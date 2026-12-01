#!/bin/sh
# LanBridge - 菜单：分流规则与访问控制
# 支持模式：大陆白名单(rule) / GFWlist(gfwlist) / 全局代理(global) / 全局直连(direct)
# 自定义规则优先级最高，可覆盖内置规则（格式见 configs/rules/custom.list）

# ---------- 规则添加向导 ----------
rule_add_wizard() {
    title "添加自定义分流规则"
    echo "  第一步：选择动作"
    echo "   1. 直连（DIRECT，访问大陆/自定义直连）"
    echo "   2. 代理（PROXY，强制走节点）"
    echo "   3. 阻断（BLOCK，拒绝访问）"
    ask _a "请选择" "1"
    case "$_a" in
        1) _act=direct; _actname=直连 ;;
        2) _act=proxy; _actname=代理 ;;
        3) _act=block; _actname=阻断 ;;
        *) return 1 ;;
    esac

    echo ""
    echo "  第二步：选择匹配类型"
    echo "   1. 域名（含子域名，如 google.com）"
    echo "   2. 模糊域名/关键字（包含关键字的域名，如 google）"
    echo "   3. 完整域名（精确匹配，如 www.example.com）"
    echo "   4. IP 或网段（如 1.2.3.4 / 1.2.3.0/24）"
    echo "   5. geosite 分类（如 netflix / openai / telegram）"
    echo "   6. geoip 分类（如 cn / private）"
    echo "   7. 端口（如 25 或 1000-2000）"
    ask _t "请选择" "1"
    case "$_t" in
        1) ask _v "请输入域名（多个用英文逗号分隔）" ""; _cond="domain:$_v" ;;
        2) ask _v "请输入关键字" ""; _cond="keyword:$_v" ;;
        3) ask _v "请输入完整域名" ""; _cond="full:$_v" ;;
        4) ask _v "请输入 IP/网段（多个用英文逗号分隔）" ""; _cond="ip:$_v" ;;
        5) ask _v "请输入 geosite 分类名" ""; _cond="geosite:$_v" ;;
        6) ask _v "请输入 geoip 分类名" ""; _cond="geoip:$_v" ;;
        7) ask _v "请输入端口/端口段" ""; _cond="port:$_v" ;;
        *) return 1 ;;
    esac
    [ -z "${_cond#*:}" ] && { err "匹配内容不能为空"; return 1; }

    rule_add "$_cond $_act"
    green "已添加规则：$_cond → $_actname"
    reload_if_running
}

# ---------- 透明代理端口过滤（类似 ShellCrash 过滤非常用端口） ----------
port_filter_menu() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── 透明代理流量过滤（只代理指定端口）──"
        say "  当前状态：$(cfg_get port_filter)    放行/代理端口：$(cfg_get allow_ports)"
        echo ""
        echo "  1. 启用/关闭端口过滤"
        echo "  2. 添加放行端口"
        echo "  3. 移除指定放行端口"
        echo "  4. 重置默认放行端口（80,443）"
        echo "  5. 重置为旧版放行端口（80,443,8080,8443）"
        echo "  0. 返回"
        echo ""
        ask _pc "请选择" "0"
        case "$_pc" in
            1)
                if is_on "$(cfg_get port_filter)"; then
                    cfg_set port_filter OFF
                    green "端口过滤：已关闭（代理所有端口）"
                else
                    cfg_set port_filter ON
                    green "端口过滤：已开启（只代理放行端口，其它端口直连）"
                fi
                reload_if_running
                pause
                ;;
            2)
                ask _p "要添加的端口（多个用逗号/空格分隔）" ""
                _ap=$(cfg_get allow_ports)
                for _np in $(printf '%s' "$_p" | tr ',' ' '); do
                    case "$_np" in ''|*[!0-9]*) warn "忽略非法端口：$_np"; continue ;; esac
                    [ "$_np" -ge 1 ] 2>/dev/null && [ "$_np" -le 65535 ] 2>/dev/null || { warn "忽略非法端口：$_np"; continue; }
                    case " $_ap " in *" $_np "*) ;; *) _ap="$_ap $_np" ;; esac
                done
                _ap=$(printf '%s' "$_ap" | sed 's/^ *//; s/  */ /g')
                cfg_set allow_ports "$_ap"
                green "放行端口：$_ap"
                reload_if_running
                pause
                ;;
            3)
                ask _p "要移除的端口" ""
                _ap=""
                for _np in $(cfg_get allow_ports | tr ',' ' '); do
                    [ "$_np" = "$_p" ] && continue
                    _ap="$_ap $_np"
                done
                _ap=$(printf '%s' "$_ap" | sed 's/^ *//; s/  */ /g')
                [ -n "$_ap" ] || { err "至少保留一个放行端口"; pause; continue; }
                cfg_set allow_ports "$_ap"
                green "放行端口：$_ap"
                reload_if_running
                pause
                ;;
            4)
                cfg_set allow_ports "80 443"
                cfg_set port_filter ON
                green "已重置：启用端口过滤，放行 80,443（只代理网页）"
                reload_if_running
                pause
                ;;
            5)
                cfg_set allow_ports "80 443 8080 8443"
                cfg_set port_filter ON
                green "已重置为旧版放行端口：80,443,8080,8443"
                reload_if_running
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}


rule_presets() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── 常用分流预设（添加到自定义规则）──"
        echo "  代理：1 Netflix  2 Disney+  3 YouTube  4 Telegram  5 OpenAI"
        echo "  代理：6 Google  7 Twitter/X  8 Spotify  9 游戏平台  10 全部境外"
        echo "  直连：11 苹果中国  12 微软中国  13 游戏中国  14 私有地址  15 全部大陆域名"
        echo "  0. 返回"
        echo ""
        ask _c "请选择" "0"
        case "$_c" in
            1) rule_add "geosite:netflix proxy"; green "已添加 geosite:netflix 代理" ;;
            2) rule_add "geosite:disney proxy"; green "已添加 geosite:disney 代理" ;;
            3) rule_add "geosite:youtube proxy"; green "已添加 geosite:youtube 代理" ;;
            4) rule_add "geosite:telegram proxy"; green "已添加 geosite:telegram 代理" ;;
            5) rule_add "geosite:openai proxy"; green "已添加 geosite:openai 代理" ;;
            6) rule_add "geosite:google proxy"; green "已添加 geosite:google 代理" ;;
            7) rule_add "geosite:twitter proxy"; green "已添加 geosite:twitter 代理" ;;
            8) rule_add "geosite:spotify proxy"; green "已添加 geosite:spotify 代理" ;;
            9) rule_add "geosite:category-games proxy"; green "已添加 geosite:category-games 代理" ;;
            10) rule_add "geosite:geolocation-!cn proxy"; green "已添加全部境外域名代理" ;;
            11) rule_add "geosite:apple-cn direct"; green "已添加苹果中国直连" ;;
            12) rule_add "geosite:microsoft@cn direct"; green "已添加微软中国直连" ;;
            13) rule_add "geosite:category-games@cn direct"; green "已添加游戏中国直连" ;;
            14) rule_add "geoip:private direct"; green "已添加私有地址直连" ;;
            15) rule_add "geosite:cn direct"; green "已添加全部大陆域名直连" ;;
            0|"") return ;;
            *) continue ;;
        esac
        reload_if_running
        pause
    done
}

# ---------- 模式说明 ----------
routing_mode_menu() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  当前路由模式：$(routing_mode_name)"
        echo ""
        echo "  1. 大陆白名单模式（推荐）"
        echo "     大陆域名/IP 直连，其余全部走代理；适合日常使用。"
        echo "  2. GFWlist 模式"
        echo "     仅 GFW 名单内的被墙域名走代理，其余全部直连；省流量。"
        echo "  3. 全局代理模式"
        echo "     所有流量走代理（局域网/私有地址仍直连）。"
        echo "  4. 全局直连模式"
        echo "     全部直连，仅用于调试/临时关闭代理。"
        echo "  0. 返回"
        echo ""
        ask _m "请选择" "0"
        case "$_m" in
            1) cfg_set routing_mode rule; routing_mode=rule ;;
            2) cfg_set routing_mode gfwlist; routing_mode=gfwlist ;;
            3) cfg_set routing_mode global; routing_mode=global ;;
            4) cfg_set routing_mode direct; routing_mode=direct ;;
            *) return ;;
        esac
        green "路由模式已设置为：$(routing_mode_name)"
        reload_if_running
        pause
        return
    done
}

menu_rules() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── 当前分流规则 ──"
        _rules=$(rule_list)
        if [ -z "$_rules" ]; then
            echo "  （无自定义规则）"
        else
            _i=0
            while IFS= read -r _line; do
                _i=$((_i + 1))
                printf '  %2d) %s\n' "$_i" "$_line"
            done <<EOF
$_rules
EOF
        fi
        echo ""
        echo "  路由模式：$(routing_mode_name)"
        echo "  访问控制：$mac_filter_type（MAC），IP 过滤：$(ip_filter_list | wc -l | tr -d ' ') 条"
        echo ""
        echo "  1. 切换路由模式（大陆白名单 / GFWlist / 全局 / 直连）"
        echo "  2. 添加自定义规则（直连域名/模糊域名/直连IP/代理/阻断）"
        echo "  3. 删除规则"
        echo "  4. 常用分流预设"
        echo "  5. 大陆流量直连开关（仅大陆白名单模式生效）"
        echo "  6. MAC 访问控制"
        echo "  7. IP 过滤列表"
        echo "  8. 从 Clash/mihomo YAML 导入分流规则"
        echo "  9. 透明代理端口过滤（只代理网页端口，其它端口直连）"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1) routing_mode_menu ;;
            2) menu_clear; rule_add_wizard; pause ;;
            3)
                [ -z "$_rules" ] && continue
                ask _n "规则编号" ""
                confirm "确定删除第 $_n 条规则？" "n" || continue
                rule_del "$_n"
                green "已删除"
                reload_if_running
                pause
                ;;
            4) rule_presets ;;
            5)
                if is_on "$(cfg_get cn_direct)"; then
                    cfg_set cn_direct OFF
                    green "大陆流量直连：已关闭（仅大陆白名单模式生效）"
                else
                    cfg_set cn_direct ON
                    green "大陆流量直连：已开启"
                fi
                reload_if_running
                pause
                ;;
            6)
                echo ""
                echo "  访问控制类型："
                echo "   1. 关闭"
                echo "   2. 黑名单（列表内设备不代理）"
                echo "   3. 白名单（仅列表内设备代理）"
                ask _m "请选择" "$(cfg_get mac_filter_type)"
                case "$_m" in
                    1) cfg_set mac_filter_type off ;;
                    2) cfg_set mac_filter_type blacklist ;;
                    3) cfg_set mac_filter_type whitelist ;;
                    *) continue ;;
                esac
                green "访问控制类型：$(cfg_get mac_filter_type)（重启服务后生效）"
                echo ""
                echo "  当前 MAC 列表："
                _ml=$(mac_list)
                [ -z "$_ml" ] && echo "  （空）" || echo "$_ml" | cat -n | sed 's/^/  /'
                echo "  1. 添加 MAC   2. 删除 MAC   0. 返回"
                ask _m2 "请选择" "0"
                case "$_m2" in
                    1) ask _mac "请输入 MAC（如 aa:bb:cc:dd:ee:ff）" ""; [ -n "$_mac" ] && mac_add "$_mac" && green "已添加" ;;
                    2) ask _n "编号" ""; _mac=$(mac_list | sed -n "${_n}p"); [ -n "$_mac" ] && mac_del "$_mac" && green "已删除" ;;
                esac
                reload_if_running
                pause
                ;;
            7)
                echo "  当前 IP 过滤列表："
                _il=$(ip_filter_list)
                [ -z "$_il" ] && echo "  （空）" || echo "$_il" | cat -n | sed 's/^/  /'
                echo "  1. 添加 IP/网段   2. 删除   0. 返回"
                ask _m "请选择" "0"
                case "$_m" in
                    1) ask _ip "IP 或网段" ""; [ -n "$_ip" ] && ip_filter_add "$_ip" && green "已添加" ;;
                    2) ask _n "编号" ""; _ip=$(ip_filter_list | sed -n "${_n}p"); [ -n "$_ip" ] && ip_filter_del "$_ip" && green "已删除" ;;
                esac
                reload_if_running
                pause
                ;;
            8)
                menu_clear
                title "从 Clash/mihomo YAML 导入分流规则"
                if ! command -v clash_import_rules >/dev/null 2>&1; then
                    err "clash.sh 解析库未安装（请先更新脚本）"
                    pause
                    continue
                fi
                ask _file "请输入 YAML 文件路径（可上传到 /tmp）" "/tmp/clash.yaml"
                if [ -f "$_file" ]; then
                    _tmp="$TMPDIR/.menurules.$$"
                    _rout=$(clash_import_rules "$_file" "$_tmp" 2>/dev/null)
                    _rcnt=$(printf '%s\n' "$_rout" | grep -v '^$' | wc -l | tr -d ' ')
                    if [ "${_rcnt:-0}" -gt 0 ]; then
                        cat "$_tmp" >>"$RULE_FILE"
                        green "已导入 $_rcnt 条规则到自定义规则（可在列表查看/删除）"
                        reload_if_running
                    else
                        warn "YAML 中没有可转换的分流规则"
                    fi
                    rm -f "$_tmp"
                else
                    err "文件不存在：$_file"
                fi
                pause
                ;;
            9) port_filter_menu ;;
            0|"") return ;;
            *) ;;
        esac
    done
}
