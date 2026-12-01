#!/bin/sh
# LanBridge - 订阅管理（拉取/解析/导入节点）
# 依赖：common.sh store.sh uri.sh node.sh

# 带 UA 下载：sub_fetch URL FILE [UA]
sub_fetch() {
    _url=$1
    _out=$2
    _ua=${3:-LanBridge/1.0 (Xray)}
    mkdir -p "$(dirname "$_out")" 2>/dev/null
    _sf_tls=''; _sf_wget_tls=''
    if [ "${LB_INSECURE:-0}" = 1 ]; then _sf_tls=-k; _sf_wget_tls=--no-check-certificate; fi
    if have curl; then
        curl $_sf_tls -fsSL --connect-timeout 15 --max-time 90 -A "$_ua" -o "$_out" "$_url" 2>/dev/null
    elif have wget; then
        wget -q $_sf_wget_tls --timeout=60 --user-agent="$_ua" -O "$_out" "$_url" 2>/dev/null
    else
        err "缺少 curl/wget，无法更新订阅"
        return 1
    fi
    [ -s "$_out" ]
}

# 是否 Xray JSON 配置
sub_is_xray_json() {
    _f=$1
    head -c 200 "$_f" 2>/dev/null | grep -q '{' && grep -q '"outbounds"' "$_f" 2>/dev/null
}

# 是否 base64 内容
sub_try_base64() {
    _in=$1
    _out=$2
    b64_decode "$(cat "$_in")" >"$_out" 2>/dev/null || return 1
    grep -q '://' "$_out" 2>/dev/null
}

# 通过订阅转换后端获取 URI 列表
# 生成：sub_convert URL OUT
sub_convert() {
    _url=$1
    _out=$2
    _conv=$(cfg_get sub_converter)
    if [ -z "$_conv" ]; then
        err "该订阅为 Clash 格式，需要先配置「订阅转换后端」"
        return 1
    fi
    _enc=$(url_encode "$_url")
    case "$_conv" in
        *'?') _full="${_conv}target=mixed&url=${_enc}" ;;
        *) _full="${_conv}?target=mixed&url=${_enc}" ;;
    esac
    logger "使用订阅转换：$_conv"
    if ! sub_fetch "$_full" "$_out.tmp" "LanBridge/1.0"; then
        rm -f "$_out.tmp"
        err "订阅转换后端请求失败"
        return 1
    fi
    if sub_try_base64 "$_out.tmp" "$_out"; then
        rm -f "$_out.tmp"
        return 0
    fi
    # 有些后端直接返回 URI 列表
    if grep -q '://' "$_out.tmp" 2>/dev/null; then
        mv -f "$_out.tmp" "$_out"
        return 0
    fi
    rm -f "$_out.tmp"
    err "订阅转换结果无法解析"
    return 1
}

# 导入 URI 列表文件：sub_import_uris 文件 订阅id 输出记录
sub_import_uris() {
    _file=$1
    _sid=$2
    _cnt=0
    _ids=''
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line=$(printf '%s' "$_line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [ -z "$_line" ] && continue
        case "$_line" in \#*) continue ;; esac
        case "$_line" in
            vmess://*|vless://*|trojan://*|ss://*|socks://*|http://*|https://*)
                _nid=$(node_import_uri "$_line" "sub:$_sid") || continue
                [ -n "$_nid" ] && { _cnt=$((_cnt + 1)); _ids="$_ids $_nid"; }
                ;;
            *)
                # 订阅内容可能带编号/注释，忽略
                ;;
        esac
    done <"$_file"
    echo "$_cnt $_ids"
}

# 更新单个订阅：sub_update ID
sub_update_raw() {
    _sid=$1
    [ -f "$SUB_DIR/$_sid.conf" ] || { err "订阅 $_sid 不存在"; return 1; }
    sub_load "$_sid"
    _su_active=$(active_node_get)
    _su_active_source=$(node_field "$_su_active" source)
    _su_active_key=''
    if [ "$_su_active_source" = "sub:$_sid" ]; then
        _su_active_key=$(_sub_node_key "$_su_active")
    fi
    [ "$sub_enabled" = "OFF" ] && { logger "订阅 $_sid 已停用，跳过"; return 0; }
    [ -z "$sub_url" ] && { err "订阅 $_sid 未配置 URL"; return 1; }

    title "更新订阅：$sub_name"
    _raw="$TMPDIR/.sub_${_sid}.raw"
    _uris="$TMPDIR/.sub_${_sid}.uris"
    rm -f "$_raw" "$_uris"

    say "下载订阅：$sub_url"
    if ! sub_fetch "$sub_url" "$_raw" "$sub_ua"; then
        err "订阅下载失败"
        return 1
    fi
    _size=$(fsize "$_raw")
    say "下载完成（$_size 字节），解析中..."

    _type=$sub_type
    [ "$_type" = "auto" ] && _type=''
    _parsed=0
    _clash_yaml=0
    if [ -z "$_type" ] && command -v clash_is_yaml >/dev/null 2>&1 && clash_is_yaml "$_raw"; then
        _clash_yaml=1
    fi
    if [ "$_type" = "clash" ] && command -v clash_import_file >/dev/null 2>&1; then
        _clash_yaml=1
    fi
    if [ "$_clash_yaml" = "1" ]; then
        # Clash/mihomo YAML：原生解析 proxies + rules（不依赖订阅转换）
        _ids=$(clash_import_file "$_raw" "sub:$_sid" 2>/dev/null | grep '^n[0-9]' | cut -d'|' -f1 | tr '\n' ' ')
        _cnt=0
        for _i in $_ids; do _cnt=$((_cnt + 1)); done
        if [ "$_cnt" -gt 0 ]; then
            _parsed=1
            say "已导入 $_cnt 个节点（Clash/mihomo YAML）"
            if is_on "$(sub_field "$_sid" import_rules)"; then
                mkdir -p "$RULE_DIR/clash"
                _rout=$(clash_import_rules "$_raw" "$RULE_DIR/clash/$_sid.list" 2>/dev/null)
                _rcnt=$(printf '%s\n' "$_rout" | grep -v '^$' | wc -l | tr -d ' ')
                [ "${_rcnt:-0}" -gt 0 ] && say "已导入 $_rcnt 条 Clash 分流规则（订阅规则文件）"
            else
                rm -f "$RULE_DIR/clash/$_sid.list"
            fi
        fi
    elif [ "$_type" = "json" ] || { [ -z "$_type" ] && sub_is_xray_json "$_raw"; }; then
        # Xray 完整配置
        _ids=$(node_import_xray_json "$_raw" "sub:$_sid") || _ids=''
        _cnt=0
        for _i in $_ids; do _cnt=$((_cnt + 1)); done
        if [ "$_cnt" -gt 0 ]; then
            _parsed=1
            say "已导入 $_cnt 个节点（Xray JSON）"
        fi
    elif [ "$_type" = "clash" ]; then
        # 没有 clash.sh 解析库时，回退到订阅转换后端
        if sub_convert "$sub_url" "$_uris"; then
            set -- $(sub_import_uris "$_uris" "$_sid")
            _cnt=$1
            shift; _ids="$*"
            [ "$_cnt" -gt 0 ] && _parsed=1 && say "已导入 $_cnt 个节点（订阅转换）"
        fi
    else
        # auto：先试 base64，再试明文 URI
        if sub_try_base64 "$_raw" "$_uris"; then
            set -- $(sub_import_uris "$_uris" "$_sid")
            _cnt=$1
            shift; _ids="$*"
        elif grep -q '://' "$_raw" 2>/dev/null; then
            cp -f "$_raw" "$_uris"
            set -- $(sub_import_uris "$_uris" "$_sid")
            _cnt=$1
            shift; _ids="$*"
        elif sub_convert "$sub_url" "$_uris"; then
            set -- $(sub_import_uris "$_uris" "$_sid")
            _cnt=$1
            shift; _ids="$*"
        else
            _cnt=0
        fi
        [ "${_cnt:-0}" -gt 0 ] && _parsed=1 && say "已导入 ${_cnt} 个节点"
    fi

    if [ "$_parsed" != "1" ]; then
        err "订阅解析失败：无法识别格式（支持 Clash/mihomo YAML / Xray JSON / base64 URI 列表 / 明文 URI）"
        rm -f "$_raw" "$_uris"
        return 1
    fi

    # 清理该订阅旧节点（新节点已导入，旧节点根据 source 删除）
    for _f in "$NODE_DIR"/n*.conf; do
        [ -e "$_f" ] || continue
        [ "$(conf_get "$_f" node_source)" = "sub:$_sid" ] || continue
        _nid=${_f##*/}
        _nid=${_nid%.conf}
        case " $_ids " in
            *" $_nid "*) continue ;;   # 新导入的保留
        esac
        rm -f "$_f" "$NODE_DIR/$_nid.json"
    done

    # 更新订阅元数据
    sub_set_field "$_sid" last_update "$(date '+%Y-%m-%d %H:%M')"
    sub_set_field "$_sid" node_count "$_cnt"
    sub_set_field "$_sid" nodes "$_ids"

    # 更新当前订阅时，按原节点身份映射到新 ID；找不到则选该分组第一个。
    if { [ "$_su_active_source" = "sub:$_sid" ] || [ -z "$(active_node_get)" ]; } && [ -n "$_ids" ]; then
        _first=$(printf '%s\n' "$_ids" | awk '{print $1}')
        if [ -n "$_su_active_key" ]; then
            for _su_id in $_ids; do
                if [ "$(_sub_node_key "$_su_id")" = "$_su_active_key" ]; then _first=$_su_id; break; fi
            done
        fi
        active_node_set "$_first"
        say "已自动选择节点：$(node_name "$_first")"
    fi

    rm -f "$_raw" "$_uris"
    _su_changed=1
    green "订阅「$sub_name」更新完成：$_cnt 个节点"
    logger "订阅 $_sid 更新完成：$_cnt 个节点"
    return 0
}

_sub_node_key() {
    [ -f "$NODE_DIR/$1.conf" ] || return 0
    awk -F= '$1 ~ /^node_(name|type|addr|port|uuid|password|method|network|path|host|sni|security|pbk|sid)$/ {print}' "$NODE_DIR/$1.conf" | sort
}

# 更新全部订阅
sub_update_all() {
    _list=$(list_ids "$SUB_DIR" s)
    if [ -z "$_list" ]; then
        warn "没有订阅"
        return 1
    fi
    _ok=0
    _fail=0
    for _sid in $_list; do
        if sub_update "$_sid"; then
            _ok=$((_ok + 1))
        else
            _fail=$((_fail + 1))
        fi
    done
    say ""
    say "订阅更新完成：成功 $_ok，失败 $_fail"
    [ "$_fail" -eq 0 ]
}

    # 新增订阅交互辅助
sub_add_interactive() {
    ask _url "请输入订阅链接"
    [ -z "$_url" ] && { err "订阅链接不能为空"; return 1; }
    ask _name "订阅名称" "订阅$(($(sub_count) + 1))"
    say "格式：1=自动识别 2=Xray JSON 3=Clash/mihomo YAML（YAML 也支持自动识别）"
    ask _t "选择格式" "1"
    case "$_t" in
        2) _type=json ;;
        3) _type=clash ;;
        *) _type=auto ;;
    esac
    _sid=$(sub_new "$_name" "$_url" "$_type") || return 1
    green "订阅已添加：$_sid（$_name）"
    confirm "该订阅是 Clash/mihomo YAML 时，是否同时导入其分流规则？" "n" && \
        sub_set_field "$_sid" import_rules ON
    confirm "是否立即更新该订阅？" "y" && sub_update "$_sid"
}

# Existing subscriptions always use isolated candidates; automatic application is opt-in.
sub_update() {
    _safe_sid=$1
    if [ -f "$CRASHDIR/scripts/libs/sub-preview.sh" ] && grep -l "^node_source='sub:$_safe_sid'$" "$NODE_DIR"/n*.conf >/dev/null 2>&1;then
        _safe_out=$(sh "$CRASHDIR/scripts/libs/sub-preview.sh" "$_safe_sid" auto) || { err "订阅预览失败，原节点未修改";return 1; }
        printf '%s\n' "$_safe_out"
    else sub_update_raw "$_safe_sid";fi
}
