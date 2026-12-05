#!/bin/sh
# =============================================================================
# LanBridge - scripts/libs/dns.sh
# dnsmasq / resolv.conf 兼容层（POSIX sh / BusyBox ash）。
#
# 透明代理接管 DNS 后需要做的系统侧兼容处理：
#   1) 记录并移除 OpenWrt dnsmasq 的 dhcp.@dnsmasq[0].dns_redirect（否则 dnsmasq 会
#      把 53 端口流量重定向到自身，绕过 Xray DNS）；
#   2) /etc/resolv.conf 没有 127.0.0.1 时在最前面插入 nameserver 127.0.0.1，
#      保证路由器本机解析走 dnsmasq -> Xray DNS。
# 修改前先将恢复记录原子写入 configs/dns.state（跨重启保留）。
#
# 测试钩子（与 firewall.sh 一致）：SHELLXRAY_TEST=1 时系统命令统一走 _run，
# 若测试定义 _sx_test_exec 函数则由其接管；可用 LB_TEST_CMDS 声明存在的命令。
# 可选扩展：LB_RESOLV_CONF=<path> 覆盖 /etc/resolv.conf 路径（测试用）。
# =============================================================================

# _dns_log / _dns_have / _run —— 日志与命令封装
. "$CRASHDIR/scripts/libs/dnsproxy.sh"
. "$CRASHDIR/scripts/libs/global-bypass.sh"

_run() {
    [ "$#" -gt 0 ] || return 1
    if [ "${SHELLXRAY_TEST:-0}" = "1" ]; then
        if command -v _sx_test_exec >/dev/null 2>&1; then
            _sx_test_exec "$@"
            return $?
        fi
        return 127
    fi
    "$@"
}

_dns_have() {
    if [ "${SHELLXRAY_TEST:-0}" = "1" ]; then
        case " ${LB_TEST_CMDS:-iptables ip6tables ip modprobe sysctl uci} " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
        esac
    fi
    command -v "$1" >/dev/null 2>&1
}

_dns_dir() {
    _dn_dir=${TMPDIR:-/tmp/LanBridge}
    mkdir -p "$_dn_dir" 2>/dev/null
    printf '%s' "$_dn_dir"
}

_dns_state_file() {
    printf '%s' "${DNS_STATE:-${CRASHDIR:-$(_dns_dir)}/configs/dns.state}"
}

_dns_state_get() {
    [ -f "${2:-}" ] || return 0
    sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1
}

_dns_resolv_file() {
    printf '%s' "${LB_RESOLV_CONF:-/etc/resolv.conf}"
}

# _dns_uci_reload —— dnsmasq 配置变更后重载（仅真实环境、存在 init 脚本时）
_dns_uci_reload() {
    [ "${SHELLXRAY_TEST:-0}" = "1" ] && return 0
    if [ -x /etc/init.d/dnsmasq ]; then
        _run /etc/init.d/dnsmasq reload >/dev/null 2>&1
    fi
}

# _dns_uci_restart —— 改上游后重启 dnsmasq（同时清空其缓存）
_dns_uci_restart() {
    [ "${SHELLXRAY_TEST:-0}" = "1" ] && return 0
    if [ -x /etc/init.d/dnsmasq ]; then
        _run /etc/init.d/dnsmasq restart >/dev/null 2>&1
    fi
}

# _dns_upstream_target —— dnsmasq 应使用的干净上游（mosdns / xray DNS）
_dns_upstream_target() {
    if lb_dnsproxy_enabled; then
        printf '127.0.0.1#15154'
    elif [ "${dns_engine:-mosdns}" = "mosdns" ] && [ "${dns_mode:-split}" != "remote" ]; then
        printf '127.0.0.1#%s' "${mosdns_port:-9995}"
    else
        printf '127.0.0.1#%s' "${dns_port:-1053}"
    fi
}

# _dns_apply_upstream —— 把 dnsmasq 上游指向 LanBridge DNS（mosdns:9995 / xray:1053）
#   解决 Windows/手机通过 IPv6 链路本地 DNS 直接问 dnsmasq 时绕过 IPv4 DNS 劫持、
#   从而拿到 ISP 污染结果的问题。停止服务时恢复原 server / noresolv。
_dns_apply_upstream() {
    _dns_have uci || return 0
    _tgt=$(_dns_upstream_target)
    if lb_bypass_domains; then _tgt='127.0.0.1#15157'; fi
    [ -n "$_tgt" ] || return 0
    _run uci -q delete dhcp.@dnsmasq[0].server 2>/dev/null
    if _run uci -q add_list "dhcp.@dnsmasq[0].server=$_tgt" 2>/dev/null; then
        _run uci -q set dhcp.@dnsmasq[0].noresolv='1' 2>/dev/null || return 1
        if _run uci -q commit dhcp 2>/dev/null; then
            _DNS_UP_CHANGED=1
            logger "DNS：dnsmasq 上游已指向 $_tgt（noresolv=1，IPv4/IPv6 客户端都走干净 DNS）"
            _dns_uci_restart || return 1
        else
            logger "DNS：设置 dnsmasq 上游失败（commit）" 31
            return 1
        fi
    else
        logger "DNS：设置 dnsmasq 上游失败（add_list）" 31
        return 1
    fi
    return 0
}

# _dns_restore_upstream —— 恢复 dnsmasq server / noresolv
_dns_restore_upstream() {
    _dns_have uci || return 1
    _run uci -q delete dhcp.@dnsmasq[0].server 2>/dev/null
    if [ -n "${_dn_up_servers:-}" ]; then
        _old_ifs=$IFS
        IFS='| '
        for _s in $_dn_up_servers; do
            if [ -n "$_s" ]; then
                _run uci -q add_list "dhcp.@dnsmasq[0].server=$_s" 2>/dev/null || { IFS=$_old_ifs; return 1; }
            fi
        done
        IFS=$_old_ifs
    fi
    if [ -n "${_dn_up_noresolv:-}" ]; then
        _run uci -q set "dhcp.@dnsmasq[0].noresolv=$_dn_up_noresolv" 2>/dev/null || return 1
    else
        _run uci -q delete dhcp.@dnsmasq[0].noresolv 2>/dev/null
    fi
    if _run uci -q commit dhcp 2>/dev/null; then
        logger "DNS：已恢复 dnsmasq 原上游配置"
        _dns_uci_restart || return 1
    else
        return 1
    fi
    return 0
}

# _dns_apply_dnsmasq —— 处理 uci dnsmasq dns_redirect，结果写 _DNS_UCI_*
_dns_apply_dnsmasq() {
    if ! _dns_have uci; then
        logger "DNS：未找到 uci，跳过 dnsmasq 兼容处理"
        return 0
    fi
    _da_val=$(_run uci -q get dhcp.@dnsmasq[0].dns_redirect 2>/dev/null)
    [ "$_da_val" = "1" ] || return 0
    _DNS_UCI_FLAG=1
    _DNS_UCI_VAL=$_da_val
    if _run uci -q del dhcp.@dnsmasq[0].dns_redirect 2>/dev/null; then
        _run uci -q commit dhcp 2>/dev/null || return 1
        logger "DNS：已移除 dnsmasq dns_redirect（原值=1），并 commit"
        _dns_uci_reload
    else
        logger "DNS：移除 dnsmasq dns_redirect 失败" 31
        return 1
    fi
    return 0
}

# _dns_apply_resolv —— 必要时在 resolv.conf 顶部插入 nameserver 127.0.0.1
_dns_apply_resolv() {
    _DNS_RESOLV_ADDED=0
    _DNS_RESOLV_FILE=$(_dns_resolv_file)
    if [ ! -f "$_DNS_RESOLV_FILE" ]; then
        logger "DNS：未找到 $_DNS_RESOLV_FILE，跳过 resolv.conf 处理"
        return 0
    fi
    if grep -q '^nameserver[[:space:]][[:space:]]*127\.0\.0\.1' "$_DNS_RESOLV_FILE" 2>/dev/null; then
        return 0
    fi
    _dr_tmp="$(_dns_dir)/resolv.$$"
    {
        printf 'nameserver 127.0.0.1 # LanBridge-dns\n'
        cat "$_DNS_RESOLV_FILE" 2>/dev/null
    } >"$_dr_tmp" 2>/dev/null
    if [ -s "$_dr_tmp" ] && cat "$_dr_tmp" >"$_DNS_RESOLV_FILE" 2>/dev/null; then
        _DNS_RESOLV_ADDED=1
        logger "DNS：已在 $_DNS_RESOLV_FILE 顶部插入 nameserver 127.0.0.1"
    else
        logger "DNS：写入 $_DNS_RESOLV_FILE 失败" 31
    fi
    rm -f "$_dr_tmp" 2>/dev/null
    return 0
}

# dns_start —— 保存状态并做 dnsmasq/resolv.conf 兼容处理（幂等）
dns_start() {
    _dn_state=$(_dns_state_file)
    # 幂等：已有状态先还原，避免叠加
    if [ -f "$_dn_state" ]; then
        dns_stop >/dev/null 2>&1 || return 1
    fi
    # 兼容 r24 的临时状态；必须先恢复，不能把接管后的值当作原配置。
    if [ -f "$(_dns_dir)/dns.state" ] && [ "$_dn_state" != "$(_dns_dir)/dns.state" ]; then
        dns_stop || return 1
    fi
    _dn_state=$(_dns_state_file)
    _DNS_UCI_FLAG=0
    _DNS_UCI_VAL=''
    _DNS_UP_CHANGED=0
    _DNS_UP_SERVERS=''
    _DNS_UP_NORESOLV=''
    if _dns_have uci; then
        _DNS_UCI_VAL=$(_run uci -q get dhcp.@dnsmasq[0].dns_redirect 2>/dev/null)
        [ "$_DNS_UCI_VAL" = 1 ] && _DNS_UCI_FLAG=1
        _DNS_UP_CHANGED=1
        _DNS_UP_SERVERS=$(_run uci -q get dhcp.@dnsmasq[0].server 2>/dev/null | tr '\n' '|' | sed 's/|$//')
        _DNS_UP_NORESOLV=$(_run uci -q get dhcp.@dnsmasq[0].noresolv 2>/dev/null)
    fi
    _DNS_RESOLV_ADDED=1
    _DNS_RESOLV_FILE=$(_dns_resolv_file)
    mkdir -p "$(dirname "$_dn_state")" || return 1
    # 写入失败时禁止改动 UCI，避免留下不可恢复的上游。
    if ! (umask 077; {
        printf 'dns_state_version=2\n'
        printf 'dns_uci_flag=%s\n' "$_DNS_UCI_FLAG"
        printf 'dns_uci_val=%s\n' "$_DNS_UCI_VAL"
        printf 'dns_up_changed=%s\n' "$_DNS_UP_CHANGED"
        printf 'dns_up_servers=%s\n' "$_DNS_UP_SERVERS"
        printf 'dns_up_noresolv=%s\n' "$_DNS_UP_NORESOLV"
        printf 'dns_resolv_added=%s\n' "$_DNS_RESOLV_ADDED"
        printf 'dns_resolv_file=%s\n' "$_DNS_RESOLV_FILE"
    } >"$_dn_state.tmp.$$") || ! mv -f "$_dn_state.tmp.$$" "$_dn_state"; then
        rm -f "$_dn_state.tmp.$$"
        logger "DNS：无法保存恢复记录，取消接管" 31
        return 1
    fi
    if ! lb_dnsproxy_start || { lb_bypass_domains && ! lb_bypass_dns_start "$(_dns_upstream_target)"; } ||
       ! _dns_apply_dnsmasq || ! _dns_apply_upstream; then
        logger "DNS：接管失败，恢复原配置" 31
        dns_stop
        return 1
    fi
    _dns_apply_resolv
    logger "DNS：兼容处理完成（dnsmasq_redirect=${_DNS_UCI_FLAG} upstream_changed=${_DNS_UP_CHANGED} resolv_added=${_DNS_RESOLV_ADDED}）"
    return 0
}

# dns_stop —— 幂等恢复 dnsmasq/resolv.conf 改动
dns_stop() {
    lb_dnsproxy_stop || return 1
    lb_bypass_dns_stop || return 1
    _dn_state=$(_dns_state_file)
    if [ ! -f "$_dn_state" ] && [ -f "$(_dns_dir)/dns.state" ]; then
        _dn_state="$(_dns_dir)/dns.state"
    fi
    if [ ! -f "$_dn_state" ]; then
        logger "DNS：无待恢复状态，跳过"
        return 0
    fi
    case $(_dns_state_get dns_state_version "$_dn_state") in
        1|2) ;;
        *) logger "DNS：恢复记录版本无效，保留文件 $_dn_state" 31; return 1 ;;
    esac
    _dn_uci_flag=$(_dns_state_get dns_uci_flag "$_dn_state")
    _dn_uci_val=$(_dns_state_get dns_uci_val "$_dn_state")
    _dn_up_changed=$(_dns_state_get dns_up_changed "$_dn_state")
    _dn_up_servers=$(_dns_state_get dns_up_servers "$_dn_state")
    _dn_up_noresolv=$(_dns_state_get dns_up_noresolv "$_dn_state")
    _dn_resolv_added=$(_dns_state_get dns_resolv_added "$_dn_state")
    _dn_resolv_file=$(_dns_state_get dns_resolv_file "$_dn_state")
    [ -n "$_dn_resolv_file" ] || _dn_resolv_file=$(_dns_resolv_file)

    if [ "$_dn_up_changed" = 1 ]; then
        _dns_restore_upstream || return 1
    fi

    if [ "$_dn_uci_flag" = 1 ]; then
        _dns_have uci || return 1
        case $_dn_uci_val in
        1)
            if _run uci -q set dhcp.@dnsmasq[0].dns_redirect=1 2>/dev/null; then
                _run uci -q commit dhcp 2>/dev/null || return 1
                logger "DNS：已恢复 dnsmasq dns_redirect=1"
                _dns_uci_reload || return 1
            else
                logger "DNS：恢复 dnsmasq dns_redirect 失败" 31
                return 1
            fi
            ;;
        esac
    fi

    if [ "$_dn_resolv_added" = 1 ] && [ -f "$_dn_resolv_file" ]; then
        _dn_tmp="$(_dns_dir)/resolv.restore.$$"
        grep -v 'LanBridge-dns' "$_dn_resolv_file" 2>/dev/null >"$_dn_tmp"
        _dn_grep_rc=$?
        [ "$_dn_grep_rc" -le 1 ] || { rm -f "$_dn_tmp"; return 1; }
        if [ -f "$_dn_tmp" ]; then
            if cat "$_dn_tmp" >"$_dn_resolv_file" 2>/dev/null; then
                logger "DNS：已从 $_dn_resolv_file 移除 127.0.0.1 兼容记录"
            else
                logger "DNS：恢复 $_dn_resolv_file 失败" 31
                rm -f "$_dn_tmp"
                return 1
            fi
        fi
        [ -f "$_dn_tmp" ] || return 1
        rm -f "$_dn_tmp" 2>/dev/null
    fi

    rm -f "$_dn_state" 2>/dev/null || return 1
    logger "DNS：dnsmasq/resolv.conf 兼容处理已恢复"
    return 0
}

# dns_restore —— dns_stop 别名
dns_restore() {
    dns_stop "$@"
}

# dns_status —— 打印 dnsmasq/resolv 当前状态
dns_status() {
    _dn_file=$(_dns_resolv_file)
    _dn_state=$(_dns_state_file)
    printf 'dnsmasq: '
    if _dns_have uci; then
        _dn_val=$(_run uci -q get dhcp.@dnsmasq[0].dns_redirect 2>/dev/null)
        if [ -n "$_dn_val" ]; then
            printf 'dns_redirect=%s' "$_dn_val"
        else
            printf 'dns_redirect 未设置'
        fi
    else
        printf 'uci 不可用'
    fi
    printf '\n'
    printf 'resolv.conf: %s' "$_dn_file"
    if [ -f "$_dn_file" ]; then
        if grep -q '^nameserver[[:space:]][[:space:]]*127\.0\.0\.1' "$_dn_file" 2>/dev/null; then
            printf ' 已包含 nameserver 127.0.0.1'
        else
            printf ' 未包含 nameserver 127.0.0.1'
        fi
        if grep -q 'LanBridge-dns' "$_dn_file" 2>/dev/null; then
            printf '（LanBridge 兼容记录存在）'
        fi
    else
        printf ' 文件不存在'
    fi
    printf '\n'
    if [ -f "$_dn_state" ]; then
        printf '接管状态: 已接管（dns.state 存在，可 dns_stop 恢复）\n'
    else
        printf '接管状态: 未接管\n'
    fi
    return 0
}
