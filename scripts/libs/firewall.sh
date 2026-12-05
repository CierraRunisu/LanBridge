#!/bin/sh
# =============================================================================
# LanBridge - scripts/libs/firewall.sh
# 透明代理防火墙层（iptables / ip6tables），POSIX sh / BusyBox ash 兼容。
#
# 支持模式（redir_mode）：
#   tun      Xray TUN——mangle 打 mark + fwmark 策略路由默认路由进 TUN（BE10000 默认）
#   redirect nat REDIRECT，仅 TCP（兜底模式，QUIC 可阻断）
#   tproxy   mangle TPROXY，TCP(+UDP)（实验：小米官方固件不可用）
#   mixed    TCP REDIRECT + UDP TPROXY（实验）
#
# 容器/VM 流量（vm_redir=ON|OFF，默认 ON；vm_cidrs 为来源网段列表，默认常见 docker 网段）：
#   开启后把 vm_cidrs 追加进 PREROUTING 代理来源（redirect/tproxy/tun/mixed 与 DNS 劫持同样生效），
#   并把以 vm_cidrs 为目标的流量直接 RETURN（容器互访/宿主机访问容器不劫持）。
#   VM 来源同样受 IP 黑白名单（configs/ip_filter）约束；MAC 名单对容器网段无意义。
#
# 依赖：
#   common.sh   logger / is_on 与全局 CRASHDIR / TMPDIR
#   detect.sh   LAN_CIDRS / LOCAL_IPS / LAN_IFACE / RESERVED_CIDRS（可选 LAN_CIDRS6 /
#               LOCAL_IPS6），以及可选能力缓存 HAS_TPROXY / HAS_IP6_REDIRECT / FW_BACKEND
#
# 两个 mark（重要）：
#   mark      防火墙 fwmark：mangle MARK / TPROXY --tproxy-mark / ip rule 策略路由
#   out_mark  Xray 出站 sockopt.mark（config.sh 注入，默认 mark+2）
#   防回环时两个 mark 都要跳过，否则 Xray 自身出站流量会被再次劫持形成环路。
#
# 约定：
#   * 自定义链统一 LB_ 前缀；fw_start 内部先 fw_stop，严格幂等，失败回滚。
#   * 本文件为库：只 return 不 exit。
#   * 所有系统命令统一经 _run 封装：SHELLXRAY_TEST=1 时不执行真实系统命令，
#     若测试脚本定义了 _sx_test_exec 函数则由其接管（单元测试用）；
#     测试可用 LB_TEST_CMDS 声明“存在”的命令（缺省 iptables ip6tables ip modprobe sysctl uci）。
#   * 命令前用 _fw_have 探测存在性；iptables 支持 -w 时自动附加。
#   * 可选扩展（非 INTERFACES 必需，不改文档）：
#       quic_block_type=reject|drop   仅 TCP-only 模式下 QUIC 处理方式，默认 reject
#       LB_TUN_WAIT_SECS=<n>          TUN 接口等待上限秒数（默认 10，测试用）
#       LB_ECM_INIT=<path>            qca-nss-ecm init 脚本路径（默认 /etc/init.d/qca-nss-ecm，测试用）
# =============================================================================

# -----------------------------------------------------------------------------
# 命令封装 / 探测
# -----------------------------------------------------------------------------

. "$CRASHDIR/scripts/libs/dnsproxy.sh"
. "$CRASHDIR/scripts/libs/global-bypass.sh"

# _run CMD [ARGS...] —— 统一命令执行入口（测试钩子）
_run() {
    [ "$#" -gt 0 ] || return 1
    if [ "${SHELLXRAY_TEST:-0}" = "1" ]; then
        if command -v _sx_test_exec >/dev/null 2>&1; then
            _sx_test_exec "$@"
            return $?
        fi
        # 测试模式且未提供 mock：绝不在宿主机执行真实系统命令
        return 127
    fi
    "$@"
}

# _fw_have CMD —— 命令存在性探测（测试模式下由 LB_TEST_CMDS 决定）
_fw_have() {
    if [ "${SHELLXRAY_TEST:-0}" = "1" ]; then
        case " ${LB_TEST_CMDS:-iptables ip6tables ip modprobe sysctl uci} " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
        esac
    fi
    command -v "$1" >/dev/null 2>&1
}

# _fw_words STR —— 去重、去空，输出空格分隔列表（纯 shell，无 fork；列表很短）
_fw_words() {
    _w_out=""
    for _w in $1; do
        case " $_w_out " in
        *" $_w "*) ;;
        *) _w_out="$_w_out $_w" ;;
        esac
    done
    printf '%s' "${_w_out# }"
}

# _fw_filter_colon_words STR —— 只保留含冒号的词（IPv6 地址/网段），去重
_fw_filter_colon_words() {
    _w_out=""
    for _w in $1; do
        case $_w in
        *:*)
            case " $_w_out " in
            *" $_w "*) ;;
            *) _w_out="$_w_out $_w" ;;
            esac
            ;;
        esac
    done
    printf '%s' "${_w_out# }"
}

# _fw_filter_v4_words STR —— 只保留不含冒号的词（IPv4 地址/网段），去重
_fw_filter_v4_words() {
    _w_out=""
    for _w in $1; do
        case $_w in
        *:*) ;;
        *)
            case " $_w_out " in
            *" $_w "*) ;;
            *) _w_out="$_w_out $_w" ;;
            esac
            ;;
        esac
    done
    printf '%s' "${_w_out# }"
}

# _fw_port VAL DEFAULT —— 输出合法端口
_fw_port() {
    case ${1:-} in
    '' | *[!0-9]*) printf '%s' "$2" && return 0 ;;
    esac
    if [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 65535 ] 2>/dev/null; then
        printf '%s' "$1"
    else
        printf '%s' "$2"
    fi
}

# _fw_num VAL DEFAULT —— 输出合法非负整数
_fw_num() {
    case ${1:-} in
    '' | *[!0-9]*) printf '%s' "$2" && return 0 ;;
    esac
    printf '%s' "$1"
}

# _fw_read_list FILE —— 读列表文件：去注释/空白/重复，输出空格分隔（纯 shell）
_fw_read_list() {
    _rl_file=${1:-}
    [ -f "$_rl_file" ] || return 0
    _rl_out=""
    while IFS= read -r _rl_line || [ -n "$_rl_line" ]; do
        _rl_line=${_rl_line%%#*}
        for _rl_w in $_rl_line; do
            case " $_rl_out " in
            *" $_rl_w "*) ;;
            *) _rl_out="$_rl_out $_rl_w" ;;
            esac
        done
    done <"$_rl_file"
    printf '%s' "${_rl_out# }"
}

# _fw_state_get KEY FILE —— 读 key=value 状态文件（取值可含空格）
_fw_state_get() {
    [ -f "${2:-}" ] || return 0
    sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1
}

# -----------------------------------------------------------------------------
# 上下文加载（配置 -> 内部变量）
# -----------------------------------------------------------------------------
_fw_load_ctx() {
    _FW_ERR=0
    _FW_MODE=${redir_mode:-redirect}
    case $_FW_MODE in
    redirect | tproxy) ;;
    *)
        logger "防火墙：不支持的 redir_mode=${_FW_MODE}，已回退为 tproxy"
        _FW_MODE=tproxy
        ;;
    esac

    # proxy_scope
    case ${proxy_scope:-both} in
    lan)
        _FW_SCOPE=lan
        _FW_LAN_ON=1
        _FW_LOCAL_ON=0
        ;;
    local)
        _FW_SCOPE=local
        _FW_LAN_ON=0
        _FW_LOCAL_ON=1
        ;;
    *)
        _FW_SCOPE=both
        _FW_LAN_ON=1
        _FW_LOCAL_ON=1
        ;;
    esac

    # IPv6 / UDP / QUIC 开关
    _FW_IPV6=0
    is_on "${ipv6_redir:-OFF}" && _FW_IPV6=1
    _FW_UDP=0
    case $_FW_MODE in
    tproxy | mixed) is_on "${udp_proxy:-ON}" && _FW_UDP=1 ;;
    esac
    _FW_QUIC=0
    is_on "${block_quic:-OFF}" && _FW_QUIC=1
    _FW_QBLOCK=${quic_block_type:-reject}
    case $_FW_QBLOCK in
    reject | drop) ;;
    *) _FW_QBLOCK=reject ;;
    esac
    # QUIC 阻断仅对“UDP 未代理”的模式有意义；tun 忽略
    _FW_QUIC_OK=0
    if [ "$_FW_QUIC" = 1 ] && [ "$_FW_LAN_ON" = 1 ]; then
        case $_FW_MODE in
        redirect) _FW_QUIC_OK=1 ;;
        tproxy | mixed) [ "$_FW_UDP" = 1 ] || _FW_QUIC_OK=1 ;;
        esac
    fi

    # 是否真的需要 TPROXY 与策略路由
    _FW_NEED_TPROXY=0
    case $_FW_MODE in
    tproxy) _FW_NEED_TPROXY=1 ;;
    mixed) [ "$_FW_UDP" = 1 ] && _FW_NEED_TPROXY=1 ;;
    esac

    # WAN 防护
    _FW_WAN=0
    is_on "${fw_wan_block:-ON}" && _FW_WAN=1

    # 访问控制
    _FW_MAC_TYPE=${mac_filter_type:-off}
    case $_FW_MAC_TYPE in
    blacklist | 黑名单) _FW_MAC_TYPE=blacklist ;;
    whitelist | 白名单) _FW_MAC_TYPE=whitelist ;;
    *) _FW_MAC_TYPE=off ;;
    esac

    # 端口
    _FW_REDIR_PORT=$(_fw_port "${redir_port:-}" 12345)
    _FW_TPROXY_PORT=$(_fw_port "${tproxy_port:-}" 12346)
    _FW_DNS_PORT=$(_fw_port "${dns_port:-}" 1053)
    _FW_SOCKS_PORT=$(_fw_port "${socks_port:-}" 7891)
    _FW_HTTP_PORT=$(_fw_port "${http_port:-}" 7890)
    _FW_API_PORT=$(_fw_port "${api_port:-}" 10085)
    _FW_EXCL_PORTS=""
    for _p in "$_FW_REDIR_PORT" "$_FW_TPROXY_PORT" "$_FW_DNS_PORT" \
        "$_FW_SOCKS_PORT" "$_FW_HTTP_PORT" "$_FW_API_PORT"; do
        case " $_FW_EXCL_PORTS " in
        *" $_p "*) ;;
        *) _FW_EXCL_PORTS="$_FW_EXCL_PORTS $_p" ;;
        esac
    done
    _FW_EXCL_PORTS=${_FW_EXCL_PORTS# }
    # mosdns 监听 LAN/WAN IPv4；只在该引擎启用时保护它的实际端口。
    # 独立于透明代理排除端口，避免影响用户其他端口的转发。
    _FW_WAN_PORTS=$_FW_EXCL_PORTS
    if [ "${dns_engine:-mosdns}" = mosdns ] && [ "${dns_mode:-split}" != remote ]; then
        _FW_MOSDNS_PORT=$(_fw_port "${mosdns_port:-}" 9995)
        case " $_FW_WAN_PORTS " in
            *" $_FW_MOSDNS_PORT "*) ;;
            *) _FW_WAN_PORTS="$_FW_WAN_PORTS $_FW_MOSDNS_PORT" ;;
        esac
    fi

    # 透明代理端口过滤（类似 ShellCrash「过滤非常用端口 / 放行端口」）
    _FW_PF=0
    case "${port_filter:-ON}" in
    ON | on | 1 | true | yes) _FW_PF=1 ;;
    esac
    _FW_ALLOW_PORTS=""
    if [ "$_FW_PF" = 1 ]; then
        for _ap in $(printf '%s' "${allow_ports:-80,443}" | tr ',' ' '); do
            case "$_ap" in '' | *[!0-9]*) continue ;; esac
            [ "$_ap" -ge 1 ] 2>/dev/null && [ "$_ap" -le 65535 ] 2>/dev/null || continue
            case " $_FW_ALLOW_PORTS " in
            *" $_ap "*) ;;
            *) _FW_ALLOW_PORTS="$_FW_ALLOW_PORTS $_ap" ;;
            esac
        done
        _FW_ALLOW_PORTS=${_FW_ALLOW_PORTS# }
        [ -n "$_FW_ALLOW_PORTS" ] || _FW_ALLOW_PORTS="80 443"
    fi

    # fwmark / 路由表
    _FW_MARK=${mark:-0x40000000}
    case $_FW_MARK in
    0x* | 0X*)
        case ${_FW_MARK#??} in
        '' | *[!0-9a-fA-F]*) _FW_MARK=0x40000000 ;;
        esac
        ;;
    *[!0-9]*) _FW_MARK=0x40000000 ;;
    esac

    # Xray 出站 mark（与防火墙 fwmark 不同，防回环用；config.sh 保证存在）
    _FW_OUT_MARK=${out_mark:-}
    case $_FW_OUT_MARK in
    0x* | 0X*)
        case ${_FW_OUT_MARK#??} in
        '' | *[!0-9a-fA-F]*) _FW_OUT_MARK='' ;;
        esac
        ;;
    '') ;;
    *[!0-9]*) _FW_OUT_MARK='' ;;
    esac
    if [ -z "$_FW_OUT_MARK" ]; then
        _FW_OUT_MARK=$(printf '0x%x' "$((_FW_MARK + 2))")
    fi

    # 高位 mark（>0xffff）使用 mask 匹配：mwan3 等会用 0x3f00 掩码改写低位，
    # 只匹配我们自己的位可避免规则失配/环路；小 mark 保持精确匹配（兼容旧配置/测试）。
    _FW_MARK_MATCH=$_FW_MARK
    _FW_OUT_MARK_MATCH=$_FW_OUT_MARK
    case $_FW_MARK in
    0x?????* | 0X?????*) _FW_MARK_MATCH="$_FW_MARK/$_FW_MARK" ;;
    esac
    case $_FW_OUT_MARK in
    0x?????* | 0X?????*) _FW_OUT_MARK_MATCH="$_FW_OUT_MARK/$_FW_OUT_MARK" ;;
    esac
    _FW_MARK_RULE=$_FW_MARK_MATCH

    _FW_TABLE=$(_fw_num "${route_table:-}" 233)
    case $_FW_TABLE in
    0?*) _FW_TABLE=${_FW_TABLE#"${_FW_TABLE%%[!0]*}"} ;;
    esac
    [ -n "$_FW_TABLE" ] || _FW_TABLE=0
    _FW_TABLE=$((_FW_TABLE))
    _FW_TABLE6=$((_FW_TABLE + 1))

    # TUN 参数
    _FW_TUN=${tun_name:-xray0}
    case $_FW_TUN in
    '' | *[!A-Za-z0-9._-]*) _FW_TUN=xray0 ;;
    esac
    _FW_TUN_WAIT=$(_fw_num "${LB_TUN_WAIT_SECS:-10}" 10)
    _FW_TUN_GW=${tun_gateway:-10.0.0.1/16}
    _FW_TUN_GW6=${tun_gateway6:-fc00::1/64}

    # 局域网/本机/保留网段（detect.sh 提供；缺失时兜底）
    _FW_LAN=$(_fw_words "${LAN_CIDRS:-}")
    _FW_LAN=${_FW_LAN% }
    if [ -z "$_FW_LAN" ]; then
        _FW_LAN="192.168.0.0/16 10.0.0.0/12 172.16.0.0/12"
        logger "防火墙：未探测到局域网网段（LAN_CIDRS 为空），使用默认私有网段"
    fi
    _FW_LOCAL=$(_fw_words "${LOCAL_IPS:-}")
    _FW_LOCAL=${_FW_LOCAL% }
    _FW_RESERVED=$(_fw_words "${RESERVED_CIDRS:-0.0.0.0/8 10.0.0.0/8 127.0.0.0/8 100.64.0.0/10 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4}")
    _FW_RESERVED=${_FW_RESERVED% }

    # 容器/VM 流量代理（vm_redir / vm_cidrs，默认 ON + 常见 docker 网段）
    _FW_VM_ON=0
    _FW_VM4=""
    is_on "${vm_redir:-ON}" && _FW_VM_ON=1
    if [ "$_FW_VM_ON" = 1 ]; then
        _FW_VM4=$(_fw_filter_v4_words "${vm_cidrs:-172.17.0.0/16 172.18.0.0/16 172.19.0.0/16 172.20.0.0/16}")
        _FW_VM4=${_FW_VM4% }
        [ -z "$_FW_VM4" ] && _FW_VM_ON=0
    fi
    # v4 代理来源 = LAN_CIDRS + vm_cidrs；v4 目标排除 = 保留段 + LAN + 本机 + vm_cidrs
    _FW_SRC4=$(_fw_words "$_FW_LAN $_FW_VM4")
    _FW_SRC4=${_FW_SRC4% }
    _FW_DEST=$(_fw_words "$_FW_RESERVED $_FW_LAN $_FW_LOCAL $_FW_VM4")
    _FW_DEST=${_FW_DEST% }
    _FW_IFACE=${LAN_IFACE:-}

    # IPv6 列表（可选扩展变量；无 v6 网段时 PREROUTING 用 LAN_IFACE 兜底）
    _FW_LAN6=$(_fw_words "${LAN_CIDRS6:-}")
    [ -z "$_FW_LAN6" ] && _FW_LAN6=$(_fw_filter_colon_words "${LAN_CIDRS:-}")
    _FW_LAN6=${_FW_LAN6% }
    _FW_LOCAL6=$(_fw_words "${LOCAL_IPS6:-}")
    [ -z "$_FW_LOCAL6" ] && _FW_LOCAL6=$(_fw_filter_colon_words "${LOCAL_IPS:-}")
    _FW_LOCAL6=${_FW_LOCAL6% }
    _FW_RESERVED6=$(_fw_words "${RESERVED_CIDRS6:-::/128 ::1/128 ::ffff:0:0/96 64:ff9b::/96 100::/64 2001::/32 2001:20::/28 2001:db8::/32 2002::/16 fc00::/7 fe80::/10 ff00::/8}")
    _FW_RESERVED6=${_FW_RESERVED6% }
    _FW_DEST6=$(_fw_words "$_FW_RESERVED6 $_FW_LAN6 $_FW_LOCAL6")
    _FW_DEST6=${_FW_DEST6% }

    # 访问控制列表（MAC / IP）
    _FW_MAC_LIST=""
    _FW_IP_LIST=""
    if [ -n "${CRASHDIR:-}" ]; then
        _FW_MAC_LIST=$(_fw_read_list "$CRASHDIR/configs/mac")
        _FW_IP_LIST=$(_fw_read_list "$CRASHDIR/configs/ip_filter")
    fi
    _FW_WLIST=0
    if [ "$_FW_MAC_TYPE" = whitelist ]; then
        if [ -n "$_FW_MAC_LIST$_FW_IP_LIST" ]; then
            _FW_WLIST=1
        else
            logger "防火墙：访问控制为白名单但列表为空，按全部代理处理"
            _FW_MAC_TYPE=off
        fi
    fi
    return 0
}

# _fw_ip_list_fam FAM —— 输出属于该地址族的 ip_filter 条目
_fw_ip_list_fam() {
    for _fip in $_FW_IP_LIST; do
        case $_fip in
        *:*)
            [ "$1" = 6 ] && printf '%s ' "$_fip"
            ;;
        *)
            [ "$1" = 4 ] && printf '%s ' "$_fip"
            ;;
        esac
    done
}

# _fw_src_list_for_fam FAM —— 输出该地址族 PREROUTING 代理来源网段
#   IPv4：LAN_CIDRS + vm_cidrs（vm_redir=ON 时）；IPv6：LAN 网段（无则用 LAN_IFACE 兜底）
_fw_src_list_for_fam() {
    if [ "$1" = 6 ]; then
        printf '%s' "$_FW_LAN6"
    else
        printf '%s' "$_FW_SRC4"
    fi
}

# -----------------------------------------------------------------------------
# iptables 基础封装
# -----------------------------------------------------------------------------

# _fw_detect_w —— 探测 iptables/ip6tables 是否支持 -w，设置 _FW_W4/_FW_W6（进程内缓存一次）
_fw_detect_w() {
    [ "${_FW_W_DETECTED:-0}" = 1 ] && return 0
    _FW_W4=''
    _FW_W6=''
    if _fw_have iptables && _run iptables -h 2>&1 | grep -q -- '--wait'; then
        _FW_W4=-w
    fi
    if _fw_have ip6tables && _run ip6tables -h 2>&1 | grep -q -- '--wait'; then
        _FW_W6=-w
    fi
    _FW_W_DETECTED=1
}

# _ipt_do FAM TABLE CHAIN ACTION [ARGS...] —— 执行 iptables/ip6tables
_ipt_do() {
    _if_fam=$1
    _if_tbl=$2
    _if_chn=$3
    _if_act=$4
    shift 4
    if [ "$_if_fam" = 6 ]; then
        _run ip6tables $_FW_W6 -t "$_if_tbl" "$_if_act" "$_if_chn" "$@"
    else
        _run iptables $_FW_W4 -t "$_if_tbl" "$_if_act" "$_if_chn" "$@"
    fi
}

# _fw_add FAM TABLE CHAIN [ARGS...] —— 追加规则（失败置 _FW_ERR）
_fw_add() {
    _ia_fam=$1
    _ia_tbl=$2
    _ia_chn=$3
    shift 3
    _ipt_do "$_ia_fam" "$_ia_tbl" "$_ia_chn" -A "$@" || _FW_ERR=1
}

# _fw_ins FAM TABLE CHAIN [ARGS...] —— 头插规则（失败置 _FW_ERR）
_fw_ins() {
    _ii_fam=$1
    _ii_tbl=$2
    _ii_chn=$3
    shift 3
    _ipt_do "$_ii_fam" "$_ii_tbl" "$_ii_chn" -I "$@" || _FW_ERR=1
}

# _fw_chain_new FAM TABLE CHAIN —— 新建（已存在则清空），保证幂等
_fw_chain_new() {
    _ipt_do "$1" "$2" "$3" -N 2>/dev/null
    _ipt_do "$1" "$2" "$3" -F 2>/dev/null
}

# _fw_target KIND PORT —— 生成 target 片段
_fw_target() {
    case $1 in
    redirect) printf '%s' "REDIRECT --to-ports $2" ;;
    tproxy) printf '%s' "TPROXY --on-port $2 --tproxy-mark $_FW_MARK" ;;
    mark) printf '%s' "MARK --set-mark $_FW_MARK" ;;
    esac
}

# _fw_builtins TABLE —— 输出内建链列表
_fw_builtins() {
    case $1 in
    nat) echo "PREROUTING INPUT OUTPUT POSTROUTING" ;;
    mangle) echo "PREROUTING INPUT FORWARD OUTPUT POSTROUTING" ;;
    filter) echo "INPUT FORWARD OUTPUT" ;;
    raw) echo "PREROUTING OUTPUT" ;;
    *) echo "" ;;
    esac
}

# _fw_chains_of_table TABLE —— 已知 LB_ 链兜底清单
_fw_chains_of_table() {
    case $1 in
    nat) echo "LB_DNS_PRE LB_DNS_OUT LB_TP_PRE LB_TP_OUT" ;;
    mangle) echo "LB_TPROXY_PRE LB_TPROXY_OUT LB_TUN_PRE LB_TUN_OUT LB_TUN_MSS LB_DP_OUT LB_DP_IN LB_DP_LOCK" ;;
    filter) echo "LB_QUIC LB_WAN LB_DEVICE LB_TUN_FWD" ;;
    *) echo "" ;;
    esac
}

# -----------------------------------------------------------------------------
# 规则片段构造
# -----------------------------------------------------------------------------

# _fw_returns_reply_local FAM TABLE CHAIN —— 不劫持端口映射/回包/访问本机地址的流量
#   1) conntrack reply：LAN/Docker 服务器对“外网端口映射”的回包不能被当作出站流量代理；
#   2) addrtype LOCAL：访问路由器 WAN/公网 IP（含 NAT 回环）不劫持，交给系统 DNAT。
#   xt_conntrack / xt_addrtype 在 OpenWrt/小米固件均可用（已实测 nat/mangle/filter 三张表）
_fw_returns_reply_local() {
    _rl2_fam=$1
    _rl2_tbl=$2
    _rl2_chn=$3
    _fw_add "$_rl2_fam" "$_rl2_tbl" "$_rl2_chn" -m conntrack --ctdir REPLY -j RETURN
    _fw_add "$_rl2_fam" "$_rl2_tbl" "$_rl2_chn" -m addrtype --dst-type LOCAL -j RETURN
}

# _fw_returns_dnat_reply FAM TABLE CHAIN —— 端口映射（DNAT）流量不参与 QUIC 阻断等
_fw_returns_dnat_reply() {
    _rd2_fam=$1
    _rd2_tbl=$2
    _rd2_chn=$3
    _fw_add "$_rd2_fam" "$_rd2_tbl" "$_rd2_chn" -m conntrack --ctstate DNAT -j RETURN
    _fw_add "$_rd2_fam" "$_rd2_tbl" "$_rd2_chn" -m conntrack --ctdir REPLY -j RETURN
}

# _fw_returns_common FAM TABLE CHAIN PROTOS —— 防回环/端口排除/53 排除
_fw_returns_common() {
    _rc_fam=$1
    _rc_tbl=$2
    _rc_chn=$3
    _rc_protos=$4
    _fw_returns_reply_local "$_rc_fam" "$_rc_tbl" "$_rc_chn"
    _fw_add "$_rc_fam" "$_rc_tbl" "$_rc_chn" -m mark --mark "$_FW_MARK_MATCH" -j RETURN
    _fw_add "$_rc_fam" "$_rc_tbl" "$_rc_chn" -m mark --mark "$_FW_OUT_MARK_MATCH" -j RETURN
    for _rc_p in $_rc_protos; do
        for _rc_port in $_FW_EXCL_PORTS; do
            _fw_add "$_rc_fam" "$_rc_tbl" "$_rc_chn" -p "$_rc_p" --dport "$_rc_port" -j RETURN
        done
        # DNS 交给 nat 劫持，标记/代理链必须跳过
        _fw_add "$_rc_fam" "$_rc_tbl" "$_rc_chn" -p "$_rc_p" --dport 53 -j RETURN
    done
}

# _fw_returns_dest FAM TABLE CHAIN —— 跳过目标为局域网/本机/保留地址的流量
_fw_bypass_returns() {
    lb_bypass_enabled || return 0
    _fw_add "$1" "$2" "$3" -m set --match-set "LB_BY$1" dst -j RETURN
    if lb_bypass_domains; then
        _fw_add "$1" "$2" "$3" -m set --match-set "LB_BD$1" dst -j RETURN
    fi
}

_fw_returns_dest() {
    _rd_fam=$1
    _rd_tbl=$2
    _rd_chn=$3
    if [ "$_rd_fam" = 6 ]; then
        _rd_list=$_FW_DEST6
    else
        _rd_list=$_FW_DEST
    fi
    case "$_rd_chn" in *_PRE) _fw_device_direct "$_rd_fam" "$_rd_tbl" "$_rd_chn";;esac
    _fw_bypass_returns "$_rd_fam" "$_rd_tbl" "$_rd_chn"
    if is_on "${cn_direct:-ON}";then
        if [ "$_rd_fam" = 6 ];then _rd_cn=LB_CN6;else _rd_cn=LB_CN4;fi
        _fw_add "$_rd_fam" "$_rd_tbl" "$_rd_chn" -m set --match-set "$_rd_cn" dst -j RETURN
    fi
    for _rd_d in $_rd_list; do
        _fw_add "$_rd_fam" "$_rd_tbl" "$_rd_chn" -d "$_rd_d" -j RETURN
    done
}

# _fw_access_returns FAM TABLE CHAIN —— 黑名单：命中 MAC/IP 直接 RETURN（仅 PREROUTING 链）
_fw_access_returns() {
    [ "$_FW_MAC_TYPE" = blacklist ] || return 0
    _ar_fam=$1
    _ar_tbl=$2
    _ar_chn=$3
    for _ar_m in $_FW_MAC_LIST; do
        _fw_add "$_ar_fam" "$_ar_tbl" "$_ar_chn" -m mac --mac-source "$_ar_m" -j RETURN
    done
    for _ar_ip in $(_fw_ip_list_fam "$_ar_fam"); do
        _fw_add "$_ar_fam" "$_ar_tbl" "$_ar_chn" -s "$_ar_ip" -j RETURN
    done
}

# _fw_add_port_rule FAM TABLE CHAIN PROTO TARGET [match-args...]
#   端口过滤开启时只对 allow_ports 中的目标端口生成规则，其它端口不命中→直连；
#   关闭时生成原来的全端口规则（保持旧行为/测试兼容）。
_fw_add_port_rule() {
    _apr_fam=$1
    _apr_tbl=$2
    _apr_chn=$3
    _apr_p=$4
    _apr_tgt=$5
    shift 5
    if [ -n "$_FW_ALLOW_PORTS" ]; then
        for _apr_dp in $_FW_ALLOW_PORTS; do
            _fw_add "$_apr_fam" "$_apr_tbl" "$_apr_chn" -p "$_apr_p" --dport "$_apr_dp" "$@" -j $_apr_tgt
        done
    else
        _fw_add "$_apr_fam" "$_apr_tbl" "$_apr_chn" -p "$_apr_p" "$@" -j $_apr_tgt
    fi
}

# _fw_src_rule_add FAM TABLE CHAIN PROTOS TARGET —— 按 proxy_scope=lan 为来源打目标规则
#   白名单模式：只有列表内 MAC/IP 命中目标（VM 来源同理，MAC 对其无意义）；
#   否则按来源列表（IPv4 = LAN_CIDRS + vm_cidrs；IPv6 无网段时用 LAN_IFACE 兜底）
_fw_src_rule_add() {
    _sr_fam=$1
    _sr_tbl=$2
    _sr_chn=$3
    _sr_protos=$4
    _sr_tgt=$5

    if [ "$_FW_WLIST" = 1 ]; then
        for _sr_p in $_sr_protos; do
            for _sr_m in $_FW_MAC_LIST; do
                _fw_add_port_rule "$_sr_fam" "$_sr_tbl" "$_sr_chn" "$_sr_p" "$_sr_tgt" -m mac --mac-source "$_sr_m"
            done
        done
        # IP 白名单条目不限协议（端口过滤开启时按 tcp/udp + allow_ports 展开）
        if [ -n "$_FW_ALLOW_PORTS" ]; then
            for _sr_p in tcp udp; do
                for _sr_ip in $(_fw_ip_list_fam "$_sr_fam"); do
                    _fw_add_port_rule "$_sr_fam" "$_sr_tbl" "$_sr_chn" "$_sr_p" "$_sr_tgt" -s "$_sr_ip"
                done
            done
        else
            for _sr_ip in $(_fw_ip_list_fam "$_sr_fam"); do
                _fw_add "$_sr_fam" "$_sr_tbl" "$_sr_chn" -s "$_sr_ip" -j $_sr_tgt
            done
        fi
        return 0
    fi

    if [ "$_sr_fam" = 6 ] && [ -z "$_FW_LAN6" ]; then
        for _sr_if in $_FW_IFACE; do
            for _sr_p in $_sr_protos; do
                _fw_add_port_rule "$_sr_fam" "$_sr_tbl" "$_sr_chn" "$_sr_p" "$_sr_tgt" -i "$_sr_if"
            done
        done
        return 0
    fi
    for _sr_p in $_sr_protos; do
        for _sr_c in $(_fw_src_list_for_fam "$_sr_fam"); do
            _fw_add_port_rule "$_sr_fam" "$_sr_tbl" "$_sr_chn" "$_sr_p" "$_sr_tgt" -s "$_sr_c"
        done
    done
}

# _fw_dns_src_rules FAM TABLE CHAIN TARGET —— DNS 劫持的来源匹配（PREROUTING）
_fw_dns_src_rules() {
    _ds_fam=$1
    _ds_tbl=$2
    _ds_chn=$3
    _ds_tgt=$4
    if [ "$_FW_WLIST" = 1 ]; then
        for _ds_p in tcp udp; do
            for _ds_m in $_FW_MAC_LIST; do
                _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p "$_ds_p" --dport 53 -m mac --mac-source "$_ds_m" -j $_ds_tgt
            done
        done
        for _ds_ip in $(_fw_ip_list_fam "$_ds_fam"); do
            _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p tcp --dport 53 -s "$_ds_ip" -j $_ds_tgt
            _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p udp --dport 53 -s "$_ds_ip" -j $_ds_tgt
        done
        return 0
    fi
    if [ "$_ds_fam" = 6 ] && [ -z "$_FW_LAN6" ]; then
        for _ds_if in $_FW_IFACE; do
            _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p tcp --dport 53 -i "$_ds_if" -j $_ds_tgt
            _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p udp --dport 53 -i "$_ds_if" -j $_ds_tgt
        done
        return 0
    fi
    for _ds_c in $(_fw_src_list_for_fam "$_ds_fam"); do
        _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p tcp --dport 53 -s "$_ds_c" -j $_ds_tgt
        _fw_add "$_ds_fam" "$_ds_tbl" "$_ds_chn" -p udp --dport 53 -s "$_ds_c" -j $_ds_tgt
    done
}

# -----------------------------------------------------------------------------
# 各模式规则应用（按地址族）
# -----------------------------------------------------------------------------

# _fw_nat_redirect FAM —— REDIRECT 模式 / mixed 的 TCP 部分（nat 表）
_fw_nat_redirect() {
    _nr_fam=$1
    _nr_tgt=$(_fw_target redirect "$_FW_REDIR_PORT")
    if [ "$_FW_LAN_ON" = 1 ]; then
        _fw_chain_new "$_nr_fam" nat LB_TP_PRE
        _fw_returns_common "$_nr_fam" nat LB_TP_PRE tcp
        _fw_returns_dest "$_nr_fam" nat LB_TP_PRE
        _fw_access_returns "$_nr_fam" nat LB_TP_PRE
        _fw_src_rule_add "$_nr_fam" nat LB_TP_PRE tcp "$_nr_tgt"
        _fw_ins "$_nr_fam" nat PREROUTING -p tcp -j LB_TP_PRE
    fi
    if [ "$_FW_LOCAL_ON" = 1 ]; then
        _fw_chain_new "$_nr_fam" nat LB_TP_OUT
        _fw_returns_common "$_nr_fam" nat LB_TP_OUT tcp
        _fw_returns_dest "$_nr_fam" nat LB_TP_OUT
        _fw_add_port_rule "$_nr_fam" nat LB_TP_OUT tcp "$_nr_tgt"
        _fw_ins "$_nr_fam" nat OUTPUT -p tcp -j LB_TP_OUT
    fi
}

# _fw_mangle_tproxy FAM —— TPROXY 模式 / mixed 的 UDP 部分（mangle 表）
_fw_mangle_tproxy() {
    _mt_fam=$1
    _mt_protos=""
    [ "$_FW_MODE" = tproxy ] && _mt_protos="tcp"
    [ "$_FW_UDP" = 1 ] && _mt_protos="$_mt_protos udp"
    [ -n "$_mt_protos" ] || return 0
    _mt_tgt=$(_fw_target tproxy "$_FW_TPROXY_PORT")

    if [ "$_FW_LAN_ON" = 1 ]; then
        _fw_chain_new "$_mt_fam" mangle LB_TPROXY_PRE
        _fw_returns_common "$_mt_fam" mangle LB_TPROXY_PRE "$_mt_protos"
        _fw_returns_dest "$_mt_fam" mangle LB_TPROXY_PRE
        _fw_access_returns "$_mt_fam" mangle LB_TPROXY_PRE
        _fw_src_rule_add "$_mt_fam" mangle LB_TPROXY_PRE "$_mt_protos" "$_mt_tgt"
        for _mt_p in $_mt_protos; do
            _fw_ins "$_mt_fam" mangle PREROUTING -p "$_mt_p" -j LB_TPROXY_PRE
        done
    fi

    if [ "$_FW_LOCAL_ON" = 1 ]; then
        _fw_chain_new "$_mt_fam" mangle LB_TPROXY_OUT
        _fw_returns_common "$_mt_fam" mangle LB_TPROXY_OUT "$_mt_protos"
        _fw_returns_dest "$_mt_fam" mangle LB_TPROXY_OUT
        for _mt_p in $_mt_protos; do
            _fw_add_port_rule "$_mt_fam" mangle LB_TPROXY_OUT "$_mt_p" "MARK --set-mark $_FW_MARK"
            _fw_ins "$_mt_fam" mangle OUTPUT -p "$_mt_p" -j LB_TPROXY_OUT
        done
        # 本机流量被 mark 后经策略路由回到 lo，在 PREROUTING 再投递到 TPROXY
        for _mt_p in $_mt_protos; do
            _fw_ins "$_mt_fam" mangle PREROUTING -p "$_mt_p" -m mark --mark "$_FW_MARK_MATCH" -j $_mt_tgt
        done
    fi
}

# _fw_mangle_tun FAM —— TUN 模式：打 fwmark，交给策略路由进 TUN 接口
_fw_mangle_tun() {
    _tu_fam=$1
    _tu_protos="tcp udp"
    _tu_tgt=$(_fw_target mark)

    if [ "$_FW_LAN_ON" = 1 ]; then
        _fw_chain_new "$_tu_fam" mangle LB_TUN_PRE
        # 来自 TUN 的流量不得再次标记（防回环）
        _fw_add "$_tu_fam" mangle LB_TUN_PRE -i "$_FW_TUN" -j RETURN
        _fw_returns_common "$_tu_fam" mangle LB_TUN_PRE "$_tu_protos"
        _fw_returns_dest "$_tu_fam" mangle LB_TUN_PRE
        _fw_access_returns "$_tu_fam" mangle LB_TUN_PRE
        _fw_src_rule_add "$_tu_fam" mangle LB_TUN_PRE "$_tu_protos" "$_tu_tgt"
        for _tu_p in $_tu_protos; do
            _fw_ins "$_tu_fam" mangle PREROUTING -p "$_tu_p" -j LB_TUN_PRE
        done

        # The OpenWrt LAN zone does not normally allow forwarding to a TUN device.
        _fw_chain_new "$_tu_fam" filter LB_TUN_FWD
        for _tu_p in $_tu_protos; do
            _fw_add "$_tu_fam" filter LB_TUN_FWD -o "$_FW_TUN" -p "$_tu_p" -m mark --mark "$_FW_MARK_MATCH" -j ACCEPT
        done
        if [ "$_tu_fam" = 6 ] && [ -z "$_FW_LAN6" ]; then
            for _tu_if in $_FW_IFACE; do
                _fw_add "$_tu_fam" filter LB_TUN_FWD -i "$_FW_TUN" -o "$_tu_if" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
            done
        else
            for _tu_c in $(_fw_src_list_for_fam "$_tu_fam"); do
                _fw_add "$_tu_fam" filter LB_TUN_FWD -i "$_FW_TUN" -d "$_tu_c" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
            done
        fi
        _fw_ins "$_tu_fam" filter FORWARD -j LB_TUN_FWD

        # Linux accepts PMTU clamping only after the routing decision.
        if [ "$_tu_fam" = 6 ];then _tu_cmd=ip6tables;else _tu_cmd=iptables;fi
        if _fw_have "$_tu_cmd" && _run "$_tu_cmd" -t mangle -j TCPMSS -h 2>&1 | grep -q -- '--clamp-mss-to-pmtu';then
            _fw_chain_new "$_tu_fam" mangle LB_TUN_MSS
            _fw_add "$_tu_fam" mangle LB_TUN_MSS -j TCPMSS --clamp-mss-to-pmtu -p tcp --tcp-flags SYN,RST SYN
            _fw_ins "$_tu_fam" mangle FORWARD -o "$_FW_TUN" -p tcp --tcp-flags SYN,RST SYN -j LB_TUN_MSS
        fi
    fi

    if [ "$_FW_LOCAL_ON" = 1 ]; then
        _fw_chain_new "$_tu_fam" mangle LB_TUN_OUT
        _fw_add "$_tu_fam" mangle LB_TUN_OUT -o "$_FW_TUN" -j RETURN
        _fw_returns_common "$_tu_fam" mangle LB_TUN_OUT "$_tu_protos"
        _fw_returns_dest "$_tu_fam" mangle LB_TUN_OUT
        if [ -n "$_FW_ALLOW_PORTS" ]; then
            for _tu_p in tcp udp; do
                _fw_add_port_rule "$_tu_fam" mangle LB_TUN_OUT "$_tu_p" "MARK --set-mark $_FW_MARK"
            done
        else
            _fw_add "$_tu_fam" mangle LB_TUN_OUT -j $_tu_tgt
        fi
        for _tu_p in $_tu_protos; do
            _fw_ins "$_tu_fam" mangle OUTPUT -p "$_tu_p" -j LB_TUN_OUT
        done
    fi
}

# _fw_dns_hijack FAM —— nat DNS 劫持（tun/redirect/tproxy/mixed 都有）
_fw_dns_hijack() {
    _dh_fam=$1
    _dh_tgt=$(_fw_target redirect "$_FW_DNS_PORT")
    if lb_bypass_domains; then _dh_tgt=$(_fw_target redirect 53); fi

    _fw_chain_new "$_dh_fam" nat LB_DNS_PRE
    _fw_returns_reply_local "$_dh_fam" nat LB_DNS_PRE
    _fw_add "$_dh_fam" nat LB_DNS_PRE -m mark --mark "$_FW_MARK_MATCH" -j RETURN
    _fw_add "$_dh_fam" nat LB_DNS_PRE -m mark --mark "$_FW_OUT_MARK_MATCH" -j RETURN
    _fw_access_returns "$_dh_fam" nat LB_DNS_PRE
    _fw_dns_src_rules "$_dh_fam" nat LB_DNS_PRE "$_dh_tgt"

    _fw_chain_new "$_dh_fam" nat LB_DNS_OUT
    _fw_returns_reply_local "$_dh_fam" nat LB_DNS_OUT
    _fw_add "$_dh_fam" nat LB_DNS_OUT -m mark --mark "$_FW_MARK_MATCH" -j RETURN
    _fw_add "$_dh_fam" nat LB_DNS_OUT -m mark --mark "$_FW_OUT_MARK_MATCH" -j RETURN
    if [ "$_dh_fam" = 6 ]; then
        _fw_add "$_dh_fam" nat LB_DNS_OUT -d ::1/128 -j RETURN
    else
        _fw_add "$_dh_fam" nat LB_DNS_OUT -d 127.0.0.0/8 -j RETURN
    fi
    _fw_add "$_dh_fam" nat LB_DNS_OUT -p udp --dport 53 -j $_dh_tgt
    _fw_add "$_dh_fam" nat LB_DNS_OUT -p tcp --dport 53 -j $_dh_tgt

    # DNS 跳转最后插入，位于通用 TCP 重定向之前（先 DNS 后通用劫持）
    _fw_ins "$_dh_fam" nat PREROUTING -p tcp --dport 53 -j LB_DNS_PRE
    _fw_ins "$_dh_fam" nat PREROUTING -p udp --dport 53 -j LB_DNS_PRE
    _fw_ins "$_dh_fam" nat OUTPUT -p udp --dport 53 -j LB_DNS_OUT
    _fw_ins "$_dh_fam" nat OUTPUT -p tcp --dport 53 -j LB_DNS_OUT
}

# _fw_quic_block FAM —— TCP-only 模式下阻断转发 QUIC（filter 表）
_fw_quic_block() {
    [ "$_FW_QUIC_OK" = 1 ] || return 0
    # 端口过滤开启且 443 不在放行列表时，不代理 443，也就不应阻断 QUIC
    if [ "$_FW_PF" = 1 ]; then
        case " $_FW_ALLOW_PORTS " in
        *" 443 "*) ;;
        *) return 0 ;;
        esac
    fi
    _qb_fam=$1
    _fw_chain_new "$_qb_fam" filter LB_QUIC
    # 端口映射（DNAT）与回包不参与 QUIC 阻断，避免影响用户端口转发/UDP 服务
    _fw_returns_dnat_reply "$_qb_fam" filter LB_QUIC
    _fw_bypass_returns "$_qb_fam" filter LB_QUIC
    if [ "$_FW_QBLOCK" = drop ]; then
        _fw_add "$_qb_fam" filter LB_QUIC -p udp --dport 443 -j DROP
    else
        _fw_add "$_qb_fam" filter LB_QUIC -p udp --dport 443 -j REJECT
    fi
    _fw_ins "$_qb_fam" filter FORWARD -p udp --dport 443 -j LB_QUIC
}

# _fw_wan_block FAM —— WAN 侧拒绝访问代理相关端口（filter 表 INPUT）
_fw_wan_block() {
    [ "$_FW_WAN" = 1 ] || return 0
    _wb_fam=$1
    _wb_lan=$(_fw_src_list_for_fam "$_wb_fam")
    _wb_iface=""
    if [ "$_wb_fam" = 6 ]; then
        # IPv6 无网段时退化为按 LAN 接口放行
        if [ -z "$_wb_lan" ]; then
            _wb_iface=$_FW_IFACE
            if [ -z "$_wb_iface" ]; then
                logger "防火墙：缺少 IPv6 局域网信息，跳过 IPv6 WAN 防护"
                return 0
            fi
        fi
    fi
    _fw_chain_new "$_wb_fam" filter LB_WAN
    _fw_add "$_wb_fam" filter LB_WAN -i lo -j RETURN
    for _wb_if in $_wb_iface; do
        _fw_add "$_wb_fam" filter LB_WAN -i "$_wb_if" -j RETURN
    done
    for _wb_s in $_wb_lan; do
        _fw_add "$_wb_fam" filter LB_WAN -s "$_wb_s" -j RETURN
    done
    if [ "$_wb_fam" = 4 ]; then
        for _wb_l in $_FW_LOCAL; do
            _fw_add "$_wb_fam" filter LB_WAN -s "$_wb_l" -j RETURN
        done
    else
        for _wb_l in $_FW_LOCAL6; do
            _fw_add "$_wb_fam" filter LB_WAN -s "$_wb_l" -j RETURN
        done
    fi
    for _wb_port in $_FW_WAN_PORTS; do
        _fw_add "$_wb_fam" filter LB_WAN -p tcp --dport "$_wb_port" -j REJECT
        _fw_add "$_wb_fam" filter LB_WAN -p udp --dport "$_wb_port" -j REJECT
    done
    # 追加到 INPUT 末尾（不抢占用户/系统防火墙规则；LB_WAN 只拒绝代理端口）
    _fw_add "$_wb_fam" filter INPUT -p tcp -j LB_WAN
    _fw_add "$_wb_fam" filter INPUT -p udp -j LB_WAN
}

# DNS proxy sockets use a dedicated policy route independent of the LAN
# interception mode, port filters, and relay DNS transport (TCP or UDP).
_fw_dnsproxy_family() {
    local family addr protocol
    family=$1
    if [ "$family" = 6 ]; then addr=::1; else addr=127.0.0.1; fi
    _run ip -"$family" rule add fwmark 0x08000000/0x08000000 table 245 &&
        _run ip -"$family" route add local default dev lo table 245 || return 1

    _fw_chain_new "$family" mangle LB_DP_OUT
    _fw_add "$family" mangle LB_DP_OUT -m owner --uid-owner 61256 -j MARK --or-mark "$_FW_OUT_MARK"
    _fw_add "$family" mangle LB_DP_OUT -m owner --uid-owner 61257 -j MARK --or-mark "$_FW_OUT_MARK"
    _fw_add "$family" mangle LB_DP_OUT -m owner --uid-owner 61257 '!' -o lo -j MARK --or-mark 0x08000000
    _fw_ins "$family" mangle OUTPUT -j LB_DP_OUT

    _fw_chain_new "$family" mangle LB_DP_IN
    for protocol in tcp udp; do
        _fw_add "$family" mangle LB_DP_IN -p "$protocol" -j TPROXY --on-ip "$addr" --on-port 15155
    done
    _fw_ins "$family" mangle PREROUTING -i lo -m mark --mark 0x08000000/0x08000000 -j LB_DP_IN

    # POSTROUTING sees the actual egress after mangle OUTPUT reroutes the packet.
    _fw_chain_new "$family" mangle LB_DP_LOCK
    _fw_add "$family" mangle LB_DP_LOCK -m owner --uid-owner 61257 '!' -o lo -j DROP
    _fw_ins "$family" mangle POSTROUTING -j LB_DP_LOCK
    for protocol in tcp udp; do
        _fw_ins "$family" filter INPUT '!' -i lo -p "$protocol" --dport 15155 -m comment --comment LB_DNSPROXY -j DROP
    done
    [ "$_FW_ERR" = 0 ]
}

_fw_dnsproxy_policy_del() {
    local family
    for family in 4 6; do
        if _run ip -"$family" rule del fwmark 0x08000000/0x08000000 table 245 2>/dev/null; then
            _run ip -"$family" route del local default dev lo table 245 2>/dev/null
        fi
    done
    return 0
}

# _fw_apply_family FAM —— 应用一个地址族的全部规则
_fw_apply_family() {
    _af_fam=$1
    _FW_ERR=0
    case $_FW_MODE in
    tun) _fw_mangle_tun "$_af_fam" ;;
    redirect) _fw_nat_redirect "$_af_fam" ;;
    tproxy) _fw_mangle_tproxy "$_af_fam" ;;
    mixed)
        _fw_nat_redirect "$_af_fam"
        _fw_mangle_tproxy "$_af_fam"
        ;;
    esac
    _fw_dns_hijack "$_af_fam"
    _fw_device_block "$_af_fam"
    _fw_quic_block "$_af_fam"
    _fw_wan_block "$_af_fam"
    [ "$_FW_ERR" = 0 ]
}

# -----------------------------------------------------------------------------
# 能力探测 / 策略路由 / TUN 等待
# -----------------------------------------------------------------------------

# _fw_v6_probe —— 当前模式所需 IPv6 target 是否可用
_fw_v6_probe() {
    _p6_redir=0
    _p6_tproxy=0
    _p6_mark=0
    _run ip6tables -j REDIRECT -h 2>&1 | grep -q -- '--to-ports' && _p6_redir=1
    case $_FW_MODE in
    tproxy | mixed)
        _run ip6tables -j TPROXY -h 2>&1 | grep -q -- '--on-port' && _p6_tproxy=1
        ;;
    tun) _run ip6tables -j MARK -h 2>&1 | grep -q -- '--set-mark' && _p6_mark=1 ;;
    esac
    [ "$_p6_redir" = 1 ] || return 1
    case $_FW_MODE in
    redirect) return 0 ;;
    tun) [ "$_p6_mark" = 1 ] && return 0 || return 1 ;;
    tproxy) [ "$_p6_tproxy" = 1 ] && return 0 || return 1 ;;
    mixed)
        if [ "$_FW_UDP" = 1 ] && [ "$_p6_tproxy" != 1 ]; then
            return 1
        fi
        return 0
        ;;
    esac
    return 1
}

# _fw_policy_add —— 策略路由（tun: default dev TUN；tproxy/mixed: local default dev lo）
_fw_policy_add() {
    _fw_have ip || return 1
    case $_FW_MODE in
    tun)
        _run ip rule add fwmark "$_FW_MARK_RULE" table "$_FW_TABLE" 2>/dev/null || return 1
        _run ip route add default dev "$_FW_TUN" table "$_FW_TABLE" 2>/dev/null || return 1
        if [ "$_FW_V6" = 1 ]; then
            _run ip -6 rule add fwmark "$_FW_MARK_RULE" table "$_FW_TABLE6" 2>/dev/null || return 1
            _run ip -6 route add default dev "$_FW_TUN" table "$_FW_TABLE6" 2>/dev/null || return 1
        fi
        ;;
    tproxy | mixed)
        [ "$_FW_NEED_TPROXY" = 1 ] || return 0
        _run ip rule add fwmark "$_FW_MARK_RULE" table "$_FW_TABLE" 2>/dev/null
        _run ip route add local default dev lo table "$_FW_TABLE" 2>/dev/null
        if [ "$_FW_V6" = 1 ]; then
            _run ip -6 rule add fwmark "$_FW_MARK_RULE" table "$_FW_TABLE6" 2>/dev/null
            _run ip -6 route add local default dev lo table "$_FW_TABLE6" 2>/dev/null
        fi
        ;;
    esac
    return 0
}

# _fw_policy_del —— 清理策略路由（幂等，IPv4/IPv6 两张表）
_fw_policy_del() {
    _fw_have ip || return 0
    _pd_i=0
    while [ "$_pd_i" -lt 8 ]; do
        _run ip rule del fwmark "$_FW_MARK_RULE" table "$_FW_TABLE" 2>/dev/null || break
        _pd_i=$((_pd_i + 1))
    done
    _pd_i=0
    while [ "$_pd_i" -lt 8 ]; do
        _run ip -6 rule del fwmark "$_FW_MARK_RULE" table "$_FW_TABLE6" 2>/dev/null || break
        _pd_i=$((_pd_i + 1))
    done
    _run ip route flush table "$_FW_TABLE" 2>/dev/null
    _run ip -6 route flush table "$_FW_TABLE6" 2>/dev/null
    return 0
}

# _fw_wait_tun —— 等待 Xray 创建 TUN 接口（最多 _FW_TUN_WAIT 秒）
_fw_wait_tun() {
    _fw_have ip || return 1
    _wt_i=0
    while :; do
        if _run ip link show "$_FW_TUN" >/dev/null 2>&1; then
            logger "防火墙：TUN 接口 ${_FW_TUN} 已就绪"
            return 0
        fi
        [ "$_wt_i" -ge "$_FW_TUN_WAIT" ] && return 1
        _wt_i=$((_wt_i + 1))
        # 测试模式不 sleep，避免拖慢用例
        [ "${SHELLXRAY_TEST:-0}" = "1" ] || sleep 1
    done
}

# -----------------------------------------------------------------------------
# 清理
# -----------------------------------------------------------------------------

# _fw_cmd_for FAM / _fw_w_for FAM —— 命令名与 -w 参数
_fw_cmd_for() {
    [ "$1" = 6 ] && printf 'ip6tables' || printf 'iptables'
}
_fw_w_for() {
    if [ "$1" = 6 ]; then
        printf '%s' "$_FW_W6"
    else
        printf '%s' "$_FW_W4"
    fi
}

# _fw_del_builtin_hits FAM TABLE BUILTIN TMPFILE CMD WPARAM —— 删除内建链中本模块遗留规则
_fw_del_builtin_hits() {
    _db_fam=$1
    _db_tbl=$2
    _db_builtin=$3
    _db_tmp=$4
    _db_cmd=$5
    _db_w=$6
    _run "$_db_cmd" $_db_w -t "$_db_tbl" -S "$_db_builtin" 2>/dev/null >"$_db_tmp"
    [ -s "$_db_tmp" ] || return 0
    while IFS= read -r _db_line; do
        case $_db_line in
        "-A "*) ;;
        *) continue ;;
        esac
        _db_rest=${_db_line#-A }
        _db_spec=${_db_rest#"$_db_builtin" }
        _db_del=0
        case $_db_spec in
        *LB_*) _db_del=1 ;;
        *"-j TPROXY"*"--on-port $_FW_TPROXY_PORT"*) _db_del=1 ;;
        *"-j MARK"*"--set-mark $_FW_MARK"*) _db_del=1 ;;
        esac
        [ "$_db_del" = 1 ] || continue
        _ipt_do "$_db_fam" "$_db_tbl" "$_db_builtin" -D $_db_spec 2>/dev/null
    done <"$_db_tmp"
}

# _fw_clean_family FAM —— 清理一个地址族的全部 LB_ 链、跳转与遗留内置链规则
_fw_clean_family() {
    _cl_fam=$1
    if [ "$_cl_fam" = 6 ]; then
        _fw_have ip6tables || return 0
        _cl_cmd=ip6tables
        _cl_w=$_FW_W6
    else
        _fw_have iptables || return 0
        _cl_cmd=iptables
        _cl_w=$_FW_W4
    fi
    _cl_tmpbase=${TMPDIR:-/tmp/LanBridge}
    mkdir -p "$_cl_tmpbase" 2>/dev/null
    _cl_tmp="$_cl_tmpbase/fw_clean_$$_${_cl_fam}"

    for _cl_tbl in nat mangle filter raw; do
        # 1) 删除内建链中本模块的跳转/直挂规则
        case $_cl_tbl in
        nat) _cl_builtins="PREROUTING INPUT OUTPUT POSTROUTING" ;;
        mangle) _cl_builtins="PREROUTING INPUT FORWARD OUTPUT POSTROUTING" ;;
        filter) _cl_builtins="INPUT FORWARD OUTPUT" ;;
        raw) _cl_builtins="PREROUTING OUTPUT" ;;
        *) _cl_builtins="" ;;
        esac
        for _cl_b in $_cl_builtins; do
            _fw_del_builtin_hits "$_cl_fam" "$_cl_tbl" "$_cl_b" "$_cl_tmp" "$_cl_cmd" "$_cl_w"
        done
        # 2) 发现并删除残留的 LB_ 用户链
        _run "$_cl_cmd" $_cl_w -t "$_cl_tbl" -S 2>/dev/null >"$_cl_tmp"
        if [ -s "$_cl_tmp" ]; then
            while IFS= read -r _cl_line; do
                case $_cl_line in
                "-N LB_"*) _cl_chn=${_cl_line#-N } ;;
                *) continue ;;
                esac
                _ipt_do "$_cl_fam" "$_cl_tbl" "$_cl_chn" -F 2>/dev/null
                _ipt_do "$_cl_fam" "$_cl_tbl" "$_cl_chn" -X 2>/dev/null
            done <"$_cl_tmp"
        fi
        # 3) 兜底：已知链名再清一次
        case $_cl_tbl in
        nat) _cl_known="LB_DNS_PRE LB_DNS_OUT LB_TP_PRE LB_TP_OUT" ;;
        mangle) _cl_known="LB_TPROXY_PRE LB_TPROXY_OUT LB_TUN_PRE LB_TUN_OUT LB_TUN_MSS LB_DP_OUT LB_DP_IN LB_DP_LOCK" ;;
        filter) _cl_known="LB_QUIC LB_WAN LB_DEVICE LB_TUN_FWD" ;;
        *) _cl_known="" ;;
        esac
        for _cl_chn in $_cl_known; do
            _ipt_do "$_cl_fam" "$_cl_tbl" "$_cl_chn" -F 2>/dev/null
            _ipt_do "$_cl_fam" "$_cl_tbl" "$_cl_chn" -X 2>/dev/null
        done
    done
    rm -f "$_cl_tmp" 2>/dev/null
    return 0
}

# _fw_cleanup —— 规则 + 策略路由清理（fw_stop 的核心）
_fw_cleanup() {
    _fw_detect_w
    _fw_clean_family 4
    _fw_clean_family 6
    _fw_policy_del
    return 0
}

# -----------------------------------------------------------------------------
# 小米 qca-nss-ecm TPROXY 兼容修复
# -----------------------------------------------------------------------------

# _fw_ecm_init —— qca-nss-ecm init 脚本路径（测试可用 LB_ECM_INIT 覆盖）
_fw_ecm_init() {
    printf '%s' "${LB_ECM_INIT:-/etc/init.d/qca-nss-ecm}"
}

# fw_tproxy_fix —— 关闭 bridge-nf-call-iptables/ip6tables 并注释 ecm 脚本相关行
#   默认由 ecm_fix=OFF 关闭：这两项会改动系统网桥/防火墙行为，可能影响 Docker、
#   端口映射和用户自己的防火墙规则；仅 TPROXY 确实无法上网时才启用。
fw_tproxy_fix() {
    case "${ecm_fix:-OFF}" in
    ON | on | 1 | true | yes) ;;
    *) logger "防火墙：ecm_fix=OFF，不修改 qca-nss-ecm/bridge-nf（保护用户端口映射与 Docker）"; return 0 ;;
    esac
    _fw_load_ctx || return 1
    case $_FW_MODE in
    tproxy | mixed) ;;
    *) return 0 ;;
    esac
    _tf_init=$(_fw_ecm_init)
    [ -f "$_tf_init" ] || return 0
    if [ "${SHELLXRAY_TEST:-0}" != "1" ] && [ "$(id -u 2>/dev/null)" != "0" ]; then
        logger "防火墙：qca-nss-ecm 兼容修复需要 root 权限，已跳过" 31
        return 1
    fi
    _tf_dir=${TMPDIR:-/tmp/LanBridge}
    mkdir -p "$_tf_dir" 2>/dev/null
    _tf_state="$_tf_dir/fw_tproxy_fix.state"
    _tf_bak="$_tf_dir/qca-nss-ecm.bak"
    if [ -f "$_tf_state" ]; then
        logger "防火墙：qca-nss-ecm 兼容修复已存在，跳过重复处理"
        return 0
    fi
    _tf_bi=''
    _tf_b6=''
    if _fw_have sysctl; then
        _tf_bi=$(_run sysctl -n net.bridge.bridge-nf-call-iptables 2>/dev/null)
        _tf_b6=$(_run sysctl -n net.bridge.bridge-nf-call-ip6tables 2>/dev/null)
    else
        logger "防火墙：未找到 sysctl，跳过 bridge-nf 内核参数关闭（仅注释 ecm 脚本）"
    fi
    _tf_have_bak=0
    _tf_changed=0
    if _run cp -p "$_tf_init" "$_tf_bak" 2>/dev/null || _run cp "$_tf_init" "$_tf_bak" 2>/dev/null; then
        _tf_have_bak=1
        _tf_new="$_tf_dir/qca-nss-ecm.new"
        _run awk '$0 !~ /^[[:space:]]*#/ && $0 ~ /bridge-nf-call-(iptables|ip6tables)/ { print "# LanBridge-disabled: " $0; next } { print }' "$_tf_bak" >"$_tf_new" 2>/dev/null
        if [ -s "$_tf_new" ] && ! _run cmp -s "$_tf_new" "$_tf_bak" 2>/dev/null; then
            if _run cat "$_tf_new" >"$_tf_init" 2>/dev/null; then
                _tf_changed=1
                logger "防火墙：已在 qca-nss-ecm 启动脚本中注释 bridge-nf 相关行"
            fi
        fi
        rm -f "$_tf_new" 2>/dev/null
    else
        logger "防火墙：qca-nss-ecm 脚本备份失败，跳过脚本注释处理" 31
    fi
    if _fw_have sysctl; then
        _run sysctl -w net.bridge.bridge-nf-call-iptables=0 >/dev/null 2>&1
        _run sysctl -w net.bridge.bridge-nf-call-ip6tables=0 >/dev/null 2>&1
    fi
    {
        printf 'fix_init=%s\n' "$_tf_init"
        printf 'fix_backup=%s\n' "$_tf_bak"
        printf 'fix_have_backup=%s\n' "$_tf_have_bak"
        printf 'fix_script_changed=%s\n' "$_tf_changed"
        printf 'fix_bridge_ipt=%s\n' "$_tf_bi"
        printf 'fix_bridge_ip6=%s\n' "$_tf_b6"
    } >"$_tf_state" 2>/dev/null
    logger "防火墙：已应用 qca-nss-ecm TPROXY 兼容修复（bridge-nf 关闭）"
    return 0
}

# fw_tproxy_unfix —— 还原 qca-nss-ecm 兼容修复（幂等）
fw_tproxy_unfix() {
    _tu_dir=${TMPDIR:-/tmp/LanBridge}
    _tu_state="$_tu_dir/fw_tproxy_fix.state"
    [ -f "$_tu_state" ] || return 0
    _tu_init=$(_fw_state_get fix_init "$_tu_state")
    _tu_bak=$(_fw_state_get fix_backup "$_tu_state")
    _tu_hb=$(_fw_state_get fix_have_backup "$_tu_state")
    _tu_bi=$(_fw_state_get fix_bridge_ipt "$_tu_state")
    _tu_b6=$(_fw_state_get fix_bridge_ip6 "$_tu_state")
    if [ "$_tu_hb" = 1 ] && [ -f "$_tu_bak" ] && [ -n "$_tu_init" ] && [ -f "$_tu_init" ]; then
        if _run cat "$_tu_bak" >"$_tu_init" 2>/dev/null; then
            logger "防火墙：已还原 qca-nss-ecm 启动脚本"
        fi
    fi
    if _fw_have sysctl; then
        case $_tu_bi in
        '' | *[!0-9]*) ;;
        *) _run sysctl -w "net.bridge.bridge-nf-call-iptables=$_tu_bi" >/dev/null 2>&1 ;;
        esac
        case $_tu_b6 in
        '' | *[!0-9]*) ;;
        *) _run sysctl -w "net.bridge.bridge-nf-call-ip6tables=$_tu_b6" >/dev/null 2>&1 ;;
        esac
    fi
    rm -f "$_tu_state" "$_tu_bak" 2>/dev/null
    logger "防火墙：qca-nss-ecm TPROXY 兼容修复已还原"
    return 0
}

# -----------------------------------------------------------------------------
# 对外接口
# -----------------------------------------------------------------------------

# fw_available redirect|tproxy|tun —— 返回 0 表示当前设备支持该模式
fw_available() {
    _fw_detect_w
    case ${1:-} in
    redirect)
        _fw_have iptables || return 1
        _run iptables $_FW_W4 -j REDIRECT -h 2>&1 | grep -q -- '--to-ports'
        ;;
    tproxy)
        _fw_have iptables || return 1
        _fw_have ip || return 1
        if _fw_have modprobe; then
            _run modprobe xt_TPROXY >/dev/null 2>&1
        fi
        _run iptables $_FW_W4 -j TPROXY -h 2>&1 | grep -q -- '--on-port'
        ;;
    tun)
        _fw_have iptables || return 1
        _fw_have ip || return 1
        _run iptables $_FW_W4 -j MARK -h 2>&1 | grep -q -- '--set-mark' || return 1
        if [ "${SHELLXRAY_TEST:-0}" = "1" ]; then
            [ "${LB_TEST_TUN_DEV:-1}" = "1" ] || return 1
            return 0
        fi
        [ -c /dev/net/tun ] && return 0
        if _fw_have modprobe; then
            _run modprobe tun >/dev/null 2>&1
        fi
        [ -c /dev/net/tun ]
        ;;
    *) return 1 ;;
    esac
}

# fw_start —— 应用透明代理规则（内部先 fw_stop；失败回滚）
fw_start() {
    _FW_V6=0
    _fw_load_ctx || return 1
    _fw_detect_w

    if ! _fw_have iptables; then
        logger "防火墙：未找到 iptables，无法启动透明代理" 31
        return 1
    fi
    if [ "${SHELLXRAY_TEST:-0}" != "1" ] && [ "$(id -u 2>/dev/null)" != "0" ]; then
        logger "防火墙：应用透明代理规则需要 root 权限" 31
        return 1
    fi
    case ${fw_backend:-iptables} in
    iptables | '') ;;
    nftables)
        logger "防火墙：当前版本仅支持 iptables 后端（fw_backend=nftables 尚未实现）" 31
        return 1
        ;;
    *)
        logger "防火墙：未知 fw_backend=${fw_backend}，仅支持 iptables" 31
        return 1
        ;;
    esac

    # 模式前置条件探测（失败时不改系统）
    case $_FW_MODE in
    redirect)
        fw_available redirect || {
            logger "防火墙：iptables nat REDIRECT 不可用，无法启动" 31
            return 1
        }
        ;;
    tproxy)
        fw_available tproxy || {
            logger "防火墙：TPROXY 不可用（内核缺少 xt_TPROXY 或 ip 命令），已放弃并回滚" 31
            return 1
        }
        ;;
    mixed)
        fw_available redirect || {
            logger "防火墙：iptables nat REDIRECT 不可用，无法启动 mixed 模式" 31
            return 1
        }
        if [ "$_FW_UDP" = 1 ]; then
            fw_available tproxy || {
                logger "防火墙：mixed 模式需要 TPROXY 代理 UDP，但当前内核不支持，已放弃并回滚" 31
                return 1
            }
        fi
        ;;
    tun)
        _fw_have ip || {
            logger "防火墙：TUN 模式需要 ip 命令（iproute2），未找到" 31
            return 1
        }
        _run iptables $_FW_W4 -j MARK -h 2>&1 | grep -q -- '--set-mark' || {
            logger "防火墙：内核缺少 xt_MARK 模块，无法使用 TUN 模式" 31
            return 1
        }
        ;;
    esac

    # IPv6 能力（影响规则与策略路由）
    if [ "$_FW_IPV6" = 1 ]; then
        if ! _fw_have ip6tables; then
            logger "防火墙：未找到 ip6tables，已跳过 IPv6 透明代理"
        elif [ "$_FW_LAN_ON" = 1 ] && [ -z "$_FW_LAN6" ] && [ -z "$_FW_IFACE" ]; then
            logger "防火墙：未获取到 IPv6 局域网网段（LAN_CIDRS6/LAN_IFACE），已跳过 IPv6 透明代理"
        elif _fw_v6_probe; then
            _FW_V6=1
        else
            logger "防火墙：ip6tables 缺少当前模式所需 target 支持，已跳过 IPv6 透明代理"
        fi
    fi

    # 幂等：先清理旧规则/策略路由（含 qca-nss 还原）
    _fw_stop_loaded >/dev/null 2>&1

    if is_on "${cn_direct:-ON}";then
        /bin/sh "$CRASHDIR/scripts/libs/cn-bypass.sh" load || { logger "大陆IP集合加载失败，保留直连网络" 31;return 1; }
    fi
    if lb_bypass_enabled && ! lb_bypass_sets_load; then
        lb_bypass_sets_clean
        logger "全局绕过地址集合加载失败，保留直连网络" 31
        return 1
    fi

    # TUN 接口由核心创建，等待其出现
    if [ "$_FW_MODE" = tun ]; then
        if ! _fw_wait_tun; then
            logger "防火墙：等待 TUN 接口 ${_FW_TUN} 超时（${_FW_TUN_WAIT}s），已回滚透明代理规则" 31
            _fw_stop_loaded >/dev/null 2>&1
            return 1
        fi
        # TUN 模式 UDP 已代理，忽略 QUIC 阻断
        _FW_QUIC_OK=0
    fi

    # 小米 qca-nss-ecm 兼容（仅 TPROXY 相关模式，且必须显式 ecm_fix=ON）
    if [ "$_FW_NEED_TPROXY" = 1 ] && is_on "${ecm_fix:-OFF}"; then
        fw_tproxy_fix || logger "防火墙：qca-nss-ecm 兼容处理失败，继续尝试应用规则" 31
    else
        # ecm_fix=OFF 时，若旧版本应用过兼容修复，先还原系统脚本/内核参数
        fw_tproxy_unfix >/dev/null 2>&1
    fi

    # 策略路由
    if ! _fw_policy_add; then
        logger "防火墙：策略路由添加失败，已回滚透明代理规则" 31
        _fw_stop_loaded >/dev/null 2>&1
        return 1
    fi

    # 实际规则
    if [ "$_FW_VM_ON" = 1 ] && [ "$_FW_LAN_ON" = 1 ]; then
        logger "防火墙：容器/VM 流量代理已启用（来源：${_FW_VM4}）"
    fi
    if ! _fw_apply_family 4; then
        logger "防火墙：IPv4 透明代理规则应用失败，已回滚" 31
        _fw_stop_loaded >/dev/null 2>&1
        return 1
    fi
    if [ "$_FW_V6" = 1 ]; then
        if ! _fw_apply_family 6; then
            logger "防火墙：IPv6 透明代理规则应用失败，已回滚" 31
            _fw_stop_loaded >/dev/null 2>&1
            return 1
        fi
    fi
    if lb_dnsproxy_enabled; then
        if ! _fw_dnsproxy_family 4 || { grep -q . /proc/net/if_inet6 2>/dev/null && ! _fw_dnsproxy_family 6; }; then
            logger "双 dnsproxy 的独立出口规则安装失败" 31
            _fw_stop_loaded >/dev/null 2>&1
            return 1
        fi
    fi

    if [ "$_FW_V6" != 1 ] && _fw_have ip6tables && lua "$CRASHDIR/scripts/libs/device-policies.lua" "$CRASHDIR" firewall | grep -q '^6|.*|block$';then
        _fw_device_block 6
        [ "$_FW_ERR" = 0 ] || { _fw_stop_loaded >/dev/null 2>&1;return 1; }
    fi
    if ! _fw_status_loaded; then
        logger "防火墙：透明代理规则校验失败，已回滚" 31
        _fw_stop_loaded >/dev/null 2>&1
        return 1
    fi

    case $_FW_MODE in
    tun) logger "防火墙：TUN 模式透明代理已生效（接口 ${_FW_TUN}，TCP+UDP）" ;;
    redirect) logger "防火墙：REDIRECT 模式透明代理已生效（仅 TCP）" ;;
    tproxy) logger "防火墙：TPROXY 模式透明代理已生效（TCP+UDP）" ;;
    mixed) logger "防火墙：MIXED 模式透明代理已生效（TCP REDIRECT + UDP TPROXY）" ;;
    esac
    return 0
}

# _fw_stop_loaded —— 假定上下文已加载：清理规则/策略路由并恢复 qca-nss 修复
_fw_stop_loaded() {
    lb_dnsproxy_stop >/dev/null 2>&1
    _fw_cleanup
    _fw_dnsproxy_policy_del
    fw_tproxy_unfix
    logger "防火墙：透明代理规则与策略路由已清理"
    return 0
}

# fw_stop —— 幂等清理全部规则/策略路由，并恢复 qca-nss 修复
fw_stop() {
    _fw_load_ctx || return 1
    _fw_stop_loaded
    if lb_bypass_enabled || _fw_have ipset; then lb_bypass_sets_clean; fi
    return 0
}

# _fw_status_family FAM —— 规则生效校验
_fw_status_family() {
    _st_fam=$1
    if [ "$_st_fam" = 6 ]; then
        _st_cmd=ip6tables
        _st_w=$_FW_W6
    else
        _st_cmd=iptables
        _st_w=$_FW_W4
    fi
    # DNS 劫持（所有模式）
    _run "$_st_cmd" $_st_w -t nat -S LB_DNS_PRE >/dev/null 2>&1 || return 1
    _run "$_st_cmd" $_st_w -t nat -S LB_DNS_OUT >/dev/null 2>&1 || return 1
    _run "$_st_cmd" $_st_w -t nat -S PREROUTING 2>/dev/null | grep -q -- '-j LB_DNS_PRE' || return 1
    _run "$_st_cmd" $_st_w -t nat -S OUTPUT 2>/dev/null | grep -q -- '-j LB_DNS_OUT' || return 1

    case $_FW_MODE in
    tun)
        if [ "$_FW_LAN_ON" = 1 ]; then
            _run "$_st_cmd" $_st_w -t mangle -S LB_TUN_PRE >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t mangle -S PREROUTING 2>/dev/null | grep -q -- '-j LB_TUN_PRE' || return 1
            _run "$_st_cmd" $_st_w -t filter -S LB_TUN_FWD >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t filter -S FORWARD 2>/dev/null | grep -q -- '-j LB_TUN_FWD' || return 1
        fi
        if [ "$_FW_LOCAL_ON" = 1 ]; then
            _run "$_st_cmd" $_st_w -t mangle -S LB_TUN_OUT >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t mangle -S OUTPUT 2>/dev/null | grep -q -- '-j LB_TUN_OUT' || return 1
        fi
        ;;
    tproxy | mixed)
        if [ "$_FW_MODE" = mixed ] && [ "$_FW_LAN_ON" = 1 ]; then
            _run "$_st_cmd" $_st_w -t nat -S LB_TP_PRE >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t nat -S PREROUTING 2>/dev/null | grep -q -- '-j LB_TP_PRE' || return 1
        fi
        if [ "$_FW_MODE" = mixed ] && [ "$_FW_LOCAL_ON" = 1 ]; then
            _run "$_st_cmd" $_st_w -t nat -S LB_TP_OUT >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t nat -S OUTPUT 2>/dev/null | grep -q -- '-j LB_TP_OUT' || return 1
        fi
        if [ "$_FW_NEED_TPROXY" = 1 ]; then
            if [ "$_FW_LAN_ON" = 1 ]; then
                _run "$_st_cmd" $_st_w -t mangle -S LB_TPROXY_PRE >/dev/null 2>&1 || return 1
                _run "$_st_cmd" $_st_w -t mangle -S PREROUTING 2>/dev/null | grep -q -- '-j LB_TPROXY_PRE' || return 1
            fi
            if [ "$_FW_LOCAL_ON" = 1 ]; then
                _run "$_st_cmd" $_st_w -t mangle -S LB_TPROXY_OUT >/dev/null 2>&1 || return 1
                _run "$_st_cmd" $_st_w -t mangle -S OUTPUT 2>/dev/null | grep -q -- '-j LB_TPROXY_OUT' || return 1
            fi
        fi
        ;;
    redirect)
        if [ "$_FW_LAN_ON" = 1 ]; then
            _run "$_st_cmd" $_st_w -t nat -S LB_TP_PRE >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t nat -S PREROUTING 2>/dev/null | grep -q -- '-j LB_TP_PRE' || return 1
        fi
        if [ "$_FW_LOCAL_ON" = 1 ]; then
            _run "$_st_cmd" $_st_w -t nat -S LB_TP_OUT >/dev/null 2>&1 || return 1
            _run "$_st_cmd" $_st_w -t nat -S OUTPUT 2>/dev/null | grep -q -- '-j LB_TP_OUT' || return 1
        fi
        ;;
    esac

    if [ "$_FW_MODE" = tun ] || [ "$_FW_NEED_TPROXY" = 1 ]; then
        if [ "$_FW_MODE" = tun ];then
            _st_route="default dev $_FW_TUN"
        else
            _st_route='default'
        fi
        if [ "$_st_fam" = 6 ];then
            _run ip -6 rule show 2>/dev/null | grep -q "fwmark $_FW_MARK_RULE" || return 1
            _run ip -6 route show table "$_FW_TABLE6" 2>/dev/null | grep -Fq "$_st_route" || return 1
        else
            _run ip rule show 2>/dev/null | grep -q "fwmark $_FW_MARK_RULE" || return 1
            _run ip route show table "$_FW_TABLE" 2>/dev/null | grep -Fq "$_st_route" || return 1
        fi
    fi
    if [ "$_FW_WAN" = 1 ]; then
        _run "$_st_cmd" $_st_w -t filter -S LB_WAN >/dev/null 2>&1 || return 1
    fi
    if [ "$_FW_QUIC_OK" = 1 ]; then
        _run "$_st_cmd" $_st_w -t filter -S LB_QUIC >/dev/null 2>&1 || return 1
    fi
    return 0
}

# _fw_status_loaded —— 假定上下文/能力已就绪：校验规则生效
_fw_status_loaded() {
    _fw_have iptables || return 1
    if lb_bypass_enabled; then
        local sets set
        sets=$(_run ipset list -name) || return 1
        for set in LB_BY4 LB_BY6 LB_BD4 LB_BD6; do
            printf '%s\n' "$sets" | grep -Fxq "$set" || return 1
        done
    fi
    _fw_status_family 4 || return 1
    if [ "$_FW_IPV6" = 1 ] && _fw_have ip6tables && _fw_v6_probe; then
        _fw_status_family 6 || return 1
    fi
    if lb_dnsproxy_enabled; then
        local family cmd
        for family in 4 6; do
            if [ "$family" = 6 ] && ! grep -q . /proc/net/if_inet6 2>/dev/null; then continue; fi
            cmd=$(_fw_cmd_for "$family")
            _run "$cmd" -t mangle -S OUTPUT | grep -q -- '-j LB_DP_OUT' || return 1
            _run "$cmd" -t mangle -S PREROUTING | grep -q -- '-j LB_DP_IN' || return 1
            _run "$cmd" -t mangle -S POSTROUTING | grep -q -- '-j LB_DP_LOCK' || return 1
            _run ip -"$family" route show table 245 2>/dev/null | grep -q '^local default dev lo' || return 1
        done
    fi
    return 0
}

# fw_status —— 0=规则已生效（VM 状态仅展示，不额外强校验 vm 链）
fw_status() {
    _fw_load_ctx || return 1
    _fw_detect_w
    if ! _fw_status_loaded; then
        return 1
    fi
    if lb_dnsproxy_enabled; then
        _lb_dp_alive domestic && _lb_dp_alive foreign || return 1
    fi
    # 供状态页/verbose 调用展示；不打印到普通脚本流程
    if [ -n "${LB_VERBOSE:-}" ]; then
        printf 'VM代理=%s  来源=%s\n' \
            "$([ "$_FW_VM_ON" = 1 ] && echo ON || echo OFF)" \
            "${_FW_VM4:-（无）}"
    fi
    return 0
}

# fw_show —— 打印规则摘要（含实际规则，便于排障）
fw_show() {
    _fw_load_ctx || return 1
    _fw_detect_w
    printf '模式: %s  范围: %s  后端: %s\n' "$_FW_MODE" "$_FW_SCOPE" "${fw_backend:-iptables}"
    printf '端口: redir=%s tproxy=%s dns=%s socks=%s http=%s api=%s\n' \
        "$_FW_REDIR_PORT" "$_FW_TPROXY_PORT" "$_FW_DNS_PORT" \
        "$_FW_SOCKS_PORT" "$_FW_HTTP_PORT" "$_FW_API_PORT"
    printf 'mark=%s  out_mark=%s  route_table=%s(v4)/%s(v6)  IPv6=%s  UDP代理=%s  QUIC阻断=%s  WAN防护=%s\n' \
        "$_FW_MARK" "$_FW_OUT_MARK" "$_FW_TABLE" "$_FW_TABLE6" \
        "$([ "$_FW_IPV6" = 1 ] && echo ON || echo OFF)" \
        "$([ "$_FW_UDP" = 1 ] && echo ON || echo OFF)" \
        "$([ "$_FW_QUIC_OK" = 1 ] && echo "$_FW_QBLOCK" || echo OFF)" \
        "$([ "$_FW_WAN" = 1 ] && echo ON || echo OFF)"
    printf 'VM代理=%s  来源=%s\n' \
        "$([ "$_FW_VM_ON" = 1 ] && echo ON || echo OFF)" \
        "${_FW_VM4:-（无）}"
    if [ "$_FW_MODE" = tun ]; then
        printf 'TUN: %s  gateway=%s/%s  等待上限=%ss\n' "$_FW_TUN" "$_FW_TUN_GW" "$_FW_TUN_GW6" "$_FW_TUN_WAIT"
    fi
    if ! _fw_have iptables; then
        printf '（未找到 iptables）\n'
        return 0
    fi
    for _sh_tbl in nat mangle filter; do
        printf '\n[IPv4 %s]\n' "$_sh_tbl"
        _run iptables $_FW_W4 -t "$_sh_tbl" -S 2>/dev/null | grep -- 'LB_' || printf '  (无)\n'
    done
    if [ "$_FW_IPV6" = 1 ] && _fw_have ip6tables; then
        for _sh_tbl in nat mangle filter; do
            printf '\n[IPv6 %s]\n' "$_sh_tbl"
            _run ip6tables $_FW_W6 -t "$_sh_tbl" -S 2>/dev/null | grep -- 'LB_' || printf '  (无)\n'
        done
    fi
    printf '\n[%s 策略路由]\n' "$_FW_MODE"
    _run ip rule show 2>/dev/null | grep -- "fwmark $_FW_MARK_RULE" || printf '  (无 ip rule)\n'
    _run ip route show table "$_FW_TABLE" 2>/dev/null | sed '/^$/d' || true
    _run ip -6 route show table "$_FW_TABLE6" 2>/dev/null | sed '/^$/d' || true
    return 0
}

# Device policy IP selectors are validated before they reach this shell.
_fw_device_direct() {
    _dp_fam=$1;_dp_tbl=$2;_dp_chain=$3
    while IFS='|' read -r _dp_f _dp_src _dp_net _dp_ports _dp_act;do
        [ "$_dp_f" = "$_dp_fam" ] && [ "$_dp_act" = direct ] || continue
        _dp_protos=$_dp_net;[ "$_dp_net" != both ] || _dp_protos='tcp udp'
        for _dp_proto in $_dp_protos;do
            if [ "$_dp_ports" = all ];then _fw_add "$_dp_fam" "$_dp_tbl" "$_dp_chain" -s "$_dp_src" -p "$_dp_proto" -j RETURN
            else for _dp_port in $(echo "$_dp_ports" | tr ',' ' ');do _fw_add "$_dp_fam" "$_dp_tbl" "$_dp_chain" -s "$_dp_src" -p "$_dp_proto" --dport "$(echo "$_dp_port" | tr '-' ':')" -j RETURN;done;fi
        done
    done <<EOF_DEVICE
$(lua "$CRASHDIR/scripts/libs/device-policies.lua" "$CRASHDIR" firewall)
EOF_DEVICE
}
_fw_device_block() {
    _db_fam=$1
    _fw_chain_new "$_db_fam" filter LB_DEVICE
    if [ "$_db_fam" = 4 ];then _db_local='10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8 169.254.0.0/16';else _db_local='::1/128 fc00::/7 fe80::/10';fi
    for _db_dst in $_db_local;do _fw_add "$_db_fam" filter LB_DEVICE -d "$_db_dst" -j RETURN;done
    while IFS='|' read -r _db_f _db_src _db_net _db_ports _db_act;do
        [ "$_db_f" = "$_db_fam" ] && [ "$_db_act" = block ] || continue
        _db_protos=$_db_net;[ "$_db_net" != both ] || _db_protos='tcp udp'
        for _db_proto in $_db_protos;do
            if [ "$_db_ports" = all ];then _fw_add "$_db_fam" filter LB_DEVICE -s "$_db_src" -p "$_db_proto" -j DROP
            else for _db_port in $(echo "$_db_ports" | tr ',' ' ');do _fw_add "$_db_fam" filter LB_DEVICE -s "$_db_src" -p "$_db_proto" --dport "$(echo "$_db_port" | tr '-' ':')" -j DROP;done;fi
        done
    done <<EOF_DEVICE
$(lua "$CRASHDIR/scripts/libs/device-policies.lua" "$CRASHDIR" firewall)
EOF_DEVICE
    _fw_ins "$_db_fam" filter FORWARD -j LB_DEVICE
}
