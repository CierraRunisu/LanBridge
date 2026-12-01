#!/bin/sh
# LanBridge - 菜单：节点管理

# 分组概览不按固定字符宽度排版，避免中文名称挤到协议/地址列。
node_group_sources() {
    printf 'manual\n'
    for _gs_sid in $(list_ids "$SUB_DIR" s); do printf 'sub:%s\n' "$_gs_sid"; done
}
node_group_summary() {
    _gs_i=0
    for _gs_source in $(node_group_sources); do
        _gs_i=$((_gs_i + 1))
        _gs_count=$(node_ids_by_source "$_gs_source" | grep -c .)
        if [ "$_gs_source" = manual ]; then
            printf '  %s) 手动/本地导入 — %s 个节点\n' "$_gs_i" "$_gs_count"
        else
            _gs_sid=${_gs_source#sub:}
            printf '  %s) 订阅：%s — 实际 %s 个节点' "$_gs_i" "$(sub_field "$_gs_sid" name)" "$_gs_count"
            _gs_declared=$(sub_field "$_gs_sid" node_count)
            [ "${_gs_declared:-0}" = "$_gs_count" ] || printf '（记录 %s，需重新更新订阅）' "${_gs_declared:-0}"
            printf '\n'
        fi
    done
}
node_choose() {
    _nc_ids=$(node_ids_by_source "${1:-all}")
    [ -n "$_nc_ids" ] || { warn "该分组没有节点，请更新订阅或添加节点"; return 1; }
    _PICK_IDS=$_nc_ids
    _nc_page=${2:-0}
    _nc_total=$(printf '%s\n' "$_nc_ids" | grep -c .)
    printf '  节点 %s 个 · 第 %s/%s 页（* 为当前节点）\n' "$_nc_total" "$((_nc_page + 1))" "$(((_nc_total + 9) / 10))"
    _nc_i=0
    _nc_active=$(active_node_get)
    for _nc_id in $_nc_ids; do
        _nc_i=$((_nc_i + 1))
        [ "$_nc_i" -gt "$((_nc_page * 10))" ] && [ "$_nc_i" -le "$((_nc_page * 10 + 10))" ] || continue
        _nc_mark=' '
        [ "$_nc_id" != "$_nc_active" ] || _nc_mark='*'
        printf ' %s %s) %s [%s]\n      %s:%s\n' "$_nc_mark" "$_nc_i" "$(node_name "$_nc_id")" "$(node_field "$_nc_id" type)" "$(node_field "$_nc_id" addr)" "$(node_field "$_nc_id" port)"
    done
}
node_pick() {
    while :; do
        node_group_summary >&2
        printf '  a) 全部节点   0) 返回\n' >&2
        ask _np_group "选择分组" "0" >&2
        case "$_np_group" in
            0|'') return 1 ;;
            a|A) _np_source=all ;;
            *[!0-9]*) continue ;;
            *) _np_source=$(node_group_sources | sed -n "${_np_group}p"); [ -n "$_np_source" ] || continue ;;
        esac
        _np_page=0
        while :; do
            node_choose "$_np_source" "$_np_page" >&2 || break
            ask _np_number "节点编号（n 下一页，p 上一页，0 返回分组）" "0" >&2
            case "$_np_number" in
                0|'') break ;;
                n|N) [ "$(((_np_page + 1) * 10))" -ge "$_nc_total" ] || _np_page=$((_np_page + 1)); continue ;;
                p|P) [ "$_np_page" -le 0 ] || _np_page=$((_np_page - 1)); continue ;;
                *[!0-9]*) continue ;;
            esac
            [ "${#_np_number}" -le 6 ] && [ "$_np_number" -ge 1 ] && [ "$_np_number" -le "$_nc_total" ] || continue
            _np_id=$(printf '%s\n' "$_PICK_IDS" | sed -n "${_np_number}p")
            [ -f "$NODE_DIR/$_np_id.conf" ] || continue
            printf '%s\n' "$_np_id"
            return 0
        done
    done
}

# 手动添加节点
node_add_manual() {
    title "手动添加节点"
    echo "  协议：1=VMess  2=VLESS  3=Trojan  4=Shadowsocks  5=SOCKS  6=HTTP"
    ask _pt "请选择协议" "2"
    case "$_pt" in
        1) _type=vmess ;;
        2) _type=vless ;;
        3) _type=trojan ;;
        4) _type=shadowsocks ;;
        5) _type=socks ;;
        6) _type=http ;;
        *) err "无效协议"; return 1 ;;
    esac
    ask _name "节点名称" "$_type节点"
    ask _addr "服务器地址" ""
    [ -z "$_addr" ] && { err "地址不能为空"; return 1; }
    ask _port "端口" "443"
    _id=$(gen_id "$NODE_DIR" n)
    _f="$NODE_DIR/$_id.conf"
    : >"$_f"
    conf_set "$_f" node_id "$_id"
    conf_set "$_f" node_name "$_name"
    conf_set "$_f" node_type "$_type"
    conf_set "$_f" node_addr "$_addr"
    conf_set "$_f" node_port "$_port"
    conf_set "$_f" node_source manual

    case "$_type" in
        vmess|vless)
            ask _uuid "UUID" ""
            [ -z "$_uuid" ] && { err "UUID 不能为空"; rm -f "$_f"; return 1; }
            conf_set "$_f" node_uuid "$_uuid"
            ask _flow "flow（如 xtls-rprx-vision，可空）" ""
            [ -n "$_flow" ] && conf_set "$_f" node_flow "$_flow"
            if [ "$_type" = "vmess" ]; then
                ask _aid "alterId" "0"
                conf_set "$_f" node_alter_id "$_aid"
                conf_set "$_f" node_vmess_security auto
            fi
            ;;
        trojan)
            ask _pwd "密码" ""
            conf_set "$_f" node_password "$_pwd"
            ;;
        shadowsocks)
            ask _method "加密方式（如 aes-256-gcm / 2022-blake3-aes-128-gcm）" "aes-256-gcm"
            conf_set "$_f" node_method "$_method"
            ask _pwd "密码" ""
            conf_set "$_f" node_password "$_pwd"
            ;;
        socks|http)
            ask _user "用户名（可空）" ""
            [ -n "$_user" ] && conf_set "$_f" node_username "$_user"
            ask _pwd "密码（可空）" ""
            [ -n "$_pwd" ] && conf_set "$_f" node_password "$_pwd"
            ;;
    esac

    echo "  传输方式：1=tcp  2=ws  3=grpc  4=httpupgrade  5=xhttp"
    ask _nt "请选择" "1"
    case "$_nt" in
        2) conf_set "$_f" node_network ws; ask _path "path" "/"; conf_set "$_f" node_path "$_path"; ask _host "Host（可空）" ""; [ -n "$_host" ] && conf_set "$_f" node_host "$_host" ;;
        3) conf_set "$_f" node_network grpc; ask _svc "serviceName" ""; [ -n "$_svc" ] && conf_set "$_f" node_service_name "$_svc" ;;
        4) conf_set "$_f" node_network httpupgrade; ask _path "path" "/"; conf_set "$_f" node_path "$_path"; ask _host "Host（可空）" ""; [ -n "$_host" ] && conf_set "$_f" node_host "$_host" ;;
        5) conf_set "$_f" node_network xhttp; ask _path "path" "/"; conf_set "$_f" node_path "$_path"; ask _host "Host（可空）" ""; [ -n "$_host" ] && conf_set "$_f" node_host "$_host" ;;
        *) conf_set "$_f" node_network tcp ;;
    esac

    if [ "$_type" != "socks" ] && [ "$_type" != "http" ]; then
        echo "  安全：1=tls  2=reality  3=none"
        ask _sec "请选择" "1"
        case "$_sec" in
            2)
                conf_set "$_f" node_security reality
                ask _sni "SNI" "$_addr"
                conf_set "$_f" node_sni "$_sni"
                ask _pbk "REALITY publicKey" ""
                conf_set "$_f" node_pbk "$_pbk"
                ask _sid "REALITY shortId（可空）" ""
                [ -n "$_sid" ] && conf_set "$_f" node_sid "$_sid"
                ask _fp "指纹（chrome/firefox/safari）" "chrome"
                conf_set "$_f" node_fp "$_fp"
                ;;
            1)
                conf_set "$_f" node_security tls
                ask _sni "SNI（可空，默认同地址）" "$_addr"
                conf_set "$_f" node_sni "$_sni"
                ask _fp "指纹（可空）" "chrome"
                [ -n "$_fp" ] && conf_set "$_f" node_fp "$_fp"
                ;;
            *) conf_set "$_f" node_security none ;;
        esac
    fi

    if node_validate "$_id" >/dev/null 2>&1; then
        green "节点已添加：$_name（$_id）"
        if [ -z "$(active_node_get)" ]; then
            active_node_set "$_id"
            green "已自动选为当前节点"
        fi
        return 0
    fi
    err "节点校验失败，已删除"
    rm -f "$_f"
    return 1
}

# 导入 URI
node_import_interactive() {
    title "导入节点链接"
    say "支持：vmess:// vless:// trojan:// ss:// socks:// http(s)://"
    say "PS：机场订阅请使用【订阅管理】功能导入"
    ask _uri "请粘贴节点链接" ""
    [ -z "$_uri" ] && return 1
    _id=$(node_import_uri "$_uri" manual 2>/dev/null)
    if [ -n "$_id" ]; then
        green "导入成功：$(node_name "$_id")（$_id）"
        if [ -z "$(active_node_get)" ]; then
            active_node_set "$_id"
            green "已自动选为当前节点"
        fi
        reload_if_running
    else
        err "导入失败：链接格式不受支持或字段缺失"
    fi
}

# 从 Xray JSON 文件导入
node_import_json_interactive() {
    title "从 Xray JSON 配置导入"
    ask _file "请输入 JSON 文件路径（可上传到 /tmp）" "/tmp/config.json"
    [ -f "$_file" ] || { err "文件不存在：$_file"; return 1; }
    _ids=$(node_import_xray_json "$_file" manual 2>/dev/null)
    _n=0
    for _i in $_ids; do _n=$((_n + 1)); done
    if [ "$_n" -gt 0 ]; then
        green "导入成功：$_n 个节点"
        for _i in $_ids; do say "  - $_i $(node_name "$_i")"; done
        [ -z "$(active_node_get)" ] && active_node_set "$(echo "$_ids" | head -n 1)"
    else
        err "未从配置中解析出可用节点"
    fi
}

menu_node() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── 节点分组（切换时进入分组选择）──"
        node_group_summary
        echo ""
        echo "  1. 切换当前节点"
        echo "  2. 导入节点链接（URI）"
        echo "  3. 手动添加节点"
        echo "  4. 从 Xray JSON 文件导入"
        echo "  5. 删除节点"
        echo "  6. 节点测速（全部）"
        echo "  7. 单个节点测速"
        echo "  8. 负载均衡开关"
        echo "  9. 自动选择最快节点"
        echo " 10. 故障自动切换开关（当前：$(cfg_get auto_switch))"
        echo " 11. 从 Clash/mihomo YAML 导入节点"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1)
                _id=$(node_pick) || continue
                active_node_set "$_id" || { err "节点选择无效"; pause; continue; }
                cfg_set balancer OFF
                if reload_if_running; then
                    green "当前节点已切换为：$(node_name "$_id")（单节点模式）"
                else
                    err "节点已保存，但服务重启失败，请检查日志"
                fi
                pause
                ;;
            2) menu_clear; node_import_interactive; pause ;;
            3) menu_clear; node_add_manual; pause ;;
            4) menu_clear; node_import_json_interactive; pause ;;
            5)
                _id=$(node_pick) || continue
                confirm "确定删除节点「$(node_name "$_id")」？" "n" || continue
                node_delete "$_id"
                green "已删除"
                reload_if_running
                pause
                ;;
            6) menu_clear; latency_all; pause ;;
            7)
                _id=$(node_pick) || continue
                menu_clear
                latency_show_one "$_id"
                pause
                ;;
            8)
                if is_on "$(cfg_get balancer)"; then
                    cfg_set balancer OFF
                    green "负载均衡已关闭（使用当前节点）"
                else
                    cfg_set balancer ON
                    green "负载均衡已开启（对所有节点按 leastPing 自动选择）"
                fi
                reload_if_running
                pause
                ;;
            9)
                menu_clear
                node_best
                pause
                ;;
            10)
                if is_on "$(cfg_get auto_switch)"; then
                    cfg_set auto_switch OFF
                    green "故障自动切换：已关闭"
                else
                    cfg_set auto_switch ON
                    green "故障自动切换：已开启（每 $(cfg_get auto_switch_interval) 分钟检查一次）"
                fi
                task_sync >/dev/null 2>&1
                pause
                ;;
            11)
                menu_clear
                title "从 Clash/mihomo YAML 导入节点"
                if ! command -v clash_import_file >/dev/null 2>&1; then
                    err "clash.sh 解析库未安装（请先更新脚本）"
                    pause
                    continue
                fi
                ask _file "请输入 YAML 文件路径（可上传到 /tmp）" "/tmp/clash.yaml"
                if [ -f "$_file" ]; then
                    _out=$(clash_import_file "$_file" manual 2>/dev/null)
                    _cnt=$(printf '%s\n' "$_out" | grep -c '^n[0-9]')
                    if [ "$_cnt" -gt 0 ]; then
                        green "已导入 $_cnt 个节点"
                        [ -z "$(active_node_get)" ] && active_node_set "$(printf '%s\n' "$_out" | grep '^n[0-9]' | head -n 1 | cut -d'|' -f1)"
                    else
                        err "未导入任何节点（格式不支持或类型全部被跳过）"
                    fi
                else
                    err "文件不存在：$_file"
                fi
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}
