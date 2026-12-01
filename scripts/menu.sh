#!/bin/sh
# LanBridge - 交互菜单框架
# 由 lanbridge.sh 在已加载 lib 的环境下调用

MENU_DIR="$CRASHDIR/scripts/menus"
[ -d "$MENU_DIR" ] || MENU_DIR="$CRASHDIR/scripts/menus"

for _m in 1_start 2_node 3_sub 4_rules 5_dns 6_settings 7_tools 0_uninstall; do
    [ -f "$MENU_DIR/$_m.sh" ] && . "$MENU_DIR/$_m.sh"
done

# 清屏（简单可靠）
menu_clear() {
    clear 2>/dev/null || printf '\033[H\033[2J'
}

# 顶部信息栏
menu_header() {
    _ver=$(cat "$CRASHDIR/VERSION" 2>/dev/null)
    _st=$(service_status >/dev/null 2>&1 && printf '\033[32m运行中\033[0m' || printf '\033[31m未运行\033[0m')
    _node=$(config_active_node_name 2>/dev/null)
    _mode=$redir_mode
    echo "=================================================="
    printf "  LanBridge %s  |  状态: %b  |  模式: %s\n" "$_ver" "$_st" "$_mode"
    printf "  节点: %s  |  架构: %s  |  %s\n" "$_node" "$ARCH" "$( [ "$SYSTYPE" = mi_snapshot ] && echo '小米官方系统' || echo "$SYSTYPE")"
    echo "=================================================="
}

# 主菜单
menu_run() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  1. 启动/停止/自启管理"
        echo "  2. 节点管理与测速"
        echo "  3. 订阅管理"
        echo "  4. 分流规则与访问控制"
        echo "  5. DNS 设置"
        echo "  6. 代理与系统设置"
        echo "  7. 更新、工具与日志"
        echo "  8. 运行状态"
        echo "  0. 退出"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1) menu_start ;;
            2) menu_node ;;
            3) menu_sub ;;
            4) menu_rules ;;
            5) menu_dns ;;
            6) menu_settings ;;
            7) menu_tools ;;
            8) menu_clear; service_show_status; pause ;;
            0|q|Q|exit) exit 0 ;;
            *) ;;
        esac
    done
}
