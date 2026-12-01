#!/bin/sh
# LanBridge - 系统与能力探测（POSIX sh / BusyBox ash）

# 架构值（单值，供 load_config 默认用）
detect_arch_value() {
    _m=$(uname -m 2>/dev/null)
    case "$_m" in
        aarch64|arm64|armv8*) echo arm64 ;;
        x86_64|amd64) echo amd64 ;;
        armv7l|armv7*) echo armv7 ;;
        armv6l|armv6*) echo armv6 ;;
        mips64el) echo mips64le ;;
        mips64) echo mips64 ;;
        mipsel|mipsle) echo mips32le ;;
        mips) echo mips32 ;;
        riscv64) echo riscv64 ;;
        loongarch64|loong64) echo loong64 ;;
        i386|i486|i586|i686) echo 386 ;;
        *) echo unknown ;;
    esac
}

# 探测 CPU 架构，设置 ARCH / CORE_ASSET
detect_arch() {
    # 测试钩子：强制指定架构（仅 CI/本地测试使用）
    if [ -n "${LB_TEST_ARCH:-}" ]; then
        ARCH=$LB_TEST_ARCH
    else
        ARCH=$(detect_arch_value)
    fi
    case "$ARCH" in
        arm64) CORE_ASSET=xray-linux-arm64-v8a.upx ;;
        amd64) CORE_ASSET=xray-linux-amd64.upx ;;
        armv7) CORE_ASSET=xray-linux-arm32-v7a.upx ;;
        armv6) CORE_ASSET=xray-linux-arm32-v6.upx ;;
        mips32) CORE_ASSET=xray-linux-mips32.upx ;;
        mips32le) CORE_ASSET=xray-linux-mips32le.upx ;;
        mips64) CORE_ASSET=xray-linux-mips64.upx ;;
        mips64le) CORE_ASSET=xray-linux-mips64le.upx ;;
        riscv64) CORE_ASSET=xray-linux-riscv64.upx ;;
        loong64) CORE_ASSET=xray-linux-loong64.upx ;;
        386) CORE_ASSET=xray-linux-32.upx ;;
        *) CORE_ASSET= ;;
    esac
    logger "CPU架构：$ARCH"
}

# Xray 官方 release 资产名（下载用）
xray_release_asset() {
    case "${1:-$ARCH}" in
        arm64) echo Xray-linux-arm64-v8a.zip ;;
        amd64) echo Xray-linux-64.zip ;;
        armv7) echo Xray-linux-arm32-v7a.zip ;;
        armv6) echo Xray-linux-arm32-v6.zip ;;
        mips32) echo Xray-linux-mips32.zip ;;
        mips32le) echo Xray-linux-mips32le.zip ;;
        mips64) echo Xray-linux-mips64.zip ;;
        mips64le) echo Xray-linux-mips64le.zip ;;
        riscv64) echo Xray-linux-riscv64.zip ;;
        loong64) echo Xray-linux-loong64.zip ;;
        386) echo Xray-linux-32.zip ;;
        *) echo "" ;;
    esac
}

# 探测系统类型与 init 方式
detect_systype() {
    # 容器
    if grep -qaE '/(docker|lxc|kubepods|crio|containerd)/' /proc/1/cgroup 2>/dev/null \
        || [ -f /run/.containerenv ] || [ -f /.dockerenv ]; then
        SYSTYPE=container
    elif [ -f /data/etc/crontabs/root ]; then
        SYSTYPE=mi_snapshot          # 小米/红米官方固件（镜像化系统）
    elif [ -f /etc/storage/started_script.sh ]; then
        SYSTYPE=padavan
    elif [ -d /jffs ]; then
        SYSTYPE=asusrouter
    elif [ -f /etc/rc.common ] || [ -f /etc/openwrt_release ] || [ -f /etc/openwrt_version ]; then
        SYSTYPE=openwrt
    else
        SYSTYPE=linux
    fi

    # init 方式
    _pid1=$(cat /proc/1/comm 2>/dev/null)
    if [ -f /etc/rc.common ] && [ "$_pid1" = "procd" ]; then
        INIT_TYPE=procd
    elif [ -d /run/systemd/system ] && [ "$_pid1" = "systemd" ]; then
        INIT_TYPE=systemd
    elif [ -f /etc/rc.common ]; then
        INIT_TYPE=openwrt_init
    else
        INIT_TYPE=legacy
    fi
    logger "系统类型：$SYSTYPE，启动方式：$INIT_TYPE"
}

# 探测局域网地址/网段，设置 LAN_CIDRS、LOCAL_IPS、LAN_IFACE
detect_lan() {
    LAN_CIDRS=''
    LOCAL_IPS=''
    LAN_IFACE=''
    if have ip; then
        # 取 scope link 路由，排除常见 WAN/虚拟接口
        LAN_CIDRS=$(ip route show scope link 2>/dev/null \
            | grep -Ev 'default|wan|utun|iot|peer|docker|podman|virbr|vnet|ovs|vmbr|veth|vmnic|vboxnet|lxcbr|xenbr|vEthernet|wgs|multicast|anycast' \
            | awk -v tun="${tun_name:-xray0}" '{for(i=1;i<NF;i++)if($i=="dev" && $(i+1)==tun)next;print $1}' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/' | sort -u | tr '\n' ' ')
        LAN_CIDRS=$(echo "$LAN_CIDRS" | sed 's/ $//')
        # 本机地址
        for _if in $(ip route show scope link 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1);break}}' | grep -v '^lo$' | sort -u); do
            case "$_if" in "${tun_name:-xray0}"|wan*|ppp*|utun*|docker*|veth*|podman*|virbr*|vmbr*|ovs*|vboxnet*|lxcbr*|xenbr*) continue ;; esac
            _addr=$(ip -4 addr show dev "$_if" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n 1)
            [ -n "$_addr" ] && LOCAL_IPS="$LOCAL_IPS $_addr"
            [ -z "$LAN_IFACE" ] && LAN_IFACE=$_if
        done
        LOCAL_IPS=$(echo "$LOCAL_IPS" | sed 's/^ //')
    fi
    # 兜底（小米默认 LAN）
    if [ -z "$LAN_CIDRS" ]; then
        LAN_CIDRS="192.168.31.0/24 192.168.0.0/16 10.0.0.0/8 172.16.0.0/12"
        logger "未能识别局域网网段，使用常见网段兜底"
    fi
    [ -z "$LOCAL_IPS" ] && LOCAL_IPS=""
    logger "局域网网段：$LAN_CIDRS；本机地址：$LOCAL_IPS"
}

# 保留地址段
detect_reserved() {
    RESERVED_CIDRS="0.0.0.0/8 10.0.0.0/8 127.0.0.0/8 100.64.0.0/10 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4"
    RESERVED_CIDRS6="::/128 ::1/128 ::ffff:0:0/96 64:ff9b::/96 100::/64 2001::/32 2001:20::/28 2001:db8::/32 2002::/16 fe80::/10 ff00::/8 fd00::/8"
}

# 防火墙能力探测，设置 FW_BACKEND / HAS_TPROXY / HAS_IP6_REDIRECT
detect_firewall() {
    HAS_TPROXY=0
    HAS_IP6_REDIRECT=0
    HAS_IP6TABLE=0
    if have nft && ! have iptables; then
        FW_BACKEND=nftables
    elif have iptables; then
        FW_BACKEND=iptables
    elif have nft; then
        FW_BACKEND=nftables
    else
        FW_BACKEND=none
    fi

    if [ "$FW_BACKEND" = "iptables" ]; then
        # 内核 TPROXY 支持
        have modprobe && modprobe xt_TPROXY >/dev/null 2>&1
        if iptables -w -t mangle -j TPROXY -h 2>&1 | grep -q -- '--on-port'; then
            HAS_TPROXY=1
        fi
        # ip6tables
        if have ip6tables && ip6tables -w -t nat -j REDIRECT -h 2>&1 | grep -q -- '--to-ports'; then
            HAS_IP6TABLE=1
            HAS_IP6_REDIRECT=1
        fi
    fi
    logger "防火墙：$FW_BACKEND，TPROXY：$HAS_TPROXY，IPv6 REDIRECT：$HAS_IP6_REDIRECT"
}

# DNS 配置方式：uci/file/none
detect_dnsmasq() {
    DNSMASQ_MODE=none
    DNSMASQ_CONF=''
    if have uci && uci -q get dhcp.@dnsmasq[0] >/dev/null 2>&1; then
        DNSMASQ_MODE=uci
    elif [ -f /etc/dnsmasq.conf ]; then
        DNSMASQ_MODE=file
        DNSMASQ_CONF=/etc/dnsmasq.conf
    fi
    logger "DNS 配置方式：$DNSMASQ_MODE"
}

# 探测可持久化安装目录
detect_persist_dir() {
    for _d in /data /userdisk /data/other_vol /etc /opt /root /usr/share; do
        [ -d "$_d" ] || continue
        [ -w "$_d" ] || continue
        # 排除 tmpfs/ramfs
        _fstype=$(df -T "$_d" 2>/dev/null | awk 'NR==2{print $2; exit}')
        case "$_fstype" in tmpfs|ramfs) continue ;; esac
        echo "$_d"
        return 0
    done
    echo ""
    return 1
}

# 网络是否就绪（有默认路由）
network_ready() {
    if have ip; then
        ip route show default 2>/dev/null | grep -q default
    else
        [ -f /proc/net/route ] && awk 'NR>1 && $2=="00000000"{f=1} END{exit !f}' /proc/net/route
    fi
}

# 等待网络就绪
wait_network() {
    _i=0
    _max=${1:-30}
    while [ "$_i" -lt "$_max" ]; do
        network_ready && return 0
        sleep 1
        _i=$((_i + 1))
    done
    return 1
}

# 基础环境检查
check_env() {
    _fail=0
    [ "$(id -u 2>/dev/null)" = "0" ] || { [ "$SYSTYPE" = "container" ] || { err "请使用 root 用户运行（当前 uid=$(id -u 2>/dev/null)）"; _fail=1; }; }
    have ip || { err "缺少 ip 命令（iproute2/busybox ip）"; _fail=1; }
    have iptables || [ "$FW_BACKEND" = "nftables" ] || { err "缺少 iptables 命令"; _fail=1; }
    have awk || { err "缺少 awk"; _fail=1; }
    have base64 || warn "缺少 base64，订阅解析可能失败"
    have curl || have wget || warn "缺少 curl/wget，在线更新不可用"
    return $_fail
}

# 一键探测
detect_all() {
    detect_arch
    detect_systype
    detect_lan
    detect_reserved
    detect_firewall
    detect_dnsmasq
}
