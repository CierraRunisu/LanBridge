#!/bin/sh
# LanBridge - 菜单：DNS 设置

menu_dns() {
    while :; do
        menu_clear
        menu_header
        echo ""
        echo "  ── DNS 设置 ──"
        echo "  模式        ：$dns_mode（split=国内外分流解析，remote=全部走代理）"
        echo "  DNS 引擎    ：${dns_engine:-mosdns}（xray=内置 DoH，mosdns=加密 DNS+缓存）"
        echo "  国内上游    ：$dns_domestic"
        echo "  国外上游    ：$dns_remote"
        echo "  fallback    ：$dns_fallback"
        echo "  查询策略    ：$dns_query_strategy"
        echo "  hosts 条数  ：$(dns_hosts_list | wc -l | tr -d ' ')"
        echo ""
        echo "  1. 切换 DNS 模式"
        echo "  2. 设置国内上游 DNS"
        echo "  3. 设置国外上游 DNS（走代理）"
        echo "  4. 设置 fallback DNS"
        echo "  5. 设置查询策略（IPv4/IPv6）"
        echo "  6. 自定义 hosts"
        echo "  7. 禁用/启用 DNS 缓存"
        echo "  8. 重启服务使 DNS 设置生效"
        echo "  9. 一键抗污染模式（全部 DNS 经代理 DoH 远端解析）"
        echo " 10. 恢复默认 DNS（推荐：国内 Ali/Tencent，国外 CF/Google/OpenDNS）"
        echo " 11. DNS 引擎：Xray 内置 / mosdns（国内/国外加密 DNS + 缓存/乐观缓存）"
        echo " 12. 立即更新 mosdns 域名/IP 规则（自动更新任务默认每日）"
        echo " 13. mosdns 手动设置（缓存/并发/回退/上游/自动更新）"
        echo "  0. 返回主菜单"
        echo ""
        ask _c "请输入数字" ""
        case "$_c" in
            1)
                echo "  1. split  —— 国内域名直连解析，国外域名走代理 DoH（推荐）"
                echo "  2. remote —— 所有 DNS 查询经代理远端解析（抗污染，要求节点支持 UDP）"
                ask _m "请选择" "1"
                case "$_m" in
                    1) cfg_set dns_mode split; dns_mode=split ;;
                    2) cfg_set dns_mode remote; dns_mode=remote ;;
                    *) continue ;;
                esac
                green "DNS 模式：$dns_mode（重启后生效）"
                pause
                ;;
            2)
                ask _v "国内 DNS（https://DoH 或 IP:端口/tcp://，多个用逗号分隔）" "$dns_domestic"
                [ -n "$_v" ] && cfg_set dns_domestic "$_v" && green "已保存"
                pause
                ;;
            3)
                ask _v "国外 DNS（https://DoH 或 IP:端口/tcp://，多个用逗号分隔）" "$dns_remote"
                [ -n "$_v" ] && cfg_set dns_remote "$_v" && green "已保存"
                pause
                ;;
            4)
                ask _v "fallback DNS（https://DoH 或 IP:端口，多个用逗号分隔）" "$dns_fallback"
                [ -n "$_v" ] && cfg_set dns_fallback "$_v" && green "已保存"
                pause
                ;;
            5)
                echo "  1. UseIP（同时 A/AAAA，推荐）"
                echo "  2. UseIPv4（仅 IPv4）"
                echo "  3. UseIPv6（仅 IPv6）"
                ask _m "请选择" "1"
                case "$_m" in
                    1) cfg_set dns_query_strategy UseIP ;;
                    2) cfg_set dns_query_strategy UseIPv4 ;;
                    3) cfg_set dns_query_strategy UseIPv6 ;;
                    *) continue ;;
                esac
                green "查询策略：$(cfg_get dns_query_strategy)"
                pause
                ;;
            6)
                echo "  hosts 列表（格式：域名 IP）："
                _hl=$(dns_hosts_list)
                [ -z "$_hl" ] && echo "  （空）" || echo "$_hl" | cat -n | sed 's/^/  /'
                echo "  1. 添加   2. 删除   0. 返回"
                ask _m "请选择" "0"
                case "$_m" in
                    1)
                        ask _d "域名" ""
                        ask _ip "IP 地址" ""
                        [ -n "$_d" ] && [ -n "$_ip" ] && dns_hosts_add "$_d $_ip" && green "已添加"
                        ;;
                    2)
                        ask _n "编号" ""
                        dns_hosts_del "$_n"
                        green "已删除"
                        ;;
                esac
                reload_if_running
                pause
                ;;
            7)
                if is_on "$(cfg_get dns_disable_cache)"; then
                    cfg_set dns_disable_cache OFF
                    green "DNS 缓存：已启用"
                else
                    cfg_set dns_disable_cache ON
                    green "DNS 缓存：已禁用"
                fi
                pause
                ;;
            8)
                menu_clear
                sh "$CRASHDIR/scripts/start.sh" restart
                pause
                ;;
            9)
                confirm "将把 DNS 模式切换为 remote（全部 DNS 经代理 DoH 解析），确定？" "y" || continue
                cfg_set dns_mode remote
                dns_mode=remote
                [ -n "$(cfg_get dns_remote)" ] || cfg_set dns_remote 'https://1.1.1.1/dns-query,https://dns.google/dns-query'
                green "已切换抗污染模式（重启服务生效）"
                confirm "立即重启服务？" "y" && sh "$CRASHDIR/scripts/start.sh" restart
                pause
                ;;
            10)
                cfg_set dns_mode split
                cfg_set dns_domestic 'https://dns.alidns.com/dns-query,https://doh.pub/dns-query'
                cfg_set dns_remote 'https://cloudflare-dns.com/dns-query,https://dns.google/dns-query,https://doh.opendns.com/dns-query'
                cfg_set dns_fallback 'https://223.5.5.5/dns-query,https://dns.alidns.com/dns-query'
                cfg_set dns_query_strategy UseIP
                green "已恢复默认加密 DNS（split：国内 Ali/Tencent DoH，国外 Cloudflare/Google/OpenDNS DoH）"
                reload_if_running
                pause
                ;;
            11)
                echo ""
                echo "  当前 DNS 引擎：${dns_engine:-mosdns}"
                echo "  1. mosdns（默认：国内/国外加密 DNS + 缓存/乐观缓存 + 规则自动更新）"
                echo "  2. Xray 内置 DoH（备用，排查用）"
                echo "  0. 取消"
                ask _m "请选择" "0"
                case "$_m" in
                    1)
                        if [ ! -x "$CRASHDIR/bin/mosdns" ] || [ ! -s "$CRASHDIR/mosdns/geosite_cn.txt" ]; then
                            err "缺少 mosdns 或 mosdns 规则文件，请使用完整安装包"
                        else
                            cfg_set dns_engine mosdns
                            green "DNS 引擎：mosdns（监听 9995，重启后生效）"
                        fi
                        ;;
                    2)
                        cfg_set dns_engine xray
                        green "DNS 引擎：Xray 内置（重启后生效）"
                        ;;
                    *) continue ;;
                esac
                reload_if_running
                pause
                ;;
            12)
                mosdns_update && green "mosdns 规则更新完成" || err "mosdns 规则更新失败"
                pause
                ;;
            13)
                echo "  适用于 mosdns + split；上游留空使用内置默认。"
                ask _mc "缓存条数（0=关闭，最大 262144）" "${mosdns_cache_size:-65536}"
                ask _ml "乐观缓存秒数（0=关闭，最大 604800）" "${mosdns_lazy_ttl:-86400}"
                ask _mn "上游并发数（1-3）" "${mosdns_concurrent:-2}"
                ask _mf "列表外回退等待毫秒（0-5000）" "${mosdns_fallback_threshold:-800}"
                ask _ma "规则自动更新（ON/OFF）" "${mosdns_auto_update:-ON}"
                echo "  自定义 DoH：HTTPS地址|连接IPv4[:端口]，多个用逗号隔开。"
                echo "  示例：https://dns.alidns.com/dns-query|223.5.5.5"
                ask _md "国内 DoH（直连）" "${mosdns_domestic_upstreams:-}"
                ask _mr "国外 DoH（经节点）" "${mosdns_remote_upstreams:-}"
                if mosdns_settings_write mosdns_cache_size "$_mc" mosdns_lazy_ttl "$_ml" mosdns_concurrent "$_mn" mosdns_fallback_threshold "$_mf" mosdns_auto_update "$_ma" mosdns_domestic_upstreams "$_md" mosdns_remote_upstreams "$_mr"; then
                    load_config
                    green "已保存 mosdns 设置，使用选项 8 重启服务生效"
                else
                    err "参数无效或保存失败，原设置保留"
                fi
                pause
                ;;
            0|"") return ;;
            *) ;;
        esac
    done
}
