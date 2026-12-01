#!/bin/sh
# LanBridge - 菜单：启动/停止/自启管理

menu_start() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  1. 启动服务"
        echo "  2. 停止服务"
        echo "  3. 重启服务"
        echo "  4. 查看运行状态"
        echo "  5. 安装/修复开机自启"
        echo "  6. 移除开机自启"
        echo "  7. 设置代理模式（tproxy/redirect）"
        echo "  8. 设置代理作用范围"
        echo "  9. 看门狗开关"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1)
                menu_clear
                sh "$CRASHDIR/scripts/start.sh" start
                pause
                ;;
            2)
                confirm "确定停止 LanBridge？（停止后网络将恢复正常直连）" "n" || continue
                menu_clear
                sh "$CRASHDIR/scripts/start.sh" stop
                pause
                ;;
            3)
                menu_clear
                sh "$CRASHDIR/scripts/start.sh" restart
                pause
                ;;
            4)
                menu_clear
                service_show_status
                pause
                ;;
            5)
                service_autostart_install
                green "开机自启已安装/修复"
                pause
                ;;
            6)
                confirm "确定移除开机自启？" "n" || continue
                service_autostart_remove
                green "开机自启已移除"
                pause
                ;;
            7)
                echo ""
                echo "  当前模式：$redir_mode"
                echo "  1. tproxy   —— TPROXY 模式，TCP+UDP 全代理（BE10000 推荐）"
                echo "  2. redirect —— REDIRECT 模式，仅 TCP，兼容性兜底"
                echo "  0. 取消"
                ask _m "请选择" ""
                case "$_m" in
                    1) cfg_set redir_mode tproxy; redir_mode=tproxy ;;
                    2) cfg_set redir_mode redirect; redir_mode=redirect ;;
                    *) continue ;;
                esac
                green "代理模式已设置为：$redir_mode（重启服务后生效）"
                confirm "是否立即重启服务使其生效？" "y" && sh "$CRASHDIR/scripts/start.sh" restart
                pause
                ;;
            8)
                echo ""
                echo "  1. both   —— 局域网设备 + 路由器本机"
                echo "  2. lan    —— 仅局域网设备"
                echo "  3. local  —— 仅路由器本机"
                ask _s "请选择" "1"
                case "$_s" in
                    1) cfg_set proxy_scope both; proxy_scope=both ;;
                    2) cfg_set proxy_scope lan; proxy_scope=lan ;;
                    3) cfg_set proxy_scope local; proxy_scope=local ;;
                    *) continue ;;
                esac
                green "作用范围已设置为：$proxy_scope"
                confirm "重启服务生效？" "y" && sh "$CRASHDIR/scripts/start.sh" restart
                pause
                ;;
            9)
                if is_on "$(cfg_get watchdog)"; then
                    cfg_set watchdog OFF
                    green "看门狗已关闭"
                else
                    cfg_set watchdog ON
                    green "看门狗已开启（每 5 分钟检查一次服务状态）"
                fi
                task_sync >/dev/null 2>&1
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}
