#!/bin/sh
# LanBridge - 菜单：代理与系统设置

port_edit() {
    echo "  1. redir_port   （REDIRECT 模式 TCP 劫持端口）当前：$redir_port"
    echo "  2. tproxy_port  （TPROXY 模式端口）当前：$tproxy_port"
    echo "  3. dns_port     （Xray DNS 入站端口）当前：$dns_port"
    echo "  4. socks_port   （SOCKS5 代理端口）当前：$socks_port"
    echo "  5. http_port    （HTTP 代理端口）当前：$http_port"
    echo "  6. api_port     （内部 API/统计端口）当前：$api_port"
    echo "  0. 取消"
    ask _p "请选择要修改的端口" ""
    case "$_p" in
        1) _k=redir_port ;;
        2) _k=tproxy_port ;;
        3) _k=dns_port ;;
        4) _k=socks_port ;;
        5) _k=http_port ;;
        6) _k=api_port ;;
        *) return 1 ;;
    esac
    ask _v "请输入新端口（1024-65535）" "$(cfg_get "$_k")"
    case "$_v" in ''|*[!0-9]*) err "无效端口"; return 1 ;; esac
    [ "$_v" -ge 1024 ] && [ "$_v" -le 65535 ] || { err "端口范围 1024-65535"; return 1; }
    cfg_set "$_k" "$_v"
    green "已设置 $_k=$_v（重启后生效）"
}

menu_settings() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── 系统信息 ──"
        echo "  代理模式：$redir_mode    作用范围：$proxy_scope"
        echo "  IPv6    ：$ipv6_redir   QUIC 阻断（仅 redirect）：$block_quic"
        echo "  日志级别：$log_level    看门狗：$watchdog"
        echo "  安装目录：$CRASHDIR"
        echo "  系统类型：$SYSTYPE（$INIT_TYPE）  防火墙：$FW_BACKEND"
        echo ""
        echo "  1. 代理模式（tproxy/redirect）"
        echo "  2. 代理作用范围（lan/local/both）"
        echo "  3. 修改端口"
        echo "  4. IPv6 透明代理开关"
        echo "  5. redirect 模式阻断 QUIC"
        echo "  6. Docker/虚拟网络容器代理"
        echo "  7. 日志级别"
        echo "  8. 定时任务管理"
        echo "  9. Web 面板开关"
        echo " 10. 恢复默认设置"
        echo " 11. qca-nss-ecm/bridge-nf 兼容修复（默认关，TPROXY 异常才开）当前：$(cfg_get ecm_fix)"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1)
                echo "  1. tproxy(推荐)     2. redirect(仅TCP兜底)"
                ask _m "请选择" ""
                case "$_m" in
                    1) cfg_set redir_mode tproxy ;;
                    2) cfg_set redir_mode redirect ;;
                    *) continue ;;
                esac
                green "已保存（重启后生效）"
                pause
                ;;
            2)
                echo "  1. both   2. lan   3. local"
                ask _m "请选择" ""
                case "$_m" in
                    1) cfg_set proxy_scope both ;;
                    2) cfg_set proxy_scope lan ;;
                    3) cfg_set proxy_scope local ;;
                    *) continue ;;
                esac
                green "已保存（重启后生效）"
                pause
                ;;
            3)
                port_edit
                pause
                ;;
            4)
                if is_on "$(cfg_get ipv6_redir)"; then cfg_set ipv6_redir OFF; else cfg_set ipv6_redir ON; fi
                green "IPv6 透明代理：$(cfg_get ipv6_redir)（重启后生效）"
                pause
                ;;
            5)
                if is_on "$(cfg_get block_quic)"; then cfg_set block_quic OFF; else cfg_set block_quic ON; fi
                green "QUIC 阻断：$(cfg_get block_quic)"
                pause
                ;;
            6)
                echo ""
                echo "  当前 Docker/虚拟网络代理：$(cfg_get vm_redir)"
                echo "  代理网段：$(cfg_get vm_cidrs)"
                echo "  1. 开启   2. 关闭   3. 修改代理网段   0. 返回"
                ask _m "请选择" "0"
                case "$_m" in
                    1) cfg_set vm_redir ON; green "已开启（重启服务后生效）" ;;
                    2) cfg_set vm_redir OFF; green "已关闭（重启服务后生效）" ;;
                    3)
                        ask _v "请输入网段（空格分隔，如 172.17.0.0/16 172.18.0.0/16）" "$(cfg_get vm_cidrs)"
                        [ -n "$_v" ] && cfg_set vm_cidrs "$_v" && green "已保存（重启服务后生效）"
                        ;;
                esac
                reload_if_running
                pause
                ;;
            7)
                echo "  1. warning  2. info  3. debug  4. error  5. none"
                ask _m "请选择" "1"
                case "$_m" in
                    1) cfg_set log_level warning ;;
                    2) cfg_set log_level info ;;
                    3) cfg_set log_level debug ;;
                    4) cfg_set log_level error ;;
                    5) cfg_set log_level none ;;
                    *) continue ;;
                esac
                green "日志级别：$(cfg_get log_level)（重启后生效）"
                pause
                ;;
            8)
                menu_task
                ;;
            9)
                if is_on "$(cfg_get webui_enabled)"; then
                    cfg_set webui_enabled OFF
                    [ -f "$LB_LIB/web.sh" ] && . "$LB_LIB/web.sh" && web_stop
                    green "Web 面板已关闭"
                else
                    ask _p "面板端口" "8889"
                    cfg_set webui_port "$_p"
                    webui_port=$_p
                    [ -f "$LB_LIB/web.sh" ] && . "$LB_LIB/web.sh"
                    if web_start; then
                        cfg_set webui_enabled ON
                        green "Web 面板已开启"
                    else
                        cfg_set webui_enabled OFF
                        err "Web 面板开启失败，已保持关闭（详见上方提示）"
                    fi
                fi
                pause
                ;;
            10)
                confirm "确定恢复默认设置？（节点/订阅/规则保留）" "n" || continue
                cfg_set redir_mode tproxy
                cfg_set proxy_scope both
                cfg_set dns_mode split
                cfg_set routing_mode rule
                cfg_set cn_direct ON
                cfg_set ipv6_redir OFF
                cfg_set block_quic ON
                cfg_set vm_redir ON
                cfg_set ecm_fix OFF
                cfg_set log_level warning
                green "已恢复默认设置（重启后生效）"
                pause
                ;;
            11)
                if is_on "$(cfg_get ecm_fix)"; then
                    cfg_set ecm_fix OFF
                    green "qca-nss-ecm/bridge-nf 兼容修复：已关闭（不会修改系统防火墙/网桥，推荐）"
                else
                    warn "开启后会修改 /etc/init.d/qca-nss-ecm 并关闭 bridge-nf，可能影响 Docker/端口映射；仅 TPROXY 无法上网时使用，停止服务会还原"
                    confirm "确定开启？" "n" || continue
                    cfg_set ecm_fix ON
                    green "兼容修复：已开启（重启服务生效；停止服务自动还原）"
                fi
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}

# 定时任务子菜单
menu_task() {
    while :; do
        menu_clear
        task_show
        echo ""
        echo "  1. 添加自定义任务   2. 删除任务   3. 立即同步   0. 返回"
        ask _c "请选择" "0"
        case "$_c" in
            1)
                ask _sched "cron 表达式（如 0 3 * * *）" "0 3 * * *"
                ask _cmd "执行命令" ""
                [ -z "$_cmd" ] && continue
                task_add "$_sched" "$_cmd" "自定义任务"
                task_sync
                green "已添加并同步"
                pause
                ;;
            2)
                ask _n "任务编号" ""
                task_del "$_n"
                task_sync
                green "已删除"
                pause
                ;;
            3)
                task_sync && green "已同步"
                pause
                ;;
            0|"") return ;;
        esac
    done
}
