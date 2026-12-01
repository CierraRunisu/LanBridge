#!/bin/sh
# LanBridge - 菜单：卸载

menu_uninstall() {
    title "卸载 LanBridge"
    say "这将："
    say "  1. 停止正在运行的服务"
    say "  2. 移除防火墙/策略路由/DNS 改动"
    say "  3. 移除开机自启、crontab 任务、命令别名"
    say "  4. 删除安装目录 $CRASHDIR（可选保留配置备份）"
    say ""
    confirm "确定要卸载 LanBridge 吗？" "n" || return 0
    confirm "再次确认：卸载后将无法使用透明代理！" "n" || return 0

    say ""
    say "正在停止服务并恢复网络..."
    sh "$CRASHDIR/scripts/start.sh" stop >/dev/null 2>&1
    # 兜底清理（即使 start.sh 不可用也尝试）
    [ -f "$CRASHDIR/scripts/starts/fw_stop.sh" ] && sh "$CRASHDIR/scripts/starts/fw_stop.sh" >/dev/null 2>&1

    say "移除开机自启..."
    service_autostart_remove >/dev/null 2>&1

    say "清理定时任务..."
    task_remove_all >/dev/null 2>&1

    say "清理命令别名与环境变量..."
    service_remove_profile >/dev/null 2>&1

    # 备份配置
    _keep='n'
    confirm "是否保留配置备份？" "y" && _keep='y'
    _bak=""
    if [ "$_keep" = "y" ]; then
        _bak="/data/lanbridge-backup-$(date +%Y%m%d%H%M).tar.gz"
        if have tar; then
            tar -czf "$_bak" -C "$(dirname "$CRASHDIR")" "$(basename "$CRASHDIR")/configs" 2>/dev/null && \
                green "配置已备份到：$_bak"
        fi
    fi

    say "删除安装目录..."
    cd /
    case "$CRASHDIR" in /|/etc|/usr|/bin|/sbin|/lib|/mnt|/data|/opt|'') err "拒绝删除系统目录";return 1;;esac
    [ -f "$CRASHDIR/VERSION" ] && [ -f "$CRASHDIR/scripts/start.sh" ] || { err "无法确认岚桥安装目录";return 1; }
    rm -rf "$CRASHDIR"
    rm -f /tmp/LanBridge/.lat_*.json 2>/dev/null

    say ""
    green "LanBridge 已卸载完成"
    [ -n "$_bak" ] && say "配置备份：$_bak"
    say "如需恢复网络，可重启路由器。"
    say ""
    pause
    exit 0
}
