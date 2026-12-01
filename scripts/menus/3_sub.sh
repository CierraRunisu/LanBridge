#!/bin/sh
# LanBridge - 菜单：订阅管理

menu_sub() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── 订阅列表 ──"
        _subs=$(list_ids "$SUB_DIR" s)
        if [ -z "$_subs" ]; then
            echo "  （暂无订阅）"
        else
            _i=0
            for _sid in $_subs; do
                _i=$((_i + 1))
                _name=$(sub_field "$_sid" name)
                _cnt=$(sub_field "$_sid" node_count)
                _last=$(sub_field "$_sid" last_update)
                printf '  %2d) %-24s 节点:%-4s 更新:%s\n' "$_i" "${_name:-未命名}" "${_cnt:-0}" "${_last:-从未}"
            done
        fi
        echo ""
        echo "  1. 更新指定订阅"
        echo "  2. 添加订阅"
        echo "  3. 删除订阅"
        echo "  4. 更新全部订阅"
        echo "  5. 设置订阅转换后端（Clash 订阅需要）"
        echo "  6. 设置自动更新间隔"
        echo "  7. 设置订阅是否导入 Clash YAML 分流规则"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1)
                [ -z "$_subs" ] && { warn "没有订阅"; pause; continue; }
                ask _n "订阅编号" ""
                _sid=$(echo "$_subs" | sed -n "${_n}p")
                [ -z "$_sid" ] && continue
                menu_clear
                sub_update "$_sid"
                pause
                ;;
            2)
                menu_clear
                sub_add_interactive
                pause
                ;;
            3)
                [ -z "$_subs" ] && continue
                ask _n "要删除的订阅编号" ""
                _sid=$(echo "$_subs" | sed -n "${_n}p")
                [ -z "$_sid" ] && continue
                confirm "删除订阅会同时删除其导入的节点，确定？" "n" || continue
                sub_delete "$_sid"
                green "已删除订阅 $_sid"
                pause
                ;;
            4)
                menu_clear
                sub_update_all
                pause
                ;;
            5)
                _cur=$(cfg_get sub_converter)
                say "当前订阅转换后端：${_cur:-未设置}"
                say "示例：https://sub.xeton.dev/sub （也可填写自建后端）"
                ask _v "请输入转换后端地址（留空清除）" "$_cur"
                cfg_set sub_converter "$_v"
                green "已保存"
                pause
                ;;
            6)
                say "当前每 ${sub_update_interval:-12} 小时自动更新一次订阅"
                ask _v "请输入间隔小时数（1-168）" "${sub_update_interval:-12}"
                case "$_v" in ''|*[!0-9]*) err "无效数字" ;; *) cfg_set sub_update_interval "$_v"; task_sync >/dev/null 2>&1 ;; esac
                green "已保存并同步定时任务"
                pause
                ;;
            7)
                [ -z "$_subs" ] && { warn "没有订阅"; pause; continue; }
                ask _n "订阅编号" ""
                _sid=$(echo "$_subs" | sed -n "${_n}p")
                [ -z "$_sid" ] && continue
                _cur=$(sub_field "$_sid" import_rules)
                [ -z "$_cur" ] && _cur=OFF
                if is_on "$_cur"; then
                    sub_set_field "$_sid" import_rules OFF
                    rm -f "$RULE_DIR/clash/$_sid.list"
                    green "订阅 $_sid：不再导入 Clash YAML 分流规则（下次更新生效）"
                else
                    sub_set_field "$_sid" import_rules ON
                    green "订阅 $_sid：更新时将导入 Clash YAML 分流规则（需该订阅为 YAML 格式）"
                fi
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}
