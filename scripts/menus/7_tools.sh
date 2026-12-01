#!/bin/sh
# LanBridge - 菜单：更新、工具与日志

menu_upgrade_core() {
    title "更新 Xray 核心"
    core_info
    echo ""
    echo "  当前版本：$(core_version 2>/dev/null)"
    echo "  1. 更新到最新稳定版（release）"
    echo "  2. 更新到最新测试版（prerelease）"
    echo "  3. 指定版本标签（如 v26.3.27）"
    echo "  4. 从本地文件安装（上传到 /tmp）"
    echo "  0. 取消"
    ask _c "请选择" "1"
    case "$_c" in
        1)
            core_update "" stable && reload_if_running
            ;;
        2)
            confirm "测试版可能不稳定，继续？" "n" || return 0
            core_update "" prerelease && reload_if_running
            ;;
        3)
            ask _v "版本标签" ""
            [ -n "$_v" ] && core_update "$_v" && reload_if_running
            ;;
        4)
            ask _f "本地核心文件路径" "/tmp/xray"
            [ -f "$_f" ] && core_install_local "$_f" && reload_if_running
            ;;
    esac
}

# 本地订阅转换：订阅/直连链接 → Clash/mihomo YAML + 本地 ACL
menu_local_converter() {
    while :; do
        menu_clear
        title "本地订阅转换（→ Clash/mihomo YAML）"
        if ! command -v converter_generate >/dev/null 2>&1; then
            err "converter.sh 未安装（请先更新脚本）"
            pause
            return
        fi
        converter_acl_status
        echo ""
        say "已生成 YAML（Web 面板 /subscribe/ 下）："
        converter_list | sed 's/^/  /'
        echo ""
        echo "  1. 更新 ACL 规则库"
        echo "  2. 输入订阅链接生成 YAML"
        echo "  3. 输入直连节点链接生成 YAML"
        echo "  4. 删除已生成的 YAML"
        echo "  0. 返回"
        ask _c "请输入数字" ""
        case "$_c" in
            1)
                converter_acl_update && converter_acl_webcopy
                pause
                ;;
            2|3)
                ask _name "输出名称（如 mynodes）" "mynodes"
                if [ "$_c" = "2" ]; then
                    ask _subs "订阅链接（多个用空格分隔）" ""
                    [ -z "$_subs" ] && continue
                    _links=''
                else
                    ask _links "节点链接（多个用空格分隔）" ""
                    [ -z "$_links" ] && continue
                    _subs=''
                fi
                confirm "是否内联 ACL 规则（不依赖 Web 面板 /acl/）？" "n" && _inline=1 || _inline=''
                say "生成中..."
                converter_generate --name "$_name" --subs "$_subs" --links "$_links" ${_inline:+--inline}
                pause
                ;;
            4)
                ask _name "要删除的名称（不含 .yaml）" ""
                [ -n "$_name" ] && converter_delete "$_name"
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}

menu_tools() {    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  1. 更新 Xray 核心"
        echo "  2. 更新规则库（geosite/geoip）"
        echo "  3. 更新 LanBridge 脚本"
        echo "  4. 查看日志"
        echo "  5. 环境自检（doctor）"
        echo "  6. 查看生成的 Xray 配置"
        echo "  7. 前台调试运行"
        echo "  8. 查看核心/规则库/配置摘要"
        echo "  9. 本地订阅转换（订阅/链接 → Clash YAML）"
        echo " 10. 更新本地 ACL 规则库"
        echo " 11. 卸载 LanBridge"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1) menu_clear; menu_upgrade_core; pause ;;
            2)
                menu_clear
                title "更新规则库"
                geo_status
                echo ""
                echo "  1. 精简内置版（约 2.6MB，无需联网，推荐小空间设备）"
                echo "  2. 完整版（Loyalsoldier，约 20MB，需要空间/网络）"
                echo "  0. 返回"
                ask _gm "请选择" "1"
                case "$_gm" in
                    1) geo_update lite && reload_if_running ;;
                    2) geo_update full && reload_if_running ;;
                esac
                pause
                ;;
            3)
                menu_clear
                if [ -f "$LB_LIB/update.sh" ]; then
                    . "$LB_LIB/update.sh"
                    script_update
                else
                    err "缺少 update.sh（脚本更新功能未安装）"
                fi
                pause
                ;;
            4)
                menu_clear
                title "管理日志（最近 50 行）"
                tail -n 50 "$LOG_FILE" 2>/dev/null
                echo ""
                title "核心日志（最近 50 行）"
                tail -n 50 "$CORE_LOG" 2>/dev/null
                pause
                ;;
            5)
                menu_clear
                sh "$CRASHDIR/lanbridge.sh" doctor
                pause
                ;;
            6)
                menu_clear
                if [ -f "$CORE_CONF" ]; then
                    title "Xray 配置：$CORE_CONF"
                    cat "$CORE_CONF"
                else
                    warn "配置尚未生成（先启动一次服务）"
                fi
                pause
                ;;
            7)
                menu_clear
                confirm "调试模式会在前台运行核心，按 Ctrl+C 退出，继续？" "n" || continue
                sh "$CRASHDIR/scripts/start.sh" debug "${log_level:-debug}"
                pause
                ;;
            8)
                menu_clear
                config_summary
                echo ""
                geo_status
                echo ""
                core_info
                pause
                ;;
            9)
                menu_clear
                menu_local_converter
                ;;
            10)
                menu_clear
                title "更新本地 ACL 规则库"
                if ! command -v converter_acl_update >/dev/null 2>&1; then
                    err "converter.sh 未安装（请先更新脚本）"
                else
                    converter_acl_update && converter_acl_webcopy
                    echo ""
                    converter_acl_status
                fi
                pause
                ;;
            11)
                if [ -f "$MENU_DIR/0_uninstall.sh" ]; then
                    . "$MENU_DIR/0_uninstall.sh"
                    menu_uninstall
                fi
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}
