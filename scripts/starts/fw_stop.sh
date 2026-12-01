#!/bin/sh
# LanBridge - 仅清理防火墙/策略路由（调试、开机自修复、卸载用）
CRASHDIR=$(cd "$(dirname "$0")/../.." && pwd)
export CRASHDIR
LB_LIB="$CRASHDIR/scripts/libs"
. "$LB_LIB/common.sh"
. "$LB_LIB/detect.sh"
. "$LB_LIB/store.sh"
. "$LB_LIB/json.sh"
. "$LB_LIB/config.sh"
. "$LB_LIB/firewall.sh" 2>/dev/null || true
. "$LB_LIB/dns.sh" 2>/dev/null || true

detect_arch
load_config
detect_lan
detect_reserved
detect_firewall

if ! command -v fw_stop >/dev/null 2>&1; then
    err "防火墙模块未加载"
    exit 1
fi
fw_stop
dns_stop 2>/dev/null || true
