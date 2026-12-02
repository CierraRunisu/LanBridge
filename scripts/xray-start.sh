#!/bin/sh
# LanBridge - 服务启停编排（核心 + 防火墙 + DNS + 定时任务）
# 用法：sh start.sh start|stop|restart|status|debug|init|config

CRASHDIR=$(cd "$(dirname "$0")/.." && pwd)
export CRASHDIR
LB_LIB="$CRASHDIR/scripts/libs"

. "$LB_LIB/common.sh"
. "$LB_LIB/detect.sh"
. "$LB_LIB/store.sh"
. "$LB_LIB/json.sh"
. "$LB_LIB/uri.sh" 2>/dev/null || true
. "$LB_LIB/node.sh" 2>/dev/null || true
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

# 环境检测（启动前）
pre_detect() {
    detect_lan
    detect_reserved
    detect_firewall
    detect_dnsmasq
    [ -z "$SYSTYPE" ] && detect_systype
}

# ---------- 启动 ----------
do_start() {
    /bin/sh "$CRASHDIR/scripts/libs/readiness.sh" xray || return 1
    if service_status; then
        yellow "服务已在运行（pid=$(service_pid)）"
        service_show_status
        return 0
    fi
    title "启动 LanBridge"
    # 必须在网络检测/配置生成前恢复上次留下的 DNS（包括重启后 /tmp 丢失）。
    dns_stop || { err "DNS 原配置恢复失败，保留恢复记录并停止启动"; return 1; }
    pre_detect

    # 预清理：防止上次异常退出的残留
    if [ -n "$(cfg_get "runtime_active")" ] || [ -f "$TMPDIR/fw.applied" ]; then
        logger "检测到上次运行残留，先执行清理"
        fw_stop >/dev/null 2>&1
        dns_stop >/dev/null 2>&1
    fi

    # 1. 准备阶段
    export LB_VERBOSE=1
    sh "$CRASHDIR/scripts/starts/bfstart.sh" || {
        err "启动准备失败，服务未启动"
        return 1
    }

    # 2. 启动核心
    export LB_VERBOSE=
    if ! service_start; then
        service_stop >/dev/null 2>&1
        mosdns_stop >/dev/null 2>&1
        return 1
    fi
    # mosdns 在 Xray 之后启动：Xray 已提供 SOCKS，mosdns 的国外 DoH 才能立刻经代理查询
    if mosdns_configured; then
        if ! mosdns_available; then
            err "已选择 mosdns 引擎，但缺少 bin/mosdns 或 mosdns/ 规则文件；请重装完整包，或先切回 Xray DNS：lanbridge dns engine xray"
            service_stop >/dev/null 2>&1
            return 1
        fi
        if ! mosdns_start; then
            err "mosdns 启动失败，服务未启动"
            service_stop >/dev/null 2>&1
            return 1
        fi
    fi

    # 3. 应用网络规则（TUN 模式需要等待接口出现）
    export LB_VERBOSE=1
    if ! sh "$CRASHDIR/scripts/starts/afstart.sh"; then
        err "网络规则应用失败，正在回滚..."
        fw_stop >/dev/null 2>&1
        dns_stop >/dev/null 2>&1
        service_stop >/dev/null 2>&1
        mosdns_stop >/dev/null 2>&1
        return 1
    fi
    export LB_VERBOSE=
    rm -f "$CRASHDIR/.dis_startup"
    cfg_set runtime_active 1
    green "LanBridge 启动成功"
    service_show_status
    return 0
}

# ---------- 停止 ----------
do_stop() {
    title "停止 LanBridge"
    # 标记为用户主动停止，避免看门狗/开机钩子自动拉起
    : >"$CRASHDIR/.dis_startup"
    # 先恢复网络，避免断网
    fw_stop >/dev/null 2>&1 && logger "已清理防火墙/路由规则"
    _stop_dns_rc=0
    dns_stop >/dev/null 2>&1 && logger "已恢复 DNS 设置" || _stop_dns_rc=1
    service_stop
    mosdns_stop >/dev/null 2>&1
    cfg_set runtime_active ''
    rm -f "$TMPDIR/fw.applied"
    if [ "$_stop_dns_rc" != 0 ]; then
        err "DNS 恢复失败，已保留恢复记录；请检查 uci/dnsmasq 后重试 lanbridge stop"
        return 1
    fi
    green "LanBridge 已停止"
    return 0
}

# ---------- 看门狗 ----------
# 仅当已安装开机自启、未主动停止、服务不在运行时拉起
do_watchdog() {
    [ -f "$CRASHDIR/.dis_startup" ] && exit 0
    service_autostart_installed || exit 0
    # mosdns 引擎：Xray 在跑但 mosdns 掉了 → 单独拉起（避免 DNS 全挂）
    if service_status && mosdns_configured && ! mosdns_pid >/dev/null 2>&1; then
        logger "看门狗：mosdns 未运行，尝试拉起"
        mosdns_start >/dev/null 2>&1
    fi
    if service_status; then
        exit 0
    fi
    logger "看门狗：检测到服务未运行，尝试拉起"
    sh "$CRASHDIR/scripts/start.sh" start >>"$LOG_DIR/watchdog.log" 2>&1
}

# ---------- 调试模式 ----------
do_debug() {
    _lvl=${1:-debug}
    pre_detect
    sh "$CRASHDIR/scripts/starts/bfstart.sh" || return 1
    service_stop >/dev/null 2>&1
    fw_stop >/dev/null 2>&1
    say "以 $_lvl 级别在前台运行核心（Ctrl+C 退出）..."
    export XRAY_LOCATION_ASSET="$GEO_DIR"
    "$CORE" run -c "$CORE_CONF"
}

# ---------- 开机初始化 ----------
do_init() {
    sh "$CRASHDIR/scripts/starts/general_init.sh"
}

case "${1:-start}" in
    start) do_start ;;
    stop) do_stop ;;
    restart)
        do_stop && do_start
        ;;
    status) service_show_status ;;
    debug) shift; do_debug "${1:-debug}" ;;
    init) do_init ;;
    watchdog) do_watchdog ;;
    config)
        config_generate && core_test "$CORE_CONF"
        ;;
    config-preview)
        [ -n "$2" ] && [ -f "$3" ] || exit 1
        LB_REMOTE_CANDIDATE=$3
        config_generate "$2" && core_test "$2"
        ;;
    *)
        err "未知指令：$1（可用：start/stop/restart/status/debug/init/watchdog/config）"
        exit 1
        ;;
esac
