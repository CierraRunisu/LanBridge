#!/bin/sh
# LanBridge - 主入口：菜单 / 非交互子命令
# 安装后可通过 lanbridge / sx 命令调用

CRASHDIR=$(cd "$(dirname "$0")" && pwd)
export CRASHDIR
LB_LIB="$CRASHDIR/scripts/libs"

. "$LB_LIB/common.sh"
. "$LB_LIB/detect.sh"
. "$LB_LIB/store.sh"
. "$LB_LIB/json.sh"
. "$LB_LIB/uri.sh" 2>/dev/null || true
. "$LB_LIB/node.sh" 2>/dev/null || true
[ -f "$LB_LIB/clash.sh" ] && . "$LB_LIB/clash.sh"
[ -f "$LB_LIB/converter.sh" ] && . "$LB_LIB/converter.sh"
. "$LB_LIB/config.sh"
. "$LB_LIB/firewall.sh" 2>/dev/null || true
. "$LB_LIB/dns.sh" 2>/dev/null || true
. "$LB_LIB/service.sh"
. "$LB_LIB/mosdns.sh"
. "$LB_LIB/core.sh"
. "$LB_LIB/geo.sh"
. "$LB_LIB/sub.sh"
. "$LB_LIB/task.sh"
. "$LB_LIB/latency.sh"

detect_arch
load_config
detect_systype

# ---------- 帮助 ----------
show_help() {
    cat <<EOF
LanBridge $(cat "$CRASHDIR/VERSION" 2>/dev/null || echo '') - 小米路由器 BE10000 Xray 透明代理管理脚本

用法：lanbridge [命令] [参数]

  直接运行                进入交互菜单
  start                   启动服务
  stop                    停止服务
  restart                 重启服务
  status                  查看运行状态
  on | off                setup/teardown（start/stop 别名）
  node list               节点列表
  node use <id>           切换节点
  node add <uri>          添加单个节点链接（vmess/vless/trojan/ss/socks/http）
  node add-file <文件|->  从文件/stdin 批量导入节点链接
  node test [id|--all]    URLTest 测速（默认 Google 204）
  node urltest [id|--all] [URL]  URLTest 测速，可自定义测试地址
  node tcping [id|--all]  TCPing 测速（TCP 握手延迟）
  node best [URL]         测速全部节点并自动切换到最快节点
  node autoswitch         故障自动切换（当前节点不可用时自动换最快节点）
  node clash <文件|->     从 Clash/mihomo YAML 导入节点
  sub list                订阅列表
  sub add <url> [名称]    添加订阅
  sub rules <id> ON|OFF   订阅更新时是否导入 Clash YAML 分流规则
  sub update [id|--all]   更新订阅
  rules list              查看分流规则
  rules add "..."         添加自定义分流规则
  rules clash <文件|->    从 Clash/mihomo YAML 导入分流规则
  convert acl             下载/更新本地通用 ACL 规则库
  convert yaml            订阅/链接 → 本地 Clash YAML（子命令与参数见 help 注释）
  convert list|del NAME   查看/删除已生成的 YAML
  update core [版本]      更新 Xray 核心（版本可填 stable/prerelease/vX）
  update geo [lite|full]  更新规则库（lite=内置精简版无需联网，full=完整版约20MB）
  update script           更新脚本（需配置 update_url）
  core latest [stable|prerelease]  查询远端最新版本（不升级）
  dns status|antipollution|default|engine 查看 DNS / 一键抗污染 / 默认 DoH / 切换 DNS 引擎（xray|mosdns）
  mosdns update|status|settings     mosdns：更新规则 / 状态 / 查看手动设置
  mosdns set <键> <值>              缓存、并发、上游等（如 cache_size 65536）
  task sync               同步定时任务到 crontab
  web on [端口] | web off 启停 Web 面板（默认端口 8889）
  web reset-password      管理员密码恢复为 admin（退出原会话）
  log [行数]              查看日志
  doctor                  环境自检
  uninstall               卸载
  help                    显示本帮助
EOF
}

# ---------- 交互菜单 ----------
menu_main() {
    . "$CRASHDIR/scripts/menu.sh"
    menu_run
}

# ---------- 非交互命令 ----------
need_node() {
    [ -n "$(active_node_get)" ] || { err "尚未选择节点（node list / node use <id>）"; exit 1; }
}

case "${1:-}" in
    ''|menu)
        menu_main
        ;;
    help|-h|--help)
        show_help
        ;;
    start|on)
        sh "$CRASHDIR/scripts/start.sh" start
        ;;
    stop|off)
        sh "$CRASHDIR/scripts/start.sh" stop
        ;;
    restart)
        sh "$CRASHDIR/scripts/start.sh" restart
        ;;
    status)
        sh "$CRASHDIR/scripts/start.sh" status
        ;;
    init)
        sh "$CRASHDIR/scripts/start.sh" init
        ;;
    node)
        case "${2:-}" in
            list|ls)
                _first=1
                node_list | while IFS='|' read -r _id _name _type _addr; do
                    _mark=' '
                    [ "$_id" = "$(active_node_get)" ] && _mark='*'
                    printf ' %s %-3s %-26s %-10s %s\n' "$_mark" "$_id" "$_name" "$_type" "$_addr"
                done
                ;;
            use)
                [ -n "${3:-}" ] || { err "用法：lanbridge node use <节点id>"; exit 1; }
                [ -f "$NODE_DIR/$3.conf" ] || { err "节点不存在：$3"; exit 1; }
                active_node_set "$3" || exit 1
                cfg_set balancer OFF || exit 1
                reload_if_running || { err "节点已保存，但服务重启失败，请检查日志"; exit 1; }
                green "已切换节点：$(node_name "$3")（单节点模式）"
                ;;
            test)
                if [ "${3:-}" = "--all" ] || [ -z "${3:-}" ]; then
                    latency_all
                else
                    latency_show_one "$3"
                fi
                ;;
            urltest)
                _target=${3:-}
                _url=${4:-}
                if [ "$_target" = "--all" ] || [ -z "$_target" ]; then
                    urltest_all "$_url"
                else
                    node_urltest "$_target" "$_url"
                fi
                ;;
            best)
                node_best "${3:-}"
                ;;
            autoswitch)
                node_autoswitch
                ;;
            clash)
                _src=${3:-}
                [ -z "$_src" ] && { err "用法：lanbridge node clash <YAML文件|->"; exit 1; }
                if [ "$_src" = "-" ]; then
                    _src="$TMPDIR/.stdin_clash.$$"
                    cat >"$_src"
                fi
                [ -f "$_src" ] || { err "文件不存在：$_src"; exit 1; }
                if ! command -v clash_import_file >/dev/null 2>&1; then
                    err "clash.sh 解析库未安装（请先更新脚本）"
                    exit 1
                fi
                _out=$(clash_import_file "$_src" manual 2>/dev/null)
                _cnt=$(printf '%s\n' "$_out" | grep -c '^n[0-9]')
                if [ "$_cnt" -gt 0 ]; then
                    if [ "${LB_MACHINE:-0}" = "1" ]; then
                        printf '%s\n' "$_out" | grep '^n[0-9]'
                        printf 'COUNT|%s\n' "$_cnt"
                    else
                        printf '%s\n' "$_out" | grep '^n[0-9]' | while IFS='|' read -r _id _name _typ _addr; do
                            say "  导入：$_name（$_id，$_typ，$_addr）"
                        done
                        green "共从 Clash/mihomo YAML 导入 $_cnt 个节点"
                    fi
                else
                    [ "${LB_MACHINE:-0}" = "1" ] && echo "COUNT|0" || err "未从 YAML 中导入任何节点"
                    exit 1
                fi
                ;;
            tcping)
                _target=${3:-}
                if [ "$_target" = "--all" ] || [ -z "$_target" ]; then
                    tcping_all
                else
                    node_tcping "$_target"
                fi
                ;;
            add)
                shift 2
                _uri="$*"
                if [ -z "$_uri" ]; then
                    err "用法：lanbridge node add \"<节点链接>\""
                    exit 1
                fi
                _id=$(node_import_uri "$_uri" manual 2>/dev/null)
                if [ -n "$_id" ]; then
                    if [ "${LB_MACHINE:-0}" = "1" ]; then
                        printf '%s|%s\n' "$_id" "$(node_name "$_id")"
                    else
                        green "导入成功：$(node_name "$_id")（$_id）"
                    fi
                else
                    [ "${LB_MACHINE:-0}" = "1" ] && echo "ERR|导入失败" || err "导入失败：链接格式不受支持或字段缺失"
                    exit 1
                fi
                ;;
            add-file)
                _src=${3:-}
                if [ -z "$_src" ]; then
                    err "用法：lanbridge node add-file <文件路径|->"
                    exit 1
                fi
                if [ "$_src" = "-" ]; then
                    _src="$TMPDIR/.stdin_uris.$$"
                    cat >"$_src"
                fi
                if [ ! -f "$_src" ]; then
                    err "文件不存在：$_src"
                    exit 1
                fi
                _cnt=0
                while IFS= read -r _line; do
                    _line=$(printf '%s' "$_line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
                    [ -z "$_line" ] && continue
                    case "$_line" in \#*) continue ;; esac
                    _id=$(node_import_uri "$_line" manual 2>/dev/null) || {
                        [ "${LB_MACHINE:-0}" = "1" ] && echo "ERR|无法解析：$(echo "$_line" | cut -c1-40)"
                        continue
                    }
                    [ -n "$_id" ] && {
                        _cnt=$((_cnt + 1))
                        if [ "${LB_MACHINE:-0}" = "1" ]; then
                            printf '%s|%s\n' "$_id" "$(node_name "$_id")"
                        else
                            say "  导入成功：$(node_name "$_id")（$_id）"
                        fi
                    }
                done <"${_src}"
                [ "${LB_MACHINE:-0}" = "1" ] || green "共导入 $_cnt 个节点"
                [ "$_cnt" -gt 0 ] || exit 1
                ;;
            del)
                [ -n "${3:-}" ] || { err "用法：lanbridge node del <节点id>"; exit 1; }
                node_delete "$3"
                ;;
            *)
                err "未知 node 子命令：${2:-}"
                exit 1
                ;;
        esac
        ;;
    sub)
        case "${2:-}" in
            list|ls)
                sub_list | while IFS='|' read -r _id _name _cnt _last _st; do
                    printf ' %-3s %-24s 节点:%-4s %-16s %s\n' "$_id" "$_name" "$_cnt" "$_last" "$_st"
                done
                ;;
            update)
                _su_changed=0; _su_rc=0
                if [ "${3:-}" = "--all" ] || [ -z "${3:-}" ]; then
                    sub_update_all || _su_rc=$?
                else
                    sub_update "$3" || _su_rc=$?
                fi
                if [ "$_su_changed" = 1 ] && [ "$(cfg_get proxy_engine)" != mihomo ]; then
                    reload_if_running || _su_rc=1
                fi
                exit "$_su_rc"
                ;;
            add)
                _url=${3:-${LB_SUB_URL:-}}
                _name=${4:-${LB_SUB_NAME:-}}
                if [ -z "$_url" ]; then
                    err "用法：lanbridge sub add <订阅链接> [名称]"
                    exit 1
                fi
                [ -z "$_name" ] && _name="订阅$(($(sub_count) + 1))"
                _sid=$(sub_new "$_name" "$_url" auto) || exit 1
                if [ "${LB_MACHINE:-0}" = "1" ]; then
                    printf 'SID|%s\n' "$_sid"
                else
                    green "订阅已添加：$_sid（$_name）"
                fi
                ;;
            rules)
                _sid=${3:-}
                _val=${4:-ON}
                if [ ! -f "$SUB_DIR/$_sid.conf" ]; then
                    err "订阅不存在：$_sid"
                    exit 1
                fi
                case "$_val" in
                    ON|on|1) _val=ON ;;
                    OFF|off|0) _val=OFF ;;
                    *) err "用法：lanbridge sub rules <id> ON|OFF"; exit 1 ;;
                esac
                sub_set_field "$_sid" import_rules "$_val"
                green "订阅 $_sid 的 Clash YAML 分流规则导入：$_val"
                ;;
            del)
                [ -n "${3:-}" ] || { err "用法：lanbridge sub del <订阅id>"; exit 1; }
                sub_delete "$3"
                ;;
            *)
                err "未知 sub 子命令：${2:-}"
                exit 1
                ;;
        esac
        ;;
    rules)
        case "${2:-}" in
            list|ls)
                rule_list | cat -n
                ;;
            add)
                shift 2
                rule_add "$*"
                green "已添加规则：$*"
                reload_if_running
                ;;
            clash)
                _src=${3:-}
                [ -z "$_src" ] && { err "用法：lanbridge rules clash <YAML文件|->"; exit 1; }
                if [ "$_src" = "-" ]; then
                    _src="$TMPDIR/.stdin_clashrules.$$"
                    cat >"$_src"
                fi
                [ -f "$_src" ] || { err "文件不存在：$_src"; exit 1; }
                if ! command -v clash_import_rules >/dev/null 2>&1; then
                    err "clash.sh 解析库未安装（请先更新脚本）"
                    exit 1
                fi
                _tmp="$TMPDIR/.clashrules.out.$$"
                _out=$(clash_import_rules "$_src" "$_tmp" 2>/dev/null)
                _cnt=$(printf '%s\n' "$_out" | grep -v '^$' | wc -l | tr -d ' ')
                if [ "${_cnt:-0}" -gt 0 ]; then
                    cat "$_tmp" >>"$RULE_FILE"
                    if [ "${LB_MACHINE:-0}" = "1" ]; then
                        printf 'COUNT|%s\n' "$_cnt"
                    else
                        green "已导入 $_cnt 条 Clash YAML 分流规则到自定义规则"
                    fi
                    reload_if_running
                else
                    [ "${LB_MACHINE:-0}" = "1" ] && echo "COUNT|0" || warn "YAML 中没有可转换的分流规则"
                fi
                rm -f "$_tmp"
                ;;
            *)
                err "未知 rules 子命令：${2:-}"
                exit 1
                ;;
        esac
        ;;
    update)
        case "${2:-}" in
            core)
                case "${3:-}" in
                    stable|prerelease) core_update "" "$3" && reload_if_running ;;
                    *) core_update "${3:-}" && reload_if_running ;;
                esac
                ;;
            geo)
                geo_update "${3:-}" && reload_if_running
                ;;
            script)
                . "$CRASHDIR/scripts/libs/update.sh" 2>/dev/null && script_update
                ;;
            *)
                err "未知 update 子命令：${2:-}"
                exit 1
                ;;
        esac
        ;;
    core)
        case "${2:-}" in
            check) core_selfcheck ;;
            info) core_info ;;
            latest)
                _tag=$(core_latest_tag "${3:-stable}")
                [ -n "$_tag" ] && echo "$_tag" || { err "获取版本失败（网络问题？）"; exit 1; }
                ;;
            *)
                err "未知 core 子命令（可用：check/info/latest）"
                exit 1
                ;;
        esac
        ;;
    web)
        case "${2:-}" in
            reset-password)
                cfg_set webui_password_hash '' || exit 1
                find "$TMPDIR/web-sessions" -type f -delete 2>/dev/null
                green "管理员密码已恢复为 admin，原会话已退出"
                ;;
            on)
                _port=${3:-$webui_port}
                cfg_set webui_port "$_port"
                webui_port=$_port
                . "$CRASHDIR/scripts/libs/web.sh" 2>/dev/null || { err "缺少 web.sh"; exit 1; }
                if web_start; then
                    cfg_set webui_enabled ON
                else
                    cfg_set webui_enabled OFF
                    exit 1
                fi
                ;;
            off)
                . "$CRASHDIR/scripts/libs/web.sh" 2>/dev/null || { err "缺少 web.sh"; exit 1; }
                web_stop
                cfg_set webui_enabled OFF
                green "Web 面板已关闭"
                ;;
            *)
                err "未知 web 子命令"
                exit 1
                ;;
        esac
        ;;
    config)
        case "${2:-}" in
            get)
                [ -n "${3:-}" ] && cfg_get "$3"
                ;;
            set)
                _ck=${3:-}
                _cv=${4:-${LB_CFG_VAL:-}}
                if [ "$_ck" = redir_mode ]; then
                    case "$_cv" in redirect | tproxy) ;; *) err "代理模式仅支持 redirect 和 tproxy"; exit 1 ;; esac
                fi
                case "$_ck" in mosdns_*) mosdns_setting_valid "$_ck" "$_cv" || { err "mosdns 参数无效"; exit 1; } ;; esac
                case "$_ck" in
                    port_filter|allow_ports|ecm_fix|dns_engine|mosdns_port|mosdns_api_port|mosdns_cache_size|mosdns_lazy_ttl|mosdns_auto_update|mosdns_concurrent|mosdns_fallback_threshold|mosdns_domestic_upstreams|mosdns_remote_upstreams|geo_profile|auto_switch|auto_switch_interval|urltest_url|webui_port|http_port|socks_port|dns_mode|dns_domestic|dns_remote|dns_fallback|dns_query_strategy|log_level|sub_update_interval|routing_mode|redir_mode|proxy_scope)
                        cfg_set "$_ck" "$_cv"
                        green "已保存：$_ck=$_cv"
                        ;;
                    *)
                        err "不允许通过该命令修改：$_ck"
                        exit 1
                        ;;
                esac
                ;;
            *)
                err "用法：lanbridge config get|set <键> [值]"
                exit 1
                ;;
        esac
        ;;
    task)
        case "${2:-}" in
            sync) task_sync && echo synchronized ;;
            *)
                err "用法：lanbridge task sync"
                exit 1
                ;;
        esac
        ;;
    dns)
        case "${2:-}" in
            status)
                say "DNS 模式  ：$(cfg_get dns_mode)"
                say "DNS 引擎  ：$(cfg_get dns_engine)（xray=内置 DoH/DoT，mosdns=国内/国外加密 DNS+缓存）"
                say "国内 DNS  ：$(cfg_get dns_domestic)"
                say "国外 DNS  ：$(cfg_get dns_remote)"
                say "fallback  ：$(cfg_get dns_fallback)"
                say "查询策略  ：$(cfg_get dns_query_strategy)"
                if [ "$(cfg_get dns_engine)" = "mosdns" ]; then
                    say "mosdns    ：监听 0.0.0.0:$(cfg_get mosdns_port)，缓存 $(cfg_get mosdns_cache_size) 条，乐观缓存 $(cfg_get mosdns_lazy_ttl) 秒"
                    say "规则更新  ：$(cfg_get mosdns_auto_update)（任务：mosdns update）"
                    mosdns_status 2>/dev/null || true
                fi
                ;;
            engine)
                case "${3:-}" in
                    xray)
                        cfg_set dns_engine xray
                        green "DNS 引擎已切回 Xray 内置 DoH/DoT"
                        reload_if_running
                        ;;
                    mosdns)
                        if [ ! -x "$CRASHDIR/bin/mosdns" ] || [ ! -s "$CRASHDIR/mosdns/geosite_cn.txt" ]; then
                            err "缺少 mosdns 二进制或 mosdns 规则文件（请使用完整包/重新安装）"
                            exit 1
                        fi
                        cfg_set dns_engine mosdns
                        green "DNS 引擎已切换为 mosdns（监听 9995：国内/国外加密 DNS，缓存+乐观缓存）"
                        reload_if_running
                        ;;
                    *)
                        err "用法：lanbridge dns engine xray|mosdns"
                        exit 1
                        ;;
                esac
                ;;
            antipollution)
                [ -n "$(cfg_get dns_remote)" ] || cfg_set dns_remote 'https://1.1.1.1/dns-query,https://dns.google/dns-query'
                cfg_set dns_mode remote
                dns_mode=remote
                green "已切换抗污染模式：全部 DNS 经代理 DoH 远端解析"
                reload_if_running
                ;;
            default)
                cfg_set dns_mode split
                cfg_set dns_domestic 'https://dns.alidns.com/dns-query,https://doh.pub/dns-query'
                cfg_set dns_remote 'https://cloudflare-dns.com/dns-query,https://dns.google/dns-query,https://doh.opendns.com/dns-query'
                cfg_set dns_fallback 'https://223.5.5.5/dns-query,https://dns.alidns.com/dns-query'
                cfg_set dns_query_strategy UseIP
                green "已恢复默认加密 DNS（split：国内 Ali/Tencent DoH，国外 Cloudflare/Google/OpenDNS DoH）"
                reload_if_running
                ;;
            *)
                err "用法：lanbridge dns status|antipollution|default|engine xray|mosdns"
                exit 1
                ;;
        esac
        ;;
    mosdns)
        case "${2:-}" in
            set)
                mosdns_settings_write "mosdns_${3:-}" "${4:-${LB_CFG_VAL:-}}" || { err "mosdns 参数无效或保存失败"; exit 1; }
                green "已保存，重启服务后生效"
                ;;
            settings)
                for _mk in cache_size lazy_ttl concurrent fallback_threshold auto_update domestic_upstreams remote_upstreams; do
                    printf '%s=%s\n' "$_mk" "$(cfg_get "mosdns_$_mk")"
                done
                ;;
            update)
                mosdns_update || exit 1
                ;;
            status)
                mosdns_status
                ;;
            restart)
                mosdns_stop
                mosdns_start || exit 1
                ;;
            *)
                err "用法：lanbridge mosdns update|status|restart|settings|set <键> <值>"
                exit 1
                ;;
        esac
        ;;
    convert)
        case "${2:-}" in
            acl)
                if ! command -v converter_acl_update >/dev/null 2>&1; then
                    err "converter.sh 未安装（请先更新脚本）"
                    exit 1
                fi
                converter_acl_update "${3:-}" && converter_acl_webcopy
                ;;
            yaml)
                if ! command -v converter_generate >/dev/null 2>&1; then
                    err "converter.sh 未安装（请先更新脚本）"
                    exit 1
                fi
                _cname=${LB_CONV_NAME:-}
                shift 2
                while [ $# -gt 0 ]; do
                    case "$1" in
                        --name) shift; _cname=${1:-} ;;
                        --subs) shift; LB_CONV_SUBS=${1:-} ;;
                        --links) shift; LB_CONV_LINKS=${1:-} ;;
                        --files) shift; LB_CONV_FILES=${1:-} ;;
                        --base-url) shift; LB_CONV_BASE=${1:-} ;;
                        --inline) LB_CONV_INLINE=1 ;;
                        *) ;;
                    esac
                    shift
                done
                [ -n "$_cname" ] || _cname="yaml-$(date +%Y%m%d%H%M%S)"
                converter_generate --name "$_cname" \
                    --subs "${LB_CONV_SUBS:-}" \
                    --links "${LB_CONV_LINKS:-}" \
                    --files "${LB_CONV_FILES:-}" \
                    ${LB_CONV_BASE:+--base-url "$LB_CONV_BASE"} \
                    ${LB_CONV_INLINE:+--inline}
                ;;
            list)
                command -v converter_list >/dev/null 2>&1 && converter_list || exit 1
                ;;
            del)
                command -v converter_delete >/dev/null 2>&1 && converter_delete "${3:-}" || exit 1
                ;;
            *)
                err "用法：lanbridge convert acl|yaml --name NAME --subs 'URL...' --links 'URI...' [--inline] | list | del NAME"
                exit 1
                ;;
        esac
        ;;
    log)
        _n=${2:-50}
        tail -n "$_n" "$LOG_FILE" 2>/dev/null
        say ""
        say "核心日志：$CORE_LOG"
        tail -n "$_n" "$CORE_LOG" 2>/dev/null | sed 's/^/  /'
        ;;
    doctor)
        title "环境自检"
        detect_systype
        detect_lan
        detect_reserved
        detect_firewall
        detect_dnsmasq
        say "安装目录：$CRASHDIR"
        say "系统类型：$SYSTYPE（init：$INIT_TYPE）"
        say "CPU 架构：$ARCH（核心包：$CORE_ASSET）"
        say "防火墙  ：$FW_BACKEND（TPROXY 支持：$HAS_TPROXY）"
        say "代理模式 ：$redir_mode（tproxy/redirect）"
        say "DNS 方式 ：$DNSMASQ_MODE"
        say "核心     ：$(core_version 2>/dev/null || echo '未安装')"
        if [ -x "$CORE" ] && ! core_file_ok "$CORE"; then
            say "核心执行 ：失败（$("$CORE" version 2>&1 | head -n 1)）"
            say "           文件：$CORE（$(wc -c <"$CORE" 2>/dev/null | tr -d ' ') 字节）"
            say "           若提示无法执行，请确认文件系统可执行/架构匹配，或把安装目录移到 /userdisk 或 ext4 移动硬盘"
        fi
        say "核心配置 ：$(config_active_node_name) / $redir_mode"
        say "规则库   ：$(geo_ready && echo OK || echo 缺失)"
        _ws=none
        for _x in httpd uhttpd lighttpd; do have "$_x" && _ws=$_x && break; done
        say "Web 服务 ：$_ws（面板需要 httpd/uhttpd/lighttpd）"
        _others=$(ps w 2>/dev/null | grep -E 'xray-linux|/xray |x-ui|clash|sing-box' | grep -v grep | grep -v "$CRASHDIR")
        if [ -n "$_others" ]; then
            say "其它代理 ：检测到其它 Xray/代理进程，同时运行可能冲突（建议先停止）"
        fi
        if [ -f /data/shellcrash_init.sh ] || { have uci 2>/dev/null && uci -q show firewall 2>/dev/null | grep -q 'ShellCrash'; }; then
            say "残留项   ：检测到 ShellCrash 钩子/防火墙 include（建议清理，见 FAQ）"
        fi
        say "存储     ：/data $(df -h /data 2>/dev/null | awk 'END{print $4}') 可用；/userdisk $(df -h /userdisk 2>/dev/null | awk 'END{print $4}') 可用"
        say ""
        core_selfcheck
        say ""
        fw_status 2>/dev/null && green "防火墙规则：已生效" || yellow "防火墙规则：未生效"
        ;;
    uninstall)
        . "$CRASHDIR/scripts/menus/0_uninstall.sh" 2>/dev/null || {
            err "缺少卸载脚本"
            exit 1
        }
        menu_uninstall
        ;;
    *)
        err "未知命令：$1"
        show_help
        exit 1
        ;;
esac
