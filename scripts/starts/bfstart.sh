#!/bin/sh
# LanBridge - 启动准备：核心/规则库检查、配置生成、配置校验
# 由 start.sh 或开机脚本调用；成功返回 0

CRASHDIR=$(cd "$(dirname "$0")/../.." && pwd)
export CRASHDIR
LB_LIB="$CRASHDIR/scripts/libs"
. "$LB_LIB/common.sh"
. "$LB_LIB/detect.sh"
. "$LB_LIB/store.sh"
. "$LB_LIB/json.sh"
. "$LB_LIB/uri.sh" 2>/dev/null || true
. "$LB_LIB/node.sh" 2>/dev/null || true
. "$LB_LIB/config.sh"
. "$LB_LIB/service.sh"
. "$LB_LIB/core.sh"
. "$LB_LIB/geo.sh"

detect_arch
load_config
detect_systype

logger "启动准备：架构 $ARCH，模式 $redir_mode，系统 $SYSTYPE"

# 0) 互斥检查：ShellCrash/其它透明代理不能与 LanBridge 同时运行
if command -v iptables >/dev/null 2>&1; then
    _sc_rules=$(iptables -t nat -S 2>/dev/null | grep -E 'SS_|ShellCrash|CRASH_' ; iptables -t mangle -S 2>/dev/null | grep -E 'SS_|ShellCrash|CRASH_')
    if [ -n "$_sc_rules" ]; then
        err "检测到 ShellCrash（或其它透明代理）的防火墙规则仍在运行，两个透明代理不能同时启动。"
        echo "  请先执行 ShellCrash 的停止（如：crash 菜单 → 停止服务），再启动 LanBridge。"
        logger "检测到其它透明代理规则，拒绝启动" 31
        exit 1
    fi
fi

# 0) 本地代理端口冲突处理（默认 80/443，被系统占用时回退到 7890/7891）
if port_in_use "$http_port"; then
    _fb_h=7890
    [ "$_fb_h" = "$socks_port" ] && _fb_h=7891
    warn "HTTP 代理端口 $http_port 已被占用，自动改用 $_fb_h（可在设置中修改）"
    logger "端口 $http_port 被占用，http_port 回退为 $_fb_h" 31
    http_port=$_fb_h
    cfg_set http_port "$_fb_h"
fi
if port_in_use "$socks_port" || [ "$socks_port" = "$http_port" ]; then
    _fb_s=7891
    [ "$_fb_s" = "$http_port" ] && _fb_s=7892
    warn "SOCKS 代理端口 $socks_port 不可用，自动改用 $_fb_s（可在设置中修改）"
    logger "端口 $socks_port 不可用，socks_port 回退为 $_fb_s" 31
    socks_port=$_fb_s
    cfg_set socks_port "$_fb_s"
fi

# Report unavailable TUN before startup rather than changing the saved mode.
if [ "$redir_mode" = tun ];then
    if [ ! -c /dev/net/tun ];then have modprobe && modprobe tun >/dev/null 2>&1;fi
    [ -c /dev/net/tun ] || { err "当前固件没有可用的 TUN 设备，代理未启动";exit 1; }
fi

# 2) TPROXY 能力检查
if [ "$redir_mode" = "tproxy" ] || [ "$redir_mode" = "mixed" ]; then
    detect_firewall
    if [ "$HAS_TPROXY" != "1" ]; then
        err "当前内核不支持 xt_TPROXY，无法使用 $redir_mode 模式"
        err "建议在「系统设置」中切换到 redirect 模式"
        exit 1
    fi
fi

# 3) 核心检查/安装
if ! core_ensure; then
    err "Xray 核心不可用，无法启动"
    exit 1
fi
logger "核心版本：$(core_version 2>/dev/null)（$core_zip_type）"

# 4) 规则库（缺失时尝试下载；失败不阻断，但会丢失去 geo 规则）
if ! geo_ready; then
    if ! geo_ensure; then
        warn "规则库不可用，将使用无 geo 规则的精简分流（建议稍后在「更新」菜单重试）"
    fi
fi

# 5) 生成配置
if ! config_generate; then
    err "生成 Xray 配置失败"
    exit 1
fi

# 6) 校验配置
if ! core_test "$CORE_CONF" >"$TMPDIR/.test.log" 2>&1; then
    err "Xray 配置校验失败："
    tail -n 8 "$TMPDIR/.test.log" | sed 's/^/  /'
    exit 1
fi
rm -f "$TMPDIR/.test.log"

# 7) 写运行环境
service_write_env
logger "启动准备完成"
exit 0
