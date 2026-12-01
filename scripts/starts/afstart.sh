#!/bin/sh
# LanBridge - 启动后置：应用防火墙/DNS 规则、同步定时任务、启动 Web 面板
# 由 start.sh 调用；失败返回非 0（start.sh 会回滚）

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
. "$LB_LIB/service.sh"
. "$LB_LIB/task.sh"
. "$LB_LIB/geo.sh"

detect_arch
load_config
detect_systype
detect_lan
detect_reserved
detect_firewall
detect_dnsmasq

# 1) 防火墙/策略路由（TUN 模式会等待 xray0 接口出现）
if ! fw_start; then
    err "应用透明代理规则失败"
    exit 1
fi
echo applied >"$TMPDIR/fw.applied"

# 2) DNS 兼容处理
dns_start || { err "DNS 接管失败"; exit 1; }

# 3) 定时任务
task_sync >/dev/null 2>&1 || warn "定时任务同步失败"

# 4) Web 面板（可选）
if is_on "$webui_enabled" && [ -f "$LB_LIB/web.sh" ]; then
    . "$LB_LIB/web.sh"
    web_start >/dev/null 2>&1 || warn "Web 面板启动失败"
fi

logger "网络规则应用完成（模式 $redir_mode）"
exit 0
