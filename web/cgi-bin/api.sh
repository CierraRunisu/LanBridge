#!/bin/sh
# LanBridge - Web 面板 CGI 接口（busybox httpd）
# 管理员密码登录 + HttpOnly 会话 Cookie；POST 表单提交设置。
# 返回：JSON（除 403/错误外均为 JSON）
#
# 支持 action：
#   status / nodes / switch / start / stop / restart / log
#   sub_list / sub_add / sub_update / sub_update_all
#   node_add / node_urltest / node_tcping / urltest_all / tcping_all
#   get_settings / save_urltest_url

CGI_DIR=$(cd "$(dirname "$0")" && pwd)
# 环境文件放在 web 根目录之外（configs/web_env.sh）；兼容旧布局 cgi-bin/env.sh
_CRASH_GUESS=$(cd "$CGI_DIR/../.." && pwd)
[ -f "$_CRASH_GUESS/configs/web_env.sh" ] && . "$_CRASH_GUESS/configs/web_env.sh"
[ -f "$CGI_DIR/env.sh" ] && . "$CGI_DIR/env.sh"
if [ -z "${CRASHDIR:-}" ]; then
    echo "Content-Type: application/json"
    echo ""
    echo '{"error":"env missing"}'
    exit 0
fi
LB_TMPDIR=${LB_TMPDIR:-/tmp/LanBridge}
. "$CRASHDIR/scripts/libs/common.sh"
. "$CRASHDIR/scripts/libs/web_auth.sh"
. "$CRASHDIR/scripts/libs/mosdns_settings.sh"
. "$CRASHDIR/scripts/libs/web_settings.sh"
. "$CRASHDIR/scripts/libs/update-lock.sh"
_CFG="$CRASHDIR/configs/lanbridge.conf"
_CLI="$CRASHDIR/lanbridge.sh"
[ -f "$_CLI" ] || _CLI="$CRASHDIR/scripts/lanbridge.sh"

# token 以配置文件为准：Web 进程/env 文件可能来自旧版或升级前，避免误报 forbidden
if [ -f "$_CFG" ]; then
    _cfg_tok=$(sed -n "s/^webui_token=['\"]*\([^'\"]*\)['\"]*$/\1/p" "$_CFG" 2>/dev/null | tail -n 1)
    [ -n "$_cfg_tok" ] && LB_TOKEN="$_cfg_tok"
fi

# ---------- 工具 ----------
# 从右侧拆分固定 type/result；名称允许含 |，不能按固定列号 cut。
latency_parse_line() {
    _lat_line=$1
    _res=${_lat_line##*|}
    _lat_rest=${_lat_line%|*}
    _typ=${_lat_rest##*|}
    _lat_rest=${_lat_rest%|*}
    _name=${_lat_rest#*|}
    _lat_id=${_lat_rest%%|*}
    valid_id "$_lat_id" && _id=$_lat_id
    case "$_res" in ''|*[!0-9]*) [ "$_res" = timeout ] || _res=timeout ;; esac
}

jesc() {
    printf '%s' "${1:-}" | tr -d '\r\n' | awk '
        BEGIN { ORS = "" }
        {
            gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t")
            print
        }'
}
json_header() {
    [ "${_JSON_HEADER_SENT:-0}" = 1 ] && return 0
    echo "Content-Type: application/json; charset=utf-8"
    echo "Cache-Control: no-store"
    echo ""
    _JSON_HEADER_SENT=1
}
json_result() {
    json_header
    printf '%s\n' "$1"
    exit 0
}
json_err() { json_result "{\"ok\":false,\"error\":\"$(jesc "$1")\"}"; }
json_ok() { json_result "{\"ok\":true$1}"; }

# URL 解码（支持 %XX 与 +）
urldecode() {
    printf '%s' "$1" | awk '
    BEGIN { for (i = 0; i < 256; i++) ord[sprintf("%02x", i)] = i }
    {
        s = $0; out = ""; n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "+") { out = out " "; continue }
            if (c == "%" && i + 2 <= n) {
                h = tolower(substr(s, i + 1, 2))
                if (h in ord) { out = out sprintf("%c", ord[h]); i += 2; continue }
            }
            out = out c
        }
        printf "%s", out
    }'
}

# 取 query 参数（已解码）：qget key [default]
qget() {
    _key=$1
    _def=${2:-}
    _raw=$(printf '%s' "${QUERY_STRING:-}" | tr '&' '\n' | sed -n "s/^${_key}=//p" | head -n 1)
    if [ -z "$_raw" ]; then
        printf '%s' "$_def"
    else
        urldecode "$_raw"
    fi
}

_conf_get() { sed -n "s/^$1='\(.*\)'\$/\1/p" "$_CFG" 2>/dev/null | head -n 1; }

web_engine_pid() {
    _we=$(_conf_get proxy_engine);_we=${_we:-xray}
    _wpid=$(cat "$LB_TMPDIR/$_we.pid" 2>/dev/null)
    case "$_wpid" in ''|*[!0-9]*) return 1;;esac
    [ "$(readlink "/proc/$_wpid/exe")" = "$CRASHDIR/bin/$_we" ] && kill -0 "$_wpid" 2>/dev/null || return 1
    printf '%s' "$_wpid"
}
web_engine_running() { web_engine_pid >/dev/null; }

# 运行 CLI（安全：内容用环境变量传递，不拼接到命令行）
run_cli() {
    _action=$1
    shift
    LB_MACHINE=1 "$SH" "$_CLI" "$@" 2>/dev/null
}

# 节点/订阅 id 校验
valid_id() {
    case "${1:-}" in n*) _vi_num=${1#n} ;; *) return 1 ;; esac
    case "$_vi_num" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}
valid_sid() {
    case "${1:-}" in s*) _vs_num=${1#s} ;; *) return 1 ;; esac
    case "$_vs_num" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

# 测试 URL 校验
valid_url() {
    _u=$1
    [ -n "$_u" ] || return 1
    case "$_u" in
        http://*|https://*) ;;
        *) return 1 ;;
    esac
    case "$_u" in
        *"'"*|*'"'*|*'`'*|*'$('*|*' '*) return 1 ;;
    esac
    return 0
}

# 加密/普通 DNS 列表校验：逗号分隔，支持 https://（DoH）、udp://、tcp://host:port、IP[:port]、[IPv6][:port]
valid_doh_list() {
    _l=$1
    [ -n "$_l" ] || return 0
    printf '%s' "$_l" | awk -F',' '
        BEGIN { bad = 0 }
        {
            for (i = 1; i <= NF; i++) {
                v = $i
                gsub(/^[ \t]+|[ \t]+$/, "", v)
                if (v == "") continue
                if (v ~ /^https:\/\/[^ \t]+$/) continue
                if (v ~ /^udp:\/\/[^ \t]+$/) continue
                if (v ~ /^tcp:\/\/[^ \t]+$/) continue
                if (v ~ /^[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*(:[0-9][0-9]*)?$/) continue
                if (v ~ /^\[[0-9a-fA-F:]+\](:[0-9][0-9]*)?$/) continue
                bad = 1
            }
        }
        END { exit bad }'
}

# POST 表单：密码及设置不再出现在 URL。
if [ "${REQUEST_METHOD:-GET}" = POST ]; then
    case "${CONTENT_LENGTH:-0}" in ''|*[!0-9]*) json_err "请求长度无效" ;; esac
    if [ "${CONTENT_TYPE:-}" = application/yaml ] && [ "$(qget action)" = profile_save_yaml ];then
        [ "${CONTENT_LENGTH:-0}" -le 4194304 ] || json_err "YAML 文件不能超过 4 MB"
    else
        [ "${CONTENT_LENGTH:-0}" -le 1048576 ] || json_err "请求过大"
        _post=$(dd bs=1 count="${CONTENT_LENGTH:-0}" 2>/dev/null)
        QUERY_STRING="${QUERY_STRING:+$QUERY_STRING&}$_post"
    fi
fi
_action=$(qget action)
SH=${LB_SH:-/bin/sh}

# Cookie 鉴权；旧 URL token 不再授予访问权限。
if [ -n "${HTTP_ORIGIN:-}" ] && [ "$HTTP_ORIGIN" != "http://${HTTP_HOST:-}" ] && [ "$HTTP_ORIGIN" != "https://${HTTP_HOST:-}" ]; then
    json_err "请求来源无效"
fi
case "$_action" in
    status|nodes|sub_list|log|get_*|converter_info|converter_outputs|core_upgrade_status) ;;
    *) [ "${REQUEST_METHOD:-GET}" = POST ] || json_err "请使用 POST 请求" ;;
esac
if [ "$_action" = login ]; then
    _login_pw=$(qget password)
    _login_user=$(qget username admin)
    _login_address=${REMOTE_ADDR:-local}
    if [ "${LB_WEB_GATEWAY:-0}" = 1 ] && [ "$_login_address" = 127.0.0.1 ];then
        case "${HTTP_X_REAL_IP:-}" in ''|*[!0-9a-fA-F.:]*) ;;*) _login_address=$HTTP_X_REAL_IP;;esac
    fi
    _login_key=$(printf '%s' "$_login_address" | tr -cd 'a-zA-Z0-9.:_' | tr ':' '_')
    mkdir -p "$TMPDIR/web-sessions"
    _login_fail="$TMPDIR/web-sessions/fail-$_login_key"
    _login_count=0
    if [ -f "$_login_fail" ]; then
        read -r _login_until _login_count <"$_login_fail"
        [ "${_login_until:-0}" -gt "$(date +%s)" ] || _login_count=0
    fi
    [ "$_login_count" -lt 5 ] || json_err "尝试过多，请 5 分钟后重试"
    if [ "$_login_user" = admin ] && [ "${#_login_pw}" -le 128 ] && web_password_check "$_login_pw"; then
        rm -f "$_login_fail"
        web_session_create || json_err "创建登录会话失败"
        json_ok ',"msg":"登录成功"'
    fi
    printf '%s %s\n' "$(( $(date +%s) + 300 ))" "$((_login_count + 1))" >"$_login_fail"
    json_err "管理员密码错误"
fi
if ! web_session_check; then
    echo 'Status: 401 Unauthorized'
    json_err 'forbidden: 请先登录'
fi
if [ "$_action" = logout ]; then
    echo 'Set-Cookie: sx_session=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0'
fi

# Avoid changing configuration while a maintenance transaction is running.
case "$_action" in
 status|nodes|sub_list|log|get_*|converter_info|converter_outputs|core_upgrade_status|logout) ;;
 *)
  if [ -d "$LB_TMPDIR/maintenance-write.lock" ];then
   _maintenance_owner=$(cat "$LB_TMPDIR/maintenance-write.lock/pid" 2>/dev/null)
   case "$_maintenance_owner" in ''|*[!0-9]*) json_err '维护操作正在进行，请稍后再修改设置';;*)
    kill -0 "$_maintenance_owner" 2>/dev/null && json_err '维护操作正在进行，请稍后再修改设置'
    rm -f "$LB_TMPDIR/maintenance-write.lock/pid";rmdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null
   ;;esac
  fi
 ;;
esac

# 运行前确保 CLI 存在
[ -f "$_CLI" ] || json_err "lanbridge CLI 缺失"

# ---------- 状态 ----------
json_header
. "$CRASHDIR/scripts/libs/profile-lock.sh"
. "$CRASHDIR/scripts/libs/webops-api.sh"
case "$_action" in
    convert_local|profile_activate|profile_delete|profile_rename)
        _webops_lock
        profile_lock_take "$LB_TMPDIR/profile-write.lock" || json_err "另一个配置保存或刷新任务正在进行"
        trap 'rm -f "$LB_TMPDIR/maintenance-write.lock/pid";profile_lock_release "$LB_TMPDIR/profile-write.lock";rmdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null' EXIT
        ;;
esac
case "$_action" in
    get_three_x_console)
        _out=$(/bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" entry "$(qget section)" 2>&1) || json_err "$_out"
        json_result "$_out"
        ;;
    get_remote_access|get_remote_credentials|diagnose_remote_access)
        case "$_action" in
            get_remote_access) _remote_command=get;;
            get_remote_credentials) _remote_command=keys;;
            diagnose_remote_access) _remote_command=diagnose;;
        esac
        _out=$(lua "$CRASHDIR/scripts/libs/remote-access.lua" "$CRASHDIR" "$_remote_command" "$(qget protocol)" "$(qget method)" 2>&1) || json_err "$_out"
        json_result "$_out"
        ;;
    preview_remote_access|save_remote_access|reset_remote_usage)
        _webops_lock
        case "$_action" in
            preview_remote_access) _remote_op=remote-preview;;
            save_remote_access) _remote_op=remote-save;;
            *) _remote_op=remote-reset-usage;;
        esac
        if _out=$(printf '%s' "$(qget data)" | NO_COLOR=1 /bin/sh "$CRASHDIR/scripts/start.sh" "$_remote_op" "$(qget token)" "$(qget revision)" 2>&1); then
            if [ "$_remote_op" = remote-preview ];then json_result "$_out";else
                printf '%s\n' "$_out" | tail -n 1 | tr -d '\n' | lua "$CRASHDIR/scripts/libs/json-text.lua" msg
            fi
        else
            printf '%s' "$_out" | lua "$CRASHDIR/scripts/libs/json-text.lua" error
        fi
        ;;
    get_mihomo_groups)
        lua "$CRASHDIR/scripts/libs/groups-command.lua" "$CRASHDIR" get
        ;;
    save_mihomo_groups)
        _web_apply_snapshot mihomo/overrides.json
        _out=$(printf '%s' "$(qget data)" | (umask 077;lua "$CRASHDIR/scripts/libs/groups-command.lua" "$CRASHDIR" save)) || json_result "$_out"
        if ! printf '%s' "$_out" | grep -q '"enabled":false' && [ "$(_conf_get proxy_engine)" = mihomo ] && web_engine_running;then
            _web_apply_restart
        fi
        json_result "$_out"
        ;;
    get_mihomo_overrides)
        lua "$CRASHDIR/scripts/libs/overrides-command.lua" "$CRASHDIR" get
        ;;
    save_mihomo_overrides)
        _web_apply_snapshot mihomo/overrides.json
        _data=$(qget data)
        _out=$(printf '%s' "$_data" | (umask 077;lua "$CRASHDIR/scripts/libs/overrides-command.lua" "$CRASHDIR" save))
        if printf '%s' "$_out" | grep -q '"ok":true';then
            if [ "$(_conf_get proxy_engine)" = mihomo ] && web_engine_running;then _web_apply_restart;fi
        fi
        json_result "$_out"
        ;;
    update_cn_bypass)
        /bin/sh "$CRASHDIR/scripts/libs/cn-bypass.sh" update >"$LB_TMPDIR/cn-bypass-update.log" 2>&1 || json_err "大陆IP库更新失败，原设置未修改"
        json_ok ',"msg":"大陆IPv4/IPv6集合已更新"'
        ;;
    get_dnsproxy)
        lua "$CRASHDIR/scripts/libs/dnsproxy-command.lua" "$CRASHDIR" get "$LB_TMPDIR"
        ;;
    test_dnsproxy)
        _webops_lock
        _out=$(lua "$CRASHDIR/scripts/libs/dnsproxy-probe.lua" "$CRASHDIR" "$LB_TMPDIR" "$(qget side)" "$(qget index)" "$(qget domain)") || json_result "$_out"
        json_result "$_out"
        ;;
    save_dnsproxy)
        _web_apply_snapshot dnsproxy.json
        _out=$(printf '%s' "$(qget data)" | (umask 077;lua "$CRASHDIR/scripts/libs/dnsproxy-command.lua" "$CRASHDIR" save))
        if printf '%s' "$_out" | grep -q '"ok":true' && web_engine_running;then _web_apply_restart;fi
        json_result "$_out"
        ;;
    get_mihomo_dns)
        lua "$CRASHDIR/scripts/libs/dns-command.lua" "$CRASHDIR" get
        ;;
    save_mihomo_dns)
        _web_apply_snapshot mihomo/dns.json
        _out=$(printf '%s' "$(qget data)" | (umask 077;lua "$CRASHDIR/scripts/libs/dns-command.lua" "$CRASHDIR" save))
        if printf '%s' "$_out" | grep -q '"validated":"core"' && [ "$(_conf_get proxy_engine)" = mihomo ] && web_engine_running;then _web_apply_restart;fi
        json_result "$_out"
        ;;
    get_geo_status)
        lua "$CRASHDIR/scripts/libs/geo-info.lua" "$CRASHDIR"
        ;;
    update_assets|rollback_assets)
        _kind=$(qget kind)
        _operation=update
        if [ "$_action" = rollback_assets ];then
            [ "$_kind" = converter ] || json_err "该规则暂未提供网页回退"
            _operation=rollback
        fi
        case "$_kind" in geoip|geosite|cn|cndns|converter) ;;*) json_err "数据类型无效";;esac
        _base="$LB_TMPDIR/assets/$_kind"
        lb_update_acquire "$_base" || json_err "已有内核或规则更新任务正在进行";mkdir -p "$_base"
        mkdir "$_base/lock" 2>/dev/null || { lb_update_release;json_err "该规则库正在更新"; }
        : >"$_base/running";: >"$_base/log";rm -f "$_base/status"
        start-stop-daemon -S -b -m -p "$_base/worker.pid" -x /bin/sh -- "$CRASHDIR/scripts/libs/assets-update.sh" "$_kind" "$_operation" || { rm -f "$_base/running";rmdir "$_base/lock";lb_update_release;json_err "无法启动更新任务"; }
        json_ok ',"msg":"规则任务已启动，网页可查看进度"'
        ;;
    get_assets_update_status)
        _kind=$(qget kind);case "$_kind" in geoip|geosite|cn|cndns|converter) ;;*) json_err "数据类型无效";;esac
        lua "$CRASHDIR/scripts/libs/update-status.lua" "$LB_TMPDIR/assets/$_kind"
        ;;
    get_engine|get_zashboard)
        if [ "$_action" = get_zashboard ];then _panel=panel;else _panel=status;fi
        lua "$CRASHDIR/scripts/libs/engine-info.lua" "$CRASHDIR" "$_panel"
        ;;
    switch_engine)
        _webops_lock
        _target=$(qget engine)
        case "$_target" in xray|mihomo) ;;*) json_err "内核模式无效";;esac
        /bin/sh "$CRASHDIR/scripts/start.sh" switch "$_target" >"$LB_TMPDIR/engine-switch.log" 2>&1 || json_err "切换未完成，已尝试恢复原模式。请查看工具页的内核切换日志。"
        json_ok ',"msg":"透明代理内核已切换"'
        ;;
    start_local_converter)
        _webops_lock
        /bin/sh "$CRASHDIR/scripts/libs/converter-service.sh" ensure || json_err "本地转换服务未能启动"
        json_ok ',"msg":"本地转换服务已就绪"'
        ;;
    get_local_converter)
        lua "$CRASHDIR/scripts/libs/local-converter.lua" "$CRASHDIR"
        ;;
    get_converter_template)
        lua "$CRASHDIR/scripts/libs/converter-template-command.lua" "$CRASHDIR" get "$(qget id)"
        ;;
    validate_converter_template|save_converter_template|delete_converter_template)
        _webops_lock
        profile_lock_take "$LB_TMPDIR/profile-write.lock" || json_err "正在保存或刷新配置，请稍后重试"
        _web_profile_edit_lock=1
        _op=${_action%_converter_template}
        _out=$(printf '%s' "$(qget data)" | (umask 077; lua "$CRASHDIR/scripts/libs/converter-template-command.lua" "$CRASHDIR" "$_op" "$(qget id)")) || json_result "$_out"
        json_result "$_out"
        ;;
    get_mihomo_profiles)
        lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" list
        ;;
    profile_activate|profile_delete|profile_rename)
        _pcmd=${_action#profile_}
        _pid=$(qget id);_pname=$(qget name)
        if [ "$_pcmd" = activate ];then
            _out=$(/bin/sh "$CRASHDIR/scripts/libs/profile-apply.sh" "$_pid") || json_result "$_out"
        elif [ "$_pcmd" = delete ];then
            _out=$(lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" delete "$_pid" "$(qget expected)" "$LB_TMPDIR") || json_result "$_out"
        else
            _out=$(lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" "$_pcmd" "$_pid" "$_pname") || json_result "$_out"
        fi
        json_result "$_out"
        ;;
    get_profile_yaml)
        _out=$(lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" edit_read "$(qget id)") || json_result "$_out"
        json_result "$_out"
        ;;
    profile_save_yaml)
        [ "${CONTENT_TYPE:-}" = application/yaml ] || json_err "请使用 YAML 编辑器保存"
        _pid=$(qget id)
        case "$_pid" in p0) ;;p[0-9]*-[0-9]*) case "$_pid" in *[!p0-9-]*) json_err "配置编号无效";;esac;;*) json_err "配置编号无效";;esac
        _web_apply_snapshot "mihomo/profiles/$_pid/converted.yaml" "mihomo/converted.yaml"
        profile_lock_take "$LB_TMPDIR/profile-write.lock" || json_err "另一个配置写入正在进行"
        _web_profile_edit_lock=1
        _out=$(lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" edit_save "$_pid" "$(qget revision)" "$CONTENT_LENGTH") || json_result "$_out"
        if printf '%s' "$_out" | grep -q '"active":true' && [ "$(_conf_get proxy_engine)" = mihomo ] && web_engine_running;then
            _web_apply_restart
        fi
        json_result "$_out"
        ;;
    get_conversion_inputs)
        cat "$CRASHDIR/configs/mihomo/source-links.txt" 2>/dev/null | lua "$CRASHDIR/scripts/libs/json-text.lua" inputs
        ;;
    refresh_conversion)
        /bin/sh "$CRASHDIR/scripts/libs/refresh-converted.sh" >"$LB_TMPDIR/conversion-refresh.log" 2>&1 || json_err "刷新未完成，原运行配置保持可用；请检查订阅来源"
        json_ok ',"msg":"已生成更新候选，请预览确认后启用；当前配置未替换"'
        ;;
    get_converted_config)
        lua "$CRASHDIR/scripts/libs/local-converter.lua" "$CRASHDIR" export
        ;;
    convert_local)
        _template=$(qget template);_sid=$(qget subscription);_url=$(qget url)
        if [ -n "$_sid" ];then
            valid_sid "$_sid" && [ -f "$CRASHDIR/configs/subs/$_sid.conf" ] || json_err "订阅不存在"
            _stored=$(conf_get "$CRASHDIR/configs/subs/$_sid.conf" sub_url)
            _url=$(printf '%s\n%s' "$_stored" "$_url")
        fi
        [ -n "$_url" ] || json_err "请填写订阅网址或节点链接，每行一个"
        case "&${QUERY_STRING:-}&" in *'&direct_domains='*) _dd=$(qget direct_domains);;*) _dd=$(cat "$CRASHDIR/configs/mihomo/direct-domains.txt" 2>/dev/null);;esac
        case "&${QUERY_STRING:-}&" in *'&direct_ips='*) _di=$(qget direct_ips);;*) _di=$(cat "$CRASHDIR/configs/mihomo/direct-ips.txt" 2>/dev/null);;esac
        _pname=$(qget name);[ -n "$_pname" ] || json_err "请填写配置名称"
        lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" list >/dev/null || json_err "初始化配置列表失败"
        _profile="p$(date +%s)-$$";_dest="$CRASHDIR/configs/mihomo/profiles/$_profile"
        _out=$(/bin/sh "$CRASHDIR/scripts/libs/local-converter.sh" "$_template" "$_url" "$_dd" "$_di" "$_dest" 2>&1) || json_err "$_out"
        _out=$(lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" commit "$_profile" "$_pname" "$_template") || json_result "$_out"
        if [ "$(qget activate)" = 1 ];then
            _out=$(/bin/sh "$CRASHDIR/scripts/libs/profile-apply.sh" "$_profile") || json_result "$_out"
            conf_set "$_CFG" mihomo_source converted
        fi
        "$SH" "$_CLI" task sync >/dev/null 2>&1 || true
        json_result "$_out"
        ;;
    save_mihomo_source)
        _web_apply_snapshot lanbridge.conf
        _source=$(qget source)
        case "$_source" in converted) [ -s "$CRASHDIR/configs/mihomo/converted.yaml" ] || json_err "请先完成订阅转换";;*) json_err "配置来源无效";;esac
        conf_set "$_CFG" mihomo_source "$_source" || json_err "保存失败"
        if [ "$(_conf_get proxy_engine)" = mihomo ] && [ -f "$LB_TMPDIR/mihomo.pid" ];then
            _web_apply_restart
        fi
        json_ok ',"msg":"Mihomo配置来源已保存"'
        ;;
    get_engine_log)
        lua - "$LB_TMPDIR/engine-switch.log" <<'LUA'
local j=require('cjson');local f=io.open(arg[1],'r');local s=f and f:read('*a') or '';if f then f:close() end;io.write(j.encode({ok=true,log=s}))
LUA
        ;;
    get_access)
        lua "$CRASHDIR/scripts/libs/access-control.lua" "$CRASHDIR" get
        ;;
    save_access)
        _web_apply_snapshot lanbridge.conf mac ip_filter
        _ac_data=$(qget data)
        mkdir "$LB_TMPDIR/access-write.lock" 2>/dev/null || json_err "另一次设备规则保存正在进行"
        _ac_out=$(printf '%s' "$_ac_data" | (umask 077; lua "$CRASHDIR/scripts/libs/access-control.lua" "$CRASHDIR" save))
        _ac_rc=$?
        rmdir "$LB_TMPDIR/access-write.lock" 2>/dev/null
        [ "$_ac_rc" = 0 ] || json_result "$_ac_out"
        chmod 600 "$CRASHDIR/configs/mac" "$CRASHDIR/configs/ip_filter" "$_CFG"
        if web_engine_running; then
            _web_apply_restart
        fi
        json_result "$_ac_out"
        ;;
    get_recycle)
        _first=1;printf '{"ok":true,"items":['
        for _f in "$CRASHDIR"/configs/trash/n[0-9]*.[0-9]*.conf; do
            [ -f "$_f" ] || continue
            _fn=${_f##*/};_id=${_fn%%.*}; valid_id "$_id" || continue
            _name=$(conf_get "$_f" node_name)
            [ "$_first" = 1 ] || printf ',';_first=0
            printf '{"file":"%s","id":"%s","name":"%s"}' "$(jesc "$_fn")" "$_id" "$(jesc "$_name")"
        done
        echo ']}'
        ;;
    recycle_delete)
        _out=$(lua "$CRASHDIR/scripts/libs/node-recycle.lua" "$CRASHDIR" purge "$(qget file)") || json_result "$_out"
        json_result "$_out"
        ;;
    get_node_edit|save_node_edit)
        _id=$(qget id);valid_id "$_id" || json_err "节点编号无效"
        _cmd=get;[ "$_action" != save_node_edit ] || _cmd=save
        if [ "$_cmd" = save ];then _web_apply_snapshot "nodes/$_id.conf" "nodes/$_id.json";fi
        _out=$(printf '%s' "$(qget data)" | lua "$CRASHDIR/scripts/libs/node-editor.lua" "$CRASHDIR" "$_cmd" "$_id") || json_result "$_out"
        if [ "$_cmd" = save ] && [ "$(_conf_get proxy_engine)" != mihomo ] && web_engine_running;then
            _web_apply_restart
        fi
        json_result "$_out"
        ;;
    node_restore)
        _out=$(lua "$CRASHDIR/scripts/libs/node-recycle.lua" "$CRASHDIR" restore "$(qget file)") || json_result "$_out"
        json_result "$_out"
        ;;
    get_subscription)
        _sid=$(qget id);valid_sid "$_sid" && [ -f "$CRASHDIR/configs/subs/$_sid.conf" ] || json_err "订阅不存在"
        _sf="$CRASHDIR/configs/subs/$_sid.conf"
        json_ok ",\"name\":\"$(jesc "$(conf_get "$_sf" sub_name)")\",\"url\":\"$(jesc "$(conf_get "$_sf" sub_url)")\",\"enabled\":\"$(jesc "$(conf_get "$_sf" sub_enabled)")\""
        ;;
    sub_edit)
        _sid=$(qget id);valid_sid "$_sid" && [ -f "$CRASHDIR/configs/subs/$_sid.conf" ] || json_err "订阅不存在"
        _su=$(qget url);_sn=$(qget name);_se=$(qget enabled)
        valid_url "$_su" || json_err "订阅网址无效"
        case "$_se" in ON|OFF) ;; *) json_err "订阅状态无效" ;; esac
        [ -n "$_sn" ] && [ "${#_sn}" -le 128 ] || json_err "订阅名不能为空或过长"
        _sf="$CRASHDIR/configs/subs/$_sid.conf";_sc="$_sf.edit.$$"
        cp "$_sf" "$_sc" && conf_set "$_sc" sub_url "$_su" && conf_set "$_sc" sub_name "$_sn" && conf_set "$_sc" sub_enabled "$_se" && mv "$_sc" "$_sf" || json_err "订阅保存失败"
        json_ok ',"msg":"订阅设置已保存；已有节点保持可用"'
        ;;
    sub_delete)
        _sid=$(qget id);valid_sid "$_sid" && [ -f "$CRASHDIR/configs/subs/$_sid.conf" ] || json_err "订阅不存在"
        mkdir -p "$CRASHDIR/configs/trash"
        cp "$CRASHDIR/configs/subs/$_sid.conf" "$CRASHDIR/configs/trash/$_sid.$(date +%s).conf" || json_err "备份订阅失败"
        for _nf in "$CRASHDIR"/configs/nodes/n*.conf; do
            [ "$(conf_get "$_nf" node_source)" != "sub:$_sid" ] || conf_set "$_nf" node_source manual || json_err "迁移节点分组失败"
        done
        rm "$CRASHDIR/configs/subs/$_sid.conf" || json_err "移除订阅失败"
        json_ok ',"msg":"订阅已移除；已导入节点保留为手动节点"'
        ;;
    node_rename)
        _id=$(qget id); _nm=$(qget name)
        valid_id "$_id" && [ -f "$CRASHDIR/configs/nodes/$_id.conf" ] || json_err "节点不存在"
        [ -n "$_nm" ] && [ "${#_nm}" -le 128 ] || json_err "节点名不能为空或过长"
        conf_set "$CRASHDIR/configs/nodes/$_id.conf" node_name "$_nm" || json_err "保存失败"
        json_ok ',"msg":"节点名称已保存"'
        ;;
    node_delete)
        _id=$(qget id)
        valid_id "$_id" && [ -f "$CRASHDIR/configs/nodes/$_id.conf" ] || json_err "节点不存在"
        [ "$(_conf_get active_node)" != "$_id" ] || json_err "请先切换到其他节点再删除当前节点"
        [ "$(_conf_get balancer)" != ON ] || json_err "负载均衡开启时请先关闭再删除节点"
        _device_used=$(lua "$CRASHDIR/scripts/libs/device-policies.lua" "$CRASHDIR" used "$_id")
        [ -z "$_device_used" ] || json_err "设备策略仍引用此节点，请先修改策略：$_device_used"
        _out=$(lua "$CRASHDIR/scripts/libs/node-recycle.lua" "$CRASHDIR" delete "$_id") || json_result "$_out"
        json_result "$_out"
        ;;
    get_multicore|save_multicore)
        json_err "Mihomo仅使用本地subconverter生成的配置，请在订阅转换页填写链接"
        ;;
    get_custom_rules)
        _rules_file="$CRASHDIR/configs/rules/custom.list"
        [ -f "$_rules_file" ] || _rules_file=/dev/null
        printf '{"ok":true,"rules":['
        awk 'function esc(s){gsub(/\\/,"\\\\",s);gsub(/"/,"\\\"",s);gsub(/\t/,"\\t",s);return s} {if(n++)printf ",";printf "\"%s\"",esc($0)}' "$_rules_file"
        printf '],"imported_count":'
        (cat "$CRASHDIR"/configs/rules/clash/*.list 2>/dev/null || true) | awk '!/^[[:space:]]*($|#)/{n++} END{printf "%d",n}'
        echo '}'
        ;;
    get_global_bypass)
        _out=$(lua "$CRASHDIR/scripts/libs/bypass-rules.lua" "$CRASHDIR" get 2>&1) || json_err "$_out"
        json_result "$_out"
        ;;
    save_global_bypass)
        _web_apply_snapshot global-bypass.list
        _out=$(printf '%s' "$(qget rules)" | lua "$CRASHDIR/scripts/libs/bypass-rules.lua" "$CRASHDIR" save 2>&1) || json_err "$_out"
        if cmp -s "$_web_apply_dir/global-bypass.list" "$CRASHDIR/configs/global-bypass.list" ||
           { [ ! -e "$_web_apply_dir/global-bypass.list" ] && [ ! -s "$CRASHDIR/configs/global-bypass.list" ]; }; then
            json_ok ',"msg":"全局绕过名单已保存"'
        fi
        if web_engine_running; then
            _web_apply_restart
            json_ok ',"msg":"全局绕过名单已生效"'
        fi
        json_ok ',"msg":"全局绕过名单已保存，下次启动生效"'
        ;;
    save_custom_rules)
        _web_apply_snapshot rules/custom.list
        _rules_text=$(qget rules)
        _rules_result=$(printf '%s\n' "$_rules_text" | /bin/sh "$CRASHDIR/scripts/libs/rules-save.sh") || json_err "$_rules_result"
        if [ "$(_conf_get proxy_engine)" != mihomo ] && web_engine_running; then
            _web_apply_restart
            json_ok ',"msg":"规则校验通过，已应用到运行代理"'
        fi
        json_ok ',"msg":"规则校验通过，下次启动代理生效"'
        ;;
    get_service_settings)
        web_settings_schema | awk -F'|' '
        function esc(s) {gsub(/\\/, "\\\\", s);gsub(/"/, "\\\"", s);gsub(/\t/, "\\t", s);return s}
        BEGIN {q=sprintf("%c",39);printf "{\"ok\":true,\"fields\":[";first=1}
        FILENAME!="-" {at=index($0,"="q);if(at>1){key=substr($0,1,at-1);v=substr($0,at+2);sub(q"$","",v);cfg[key]=v}next}
        NF>=6 {if(!first)printf ",";first=0;v=cfg[$1];if(v=="" || ($1=="redir_mode" && v!="redirect" && v!="tproxy"))v=$5
          printf "{\"key\":\"%s\",\"label\":\"%s\",\"type\":\"%s\",\"options\":\"%s\",\"value\":\"%s\",\"group\":\"%s\"}",esc($1),esc($2),esc($3),esc($4),esc(v),esc($6)}
        END {print "]}"}' "$_CFG" -
        ;;
    save_service_settings)
        _web_apply_snapshot lanbridge.conf
        _runtime_changed=0
        set --
        for _key in $(web_settings_schema | cut -d'|' -f1); do
            _value=$(qget "$_key")
            web_setting_valid "$_key" "$_value" || json_err "设置无效：$_key"
            _old=$(_conf_get "$_key")
            [ -n "$_old" ] || _old=$(web_settings_schema | awk -F'|' -v k="$_key" '$1==k{print $5;exit}')
            if [ "$_key" != boot_delay ] && [ "$_old" != "$_value" ];then _runtime_changed=1;fi
            set -- "$@" "$_key" "$_value"
        done
        web_settings_write "$@" || json_err "保存失败：请检查内部端口是否与 HTTP/SOCKS/Web 端口重复"
        if [ "$_runtime_changed" = 1 ] && web_engine_running; then
            _web_apply_restart
            json_ok ',"msg":"主要设置已保存，已应用到运行服务"'
        fi
        json_ok ',"msg":"主要设置已保存；开机延时在下次开机生效"'
        ;;
    logout)
        rm -f "$_wa_session"
        json_ok ',"msg":"已退出"'
        ;;
    change_password)
        web_password_check "$(qget old_password)" || json_err "原密码错误"
        _new_pw=$(qget new_password)
        web_password_set "$_new_pw" || json_err "新密码不能为空、超过 128 字符或包含换行"
        rm -f "$_wa_session"
        json_ok ',"msg":"密码已修改，请重新登录"'
        ;;
    status)
        _engine=$(_conf_get proxy_engine);_engine=${_engine:-xray}
        _pid=$(web_engine_pid);_running=false
        [ -z "$_pid" ] || _running=true
        _up=0;_mem=0;_upb=0;_dnb=0
        if [ "$_running" = true ];then
            _bt=$(awk '/^btime/{print $2}' /proc/stat);_st=$(awk '{print $22}' "/proc/$_pid/stat")
            _up=$(( $(date +%s) - _bt - _st / 100 ))
            _mem=$(awk '/^VmRSS:/{print int($2/1024)}' "/proc/$_pid/status")
        fi
        _nid=$(_conf_get active_node);_node=''
        valid_id "$_nid" && _node=$(conf_get "$CRASHDIR/configs/nodes/$_nid.conf" node_name)
        if [ "$_engine" = mihomo ];then
            _node=$(lua "$CRASHDIR/scripts/libs/mihomo-profiles.lua" "$CRASHDIR" current)
            _ver=$("$CRASHDIR/bin/mihomo" -v | head -n 1 | awk '{print $3}')
            if [ "$_running" = true ];then
                _secret=$(cat "$CRASHDIR/configs/mihomo/controller.secret")
                set -- $(curl -sf --max-time 3 -H "Authorization: Bearer $_secret" $(lb_controller_url)/connections | lua "$CRASHDIR/scripts/libs/mihomo-control.lua" traffic)
                _upb=${1:-0};_dnb=${2:-0}

            fi
        else
            _ver=$("$CRASHDIR/bin/xray" version | head -n 1 | awk '{print $2}')
            if [ "$_running" = true ];then
                _ap=$(_conf_get api_port);_ap=${_ap:-10085}
                _traffic=$("$CRASHDIR/bin/xray" api statsquery --server="127.0.0.1:$_ap" -t 1 2>/dev/null)
                set -- $(printf '%s' "$_traffic" | awk '/"name"/{if(/uplink/)mode="up";else if(/downlink/)mode="down";else mode="";next} /"value"/{v=$0;sub(/.*"value"[ \t]*:[ \t]*/,"",v);sub(/[^0-9].*/,"",v);if(mode=="up")up+=v;else if(mode=="down")down+=v} END{printf "%.0f %.0f",up,down}')
                _upb=${1:-0};_dnb=${2:-0}
            fi
        fi
        _as=$(_conf_get auto_switch);_as=${_as:-OFF}
        [ "$_engine" != mihomo ] || _as=RULES
        _route=$(_conf_get routing_mode);[ "$_engine" != mihomo ] || _route='本地转换规则' 
        _ut=$(_conf_get urltest_url);_ut=${_ut:-https://www.gstatic.com/generate_204}
        json_result "{\"ok\":true,\"engine\":\"$_engine\",\"running\":$_running,\"pid\":\"$(jesc "$_pid")\",\"uptime\":$_up,\"node\":\"$(jesc "$_node")\",\"mode\":\"$(jesc "$(_conf_get redir_mode)")\",\"routing\":\"$(jesc "$_route")\",\"version\":\"$(jesc "$_ver")\",\"urltest_url\":\"$(jesc "$_ut")\",\"traffic_up\":$_upb,\"traffic_down\":$_dnb,\"mem_mb\":${_mem:-0},\"auto_switch\":\"$_as\"}"
        ;;
    nodes)
        _active=$(_conf_get active_node)
        _first=1
        printf '{"ok":true,"nodes":['
        for _f in "$CRASHDIR"/configs/nodes/n*.conf; do
            [ -f "$_f" ] || continue
            _id=${_f##*/}; _id=${_id%.conf}
            _name=$(sed -n "s/^node_name='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _type=$(sed -n "s/^node_type='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _addr=$(sed -n "s/^node_addr='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _port=$(sed -n "s/^node_port='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _source=$(conf_get "$_f" node_source)
            _group='手动/本地导入'
            case "$_source" in sub:s[0-9]*) _group=$(conf_get "$CRASHDIR/configs/subs/${_source#sub:}.conf" sub_name); _group=${_group:-$_source} ;; *) _source=manual ;; esac
            _act=false
            [ "$_id" = "$_active" ] && _act=true
            [ "$_first" = "1" ] || printf ','
            _first=0
            printf '{"id":"%s","name":"%s","type":"%s","addr":"%s","port":"%s","active":%s,"source":"%s","group":"%s"}' \
                "$(jesc "$_id")" "$(jesc "${_name:-未命名}")" "$(jesc "$_type")" "$(jesc "$_addr")" "$(jesc "$_port")" "$_act" "$(jesc "$_source")" "$(jesc "$_group")"
        done
        printf ']}\n'
        ;;
    switch)
        _web_apply_snapshot lanbridge.conf
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "Mihomo节点选择与自动切换请在本地Zashboard策略组中操作"
        _id=$(qget id)
        valid_id "$_id" || json_err "节点 id 无效"
        [ -f "$CRASHDIR/configs/nodes/$_id.conf" ] || json_err "节点不存在"
        cfg_set active_node "$_id" || json_err "保存当前节点失败"
        cfg_set balancer OFF || json_err "切换单节点模式失败"
        if web_engine_running; then
            _web_apply_restart
            json_ok ',"msg":"已切换节点，已重新加载服务"'
        else
            json_ok ',"msg":"已切换节点"'
        fi
        ;;
    get_autostart|set_autostart)
        . "$CRASHDIR/scripts/libs/detect.sh"
        . "$CRASHDIR/scripts/libs/service.sh"
        if [ "$_action" = set_autostart ]; then
            _webops_lock
            detect_systype
            case "$(qget enabled)" in
                true)
                    service_autostart_install >/dev/null 2>&1 || json_err '写入开机自启失败'
                    if [ -x "$INITD" ]; then "$INITD" enable >/dev/null 2>&1 || json_err '无法启用开机脚本'; fi
                    service_autostart_enabled || json_err '系统未注册开机自启'
                    ;;
                false)
                    service_autostart_remove >/dev/null 2>&1
                    if service_autostart_enabled; then json_err '开机入口未能完全关闭'; fi
                    ;;
                *) json_err '开机自启设置无效' ;;
            esac
        fi
        _boot=false;service_autostart_enabled && _boot=true
        _paused=false;[ ! -f "$CRASHDIR/.dis_startup" ] || _paused=true
        _delay=$(_conf_get boot_delay)
        case "$_delay" in ''|*[!0-9]*) _delay=30;;esac
        json_ok ",\"enabled\":$_boot,\"paused\":$_paused,\"delay\":\"$_delay\""
        ;;
    start)
        _webops_lock
        _ready=$(/bin/sh "$CRASHDIR/scripts/libs/readiness.sh" "$(_conf_get proxy_engine)" 2>&1) || json_err "$_ready"
        _web_run_proxy start || json_err "代理启动失败，请查看服务操作日志"
        json_ok ',"msg":"代理已启动"' 
        ;;
    stop)
        _webops_lock
        _web_run_proxy stop || json_err "代理停止失败，请查看服务操作日志"
        if web_engine_running;then json_err "代理进程仍在运行，请查看服务操作日志";fi
        json_ok ',"msg":"代理已停止"' 
        ;;
    force_restart)
        _webops_lock
        profile_lock_recover "$LB_TMPDIR/profile-write.lock" "$CRASHDIR" ||
            json_err "配置写入仍在进行或锁无法安全清理，请稍后重试"
        _web_profile_edit_lock=1
        _ready=$(/bin/sh "$CRASHDIR/scripts/libs/readiness.sh" "$(_conf_get proxy_engine)" 2>&1) || json_err "$_ready"
        _web_run_proxy force-restart || json_err "强制重启失败，请查看服务操作日志"
        web_engine_running || json_err "核心未能重新运行，请查看服务操作日志"
        json_ok ',"msg":"代理已强制重启"'
        ;;
    restart)
        _webops_lock
        _ready=$(/bin/sh "$CRASHDIR/scripts/libs/readiness.sh" "$(_conf_get proxy_engine)" 2>&1) || json_err "$_ready"
        _web_run_proxy restart || json_err "代理重启失败，请查看服务操作日志"
        json_ok ',"msg":"代理已重启"' 
        ;;
    log)
        _eng=$(_conf_get proxy_engine);_eng=${_eng:-xray}
        { tail -n 18 "$LB_TMPDIR/web-service.log" 2>/dev/null; tail -n 40 "$CRASHDIR/logs/lanbridge.log" 2>/dev/null; tail -n 30 "$LB_TMPDIR/$_eng.log" 2>/dev/null; } | lua "$CRASHDIR/scripts/libs/json-text.lua" log
        ;;

    # ---------- 订阅 ----------
    sub_list)
        _first=1
        printf '{"ok":true,"subs":['
        for _f in "$CRASHDIR"/configs/subs/s*.conf; do
            [ -f "$_f" ] || continue
            _id=${_f##*/}; _id=${_id%.conf}
            _name=$(sed -n "s/^sub_name='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _cnt=$(sed -n "s/^sub_node_count='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _last=$(sed -n "s/^sub_last_update='\(.*\)'\$/\1/p" "$_f" | head -n 1)
            _actual=$(grep -l "^node_source='sub:$_id'$" "$CRASHDIR"/configs/nodes/n*.conf 2>/dev/null | wc -l | tr -d ' ')
            [ "$_first" = "1" ] || printf ','
            _first=0
            printf '{"id":"%s","name":"%s","count":"%s","actual_count":"%s","last":"%s"}' \
                "$(jesc "$_id")" "$(jesc "${_name:-未命名}")" "$(jesc "${_cnt:-0}")" "$(jesc "$_actual")" "$(jesc "${_last:-从未}")"
        done
        printf ']}\n'
        ;;
    sub_add)
        _url=$(qget url)
        _name=$(qget name)
        _rules=$(qget rules)
        valid_url "$_url" || json_err "订阅链接无效（必须以 http:// 或 https:// 开头）"
        # BusyBox ash does not export temporary assignments on shell functions.
        _sid=$(LB_MACHINE=1 LB_SUB_URL="$_url" LB_SUB_NAME="$_name" "$SH" "$_CLI" sub add)
        case "$_sid" in
            SID\|*) _sid=${_sid#SID|} ;;
            *) json_err "添加订阅失败" ;;
        esac
        if [ "$_rules" = "1" ]; then
            "$SH" "$_CLI" sub rules "$_sid" ON >/dev/null 2>&1 || true
        fi
        # 添加后立即更新（同步，返回节点数）
        LB_MACHINE=1 "$SH" "$_CLI" sub update "$_sid" >/dev/null 2>&1 || json_err "订阅已添加，但下载或导入失败，请检查订阅地址后重试"
        _cnt=$(ls "$CRASHDIR"/configs/nodes/n*.conf 2>/dev/null | wc -l | tr -d ' ')
        printf '{"ok":true,"sid":"%s","msg":"订阅已添加并更新，当前共 %s 个节点"}\n' "$(jesc "$_sid")" "$_cnt"
        ;;
    sub_update)
        _id=$(qget id)
        case "${_id:-all}" in
            all|"")
                LB_MACHINE=1 "$SH" "$_CLI" sub update --all >/dev/null 2>&1 || json_err "订阅更新未全部成功，请检查地址和运行日志"
                ;;
            *)
                valid_sid "$_id" || json_err "订阅 id 无效"
                LB_MACHINE=1 "$SH" "$_CLI" sub update "$_id" >/dev/null 2>&1 || json_err "订阅下载、导入或应用失败，请检查运行日志"
                ;;
        esac
        _cnt=$(ls "$CRASHDIR"/configs/nodes/n*.conf 2>/dev/null | wc -l | tr -d ' ')
        json_ok ",\"msg\":\"订阅更新完成，当前节点文件：$_cnt 个\""
        ;;
    sub_update_all)
        LB_MACHINE=1 "$SH" "$_CLI" sub update --all >/dev/null 2>&1 || json_err "订阅更新未全部成功，请检查地址和运行日志"
        _cnt=$(ls "$CRASHDIR"/configs/nodes/n*.conf 2>/dev/null | wc -l | tr -d ' ')
        json_ok ",\"msg\":\"全部订阅更新完成，当前节点文件：$_cnt 个\""
        ;;

    # ---------- 节点导入 / 测速 ----------
    node_add)
        _txt=$(qget uri)
        [ -n "$_txt" ] || json_err "节点链接为空"
        _tmp="$LB_TMPDIR/web_node_$$.txt"
        printf '%s\n' "$_txt" >"$_tmp" 2>/dev/null || json_err "无法写临时文件"
        chmod 600 "$_tmp" 2>/dev/null
        _out=$(LB_MACHINE=1 "$SH" "$_CLI" node add-file "$_tmp" 2>/dev/null)
        rm -f "$_tmp"
        _cnt=$(printf '%s\n' "$_out" | grep -c '^n[0-9]')
        _ok=0
        [ "$_cnt" -gt 0 ] && _ok=1
        # 首批节点：如果没有当前节点，自动选第一个
        _active=$(_conf_get active_node)
        if [ -z "$_active" ] && [ "$_cnt" -gt 0 ]; then
            _first_id=$(printf '%s\n' "$_out" | grep '^n[0-9]' | head -n 1 | cut -d'|' -f1)
            if grep -q '^active_node=' "$_CFG"; then
                sed -i "s/^active_node=.*/active_node='$_first_id'/" "$_CFG"
            else
                echo "active_node='$_first_id'" >>"$_CFG"
            fi
        fi
        _names=$(printf '%s\n' "$_out" | grep '^n[0-9]' | cut -d'|' -f2 | tr '\n' ',' | sed 's/,$//')
        printf '{"ok":true,"count":%s,"added":%s,"names":"%s","msg":"成功导入 %s 个节点"}\n' \
            "$_cnt" "$_ok" "$(jesc "$_names")" "$_cnt"
        ;;
    node_urltest)
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "此处用于Xray节点库；Mihomo测速请打开本地Zashboard"
        _id=$(qget id)
        _url=$(qget url)
        valid_id "$_id" || json_err "节点 id 无效"
        [ -n "$_url" ] && { valid_url "$_url" || json_err "测试地址无效"; } || _url=$(_conf_get urltest_url)
        _line=$(LB_URITEST_URL="$_url" "$SH" "$_CLI" node urltest "$_id" 2>/dev/null | head -n 1)
        latency_parse_line "$_line"
        printf '{"ok":true,"id":"%s","name":"%s","type":"urltest","url":"%s","result":"%s"}\n' \
            "$(jesc "$_id")" "$(jesc "$_name")" "$(jesc "$_url")" "$(jesc "$_res")"
        ;;
    node_tcping)
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "此处用于Xray节点库；Mihomo测速请打开本地Zashboard"
        _id=$(qget id)
        valid_id "$_id" || json_err "节点 id 无效"
        _line=$("$SH" "$_CLI" node tcping "$_id" 2>/dev/null | head -n 1)
        latency_parse_line "$_line"
        printf '{"ok":true,"id":"%s","name":"%s","type":"tcping","result":"%s"}\n' \
            "$(jesc "$_id")" "$(jesc "$_name")" "$(jesc "$_res")"
        ;;
    urltest_all)
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "此处用于Xray节点库；Mihomo测速请打开本地Zashboard"
        _url=$(qget url)
        if [ -n "$_url" ]; then valid_url "$_url" || json_err "测试地址无效"; else _url=$(_conf_get urltest_url); fi
        _out=$(LB_URITEST_URL="$_url" "$SH" "$_CLI" node urltest --all 2>/dev/null)
        _first=1
        printf '{"ok":true,"type":"urltest","url":"%s","results":[' "$(jesc "$_url")"
        printf '%s\n' "$_out" | while IFS= read -r _line; do
            [ -n "$_line" ] || continue
            latency_parse_line "$_line"
            valid_id "$_id" || continue
            [ "$_first" = "1" ] || printf ','
            _first=0
            printf '{"id":"%s","name":"%s","result":"%s"}' "$(jesc "$_id")" "$(jesc "$_name")" "$(jesc "$_res")"
        done
        printf ']}\n'
        ;;
    tcping_all)
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "此处用于Xray节点库；Mihomo测速请打开本地Zashboard"
        _out=$("$SH" "$_CLI" node tcping --all 2>/dev/null)
        _first=1
        printf '{"ok":true,"type":"tcping","results":['
        printf '%s\n' "$_out" | while IFS= read -r _line; do
            [ -n "$_line" ] || continue
            latency_parse_line "$_line"
            valid_id "$_id" || continue
            [ "$_first" = "1" ] || printf ','
            _first=0
            printf '{"id":"%s","name":"%s","result":"%s"}' "$(jesc "$_id")" "$(jesc "$_name")" "$(jesc "$_res")"
        done
        printf ']}\n'
        ;;

    # ---------- DNS 设置 ----------
    get_mosdns)
        json_result "{\"ok\":true,\"cache_size\":\"$(jesc "${mosdns_cache_size:-$(_conf_get mosdns_cache_size)}")\",\"lazy_ttl\":\"$(jesc "$(_conf_get mosdns_lazy_ttl)")\",\"concurrent\":\"$(jesc "$(_conf_get mosdns_concurrent)")\",\"fallback_threshold\":\"$(jesc "$(_conf_get mosdns_fallback_threshold)")\",\"auto_update\":\"$(jesc "$(_conf_get mosdns_auto_update)")\",\"domestic\":\"$(jesc "$(_conf_get mosdns_domestic_upstreams)")\",\"remote\":\"$(jesc "$(_conf_get mosdns_remote_upstreams)")\"}"
        ;;
    save_mosdns)
        _web_apply_snapshot lanbridge.conf
        _md=$(qget domestic); _mr=$(qget remote)
        _md=$(printf '%s' "$_md" | tr '\r\n' ',,' | sed 's/,,*/,/g;s/^,//;s/,$//')
        _mr=$(printf '%s' "$_mr" | tr '\r\n' ',,' | sed 's/,,*/,/g;s/^,//;s/,$//')
        mosdns_settings_write mosdns_cache_size "$(qget cache_size)" mosdns_lazy_ttl "$(qget lazy_ttl)" mosdns_concurrent "$(qget concurrent)" mosdns_fallback_threshold "$(qget fallback_threshold)" mosdns_auto_update "$(qget auto_update)" mosdns_domestic_upstreams "$_md" mosdns_remote_upstreams "$_mr" || json_err "mosdns 参数无效或保存失败：请检查范围及 HTTPS地址|IPv4[:端口] 格式"
        if web_engine_running; then
            _web_apply_restart
            json_ok ',"msg":"mosdns 设置已保存，已应用到运行服务"'
        fi
        json_ok ',"msg":"mosdns 设置已保存，下次启动生效"'
        ;;
    get_dns)
        json_result "{\"ok\":true,\"mode\":\"$(jesc "$(_conf_get dns_mode)")\",\"engine\":\"$(jesc "$(_conf_get dns_engine)")\",\"domestic\":\"$(jesc "$(_conf_get dns_domestic)")\",\"remote\":\"$(jesc "$(_conf_get dns_remote)")\",\"fallback\":\"$(jesc "$(_conf_get dns_fallback)")\",\"strategy\":\"$(jesc "$(_conf_get dns_query_strategy)")\"}"
        ;;
    save_dns)
        _web_apply_snapshot lanbridge.conf
        _mode=$(qget mode)
        _eng=$(qget engine)
        _dom=$(qget domestic)
        _rem=$(qget remote)
        _fb=$(qget fallback)
        _st=$(qget strategy)
        # 多行输入统一转为逗号分隔（支持一次填多个 DNS）
        _dom=$(printf '%s' "$_dom" | tr '\r\n' '  ' | sed 's/[[:space:]][[:space:]]*/ /g; s/ $//' | tr ' ' ',')
        _rem=$(printf '%s' "$_rem" | tr '\r\n' '  ' | sed 's/[[:space:]][[:space:]]*/ /g; s/ $//' | tr ' ' ',')
        _fb=$(printf '%s' "$_fb" | tr '\r\n' '  ' | sed 's/[[:space:]][[:space:]]*/ /g; s/ $//' | tr ' ' ',')
        _dom=$(printf '%s' "$_dom" | sed 's/,\+/,/g; s/^,//; s/,$//')
        _rem=$(printf '%s' "$_rem" | sed 's/,\+/,/g; s/^,//; s/,$//')
        _fb=$(printf '%s' "$_fb" | sed 's/,\+/,/g; s/^,//; s/,$//')
        case "$_mode" in split|remote) ;; *) json_err "DNS 模式无效（split/remote）" ;; esac
        case "$_eng" in
            ''|mosdns) _eng=mosdns ;;
            xray) _eng=xray ;;
            *) json_err "DNS 引擎无效（xray/mosdns）" ;;
        esac
        case "$_st" in
            UseIP|UseIPv4|UseIPv6|UseSystem|'') _st=${_st:-UseIP} ;;
            *) json_err "查询策略无效" ;;
        esac
        [ -n "$_dom" ] || json_err "国内 DNS 不能为空"
        [ -n "$_rem" ] || json_err "国外 DNS 不能为空"
        valid_doh_list "$_dom" || json_err "国内 DNS 格式无效（支持 https://DoH、udp://、tcp://、IP:端口）"
        valid_doh_list "$_rem" || json_err "国外 DNS 格式无效（支持 https://DoH、udp://、tcp://、IP:端口）"
        valid_doh_list "$_fb" || json_err "fallback DNS 格式无效（支持 https://DoH、udp://、tcp://、IP:端口）"
        LB_CFG_VAL="$_mode" "$SH" "$_CLI" config set dns_mode >/dev/null 2>&1 || json_err "保存 dns_mode 失败"
        LB_CFG_VAL="$_eng" "$SH" "$_CLI" config set dns_engine >/dev/null 2>&1 || json_err "保存 dns_engine 失败"
        LB_CFG_VAL="$_dom" "$SH" "$_CLI" config set dns_domestic >/dev/null 2>&1 || json_err "保存国内 DNS 失败"
        LB_CFG_VAL="$_rem" "$SH" "$_CLI" config set dns_remote >/dev/null 2>&1 || json_err "保存国外 DNS 失败"
        LB_CFG_VAL="$_fb" "$SH" "$_CLI" config set dns_fallback >/dev/null 2>&1 || json_err "保存 fallback DNS 失败"
        LB_CFG_VAL="$_st" "$SH" "$_CLI" config set dns_query_strategy >/dev/null 2>&1 || json_err "保存查询策略失败"
        # 配置变更需要重启服务生效（后台执行）
        if web_engine_running; then
            _web_apply_restart
            json_ok ',"msg":"DNS 设置已保存，已应用到运行服务"'
        else
            json_ok ',"msg":"DNS 设置已保存（服务未运行，下次启动生效）"'
        fi
        ;;

    dns_antipollution)
        _web_apply_snapshot lanbridge.conf
        # 一键抗污染：全部 DNS 经代理远端解析（DoH）
        _rem=$(_conf_get dns_remote)
        if [ -z "$_rem" ]; then
            LB_CFG_VAL="https://1.1.1.1/dns-query,https://dns.google/dns-query" "$SH" "$_CLI" config set dns_remote >/dev/null 2>&1 || true
        fi
        LB_CFG_VAL="remote" "$SH" "$_CLI" config set dns_mode >/dev/null 2>&1 || json_err "保存 DNS 模式失败"
        if web_engine_running; then
            _web_apply_restart
            json_ok ',"mode":"remote","msg":"已切换抗污染模式（全部 DNS 经代理 DoH 解析），已重新加载服务"'
        else
            json_ok ',"mode":"remote","msg":"已切换抗污染模式（服务未运行，下次启动生效）"'
        fi
        ;;

    # ---------- Clash/mihomo YAML 导入 ----------
    clash_nodes)
        _yaml=$(qget yaml)
        [ -n "$_yaml" ] || json_err "YAML 内容为空"
        _tmp="$LB_TMPDIR/web_clash_$$.yaml"
        printf '%s\n' "$_yaml" >"$_tmp" 2>/dev/null || json_err "无法写临时文件"
        chmod 600 "$_tmp" 2>/dev/null
        _out=$(LB_MACHINE=1 "$SH" "$_CLI" node clash "$_tmp" 2>/dev/null)
        rm -f "$_tmp"
        _cnt=$(printf '%s\n' "$_out" | grep '^COUNT|' | head -n 1 | cut -d'|' -f2)
        case "$_cnt" in ''|*[!0-9]*) _cnt=0 ;; esac
        _names=$(printf '%s\n' "$_out" | grep '^n[0-9]' | cut -d'|' -f2 | tr '\n' ',' | sed 's/,$//')
        if [ "$_cnt" -gt 0 ]; then
            _active=$(_conf_get active_node)
            if [ -z "$_active" ]; then
                _fid=$(printf '%s\n' "$_out" | grep '^n[0-9]' | head -n 1 | cut -d'|' -f1)
                if grep -q '^active_node=' "$_CFG"; then
                    sed -i "s/^active_node=.*/active_node='$_fid'/" "$_CFG"
                else
                    echo "active_node='$_fid'" >>"$_CFG"
                fi
            fi
            json_result "{\"ok\":true,\"count\":$_cnt,\"names\":\"$(jesc "$_names")\",\"msg\":\"已从 Clash/mihomo YAML 导入 $_cnt 个节点\"}"
        else
            json_err "未导入任何节点（格式不支持或节点类型全部被跳过）"
        fi
        ;;
    clash_rules)
        _yaml=$(qget yaml)
        [ -n "$_yaml" ] || json_err "YAML 内容为空"
        _tmp="$LB_TMPDIR/web_clashr_$$.yaml"
        printf '%s\n' "$_yaml" >"$_tmp" 2>/dev/null || json_err "无法写临时文件"
        chmod 600 "$_tmp" 2>/dev/null
        _out=$(LB_MACHINE=1 "$SH" "$_CLI" rules clash "$_tmp" 2>/dev/null)
        rm -f "$_tmp"
        _cnt=$(printf '%s\n' "$_out" | grep '^COUNT|' | head -n 1 | cut -d'|' -f2)
        case "$_cnt" in ''|*[!0-9]*) _cnt=0 ;; esac
        if [ "$_cnt" -gt 0 ]; then
            json_ok ",\"count\":$_cnt,\"msg\":\"已导入 $_cnt 条 Clash 分流规则到自定义规则\""
        else
            json_err "YAML 中没有可转换的分流规则（支持 DOMAIN/DOMAIN-SUFFIX/DOMAIN-KEYWORD/IP-CIDR/GEOIP/GEOSITE 等）"
        fi
        ;;

    # ---------- 透明代理端口过滤 ----------
    get_port_filter)
        _pf=$(_conf_get port_filter)
        [ -z "$_pf" ] && _pf=ON
        _ap=$(_conf_get allow_ports)
        [ -z "$_ap" ] && _ap='80,443'
        json_result "{\"ok\":true,\"enabled\":\"$(jesc "$_pf")\",\"allow_ports\":\"$(jesc "$_ap")\"}"
        ;;
    save_port_filter)
        _web_apply_snapshot lanbridge.conf
        _en=$(qget enabled)
        _ap=$(qget ports)
        case "$_en" in
            ON|on|1|true) _en=ON ;;
            OFF|off|0|false) _en=OFF ;;
            *) json_err "启用状态无效" ;;
        esac
        _normalized=""
        for _p in $(printf '%s' "$_ap" | tr ',' ' '); do
            case "$_p" in ''|*[!0-9]*) json_err "端口必须是数字：$_p" ;; esac
            [ "$_p" -ge 1 ] 2>/dev/null && [ "$_p" -le 65535 ] 2>/dev/null || json_err "端口范围 1-65535：$_p"
            case ",$_normalized," in *",$_p,"*) ;; *) _normalized="${_normalized:+$_normalized,}$_p" ;; esac
        done
        [ -n "$_normalized" ] || json_err "至少填写一个放行端口"
        LB_CFG_VAL="$_en" "$SH" "$_CLI" config set port_filter >/dev/null 2>&1 || json_err "保存 port_filter 失败"
        LB_CFG_VAL="$_normalized" "$SH" "$_CLI" config set allow_ports >/dev/null 2>&1 || json_err "保存 allow_ports 失败"
        if web_engine_running; then
            _web_apply_restart
            json_ok ",\"enabled\":\"$_en\",\"allow_ports\":\"$_normalized\",\"msg\":\"端口过滤已保存（$_en，放行 $_normalized），已重新加载服务\""
        else
            json_ok ",\"enabled\":\"$_en\",\"allow_ports\":\"$_normalized\",\"msg\":\"端口过滤已保存（$_en，放行 $_normalized）\""
        fi
        ;;

    # ---------- 端口设置 ----------
    get_ports)
        json_result "{\"ok\":true,\"http_port\":\"$(_conf_get http_port)\",\"socks_port\":\"$(_conf_get socks_port)\",\"webui_port\":\"$(_conf_get webui_port)\",\"redir_port\":\"$(_conf_get redir_port)\",\"tproxy_port\":\"$(_conf_get tproxy_port)\",\"dns_port\":\"$(_conf_get dns_port)\"}"
        ;;
    save_ports)
        _web_apply_snapshot lanbridge.conf
        _hp=$(qget http_port); _sp=$(qget socks_port); _wp=$(qget webui_port)
        _oldwp=$(_conf_get webui_port); _oldhp=$(_conf_get http_port); _oldsp=$(_conf_get socks_port)
        _used=' '
        for _key in redir_port tproxy_port dns_port api_port mosdns_port mosdns_api_port; do
            _p=$(_conf_get "$_key"); [ -z "$_p" ] || _used="$_used$_p "
        done
        _used="${_used}19090 "
        for _pair in "$_hp:$_oldhp" "$_sp:$_oldsp" "$_wp:$_oldwp"; do
            _p=${_pair%:*}; _oldp=${_pair#*:}
            case "$_p" in ''|*[!0-9]*) json_err "端口必须是数字" ;; esac
            [ "${#_p}" -le 5 ] && [ "$_p" -ge 1024 ] && [ "$_p" -le 65535 ] || json_err "端口范围1024至65535"
            case "$_used" in *" $_p "*) json_err "端口重复或与内部端口冲突：$_p" ;; esac
            _used="$_used$_p "
            if [ "$_p" != "$_oldp" ] && netstat -lnt 2>/dev/null | awk '{print $4}' | grep -q ":$_p$"; then json_err "端口已被其他服务占用：$_p"; fi
        done
        mkdir "$LB_TMPDIR/ports-write.lock" 2>/dev/null || json_err "端口保存正在进行"
        _pt="$_CFG.ports.$$"
        cp "$_CFG" "$_pt" && conf_set "$_pt" http_port "$_hp" && conf_set "$_pt" socks_port "$_sp" && conf_set "$_pt" webui_port "$_wp" && mv "$_pt" "$_CFG"
        _rc=$?;rmdir "$LB_TMPDIR/ports-write.lock" 2>/dev/null
        [ "$_rc" = 0 ] || json_err "配置保存失败"
        if web_engine_running; then
            _web_apply_restart
        fi
        if [ "$_wp" != "$_oldwp" ]; then
            ( sleep 3; /bin/sh "$_CLI" web on "$_wp" >/dev/null 2>&1 || /bin/sh "$_CLI" web on "$_oldwp" >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
        fi
        json_ok ",\"webui_port\":\"$_wp\",\"msg\":\"端口已保存并将自动生效\""
        ;;

    # ---------- 核心升级 ----------
    core_local_info)
        lua "$CRASHDIR/scripts/libs/core-local-info.lua" "$CRASHDIR"
        ;;
    core_info)
        _kind=$(qget engine xray)
        case "$_kind" in xray|mihomo|subconverter) ;;*) json_err "组件类型无效";;esac
        /bin/sh "$CRASHDIR/scripts/libs/update-core.sh" "$_kind" info
        ;;
    core_upgrade)
        _kind=$(qget engine xray)
        case "$_kind" in xray|mihomo|subconverter) ;;*) json_err "组件类型无效";;esac
        _base="$LB_TMPDIR/updates/$_kind"
        lb_update_acquire "$_base" || json_err "已有内核更新任务正在进行"
        mkdir -p "$_base"
        : >"$_base/running";: >"$_base/log"
        rm -f "$_base/status"
        if ! start-stop-daemon -S -b -m -p "$_base/worker.pid" -x /bin/sh -- "$CRASHDIR/scripts/libs/update-core.sh" "$_kind" latest;then
            rm -f "$_base/running";lb_update_release;json_err "无法启动更新任务"
        fi
        json_ok ",\"msg\":\"已开始更新 $_kind，可查看更新日志\""
        ;;
    core_upgrade_status)
        _kind=$(qget engine xray)
        case "$_kind" in xray|mihomo|subconverter) ;;*) json_err "组件类型无效";;esac
        lua "$CRASHDIR/scripts/libs/update-status.lua" "$LB_TMPDIR/updates/$_kind"
        ;;

    # ---------- 自动切换 / 最快节点 ----------
    toggle_autoswitch)
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "Mihomo节点选择与自动切换请在本地Zashboard策略组中操作"
        _cur=$(_conf_get auto_switch)
        case "$_cur" in
            ON) _new=OFF ;;
            *) _new=ON ;;
        esac
        LB_CFG_VAL="$_new" "$SH" "$_CLI" config set auto_switch >/dev/null 2>&1 || json_err "保存失败"
        "$SH" "$_CLI" task sync >/dev/null 2>&1 || true
        json_ok ",\"auto_switch\":\"$_new\",\"msg\":\"故障自动切换已$([ "$_new" = ON ] && echo 开启 || echo 关闭)\""
        ;;
    node_best)
        [ "$(_conf_get proxy_engine)" != mihomo ] || json_err "Mihomo节点选择与自动切换请在本地Zashboard策略组中操作"
        _url=$(qget url)
        if [ -n "$_url" ]; then valid_url "$_url" || json_err "测试地址无效"; else _url=$(_conf_get urltest_url); fi
        _out=$(LB_MACHINE=1 LB_URITEST_URL="$_url" "$SH" "$_CLI" node best 2>/dev/null) || json_err "测速或服务切换失败，请检查运行日志"
        _out=$(printf '%s\n' "$_out" | grep -E '^n[0-9]+\|' | tail -n 1)
        [ -n "$_out" ] || json_err "没有可用节点（全部测速失败）"
        _id=${_out%%|*}
        _ms=${_out##*|}
        _rest=${_out%|*}; _name=${_rest#*|}
        _msg="已切换到最快节点：$_name（${_ms}ms）"
        json_result "{\"ok\":true,\"id\":\"$(jesc "$_id")\",\"name\":\"$(jesc "$_name")\",\"ms\":\"$(jesc "$_ms")\",\"msg\":\"$(jesc "$_msg")\"}"
        ;;

    # ---------- 本地订阅转换 / ACL ----------
    converter_info)
        _acl="$CRASHDIR/acl"
        _ready=false
        _cnt=0
        for _f in ads.list direct-domain.list proxy-domain.list cn-ip.list; do
            [ -s "$_acl/$_f" ] && _cnt=$((_cnt + 1))
        done
        [ "$_cnt" = "4" ] && _ready=true
        _outs=""
        if [ -d "$CRASHDIR/web/subscribe" ]; then
            _first=1
            for _f in "$CRASHDIR/web/subscribe"/*.yaml; do
                [ -f "$_f" ] || continue
                _n=$(basename "$_f" .yaml)
                case "$_n" in *"'"*|*'"'*) continue ;; esac
                _sz=$(wc -c <"$_f" | tr -d ' ')
                _tm=$(date -r "$_f" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '-')
                [ "$_first" = "1" ] || _outs="$_outs,"
                _first=0
                _outs="$_outs{\"name\":\"$(jesc "$_n")\",\"size\":$_sz,\"time\":\"$(jesc "$_tm")\"}"
            done
        fi
        _port=$(_conf_get webui_port)
        [ -z "$_port" ] && _port=8889
        json_result "{\"ok\":true,\"acl_ready\":$_ready,\"acl_count\":$_cnt,\"webui_port\":\"$_port\",\"outputs\":[${_outs}]}"
        ;;
    converter_acl)
        _out=$(LB_MACHINE=1 "$SH" "$_CLI" convert acl 2>&1 | tail -n 5)
        json_ok ",\"msg\":\"ACL 规则库已更新（BanAD/ChinaDomain/ProxyLite/ChinaIp）\",\"detail\":\"$(jesc "$_out")\""
        ;;
    converter_generate)
        _cname=$(qget name)
        _subs=$(qget subs)
        _links=$(qget links)
        _files=$(qget files)
        _inline=$(qget inline)
        [ -n "$_cname" ] || _cname="yaml-$(date +%Y%m%d%H%M%S)"
        case "$_cname" in *[!A-Za-z0-9_-]*) json_err "名称只能包含字母数字下划线短横线" ;; esac
        [ -n "$_subs$_links$_files" ] || json_err "请至少填写订阅链接、节点链接或本地文件"
        _subs=$(printf '%s' "$_subs" | tr '\r\n' '  ')
        _links=$(printf '%s' "$_links" | tr '\r\n' '  ')
        _files=$(printf '%s' "$_files" | tr '\r\n' '  ')
        set -- convert yaml --name "$_cname"
        [ -n "$_subs" ] && set -- "$@" --subs "$_subs"
        [ -n "$_links" ] && set -- "$@" --links "$_links"
        [ -n "$_files" ] && set -- "$@" --files "$_files"
        [ "$_inline" = "1" ] && set -- "$@" --inline
        _out=$("$SH" "$_CLI" "$@" 2>&1)
        _path=$(printf '%s\n' "$_out" | sed -n 's/^PATH|//p' | tail -n 1)
        _url=$(printf '%s\n' "$_out" | sed -n 's/^URL|//p' | tail -n 1)
        _nodes=$(printf '%s\n' "$_out" | sed -n 's/^NODES|//p' | tail -n 1)
        _rules=$(printf '%s\n' "$_out" | sed -n 's/^RULES|//p' | tail -n 1)
        if [ -z "$_path" ] || [ ! -s "$_path" ]; then
            json_err "生成失败：$(printf '%s' "$_out" | tr '\n' ' ' | cut -c1-300)"
        fi
        json_result "{\"ok\":true,\"name\":\"$(jesc "$_cname")\",\"path\":\"$(jesc "$_path")\",\"url\":\"$(jesc "$_url")\",\"nodes\":\"$(jesc "${_nodes:-0}")\",\"rules\":\"$(jesc "${_rules:-0}")\",\"msg\":\"已生成 YAML：$_cname（节点 ${_nodes:-0} 个）\"}"
        ;;
    converter_list)
        _out=$("$SH" "$_CLI" convert list 2>/dev/null)
        _first=1
        printf '{"ok":true,"files":['
        printf '%s\n' "$_out" | while IFS='|' read -r _f _sz _tm; do
            [ -n "$_f" ] || continue
            [ "$_first" = "1" ] || printf ','
            _first=0
            printf '{"name":"%s","size":"%s","time":"%s"}' "$(jesc "$_f")" "$(jesc "$_sz")" "$(jesc "$_tm")"
        done
        printf ']}\n'
        ;;
    converter_delete)
        _cname=$(qget name)
        case "$_cname" in ''|*[!A-Za-z0-9_-]*) json_err "名称只能包含字母数字下划线短横线" ;; esac
        "$SH" "$_CLI" convert del "$_cname" >/dev/null 2>&1 || json_err "删除失败（文件不存在？）"
        json_ok ",\"msg\":\"已删除 $_cname\""
        ;;

    # ---------- 设置 ----------
    get_settings)
        json_result "{\"ok\":true,\"urltest_url\":\"$(jesc "$(_conf_get urltest_url)")\",\"sub_update_interval\":\"$(jesc "$(_conf_get sub_update_interval)")\",\"auto_switch\":\"$(jesc "$(_conf_get auto_switch)")\"}"
        ;;
    save_urltest_url)
        _url=$(qget url)
        valid_url "$_url" || json_err "测试地址无效（必须以 http:// 或 https:// 开头）"
        LB_CFG_VAL="$_url" "$SH" "$_CLI" config set urltest_url >/dev/null 2>&1 || json_err "保存失败"
        json_ok ",\"msg\":\"测试地址已保存\",\"url\":\"$(jesc "$_url")\""
        ;;
    *)
        json_err "未知 action：${_action:-空}"
        ;;
esac
exit 0
