#!/bin/sh
# LanBridge - 开机初始化（由 init.d / 开机钩子 / lanbridge.sh init 调用）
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
. "$LB_LIB/core.sh"
. "$LB_LIB/geo.sh"

detect_arch
load_config
detect_systype

mkdir -p "$TMPDIR" "$LOG_DIR"
. "$LB_LIB/web.sh"
. "$LB_LIB/task.sh"
. "$LB_LIB/sub.sh"
if is_on "${webui_enabled:-ON}";then web_start >>"$LOG_DIR/boot.log" 2>&1;fi
mkdir "$TMPDIR/boot-init.lock" 2>/dev/null || exit 0
trap 'rmdir "$TMPDIR/boot-init.lock" 2>/dev/null' EXIT
service_status && exit 0
[ ! -f "$CRASHDIR/.dis_startup" ] || exit 0
sh "$CRASHDIR/scripts/libs/readiness.sh" "${proxy_engine:-xray}" >>"$LOG_DIR/boot.log" 2>&1 || exit 0
_delay=${boot_delay:-30};case "$_delay" in ''|*[!0-9]*) _delay=30;;esac
_delay=$(printf '%s' "$_delay" | sed 's/^0*//');_delay=${_delay:-0}
[ "$_delay" -le 3600 ] || _delay=3600
logger "开机代理延时 $_delay 秒，网页管理已就绪"
while [ "$_delay" -gt 0 ];do
 [ ! -f "$CRASHDIR/.dis_startup" ] || exit 0
 service_status && exit 0
 sleep 1;_delay=$((_delay-1))
done
# Network readiness is bounded and cancellation remains available from the web.
n=0
while ! network_ready && [ "$n" -lt 30 ];do
 [ ! -f "$CRASHDIR/.dis_startup" ] || exit 0
 service_status && exit 0
 sleep 2;n=$((n+1))
done
[ ! -f "$CRASHDIR/.dis_startup" ] || exit 0
sh "$CRASHDIR/scripts/start.sh" start >>"$LOG_DIR/boot.log" 2>&1
