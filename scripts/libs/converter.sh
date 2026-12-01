#!/bin/sh
# =============================================================================
# LanBridge - 本地订阅转换器 + 本地 ACL 规则库（POSIX sh / BusyBox ash）
# ---------------------------------------------------------------------------
# 纯 sh + awk/sed/grep，无 jq/python。输入「订阅 URL / 本地文件 / 直连 URI」，
# 自动识别 Clash/mihomo YAML、Xray JSON、base64/明文 URI 列表，输出 mihomo
# (Clash Meta) 兼容 YAML 到 $CRASHDIR/web/subscribe/<name>.yaml，配合本地 ACL
#（ACL4SSR 规则）实现无外部 subconverter 的订阅转换。
#
# 对外函数（CLI/Web 由入口脚本调用）：
#   converter_acl_update [--force]
#       下载/更新 ACL 规则到 $CRASHDIR/acl/：
#         ads.list         ← ACL4SSR Clash/BanAD.list
#         direct-domain.list ← ACL4SSR Clash/ChinaDomain.list
#         proxy-domain.list  ← ACL4SSR Clash/ProxyLite.list
#         cn-ip.list       ← ACL4SSR Clash/ChinaIp.list
#       URL 可用环境变量覆盖：CONVERTER_ACL_ADS_URL / DIRECT_URL / PROXY_URL / CNIP_URL；
#       主地址失败自动重试 jsdelivr 镜像；成功后写 $CRASHDIR/acl/VERSION。
#       测试/离线：CONVERTER_ACL_SRC_DIR=<目录>，直接从本地复制（BanAD.list 等原名
#       或 ads.list 等目标名均可），不联网。
#   converter_acl_ready        4 个 ACL 文件存在且非空则返回 0
#   converter_acl_status       打印每个 ACL 文件行数/大小/更新时间（人类可读）
#   converter_acl_webcopy      复制 $CRASHDIR/acl/*.list → $CRASHDIR/web/acl/
#   converter_generate --name NAME [--subs "URL..."] [--files "PATH..."]
#                      [--links "URI..."] [--base-url http://IP:PORT] [--inline]
#       导入输入 → 生成 web/subscribe/NAME.yaml；stdout 机读行：
#         PATH|<文件路径>  URL|<下载地址>  NODES|<节点数>  RULES|<规则数>
#       * 节点库隔离：在临时 NODE_DIR 导入，生成完删除（不污染用户节点库）
#       * 非 --inline 需要本地 ACL 已就绪（先 converter_acl_update），rule-providers
#         指向 http://<LAN IP>:<webui_port>/acl/*.list；--inline 时把 ACL 行内联，
#         不依赖 rule-providers
#   converter_list            每行 file|size|time（web/subscribe/*.yaml）
#   converter_delete NAME     删除生成的订阅文件
#
# 依赖（按 INTERFACES 加载顺序，应已 source）：common.sh（logger/webget/fsize/
#   conf_get/is_on）、uri.sh（b64_decode）、node.sh（node_import_uri /
#   node_import_xray_json / node_load）、clash.sh（clash_is_yaml/clash_import_file）、
#   sub.sh（sub_fetch，可选）、store.sh（node_list，可选）。
#
# 可选环境变量：
#   CONVERTER_ACL_SRC_DIR   本地 ACL 来源目录（离线/测试，优先于下载）
#   CONVERTER_ACL_<X>_URL   覆盖单文件下载地址（见上）
#   CONVERTER_ACL_BEHAVIOR  rule-provider behavior：留空=按任务约定
#                           （domain/domain/domain/ipcidr）；设为 classical 时
#                           4 个 rule-provider 全用 classical（ACL4SSR 文件是完整规则行）
#   CONVERTER_WEB_PORT      自动拼 rule-provider URL 时的端口（默认 8889）
#   CONVERTER_BASE_IP       自动拼 rule-provider URL 时强制使用的主机 IP
# =============================================================================

# ---------------------------------------------------------------------------
# 日志 / 路径 / 通用
# ---------------------------------------------------------------------------

_cv_log() {
    if command -v logger >/dev/null 2>&1; then
        logger "[converter] $1" 2>/dev/null || printf '%s\n' "[converter] $1" >&2
    else
        printf '%s\n' "[converter] $1" >&2
    fi
}

_cv_err() {
    if command -v logger >/dev/null 2>&1; then
        logger "[converter] 错误：$1" 31 2>/dev/null || printf '%s\n' "[converter] 错误：$1" >&2
    else
        printf '%s\n' "[converter] 错误：$1" >&2
    fi
    return 1
}

_cv_init_paths() {
    if [ -z "${CRASHDIR:-}" ]; then
        _cv_err "CRASHDIR 未设置"
        return 1
    fi
    _CV_ACL_DIR="$CRASHDIR/acl"
    _CV_WEB_DIR="$CRASHDIR/web"
    _CV_SUB_DIR="$CRASHDIR/web/subscribe"
    _CV_WEB_ACL_DIR="$CRASHDIR/web/acl"
    _CV_TMPBASE=${TMPDIR:-/tmp/LanBridge}
    _CV_CFG_FILE=${CFG_FILE:-$CRASHDIR/configs/lanbridge.conf}
    return 0
}

_cv_mkdirs() {
    mkdir -p "$_CV_ACL_DIR" "$_CV_SUB_DIR" "$_CV_WEB_ACL_DIR" "$_CV_TMPBASE" 2>/dev/null
}

# ACL 清单：dest|upstream_name|override_env
_cv_acl_items() {
    printf '%s\n' \
        'ads.list|BanAD.list|CONVERTER_ACL_ADS_URL' \
        'direct-domain.list|ChinaDomain.list|CONVERTER_ACL_DIRECT_URL' \
        'proxy-domain.list|ProxyLite.list|CONVERTER_ACL_PROXY_URL' \
        'cn-ip.list|ChinaIp.list|CONVERTER_ACL_CNIP_URL'
}

# 主下载地址（含环境变量覆盖）
_cv_acl_url_primary() { # dest upstream
    case $1 in
    ads.list) printf '%s' "${CONVERTER_ACL_ADS_URL:-https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/$2}" ;;
    direct-domain.list) printf '%s' "${CONVERTER_ACL_DIRECT_URL:-https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/$2}" ;;
    proxy-domain.list) printf '%s' "${CONVERTER_ACL_PROXY_URL:-https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/$2}" ;;
    cn-ip.list) printf '%s' "${CONVERTER_ACL_CNIP_URL:-https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/$2}" ;;
    *) printf '' ;;
    esac
}

# 备用下载地址（jsdelivr CDN；用户自定义主地址时不再覆盖备用）
_cv_acl_url_backup() { # dest upstream env
    case $3 in
    CONVERTER_ACL_ADS_URL | CONVERTER_ACL_DIRECT_URL | CONVERTER_ACL_PROXY_URL | CONVERTER_ACL_CNIP_URL)
        eval "_cv_override=\${$3:-}"
        [ -n "$_cv_override" ] && return 0
        ;;
    esac
    printf '%s' "https://testingcf.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/$2"
}

_cv_fetch_url() { # URL DEST
    _cv_fu_url=$1
    _cv_fu_out=$2
    if command -v webget >/dev/null 2>&1; then
        webget "$_cv_fu_url" "$_cv_fu_out" 90 quiet
        return $?
    fi
    if command -v sub_fetch >/dev/null 2>&1; then
        sub_fetch "$_cv_fu_url" "$_cv_fu_out"
        return $?
    fi
    return 1
}

# 规范化 ACL 文本：去 CRLF/BOM，输出为目标文件；成功返回 0
_cv_normalize_acl() { # SRC DEST
    _cv_na_src=$1
    _cv_na_dest=$2
    [ -s "$_cv_na_src" ] || return 1
    awk '{ sub(/\r$/, ""); if (NR == 1) sub(/^\357\273\277/, ""); print }' "$_cv_na_src" >"$_cv_na_dest" 2>/dev/null || return 1
    [ -s "$_cv_na_dest" ]
}

_cv_count_lines() { # FILE
    [ -f "$1" ] || {
        printf '0'
        return 0
    }
    wc -l <"$1" 2>/dev/null | tr -d ' '
}

_cv_mtime() { # FILE
    date -r "$1" '+%Y-%m-%d %H:%M:%S' 2>/dev/null && return 0
    ls -l "$1" 2>/dev/null | awk '{ print $6, $7, $8 }'
}

_cv_human_size() { # BYTES
    case ${1:-} in
    '' | *[!0-9]*) printf '0B' ;;
    *)
        if [ "$1" -ge 1048576 ]; then
            printf '%s.%sM' "$(( $1 / 1048576 ))" "$(( ($1 % 1048576) / 104857 ))"
        elif [ "$1" -ge 1024 ]; then
            printf '%s.%sK' "$(( $1 / 1024 ))" "$(( ($1 % 1024) / 102 ))"
        else
            printf '%sB' "$1"
        fi
        ;;
    esac
}

# ---------------------------------------------------------------------------
# ACL：更新 / 就绪 / 状态 / 复制到 web
# ---------------------------------------------------------------------------
converter_acl_update() {
    _cv_init_paths || return 1
    _cv_force=0
    case ${1:-} in
    --force) _cv_force=1 ;;
    '') ;;
    *)
        _cv_err "未知参数：$1"
        return 1
        ;;
    esac
    _cv_mkdirs || {
        _cv_err "无法创建 ACL 目录（$_CV_ACL_DIR）"
        return 1
    }

    _cv_ver_tmp="$_CV_TMPBASE/.aclver.$$"
    _cv_result=0
    _cv_total=0
    {
        printf 'updated=%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
        if [ -n "${CONVERTER_ACL_SRC_DIR:-}" ]; then
            printf 'source=local:%s\n' "$CONVERTER_ACL_SRC_DIR"
        else
            printf 'source=ACL4SSR/ACL4SSR@master/Clash\n'
        fi
    } >"$_cv_ver_tmp"

    for _cv_item in $(_cv_acl_items); do
        _cv_dest_name=${_cv_item%%|*}
        _cv_rest=${_cv_item#*|}
        _cv_upstream=${_cv_rest%%|*}
        _cv_env=${_cv_rest#*|}
        _cv_dest="$_CV_ACL_DIR/$_cv_dest_name"

        if [ "$_cv_force" != "1" ] && [ -s "$_cv_dest" ]; then
            _cv_log "ACL 已存在，跳过：$_cv_dest_name（用 --force 强制更新）"
        else
            _cv_src_tmp="$_CV_TMPBASE/.aclraw.$$.$_cv_dest_name"
            _cv_ok=0
            rm -f "$_cv_src_tmp" 2>/dev/null

            if [ -n "${CONVERTER_ACL_SRC_DIR:-}" ]; then
                # 离线/测试：本地来源目录（支持 upstream 原名或目标名）
                for _cv_cand in "$CONVERTER_ACL_SRC_DIR/$_cv_upstream" "$CONVERTER_ACL_SRC_DIR/$_cv_dest_name"; do
                    [ -s "$_cv_cand" ] || continue
                    cp -f "$_cv_cand" "$_cv_src_tmp" 2>/dev/null && _cv_ok=1 && break
                done
                [ "$_cv_ok" = 1 ] || _cv_log "本地 ACL 来源缺少：$_cv_upstream / $_cv_dest_name"
            else
                _cv_url=$(_cv_acl_url_primary "$_cv_dest_name" "$_cv_upstream")
                _cv_backup=$(_cv_acl_url_backup "$_cv_dest_name" "$_cv_upstream" "$_cv_env")
                if _cv_fetch_url "$_cv_url" "$_cv_src_tmp" && [ -s "$_cv_src_tmp" ]; then
                    _cv_ok=1
                elif [ -n "$_cv_backup" ]; then
                    _cv_log "主地址失败，重试镜像：$_cv_dest_name"
                    rm -f "$_cv_src_tmp" 2>/dev/null
                    if _cv_fetch_url "$_cv_backup" "$_cv_src_tmp" && [ -s "$_cv_src_tmp" ]; then
                        _cv_ok=1
                    fi
                fi
            fi

            if [ "$_cv_ok" = 1 ] && _cv_normalize_acl "$_cv_src_tmp" "$_cv_dest"; then
                chmod 644 "$_cv_dest" 2>/dev/null
                _cv_n=$(_cv_count_lines "$_cv_dest")
                _cv_log "ACL 已更新：$_cv_dest_name（$_cv_n 行）"
            else
                _cv_log "ACL 更新失败：$_cv_dest_name"
                _cv_result=1
                _cv_n=0
            fi
            rm -f "$_cv_src_tmp" 2>/dev/null
        fi

        _cv_n=$(_cv_count_lines "$_cv_dest")
        _cv_total=$((_cv_total + _cv_n))
        printf '%s=%s\n' "$_cv_dest_name" "$_cv_n" >>"$_cv_ver_tmp"
    done
    printf 'total=%s\n' "$_cv_total" >>"$_cv_ver_tmp"
    mv -f "$_cv_ver_tmp" "$_CV_ACL_DIR/VERSION" 2>/dev/null
    chmod 644 "$_CV_ACL_DIR/VERSION" 2>/dev/null

    if [ "$_cv_result" = 0 ]; then
        converter_acl_webcopy >/dev/null 2>&1 || _cv_log "ACL 复制到 web/acl 失败（rule-providers 可能不可用）"
        _cv_log "ACL 更新完成：4 个文件，共 $_cv_total 行"
    else
        _cv_log "ACL 更新部分失败（共 $_cv_total 行），请检查网络后重试"
    fi
    return $_cv_result
}

converter_acl_ready() {
    _cv_init_paths || return 1
    for _cv_r in ads.list direct-domain.list proxy-domain.list cn-ip.list; do
        [ -s "$_CV_ACL_DIR/$_cv_r" ] || return 1
    done
    return 0
}

converter_acl_status() {
    _cv_init_paths || return 1
    _cv_mkdirs
    printf 'ACL 目录：%s\n' "$_CV_ACL_DIR"
    _cv_tot=0
    _cv_totbytes=0
    for _cv_item in $(_cv_acl_items); do
        _cv_name=${_cv_item%%|*}
        _cv_file="$_CV_ACL_DIR/$_cv_name"
        if [ -s "$_cv_file" ]; then
            _cv_n=$(_cv_count_lines "$_cv_file")
            _cv_b=$(fsize "$_cv_file" 2>/dev/null)
            case $_cv_b in '' | *[!0-9]*) _cv_b=0 ;; esac
            _cv_tot=$((_cv_tot + _cv_n))
            _cv_totbytes=$((_cv_totbytes + _cv_b))
            printf '  %-18s %6s 行  %8s  %s\n' "$_cv_name" "$_cv_n" "$(_cv_human_size "$_cv_b")" "$(_cv_mtime "$_cv_file")"
        else
            printf '  %-18s %s\n' "$_cv_name" "缺失（请先 converter_acl_update）"
        fi
    done
    printf '  合计：%s 行，%s\n' "$_cv_tot" "$(_cv_human_size "$_cv_totbytes")"
    if [ -s "$_CV_ACL_DIR/VERSION" ]; then
        printf 'VERSION：\n'
        sed 's/^/  /' "$_CV_ACL_DIR/VERSION" 2>/dev/null
    fi
    converter_acl_ready
}

converter_acl_webcopy() {
    _cv_init_paths || return 1
    converter_acl_ready || {
        _cv_err "ACL 规则缺失，无法复制到 web/acl（请先 converter_acl_update）"
        return 1
    }
    mkdir -p "$_CV_WEB_ACL_DIR" 2>/dev/null || {
        _cv_err "无法创建目录（$_CV_WEB_ACL_DIR）"
        return 1
    }
    _cv_copied=0
    for _cv_item in $(_cv_acl_items); do
        _cv_name=${_cv_item%%|*}
        [ -s "$_CV_ACL_DIR/$_cv_name" ] || continue
        cp -f "$_CV_ACL_DIR/$_cv_name" "$_CV_WEB_ACL_DIR/$_cv_name" 2>/dev/null || {
            _cv_err "复制失败：$_cv_name"
            return 1
        }
        chmod 644 "$_CV_WEB_ACL_DIR/$_cv_name" 2>/dev/null
        _cv_copied=$((_cv_copied + 1))
    done
    [ -f "$_CV_ACL_DIR/VERSION" ] && cp -f "$_CV_ACL_DIR/VERSION" "$_CV_WEB_ACL_DIR/VERSION" 2>/dev/null
    chmod 755 "$_CV_WEB_DIR" "$_CV_WEB_ACL_DIR" 2>/dev/null
    _cv_log "ACL 已复制到 $_CV_WEB_ACL_DIR（$_cv_copied 个文件）"
    return 0
}

# ---------------------------------------------------------------------------
# mihomo YAML 基础工具
# ---------------------------------------------------------------------------

# YAML 双引号安全转义（纯 shell，无 fork）：输出 "..."（含外层引号）
_cv_yq() {
    _cv_yq_in=${1:-}
    _cv_yq_out=''
    while [ -n "$_cv_yq_in" ]; do
        _cv_yq_c=${_cv_yq_in%"${_cv_yq_in#?}"}
        _cv_yq_in=${_cv_yq_in#?}
        case $_cv_yq_c in
        '"') _cv_yq_out="$_cv_yq_out\\\"" ;;
        '\') _cv_yq_out="$_cv_yq_out\\\\" ;;
        *) _cv_yq_out="$_cv_yq_out$_cv_yq_c" ;;
        esac
    done
    printf '"%s"' "$_cv_yq_out"
}

# ---------------------------------------------------------------------------
# 节点渲染：统一 cv_* 变量，conf / Xray JSON 两种加载器共用
# ---------------------------------------------------------------------------
_cv_reset_fields() {
    cv_name=''
    cv_type=''
    cv_server=''
    cv_port=''
    cv_uuid=''
    cv_alter='0'
    cv_cipher=''
    cv_password=''
    cv_method=''
    cv_username=''
    cv_flow=''
    cv_network='tcp'
    cv_sec='none'
    cv_sni=''
    cv_alpn=''
    cv_fp=''
    cv_pbk=''
    cv_sid=''
    cv_skipcert='0'
    cv_path=''
    cv_host=''
    cv_service=''
    cv_early=''
}

_cv_load_conf() { # ID（使用 node.sh 的 node_load/node_* 字段）
    _cv_reset_fields
    node_load "$1" || return 1
    cv_name=${node_name:-$1}
    case ${node_type:-} in
    shadowsocks) cv_type=ss ;;
    socks) cv_type=socks5 ;;
    http) cv_type=http ;;
    vmess | vless | trojan) cv_type=${node_type} ;;
    *) return 1 ;;
    esac
    cv_server=${node_addr:-}
    cv_port=${node_port:-}
    cv_uuid=${node_uuid:-}
    cv_alter=${node_alter_id:-0}
    cv_cipher=${node_vmess_security:-auto}
    cv_password=${node_password:-}
    cv_method=${node_method:-}
    cv_username=${node_username:-}
    cv_flow=${node_flow:-}
    cv_network=${node_network:-tcp}
    cv_sec=${node_security:-none}
    cv_sni=${node_sni:-}
    cv_alpn=${node_alpn:-}
    cv_fp=${node_fp:-}
    cv_pbk=${node_pbk:-}
    cv_sid=${node_sid:-}
    cv_skipcert=${node_skip_cert:-0}
    cv_path=${node_path:-}
    cv_host=${node_host:-}
    cv_service=${node_service_name:-}
    cv_early=${node_early_data:-}
    [ -n "$cv_port" ] || return 1
    return 0
}

_cv_jget() { # FILE KEY
    grep -m1 -F -- "$2=" "$1" 2>/dev/null | cut -d= -f2-
}

# Xray outbound JSON → path=value 行（mini JSON 扫描器，纯 awk）
_cv_json_extract() {
    awk '
    BEGIN { S = ""; N = 0; I = 1 }
    { S = S (NR > 1 ? "\n" : "") $0 }
    function skipws(   c) {
        while (I <= N) {
            c = substr(S, I, 1)
            if (c == " " || c == "\t" || c == "\n" || c == "\r") I++
            else return
        }
    }
    function readstr(   o, ch, nx) {
        I++; o = ""
        while (I <= N) {
            ch = substr(S, I, 1)
            if (ch == "\\") {
                nx = substr(S, I + 1, 1); I += 2
                if (nx == "n" || nx == "r" || nx == "t") o = o " "
                else if (nx == "u") { I += 4 }
                else o = o nx
                continue
            }
            if (ch == "\"") { I++; return o }
            o = o ch; I++
        }
        return o
    }
    function readprim(   st, ch) {
        st = I
        while (I <= N) {
            ch = substr(S, I, 1)
            if (ch == "," || ch == "}" || ch == "]" || ch == " " || ch == "\t" || ch == "\n" || ch == "\r") break
            I++
        }
        return substr(S, st, I - st)
    }
    function walk(path,   c, key, idx, val) {
        skipws(); c = substr(S, I, 1)
        if (c == "{") {
            I++
            while (1) {
                skipws()
                if (substr(S, I, 1) == "}") { I++; return }
                key = readstr()
                skipws()
                if (substr(S, I, 1) == ":") I++
                walk(path == "" ? key : path "." key)
                skipws(); c = substr(S, I, 1)
                if (c == ",") { I++; continue }
                if (c == "}") { I++; return }
                return
            }
        }
        if (c == "[") {
            I++; idx = 0
            while (1) {
                skipws()
                if (substr(S, I, 1) == "]") { I++; return }
                walk(path "[" idx "]")
                idx++
                skipws(); c = substr(S, I, 1)
                if (c == ",") { I++; continue }
                if (c == "]") { I++; return }
                return
            }
        }
        if (c == "\"") { val = readstr(); print path "=" val; return }
        val = readprim(); print path "=" val
    }
    END { N = length(S); I = 1; walk("") }
    ' "$1" 2>/dev/null
}

# 从 Xray JSON 原始 outbound 文件加载 cv_*（供 node_import_xray_json 导入的节点）
_cv_load_json() { # ID
    _cv_reset_fields
    _cv_lj_file="$NODE_DIR/$1.json"
    [ -s "$_cv_lj_file" ] || return 1
    _cv_lj_fields="$_CV_TMPBASE/.jsonfields.$$"
    _cv_json_extract "$_cv_lj_file" >"$_cv_lj_fields" 2>/dev/null
    [ -s "$_cv_lj_fields" ] || {
        rm -f "$_cv_lj_fields"
        return 1
    }
    _cv_lj_proto=$(_cv_jget "$_cv_lj_fields" "protocol")
    cv_type=$_cv_lj_proto
    case $cv_type in
    shadowsocks) cv_type=ss ;;
    socks) cv_type=socks5 ;;
    vmess | vless | trojan | http) cv_type=$cv_type ;;
    *) rm -f "$_cv_lj_fields"; return 1 ;;
    esac
    cv_server=$(_cv_jget "$_cv_lj_fields" "settings.vnext[0].address")
    [ -n "$cv_server" ] || cv_server=$(_cv_jget "$_cv_lj_fields" "settings.servers[0].address")
    cv_port=$(_cv_jget "$_cv_lj_fields" "settings.vnext[0].port")
    [ -n "$cv_port" ] || cv_port=$(_cv_jget "$_cv_lj_fields" "settings.servers[0].port")
    cv_uuid=$(_cv_jget "$_cv_lj_fields" "settings.vnext[0].users[0].id")
    _cv_lj_alter=$(_cv_jget "$_cv_lj_fields" "settings.vnext[0].users[0].alterId")
    [ -n "$_cv_lj_alter" ] && cv_alter=$_cv_lj_alter
    cv_cipher=$(_cv_jget "$_cv_lj_fields" "settings.vnext[0].users[0].security")
    [ -n "$cv_cipher" ] || cv_cipher=auto
    cv_password=$(_cv_jget "$_cv_lj_fields" "settings.servers[0].password")
    cv_method=$(_cv_jget "$_cv_lj_fields" "settings.servers[0].method")
    cv_username=$(_cv_jget "$_cv_lj_fields" "settings.servers[0].users[0].user")
    cv_password=${cv_password:-$(_cv_jget "$_cv_lj_fields" "settings.servers[0].users[0].pass")}
    cv_flow=$(_cv_jget "$_cv_lj_fields" "settings.vnext[0].users[0].flow")
    cv_network=$(_cv_jget "$_cv_lj_fields" "streamSettings.network")
    [ -n "$cv_network" ] || cv_network=tcp
    cv_sec=$(_cv_jget "$_cv_lj_fields" "streamSettings.security")
    [ -n "$cv_sec" ] || cv_sec=none
    cv_sni=$(_cv_jget "$_cv_lj_fields" "streamSettings.tlsSettings.serverName")
    [ -n "$cv_sni" ] || cv_sni=$(_cv_jget "$_cv_lj_fields" "streamSettings.realitySettings.serverName")
    _cv_lj_skip=$(_cv_jget "$_cv_lj_fields" "streamSettings.tlsSettings.allowInsecure")
    [ "$_cv_lj_skip" = "true" ] && cv_skipcert=1
    cv_pbk=$(_cv_jget "$_cv_lj_fields" "streamSettings.realitySettings.publicKey")
    cv_sid=$(_cv_jget "$_cv_lj_fields" "streamSettings.realitySettings.shortId")
    cv_fp=$(_cv_jget "$_cv_lj_fields" "streamSettings.realitySettings.fingerprint")
    [ -n "$cv_fp" ] || cv_fp=$(_cv_jget "$_cv_lj_fields" "streamSettings.tlsSettings.fingerprint")
    cv_path=$(_cv_jget "$_cv_lj_fields" "streamSettings.wsSettings.path")
    cv_host=$(_cv_jget "$_cv_lj_fields" "streamSettings.wsSettings.headers.Host")
    cv_service=$(_cv_jget "$_cv_lj_fields" "streamSettings.grpcSettings.serviceName")
    rm -f "$_cv_lj_fields" 2>/dev/null
    [ -n "$cv_server" ] && [ -n "$cv_port" ] || return 1
    return 0
}

# 输出 ALPN 列表
_cv_emit_alpn() {
    [ -n "$cv_alpn" ] || return 0
    printf '    alpn:\n'
    _cv_eal_rest=$cv_alpn
    while [ -n "$_cv_eal_rest" ]; do
        _cv_eal_one=${_cv_eal_rest%%,*}
        if [ "$_cv_eal_one" = "$_cv_eal_rest" ]; then _cv_eal_rest=''; else _cv_eal_rest=${_cv_eal_rest#*,}; fi
        [ -n "$_cv_eal_one" ] && printf '      - %s\n' "$(_cv_yq "$_cv_eal_one")"
    done
}

# TLS / REALITY 段
_cv_emit_tls() { # 1=snikey(servername) 或 sni
    case $cv_sec in
    tls | reality) ;;
    *) return 0 ;;
    esac
    printf '    tls: true\n'
    if [ "$1" = "sni" ]; then
        [ -n "$cv_sni" ] && printf '    sni: %s\n' "$(_cv_yq "$cv_sni")"
    else
        [ -n "$cv_sni" ] && printf '    servername: %s\n' "$(_cv_yq "$cv_sni")"
    fi
    [ "$cv_skipcert" = "1" ] && printf '    skip-cert-verify: true\n'
    _cv_emit_alpn
    if [ "$cv_sec" = "reality" ]; then
        printf '    reality-opts:\n'
        [ -n "$cv_pbk" ] && printf '      public-key: %s\n' "$(_cv_yq "$cv_pbk")"
        [ -n "$cv_sid" ] && printf '      short-id: %s\n' "$(_cv_yq "$cv_sid")"
        printf '    client-fingerprint: %s\n' "$(_cv_yq "${cv_fp:-chrome}")"
    elif [ -n "$cv_fp" ]; then
        printf '    client-fingerprint: %s\n' "$(_cv_yq "$cv_fp")"
    fi
}

# 传输层段（ws/grpc/h2；tcp 省略）
_cv_emit_net() {
    case $cv_network in
    ws)
        printf '    network: ws\n'
        printf '    ws-opts:\n'
        printf '      path: %s\n' "$(_cv_yq "${cv_path:-/}")"
        if [ -n "$cv_host" ]; then
            printf '      headers:\n'
            printf '        Host: %s\n' "$(_cv_yq "$cv_host")"
        fi
        ;;
    grpc)
        printf '    network: grpc\n'
        printf '    grpc-opts:\n'
        printf '      grpc-service-name: %s\n' "$(_cv_yq "${cv_service:-}")"
        ;;
    h2)
        printf '    network: h2\n'
        printf '    h2-opts:\n'
        printf '      path: %s\n' "$(_cv_yq "${cv_path:-/}")"
        ;;
    tcp | '') ;;
    *)
        _cv_log "节点 ${cv_name} 的传输类型（$cv_network）mihomo 不直接支持，已按 tcp 输出"
        ;;
    esac
}

# 输出一个 proxies 条目（使用 cv_*）
_cv_emit_proxy() {
    _cv_ep_name=$1
    printf '  - name: %s\n' "$(_cv_yq "$_cv_ep_name")"
    printf '    type: %s\n' "$cv_type"
    if [ -z "$cv_server" ] || [ -z "$cv_port" ]; then
        return 1
    fi
    printf '    server: %s\n' "$(_cv_yq "$cv_server")"
    printf '    port: %s\n' "$cv_port"
    case $cv_type in
    ss)
        printf '    cipher: %s\n' "$(_cv_yq "$cv_method")"
        printf '    password: %s\n' "$(_cv_yq "$cv_password")"
        printf '    udp: true\n'
        case $cv_network in
        tcp | '') ;;
        *) _cv_log "节点 ${cv_name} 为 ss+${cv_network}（插件/传输），mihomo 需 plugin-opts，已按普通 ss 输出" ;;
        esac
        ;;
    vmess)
        printf '    uuid: %s\n' "$(_cv_yq "$cv_uuid")"
        printf '    alterId: %s\n' "${cv_alter:-0}"
        printf '    cipher: %s\n' "$(_cv_yq "${cv_cipher:-auto}")"
        printf '    udp: true\n'
        _cv_emit_tls servername
        _cv_emit_net
        ;;
    vless)
        printf '    uuid: %s\n' "$(_cv_yq "$cv_uuid")"
        [ -n "$cv_flow" ] && printf '    flow: %s\n' "$(_cv_yq "$cv_flow")"
        printf '    udp: true\n'
        _cv_emit_tls servername
        _cv_emit_net
        ;;
    trojan)
        printf '    password: %s\n' "$(_cv_yq "$cv_password")"
        printf '    udp: true\n'
        _cv_emit_tls sni
        _cv_emit_net
        ;;
    socks5)
        [ -n "$cv_username" ] && printf '    username: %s\n' "$(_cv_yq "$cv_username")"
        [ -n "$cv_password" ] && printf '    password: %s\n' "$(_cv_yq "$cv_password")"
        printf '    udp: true\n'
        ;;
    http)
        [ -n "$cv_username" ] && printf '    username: %s\n' "$(_cv_yq "$cv_username")"
        [ -n "$cv_password" ] && printf '    password: %s\n' "$(_cv_yq "$cv_password")"
        [ "$cv_sec" = "tls" ] && printf '    tls: true\n'
        ;;
    esac
    return 0
}

# ---------------------------------------------------------------------------
# 输入导入（临时 NODE_DIR，不污染用户节点库）
# ---------------------------------------------------------------------------
_cv_is_xray_json() { # FILE
    _cv_ij_file=$1
    [ -s "$_cv_ij_file" ] || return 1
    head -c 400 "$_cv_ij_file" 2>/dev/null | grep -q '{' || return 1
    grep -q '"outbounds"' "$_cv_ij_file" 2>/dev/null
}

# URI 列表文件导入：追加 id 到 $_CV_IDS；设置 _cv_imported/_cv_skipped_* 计数
_cv_import_uris() { # FILE SOURCE_LABEL
    _cv_iu_file=$1
    _cv_iu_src=$2
    _cv_iu_ok=0
    _cv_iu_bad=0
    while IFS= read -r _cv_iu_line || [ -n "$_cv_iu_line" ]; do
        _cv_iu_line=$(printf '%s' "$_cv_iu_line" | tr -d '\r')
        # 去首尾空白
        while :; do
            case $_cv_iu_line in
            ' '*) _cv_iu_line=${_cv_iu_line# } ;;
            '	'*) _cv_iu_line=${_cv_iu_line#	} ;;
            *) break ;;
            esac
        done
        while :; do
            case $_cv_iu_line in
            *' ') _cv_iu_line=${_cv_iu_line% } ;;
            *'	') _cv_iu_line=${_cv_iu_line%	} ;;
            *) break ;;
            esac
        done
        [ -z "$_cv_iu_line" ] && continue
        case $_cv_iu_line in \#*) continue ;; esac
        case $_cv_iu_line in
        *://*) ;;
        *)
            _cv_iu_bad=$((_cv_iu_bad + 1))
            [ "$_cv_iu_bad" -le 3 ] && _cv_log "跳过非 URI 行（$_cv_iu_src）：$(printf '%s' "$_cv_iu_line" | cut -c1-60)"
            continue
            ;;
        esac
        _cv_iu_id=$(node_import_uri "$_cv_iu_line" "conv:$_CV_NAME" 2>/dev/null) || _cv_iu_id=''
        if [ -n "$_cv_iu_id" ]; then
            printf '%s\n' "$_cv_iu_id" >>"$_CV_IDS"
            _cv_iu_ok=$((_cv_iu_ok + 1))
        else
            _cv_iu_bad=$((_cv_iu_bad + 1))
            [ "$_cv_iu_bad" -le 3 ] && _cv_log "跳过无法解析的链接（$_cv_iu_src）：$(printf '%s' "$_cv_iu_line" | cut -c1-60)"
        fi
    done <"$_cv_iu_file"
    _cv_IMPORTED=$((_cv_IMPORTED + _cv_iu_ok))
    _cv_SKIPPED=$((_cv_SKIPPED + _cv_iu_bad))
    [ "$_cv_iu_bad" -gt 0 ] && _cv_log "$_cv_iu_src 中跳过 $_cv_iu_bad 行无效/重复链接"
    [ "$_cv_iu_ok" -gt 0 ]
}

# base64 → URI 列表
_cv_try_base64() { # FILE OUT
    _cv_tb_in=$1
    _cv_tb_out=$2
    if command -v b64_decode >/dev/null 2>&1; then
        b64_decode "$(cat "$_cv_tb_in" 2>/dev/null)" >"$_cv_tb_out" 2>/dev/null || return 1
    elif command -v base64 >/dev/null 2>&1; then
        base64 -d "$_cv_tb_in" >"$_cv_tb_out" 2>/dev/null || return 1
    else
        return 1
    fi
    grep -q '://' "$_cv_tb_out" 2>/dev/null
}

# 自动识别并导入单个输入文件
_cv_import_input() { # FILE LABEL
    _cv_ii_file=$1
    _cv_ii_label=$2
    [ -s "$_cv_ii_file" ] || {
        _cv_log "输入为空，跳过：$_cv_ii_label"
        return 1
    }
    _cv_ii_rc=1

    # 1) Clash/mihomo YAML
    if command -v clash_is_yaml >/dev/null 2>&1 && clash_is_yaml "$_cv_ii_file" 2>/dev/null; then
        _cv_ii_out=$(clash_import_file "$_cv_ii_file" "conv:$_CV_NAME" 2>/dev/null) || _cv_ii_out=''
        _cv_ii_n=0
        if [ -n "$_cv_ii_out" ]; then
            printf '%s\n' "$_cv_ii_out" >"$_CV_TMP/clash.ids"
            while IFS='|' read -r _cv_ii_id _cv_ii_rest || [ -n "$_cv_ii_id" ]; do
                [ -n "$_cv_ii_id" ] || continue
                printf '%s\n' "$_cv_ii_id" >>"$_CV_IDS"
                _cv_ii_n=$((_cv_ii_n + 1))
            done <"$_CV_TMP/clash.ids"
            rm -f "$_CV_TMP/clash.ids" 2>/dev/null
        fi
        _cv_IMPORTED=$((_cv_IMPORTED + _cv_ii_n))
        _cv_log "导入 Clash YAML：$_cv_ii_label（$_cv_ii_n 个节点）"
        [ "$_cv_ii_n" -gt 0 ] && return 0
        return 1
    fi

    # 2) Xray JSON（完整配置）
    if _cv_is_xray_json "$_cv_ii_file"; then
        _cv_ii_out=$(node_import_xray_json "$_cv_ii_file" "conv:$_CV_NAME" 2>/dev/null) || _cv_ii_out=''
        _cv_ii_n=0
        for _cv_ii_id in $_cv_ii_out; do
            printf '%s\n' "$_cv_ii_id" >>"$_CV_IDS"
            _cv_ii_n=$((_cv_ii_n + 1))
        done
        _cv_IMPORTED=$((_cv_IMPORTED + _cv_ii_n))
        _cv_log "导入 Xray JSON：$_cv_ii_label（$_cv_ii_n 个节点）"
        [ "$_cv_ii_n" -gt 0 ] && return 0
        return 1
    fi

    # 3) base64 / 明文 URI 列表
    _cv_ii_dec="$_CV_TMPBASE/.decoded.$$"
    if _cv_try_base64 "$_cv_ii_file" "$_cv_ii_dec"; then
        _cv_log "检测到 base64 订阅：$_cv_ii_label"
        _cv_import_uris "$_cv_ii_dec" "$_cv_ii_label(base64)" && _cv_ii_rc=0
        rm -f "$_cv_ii_dec" 2>/dev/null
        return $_cv_ii_rc
    fi
    rm -f "$_cv_ii_dec" 2>/dev/null
    if grep -q '://' "$_cv_ii_file" 2>/dev/null; then
        _cv_import_uris "$_cv_ii_file" "$_cv_ii_label" && _cv_ii_rc=0
        return $_cv_ii_rc
    fi

    _cv_log "无法识别输入格式（支持 Clash YAML / Xray JSON / base64 / URI 列表）：$_cv_ii_label"
    return 1
}

# ---------------------------------------------------------------------------
# 生成：命名去重 / groups / rules / rule-providers
# ---------------------------------------------------------------------------
_cv_dedupe_names() { # 输出 "$_CV_TMP/names"：id|display_name（全局唯一）
    _cv_dn_out="$_CV_TMP/names"
    : >"$_cv_dn_out"
    _cv_dn_seen="$_CV_TMP/names.seen"
    : >"$_cv_dn_seen"
    for _cv_dn_id in $(_cv_node_ids); do
        if command -v conf_get >/dev/null 2>&1; then
            _cv_dn_name=$(conf_get "$NODE_DIR/$_cv_dn_id.conf" node_name 2>/dev/null)
        else
            _cv_dn_name=''
        fi
        [ -n "$_cv_dn_name" ] || _cv_dn_name=$_cv_dn_id
        _cv_dn_base=$_cv_dn_name
        _cv_dn_try=$_cv_dn_base
        _cv_dn_i=2
        while grep -Fxq -- "$_cv_dn_try" "$_cv_dn_seen" 2>/dev/null; do
            _cv_dn_try="$_cv_dn_base-$_cv_dn_i"
            _cv_dn_i=$((_cv_dn_i + 1))
            [ "$_cv_dn_i" -le 999 ] || break
        done
        printf '%s\n' "$_cv_dn_try" >>"$_cv_dn_seen"
        printf '%s|%s\n' "$_cv_dn_id" "$_cv_dn_try" >>"$_cv_dn_out"
    done
}

_cv_node_ids() {
    # 直接扫描临时 NODE_DIR（不依赖 store.sh 是否加载）；按 n<数字> 数值排序
    for _cv_ni_f in "$NODE_DIR"/n*.conf; do
        [ -e "$_cv_ni_f" ] || continue
        _cv_ni_id=${_cv_ni_f##*/}
        printf '%s\n' "${_cv_ni_id%.conf}"
    done | sed 's/^n//' | sort -n | sed 's/^/n/'
}

_cv_emit_groups() { # OUT —— 输出 proxy-groups（名称取自 names 文件）
    {
        printf 'proxy-groups:\n'
        printf '  - name: PROXY\n'
        printf '    type: select\n'
        printf '    proxies:\n'
        while IFS='|' read -r _cv_g_id _cv_g_name; do
            printf '      - %s\n' "$(_cv_yq "$_cv_g_name")"
        done <"$_CV_TMP/names"
        printf '  - name: Auto\n'
        printf '    type: url-test\n'
        printf '    url: http://www.gstatic.com/generate_204\n'
        printf '    interval: 300\n'
        printf '    proxies:\n'
        while IFS='|' read -r _cv_g_id _cv_g_name; do
            printf '      - %s\n' "$(_cv_yq "$_cv_g_name")"
        done <"$_CV_TMP/names"
    } >>"$1"
}

# ACL 规则行 → 带策略的 Clash 规则；无法解析输出空
_cv_acl_rule_line() { # LINE POLICY -> stdout
    _cv_ar_line=$1
    _cv_ar_policy=$2
    # 去首尾空白（纯 shell）
    while :; do
        case $_cv_ar_line in
        ' '*) _cv_ar_line=${_cv_ar_line# } ;;
        '	'*) _cv_ar_line=${_cv_ar_line#	} ;;
        *) break ;;
        esac
    done
    while :; do
        case $_cv_ar_line in
        *' ') _cv_ar_line=${_cv_ar_line% } ;;
        *'	') _cv_ar_line=${_cv_ar_line%	} ;;
        *) break ;;
        esac
    done
    [ -z "$_cv_ar_line" ] && return 0
    case $_cv_ar_line in \#*) return 0 ;; esac
    case $_cv_ar_line in
    *,*) ;;
    *) return 0 ;;
    esac
    _cv_ar_type=${_cv_ar_line%%,*}
    _cv_ar_rest=${_cv_ar_line#*,}
    _cv_ar_val=${_cv_ar_rest%%,*}
    case $_cv_ar_type in
    DOMAIN | DOMAIN-SUFFIX | DOMAIN-KEYWORD | DOMAIN-REGEX | \
    IP-CIDR | IP-CIDR6 | IP-SUFFIX | SRC-IP-CIDR | SRC-IP-CIDR6 | \
    GEOIP | GEOSITE | PROCESS-NAME | PROCESS-PATH | DST-PORT | SRC-PORT)
        ;;
    *) return 0 ;;
    esac
    [ -n "$_cv_ar_val" ] || return 0
    if [ "$_cv_ar_rest" = "$_cv_ar_val" ]; then
        printf '%s,%s,%s' "$_cv_ar_type" "$_cv_ar_val" "$_cv_ar_policy"
    else
        _cv_ar_opts=${_cv_ar_rest#*,}
        # 已有策略字样（DIRECT/PROXY/REJECT）则不加策略，避免重复
        case ",$_cv_ar_opts," in
        *,DIRECT,* | *,PROXY,* | *,REJECT,*) printf '%s,%s' "$_cv_ar_type" "$_cv_ar_val" ;;
        *) printf '%s,%s,%s,%s' "$_cv_ar_type" "$_cv_ar_val" "$_cv_ar_policy" "$_cv_ar_opts" ;;
        esac
    fi
}

_cv_emit_rules_inline() { # OUT
    _cv_ri_n=0
    _cv_ri_out="$1"
    {
        printf 'rules:\n'
        for _cv_ri_pair in "ads.list REJECT" "direct-domain.list DIRECT" "proxy-domain.list PROXY" "cn-ip.list DIRECT"; do
            _cv_ri_file=${_cv_ri_pair%% *}
            _cv_ri_pol=${_cv_ri_pair#* }
            [ -s "$_CV_ACL_DIR/$_cv_ri_file" ] || continue
            while IFS= read -r _cv_ri_line || [ -n "$_cv_ri_line" ]; do
                _cv_ri_rule=$(_cv_acl_rule_line "$_cv_ri_line" "$_cv_ri_pol")
                [ -n "$_cv_ri_rule" ] || continue
                printf '  - %s\n' "$_cv_ri_rule"
                _cv_ri_n=$((_cv_ri_n + 1))
            done <"$_CV_ACL_DIR/$_cv_ri_file"
        done
        printf '  - GEOIP,CN,DIRECT\n'
        printf '  - MATCH,PROXY\n'
    } >>"$_cv_ri_out"
    _CV_RULES_N=$((_cv_ri_n + 2))
    _cv_log "内联 ACL 规则：$_cv_ri_n 条 + GEOIP/MATCH"
}

_cv_emit_rules_acl() { # OUT BASEURL
    # ACL4SSR Clash/*.list 是「完整规则行」（DOMAIN-SUFFIX,x / IP-CIDR,x,no-resolve），
    # 因此 rule-provider 默认用 behavior=classical（mihomo 会按规则行解析，策略由 RULE-SET 指定）。
    # 如其它内核只接受 domain/ipcidr，可 export CONVERTER_ACL_BEHAVIOR=domain。
    case ${CONVERTER_ACL_BEHAVIOR:-classical} in
    domain)
        _cv_bh_ads=domain
        _cv_bh_direct=domain
        _cv_bh_proxy=domain
        _cv_bh_cnip=ipcidr
        ;;
    *)
        _cv_bh_ads=classical
        _cv_bh_direct=classical
        _cv_bh_proxy=classical
        _cv_bh_cnip=classical
        ;;
    esac
    {
        printf 'rules:\n'
        printf '  - RULE-SET,acl-ads,REJECT\n'
        printf '  - RULE-SET,acl-direct,DIRECT\n'
        printf '  - RULE-SET,acl-proxy,PROXY\n'
        printf '  - GEOIP,CN,DIRECT\n'
        printf '  - MATCH,PROXY\n'
    } >>"$1"
    _CV_RULES_N=5
    {
        printf 'rule-providers:\n'
        printf '  acl-ads:\n'
        printf '    type: http\n'
        printf '    behavior: %s\n' "$_cv_bh_ads"
        printf '    format: text\n'
        printf '    url: %s\n' "$(_cv_yq "$2/acl/ads.list")"
        printf '    path: ./ruleset/ads.list\n'
        printf '    interval: 86400\n'
        printf '  acl-direct:\n'
        printf '    type: http\n'
        printf '    behavior: %s\n' "$_cv_bh_direct"
        printf '    format: text\n'
        printf '    url: %s\n' "$(_cv_yq "$2/acl/direct-domain.list")"
        printf '    path: ./ruleset/direct-domain.list\n'
        printf '    interval: 86400\n'
        printf '  acl-proxy:\n'
        printf '    type: http\n'
        printf '    behavior: %s\n' "$_cv_bh_proxy"
        printf '    format: text\n'
        printf '    url: %s\n' "$(_cv_yq "$2/acl/proxy-domain.list")"
        printf '    path: ./ruleset/proxy-domain.list\n'
        printf '    interval: 86400\n'
        printf '  acl-cnip:\n'
        printf '    type: http\n'
        printf '    behavior: %s\n' "$_cv_bh_cnip"
        printf '    format: text\n'
        printf '    url: %s\n' "$(_cv_yq "$2/acl/cn-ip.list")"
        printf '    path: ./ruleset/cn-ip.list\n'
        printf '    interval: 86400\n'
    } >>"$1"
}

# 自动探测 rule-provider URL 前缀：http://<LAN IP>:<webui_port>
_cv_base_url() {
    if [ -n "${_CV_BASE_URL:-}" ]; then
        printf '%s' "${_CV_BASE_URL%/}"
        return 0
    fi
    _cv_bu_ip=${CONVERTER_BASE_IP:-}
    if [ -z "$_cv_bu_ip" ]; then
        if command -v detect_lan >/dev/null 2>&1 && [ -z "${LOCAL_IPS:-}" ]; then
            detect_lan >/dev/null 2>&1 || true
        fi
        if [ -n "${LOCAL_IPS:-}" ]; then
            _cv_bu_ip=${LOCAL_IPS%% *}
        fi
    fi
    if [ -z "$_cv_bu_ip" ] && command -v ip >/dev/null 2>&1; then
        _cv_bu_ip=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9][0-9.]*\).*/\1/p' | head -n 1)
    fi
    if [ -z "$_cv_bu_ip" ]; then
        _cv_bu_ip=127.0.0.1
        _cv_log "警告：未探测到局域网 IP，rule-provider URL 使用 127.0.0.1（建议传 --base-url）"
    fi
    _cv_bu_port=''
    if [ -s "$_CV_CFG_FILE" ] && command -v conf_get >/dev/null 2>&1; then
        _cv_bu_port=$(conf_get "$_CV_CFG_FILE" web_port 2>/dev/null)
        [ -n "$_cv_bu_port" ] || _cv_bu_port=$(conf_get "$_CV_CFG_FILE" webui_port 2>/dev/null)
    fi
    [ -n "$_cv_bu_port" ] || _cv_bu_port=${CONVERTER_WEB_PORT:-8889}
    printf 'http://%s:%s' "$_cv_bu_ip" "$_cv_bu_port"
}

# ---------------------------------------------------------------------------
# 生成主流程
# ---------------------------------------------------------------------------
_cv_cleanup() {
    if [ -n "${_CV_NODE_SAVED+x}" ]; then
        NODE_DIR=$_CV_NODE_SAVED
        # 兼容 node.sh 内部缓存的 _node_dir（其 _node_init_paths 会按 NODE_DIR 刷新，
        # 这里同步还原，避免未来 node.sh 缓存策略变化时写错目录）
        if [ "${_CV_NODE_DIR_CACHE_SET:-}" = "x" ]; then
            _node_dir=$_CV_NODE_DIR_CACHE_SAVED
        else
            unset _node_dir 2>/dev/null || true
        fi
        unset _CV_NODE_SAVED _CV_NODE_DIR_CACHE_SAVED _CV_NODE_DIR_CACHE_SET 2>/dev/null || true
    fi
    if [ -n "${_CV_SV_SAVED+x}" ]; then
        if [ -n "$_CV_SV_SAVED" ]; then LB_VERBOSE=$_CV_SV_SAVED; else unset LB_VERBOSE; fi
    fi
    [ -n "${_CV_TMP:-}" ] && rm -rf "$_CV_TMP" 2>/dev/null
    rm -f "${_CV_TMPBASE:-/tmp}"/.import.$$ "${_CV_TMPBASE:-/tmp}"/.decoded.$$ 2>/dev/null
    return 0
}

_cv_generate_fail() {
    _cv_err "$1"
    _cv_cleanup
    return 1
}

converter_generate() {
    _cv_init_paths || return 1
    _CV_NAME=''
    _CV_SUBS=''
    _CV_FILES=''
    _CV_LINKS=''
    _CV_BASE_URL=''
    _CV_INLINE=0

    while [ $# -gt 0 ]; do
        case $1 in
        --name)
            _CV_NAME=${2:-}
            shift 2 || shift
            ;;
        --subs)
            _CV_SUBS=${2:-}
            shift 2 || shift
            ;;
        --files)
            _CV_FILES=${2:-}
            shift 2 || shift
            ;;
        --links)
            _CV_LINKS=${2:-}
            shift 2 || shift
            ;;
        --base-url)
            _CV_BASE_URL=${2:-}
            shift 2 || shift
            ;;
        --inline)
            _CV_INLINE=1
            shift
            ;;
        *)
            _cv_err "未知参数：$1（支持 --name/--subs/--files/--links/--base-url/--inline）"
            return 1
            ;;
        esac
    done

    case $_CV_NAME in
    '')
        _cv_err "缺少 --name"
        return 1
        ;;
    *[!A-Za-z0-9_-]*)
        _cv_err "非法 NAME：$_CV_NAME（仅允许 A-Za-z0-9_-）"
        return 1
        ;;
    esac
    if [ -z "$_CV_SUBS$_CV_FILES$_CV_LINKS" ]; then
        _cv_err "缺少输入（--subs/--files/--links 至少一个）"
        return 1
    fi
    if [ "$_CV_INLINE" != "1" ]; then
        converter_acl_ready || {
            _cv_err "ACL 规则缺失，请先执行 converter_acl_update（或使用 --inline）"
            return 1
        }
        converter_acl_webcopy >/dev/null 2>&1 || {
            _cv_err "ACL 复制到 web/acl 失败（rule-providers 需要 httpd 提供这些文件）"
            return 1
        }
    fi

    _cv_mkdirs || {
        _cv_err "无法创建输出目录（$_CV_SUB_DIR）"
        return 1
    }

    # 安静模式：避免库函数日志污染 stdout 机读行
    _CV_SV_SAVED=${LB_VERBOSE:-}
    unset LB_VERBOSE 2>/dev/null || true

    _CV_TMP="$_CV_TMPBASE/.converter.$$"
    rm -rf "$_CV_TMP" 2>/dev/null
    mkdir -p "$_CV_TMP/nodes" 2>/dev/null || {
        _cv_cleanup
        _cv_err "无法创建临时目录（$_CV_TMP）"
        return 1
    }
    _CV_IDS="$_CV_TMP/ids"
    : >"$_CV_IDS"
    _CV_NODE_SAVED=${NODE_DIR:-}
    # 同步 node.sh 的内部目录缓存（_node_init_paths 每调用会按 NODE_DIR 刷新；
    # 这里显式覆盖并在 _cv_cleanup 还原，兼容未来 node.sh 缓存策略变化）
    _CV_NODE_DIR_CACHE_SAVED=${_node_dir:-}
    if [ -n "${_node_dir+x}" ]; then
        _CV_NODE_DIR_CACHE_SET=x
    else
        _CV_NODE_DIR_CACHE_SET=''
    fi
    NODE_DIR="$_CV_TMP/nodes"
    _node_dir=$NODE_DIR
    export NODE_DIR
    _cv_IMPORTED=0
    _cv_SKIPPED=0

    # 1) 订阅 URL 下载 + 导入
    _cv_subs_file="$_CV_TMP/links.txt"
    : >"$_cv_subs_file"
    _cv_sub_i=0
    for _cv_url in $_CV_SUBS; do
        _cv_sub_i=$((_cv_sub_i + 1))
        _cv_dl="$_CV_TMP/sub.$_cv_sub_i.raw"
        _cv_log "下载订阅：$_cv_url"
        _cv_dl_ok=0
        if command -v sub_fetch >/dev/null 2>&1; then
            sub_fetch "$_cv_url" "$_cv_dl" >/dev/null 2>&1 && _cv_dl_ok=1
        fi
        if [ "$_cv_dl_ok" != "1" ] && command -v webget >/dev/null 2>&1; then
            webget "$_cv_url" "$_cv_dl" 90 quiet >/dev/null 2>&1 && _cv_dl_ok=1
        fi
        if [ "$_cv_dl_ok" = 1 ] && [ -s "$_cv_dl" ]; then
            _cv_import_input "$_cv_dl" "订阅 URL $_cv_url" || _cv_log "订阅未导入节点：$_cv_url"
        else
            _cv_log "订阅下载失败，跳过：$_cv_url"
        fi
        rm -f "$_cv_dl" 2>/dev/null
    done

    # 2) 本地文件
    for _cv_file in $_CV_FILES; do
        if [ -r "$_cv_file" ]; then
            _cv_import_input "$_cv_file" "文件 $_cv_file" || _cv_log "文件未导入节点：$_cv_file"
        else
            _cv_log "文件不存在或不可读，跳过：$_cv_file"
        fi
    done

    # 3) 直连链接（URI 列表）
    if [ -n "$_CV_LINKS" ]; then
        for _cv_link in $_CV_LINKS; do
            printf '%s\n' "$_cv_link" >>"$_cv_subs_file"
        done
        _cv_import_input "$_cv_subs_file" "--links 直连链接" || _cv_log "直连链接未导入节点"
    fi

    [ "$_cv_IMPORTED" -gt 0 ] || {
        _cv_generate_fail "未导入任何节点（请检查输入链接/文件）"
        return 1
    }

    # 4) 命名去重 + 渲染 proxies
    _cv_dedupe_names
    _cv_yaml="$_CV_SUB_DIR/$_CV_NAME.yaml"
    _cv_yaml_tmp="$_CV_SUB_DIR/.$_CV_NAME.yaml.tmp.$$"
    _cv_nodes=0
    {
        printf '# LanBridge 订阅转换（mihomo/Clash Meta）\n'
        printf '# 由 scripts/libs/converter.sh 生成：%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
        printf '# 名称：%s\n' "$_CV_NAME"
        printf 'port: 7890\n'
        printf 'socks-port: 7891\n'
        printf 'allow-lan: true\n'
        printf 'mode: rule\n'
        printf 'log-level: info\n'
        printf 'proxies:\n'
        while IFS='|' read -r _cv_id _cv_disp; do
            [ -n "$_cv_id" ] || continue
            if [ -s "$NODE_DIR/$_cv_id.json" ]; then
                _cv_load_json "$_cv_id" || continue
            else
                _cv_load_conf "$_cv_id" || continue
            fi
            _cv_emit_proxy "$_cv_disp" || continue
            _cv_nodes=$((_cv_nodes + 1))
        done <"$_CV_TMP/names"
    } >"$_cv_yaml_tmp" 2>/dev/null

    [ "$_cv_nodes" -gt 0 ] || {
        rm -f "$_cv_yaml_tmp" 2>/dev/null
        _cv_generate_fail "节点渲染失败（可转换节点数为 0）"
        return 1
    }

    # 5) groups + rules + rule-providers
    _cv_emit_groups "$_cv_yaml_tmp"
    if [ -n "$_CV_BASE_URL" ]; then
        _cv_base="${_CV_BASE_URL%/}"
    else
        _cv_base=$(_cv_base_url)
    fi
    if [ "$_CV_INLINE" = "1" ]; then
        _cv_emit_rules_inline "$_cv_yaml_tmp"
    else
        _cv_emit_rules_acl "$_cv_yaml_tmp" "$_cv_base"
    fi

    chmod 600 "$_cv_yaml_tmp" 2>/dev/null
    mv -f "$_cv_yaml_tmp" "$_cv_yaml" 2>/dev/null || {
        rm -f "$_cv_yaml_tmp" 2>/dev/null
        _cv_generate_fail "写入订阅文件失败（$_cv_yaml）"
        return 1
    }
    chmod 600 "$_cv_yaml" 2>/dev/null
    chmod 755 "$_CV_WEB_DIR" "$_CV_SUB_DIR" 2>/dev/null

    _cv_out_url="$_cv_base/subscribe/$_CV_NAME.yaml"

    _cv_log "订阅已生成：$_cv_yaml（节点 $_cv_nodes，规则 $_CV_RULES_N）"
    [ "$_cv_SKIPPED" -gt 0 ] && _cv_log "共跳过 $_cv_SKIPPED 行无效/重复链接"
    printf 'PATH|%s\n' "$_cv_yaml"
    printf 'URL|%s\n' "$_cv_out_url"
    printf 'NODES|%s\n' "$_cv_nodes"
    printf 'RULES|%s\n' "$_CV_RULES_N"

    _cv_cleanup
    return 0
}

# ---------------------------------------------------------------------------
# 列表 / 删除
# ---------------------------------------------------------------------------
converter_list() {
    _cv_init_paths || return 1
    [ -d "$_CV_SUB_DIR" ] || return 0
    for _cv_l_file in "$_CV_SUB_DIR"/*.yaml; do
        [ -e "$_cv_l_file" ] || continue
        _cv_l_name=${_cv_l_file##*/}
        _cv_l_size=$(fsize "$_cv_l_file" 2>/dev/null)
        case $_cv_l_size in '' | *[!0-9]*) _cv_l_size=0 ;; esac
        printf '%s|%s|%s\n' "$_cv_l_name" "$_cv_l_size" "$(_cv_mtime "$_cv_l_file")"
    done
    return 0
}

converter_delete() {
    _cv_init_paths || return 1
    _cv_del_name=${1:-}
    case $_cv_del_name in
    '')
        _cv_err "缺少 NAME"
        return 1
        ;;
    *[!A-Za-z0-9_-]*)
        _cv_err "非法 NAME：$_cv_del_name（仅允许 A-Za-z0-9_-）"
        return 1
        ;;
    esac
    _cv_del_file="$_CV_SUB_DIR/$_cv_del_name.yaml"
    if [ -f "$_cv_del_file" ]; then
        rm -f "$_cv_del_file" 2>/dev/null || {
            _cv_err "删除失败：$_cv_del_file"
            return 1
        }
        _cv_log "已删除订阅：$_cv_del_file"
        return 0
    fi
    _cv_err "订阅不存在：$_cv_del_file"
    return 1
}
