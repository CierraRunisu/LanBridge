#!/bin/sh
# LanBridge - Xray 配置生成器
# 依赖：common.sh（路径/配置）、json.sh（JSON 辅助）、detect.sh（能力）、store.sh（节点/规则）
# 输出：$CORE_CONF（默认 /tmp/LanBridge/config.json）

# ---------- 内部工具 ----------

# 当前是否启用负载均衡（至少 2 个节点且配置开启）
_balancer_active() {
    is_on "$balancer" || return 1
    _cnt=0
    for _i in $(config_node_ids); do _cnt=$((_cnt + 1)); done
    [ "$_cnt" -ge 2 ]
}

# 与上游 DNS 的 local 模式转换：
#   https://(DoH) -> https+local://；UDP 使用 address/port 对象及 dns-local 路由；
#   tcp:// -> tcp+local://；纯 IP:端口 -> tcp+local://；IPv6 -> tcp+local://[v6]:53
_to_local_dns() {
    case "$1" in
        https://*) echo "https+local://${1#https://}" ;;
        tls://*|tls+local://*) return 1 ;;
        http://*) echo "${1#http://}" ;;
        tcp://*) echo "tcp+local://${1#tcp://}" ;;
        *://*) echo "$1" ;;
        \[*\]:*) echo "tcp+local://$1" ;;
        \[*\]) echo "tcp+local://$1:53" ;;
        *:*:*) echo "tcp+local://[$1]:53" ;;
        *:*[0-9]) echo "tcp+local://$1" ;;
        *) echo "tcp+local://$1:53" ;;
    esac
}

# 使用 JSON 转义后输出双引号字符串
_q() { printf '"%s"' "$(json_escape "$1")"; }

# Xray classic UDP DNS 用 address + port，不能把 udp:// 当成主机名。
_dns_address_fields() {
    # 无 scheme 的国外 IP[:port] 同样是 classic UDP 对象。
    case "$1" in *://*) ;; *) [ "${2:-}" = local ] || set -- "udp://$1" "${2:-}" ;; esac
    case "$1" in
        udp://*)
            _du_hp=${1#udp://}; _du_port=53
            case "$_du_hp" in
                \[*\]:*) _du_host=${_du_hp%]:*}; _du_host=${_du_host#\[}; _du_port=${_du_hp##*:} ;;
                \[*\]) _du_host=${_du_hp#\[}; _du_host=${_du_host%\]} ;;
                *:*:*) _du_host=$_du_hp ;;
                *:*) _du_host=${_du_hp%:*}; _du_port=${_du_hp##*:} ;;
                *) _du_host=$_du_hp ;;
            esac
            [ -n "$_du_host" ] || return 1
            case "$_du_port" in ''|*[!0-9]*) return 1 ;; esac
            [ "$_du_port" -ge 1 ] && [ "$_du_port" -le 65535 ] || return 1
            _du_port=$(printf '%s' "$_du_port" | awk '{printf "%d", $1}')
            printf '"address": %s, "port": %s' "$(_q "$_du_host")" "$_du_port"
            [ "${2:-}" != local ] || printf ', "tag": "dns-local"'
            ;;
        *)
            _du_addr=$1
            if [ "${2:-}" = local ]; then _du_addr=$(_to_local_dns "$1") || return 1; fi
            printf '"address": %s' "$(_q "$_du_addr")"
            ;;
    esac
}

# mosdns 引擎是否生效（remote 模式仍由 Xray 全代理 DNS 处理）
. "$CRASHDIR/scripts/libs/dnsproxy.sh"

_mosdns_cfg_on() {
    lb_dnsproxy_enabled && return 1
    [ "${dns_engine:-mosdns}" = "mosdns" ] || return 1
    [ "${dns_mode:-split}" != "remote" ] || return 1
    return 0
}

# 逗号分隔列表转 JSON 数组
_arr() {
    _vals=$1
    printf '['
    echo "$_vals" | awk -F',' '{
        for (i = 1; i <= NF; i++) {
            v = $i
            gsub(/^[ \t]+|[ \t]+$/, "", v)
            if (v == "") continue
            gsub(/\\/, "\\\\", v); gsub(/"/, "\\\"", v)
            printf "%s\"%s\"", (n++ ? "," : ""), v
        }
    }'
    printf ']'
}

# 单值/逗号列表转 JSON 数组
_val_arr() { _arr "$1"; }

# ---------- DNS ----------
_gen_dns() {
    if lb_dnsproxy_enabled; then
        printf '  "dns": {"servers":["tcp+local://127.0.0.1:15153"],"disableCache":true},\n'
        return 0
    fi
    _hosts=$(_gen_dns_hosts)
    _servers="$TMPDIR/.dns_servers.$$"
    : >"$_servers"

    # mosdns 引擎：Xray DNS 只做本地转发，分流/防污染/缓存全部由 mosdns:9995 完成
    if _mosdns_cfg_on; then
        _qs=${dns_query_strategy:-UseIP}
        case "$_qs" in UseIP | UseIPv4 | UseIPv6 | UseSystem) ;; *) _qs=UseIP ;; esac
        if is_on "$dns_disable_cache"; then _dc=true; else _dc=false; fi
        printf '  "dns": {\n'
        printf '    "tag": "dns-module",\n'
        [ -n "$_hosts" ] && printf '    "hosts": %s,\n' "$_hosts"
        printf '    "servers": [\n'
        # Xray v26 的 DNS server 不支持 udp+local scheme；mosdns 同时提供 TCP。
        printf '      {"address": %s}\n' "$(_q "tcp+local://127.0.0.1:${mosdns_port:-9995}")"
        printf '    ],\n'
        printf '    "queryStrategy": %s,\n' "$(_q "$_qs")"
        printf '    "disableCache": %s\n' "$_dc"
        printf '  },\n'
        rm -f "$_servers"
        return 0
    fi

    if [ "$dns_mode" = "remote" ]; then
        # 远端解析模式：仅需 bootstrap DNS（直连），客户端 DNS 走代理
        for _a in $(echo "$dns_domestic" | tr ',' ' '); do
            _fields=$(_dns_address_fields "$_a" local) || return 1
            printf '{%s}\n' "$_fields" >>"$_servers"
        done
    else
        # split 模式：国内域名本地直连解析，国外域名经代理 DoH 解析
        for _a in $(echo "$dns_domestic" | tr ',' ' '); do
            _fields=$(_dns_address_fields "$_a" local) || return 1
            printf '{%s, "domains": ["geosite:cn", "geosite:private"], "skipFallback": true, "timeoutMs": 3000}\n' "$_fields" >>"$_servers"
        done
        _first=1
        for _a in $(echo "$dns_remote" | tr ',' ' '); do
            _fields=$(_dns_address_fields "$_a") || return 1
            if [ -n "$_first" ]; then
                printf '{%s, "domains": ["geosite:geolocation-!cn"], "skipFallback": true, "timeoutMs": 4000}\n' "$_fields" >>"$_servers"
                _first=''
            else
                printf '{%s, "timeoutMs": 4000}\n' "$_fields" >>"$_servers"
            fi
        done
        for _a in $(echo "$dns_fallback" | tr ',' ' '); do
            _fields=$(_dns_address_fields "$_a") || return 1
            printf '{%s, "timeoutMs": 3000}\n' "$_fields" >>"$_servers"
        done
        # 最终兜底：本地直连 DoH（避免部分 ISP 封 TCP/UDP 53，比 tcp+local://IP:53 稳）
        _final=$(_to_local_dns "https://223.5.5.5/dns-query")
        printf '%s\n' "$(_q "$_final")" >>"$_servers"
    fi

    _qs=${dns_query_strategy:-UseIP}
    case "$_qs" in UseIP|UseIPv4|UseIPv6|UseSystem) ;; *) _qs=UseIP ;; esac
    if is_on "$dns_disable_cache"; then _dc=true; else _dc=false; fi

    printf '  "dns": {\n'
    printf '    "tag": "dns-module",\n'
    [ -n "$_hosts" ] && printf '    "hosts": %s,\n' "$_hosts"
    printf '    "servers": [\n'
    join_json_lines "$_servers" '      '
    printf '    ],\n'
    printf '    "queryStrategy": %s,\n' "$(_q "$_qs")"
    printf '    "disableCache": %s\n' "$_dc"
    printf '  },\n'
    rm -f "$_servers"
}

# DNS hosts：
#   - 内置 DoH 域名的 bootstrap 映射（Xray 先按 hosts 得到 IP，避免解析 DNS 服务器域名时死循环）
#   - configs/dns_hosts.list（每行 "域名 IP"，用户条目在后，重复时后者优先）
_gen_dns_hosts() {
    _f="$CRASHDIR/configs/dns_hosts.list"
    _tmp="$TMPDIR/.dns_hosts.$$"
    {
        cat <<'EOF'
dns.alidns.com 223.5.5.5
doh.pub 1.12.12.12
cloudflare-dns.com 1.1.1.1
dns.google 8.8.8.8
doh.opendns.com 146.112.41.2
EOF
        [ -f "$_f" ] && cat "$_f"
    } >"$_tmp"
    jhosts_from_file "$_tmp"
    rm -f "$_tmp"
}

# ---------- 入站 ----------
_gen_inbounds() {
    _sniff='{"enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true}'
    is_on "${sniffing:-ON}" || _sniff='{"enabled":false}' 
    _if="$TMPDIR/.inbounds.$$"
    : >"$_if"

    # 透明代理入站
    case "$redir_mode" in
        tun)
            if is_on "$ipv6_redir"; then
                _gw="$(printf '%s' "$tun_gateway"), $(printf '%s' "$tun_gateway6")"
            else
                _gw="$tun_gateway"
            fi
            _gw_arr=$(echo "$_gw" | awk -F',' '{for(i=1;i<=NF;i++){gsub(/^[ \t]+|[ \t]+$/,"",$i); printf "%s\"%s\"", (i>1?",":""), $i}}')
            printf '{"tag": "tun-in", "protocol": "tun", "settings": {"name": %s, "mtu": %s, "gateway": [%s], "autoOutboundsInterface": "auto"}, "sniffing": %s}\n' \
                "$(_q "$tun_name")" "$tun_mtu" "$_gw_arr" "$_sniff" >>"$_if"
            ;;
        redirect)
            printf '{"tag": "redir-in", "listen": "0.0.0.0", "port": %s, "protocol": "dokodemo-door", "settings": {"network": "tcp", "followRedirect": true}, "sniffing": %s}\n' \
                "$redir_port" "$_sniff" >>"$_if"
            ;;
        tproxy)
            printf '{"tag": "tproxy-in", "listen": "0.0.0.0", "port": %s, "protocol": "dokodemo-door", "settings": {"network": "tcp,udp", "followRedirect": true}, "streamSettings": {"sockopt": {"tproxy": "tproxy"}}, "sniffing": %s}\n' \
                "$tproxy_port" "$_sniff" >>"$_if"
            ;;
        mixed)
            printf '{"tag": "redir-in", "listen": "0.0.0.0", "port": %s, "protocol": "dokodemo-door", "settings": {"network": "tcp", "followRedirect": true}, "sniffing": %s}\n' \
                "$redir_port" "$_sniff" >>"$_if"
            printf '{"tag": "tproxy-in", "listen": "0.0.0.0", "port": %s, "protocol": "dokodemo-door", "settings": {"network": "udp", "followRedirect": true}, "streamSettings": {"sockopt": {"tproxy": "tproxy"}}, "sniffing": %s}\n' \
                "$tproxy_port" "$_sniff" >>"$_if"
            ;;
    esac

    # DNS 入站（iptables 把 53 重定向到这里）
    if lb_dnsproxy_enabled; then
        _dns_in_net="tcp,udp"
        _dns_in_addr="127.0.0.1"
        _dns_in_port=15154
        printf '{"tag":"dnsproxy-relay","listen":"::","port":15155,"protocol":"dokodemo-door","settings":{"network":"tcp,udp","followRedirect":true},"streamSettings":{"sockopt":{"tproxy":"tproxy"}}}\n' >>"$_if"
    elif [ "$dns_mode" = "remote" ]; then
        _dns_in_net="tcp,udp"
        _dns_in_addr="8.8.8.8"
        _dns_in_port=53
    else
        _dns_in_net="tcp,udp"
        _dns_in_addr="1.1.1.1"
        _dns_in_port=53
    fi
    printf '{"tag": "dns-in", "listen": "0.0.0.0", "port": %s, "protocol": "dokodemo-door", "settings": {"address": %s, "port": %s, "network": %s}}\n' \
        "$dns_port" "$(_q "$_dns_in_addr")" "$_dns_in_port" "$(_q "$_dns_in_net")" >>"$_if"

    # mosdns 引擎不需要额外 Xray 入站：国内/国外 DNS 都由 mosdns 自己发起
    # （国内 DoH 直连，国外 DoH 经本地 SOCKS 走节点）

    # SOCKS / HTTP 代理入站（供局域网设备或本机程序使用）
    if scope_lan; then _listen="0.0.0.0"; else _listen="127.0.0.1"; fi
    printf '{"tag": "socks-in", "listen": %s, "port": %s, "protocol": "socks", "settings": {"auth": "noauth", "udp": true}, "sniffing": %s}\n' \
        "$(_q "$_listen")" "$socks_port" "$_sniff" >>"$_if"
    printf '{"tag": "http-in", "listen": %s, "port": %s, "protocol": "http", "settings": {"allowTransparent": false}, "sniffing": %s}\n' \
        "$(_q "$_listen")" "$http_port" "$_sniff" >>"$_if"

    printf '  "inbounds": [\n'
    join_json_lines "$_if" '    '
    printf '  ],\n'
    rm -f "$_if"
}

# ---------- 出站 ----------
_gen_outbounds() {
    _of="$TMPDIR/.outbounds.$$"
    : >"$_of"

    # 直连出站：带 out_mark 防止被本机规则再次劫持
    printf '{"tag": "direct", "protocol": "freedom", "settings": {}, "streamSettings": {"sockopt": {"mark": %s, "domainStrategy": "UseIP"}}}\n' \
        "$OUT_MARK_DEC" >>"$_of"
    # 阻断出站
    printf '{"tag": "block", "protocol": "blackhole", "settings": {}}\n' >>"$_of"
    # DNS 出站（split 模式使用）
    printf '{"tag": "dns-out", "protocol": "dns", "settings": {}}\n' >>"$_of"

    # 代理节点出站
    NODE_MARK_DEC=$OUT_MARK_DEC
    NODE_DNSPROXY_USE_IP=
    if lb_dnsproxy_enabled; then NODE_DNSPROXY_USE_IP=1; fi
    export NODE_MARK_DEC NODE_DNSPROXY_USE_IP
    _remote_node_ids=''
    if ! /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" enabled;then
        _remote_node_ids=$(lua "$CRASHDIR/scripts/libs/remote-access.lua" "$CRASHDIR" node-ids "${LB_REMOTE_CANDIDATE:-}") || return 1
    fi
    for _id in $( { config_node_ids;lua "$CRASHDIR/scripts/libs/device-policies.lua" "$CRASHDIR" ids;printf '%s\n' "$_remote_node_ids"; } | sort -u); do
        _ob=$(node_outbound_json "$_id") || {
            unset NODE_MARK_DEC
            err "生成节点 $_id 出站配置失败"
            return 1
        }
        [ -n "$_ob" ] && printf '%s\n' "$_ob" >>"$_of"
    done
    unset NODE_MARK_DEC NODE_DNSPROXY_USE_IP

    printf '  "outbounds": [\n'
    join_json_lines "$_of" '    '
    printf '  ]'
    rm -f "$_of"
}

# ---------- 路由规则 ----------
# 生成一条自定义规则
_rule_json() {
    _cond=$1
    _action=$2
    _key=''
    _vals=''
    case "$_cond" in
        domain:*)
            _key=domain
            _vals=$(echo "${_cond#domain:}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%sdomain:%s",(n++?",":""),v}}')
            ;;
        full:*)
            _key=domain
            _vals=$(echo "${_cond#full:}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%sfull:%s",(n++?",":""),v}}')
            ;;
        regexp:*)
            _key=domain
            _vals=$(echo "${_cond#regexp:}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%sregexp:%s",(n++?",":""),v}}')
            ;;
        keyword:*)
            _key=domain
            _vals=$(echo "${_cond#keyword:}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%skeyword:%s",(n++?",":""),v}}')
            ;;
        geosite:*)
            _key=domain
            _vals=$(echo "${_cond#geosite:}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%sgeosite:%s",(n++?",":""),v}}')
            ;;
        ip:*)
            _key=ip
            _vals=${_cond#ip:}
            ;;
        geoip:*)
            _key=ip
            _vals=$(echo "${_cond#geoip:}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%sgeoip:%s",(n++?",":""),v}}')
            ;;
        port:*)
            _key=port
            _vals=${_cond#port:}
            ;;
        *)
            _key=domain
            _vals=$(echo "$_cond" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%sdomain:%s",(n++?",":""),v}}')
            ;;
    esac

    # 目标（片段，不含外层大括号）
    case "$_action" in
        direct) _target='"outboundTag": "direct"' ;;
        block) _target='"outboundTag": "block"' ;;
        node:*) _target='"outboundTag": "node_'"${_action#node:}"'"' ;;
        proxy|'') _target=$(_proxy_target_rule) ;;
        *) _target=$(_proxy_target_rule) ;;
    esac

    if [ "$_key" = "port" ]; then
        # 端口规则：值为字符串
        printf '{"type": "field", "port": %s, %s}' "$(_q "$_vals")" "$_target"
    else
        printf '{"type": "field", "%s": %s, %s}' "$_key" "$(_val_arr "$_vals")" "$_target"
    fi
}

# 代理目标规则片段（出站 tag 或负载均衡 tag；不含外层大括号）
_proxy_target_rule() {
    if _balancer_active; then
        printf '"balancerTag": "auto"'
    else
        _n=$(config_node_ids | head -n 1)
        printf '"outboundTag": "node_%s"' "$_n"
    fi
}

_gen_routing() {
    _geo_ok=0
    [ -f "$GEO_DIR/geosite.dat" ] && [ -f "$GEO_DIR/geoip.dat" ] && _geo_ok=1
    _rf="$TMPDIR/.rules.$$"
    : >"$_rf"

    # 1. DNS 规则：国内 classic UDP 明确直连，与国外 dns-module 分开。
    printf '{"type": "field", "inboundTag": ["dns-local"], "outboundTag": "direct"}\n' >>"$_rf"
    if lb_dnsproxy_enabled; then
        printf '{"type":"field","inboundTag":["dnsproxy-relay"],%s}\n' "$(_proxy_target_rule)" >>"$_rf"
        printf '{"type":"field","inboundTag":["dns-in"],"outboundTag":"direct"}\n' >>"$_rf"
    elif _mosdns_cfg_on; then
        # 客户端 DNS → Xray dns-out → 本机 mosdns:9995
        printf '{"type": "field", "inboundTag": ["dns-in"], "outboundTag": "dns-out"}\n' >>"$_rf"
        if [ "$_geo_ok" = "1" ]; then
            printf '{"type": "field", "inboundTag": ["dns-module"], "ip": ["geoip:private"], "outboundTag": "direct"}\n' >>"$_rf"
        fi
    elif [ "$dns_mode" = "remote" ]; then
        printf '{"type": "field", "inboundTag": ["dns-in"], %s}\n' "$(_proxy_target_rule)" >>"$_rf"
    else
        printf '{"type": "field", "inboundTag": ["dns-in"], "outboundTag": "dns-out"}\n' >>"$_rf"
        # 指向本机/局域网（如 AdGuardHome 127.0.0.1:5053）的 DNS 查询必须直连，不能经代理
        if [ "$_geo_ok" = "1" ]; then
            printf '{"type": "field", "inboundTag": ["dns-module"], "ip": ["geoip:private"], "outboundTag": "direct"}\n' >>"$_rf"
        fi
        # dns 模块向国外 DoH 发起的查询走代理
        printf '{"type": "field", "inboundTag": ["dns-module"], %s}\n' "$(_proxy_target_rule)" >>"$_rf"
    fi

    # 2. 私有/保留地址直连
    if [ "$_geo_ok" = "1" ]; then
        printf '{"type": "field", "ip": ["geoip:private"], "outboundTag": "direct"}\n' >>"$_rf"
    fi

    lua "$CRASHDIR/scripts/libs/device-policies.lua" "$CRASHDIR" xray >>"$_rf" || return 1

    # 3. 自定义规则（顺序优先）
    _has_geo_custom=0
    while IFS= read -r _line; do
        [ -z "$_line" ] && continue
        case "$_line" in \#*) continue ;; esac
        # shellcheck disable=SC2086
        set -- $_line
        _cond=$1
        _act=${2:-proxy}
        case "$_cond" in
            geosite:*|geoip:*)
                [ "$_geo_ok" = "1" ] || { logger "规则库缺失，跳过规则：$_line"; continue; }
                ;;
        esac
        _rj=$(_rule_json "$_cond" "$_act") && printf '%s\n' "$_rj" >>"$_rf"
    done <<EOF
$(rule_list)
EOF

    # 4. 按路由模式生成预设规则
    case "$routing_mode" in
        rule)
            # 大陆白名单模式：大陆域名/IP 直连，其余走代理
            if is_on "$cn_direct" && [ "$_geo_ok" = "1" ]; then
                printf '{"type": "field", "domain": ["geosite:cn"], "outboundTag": "direct"}\n' >>"$_rf"
                printf '{"type": "field", "ip": ["geoip:cn"], "outboundTag": "direct"}\n' >>"$_rf"
            fi
            ;;
        gfwlist)
            # GFWlist 模式：仅 GFW 名单域名走代理，其余直连
            if [ "$_geo_ok" = "1" ]; then
                _gfw_domains=$(echo "${gfw_tags:-gfw,greatfire}" | awk -F',' '{for(i=1;i<=NF;i++){v=$i;gsub(/^[ \t]+|[ \t]+$/,"",v); if(v!="")printf "%s\"geosite:%s\"",(n++?",":""),v}}')
                printf '{"type": "field", "domain": [%s], %s}\n' "$_gfw_domains" "$(_proxy_target_rule)" >>"$_rf"
            fi
            ;;
        returnhome)
            if [ "$_geo_ok" = 1 ]; then
                printf '{"type":"field","domain":["geosite:cn"],%s}\n' "$(_proxy_target_rule)" >>"$_rf"
                printf '{"type":"field","ip":["geoip:cn"],%s}\n' "$(_proxy_target_rule)" >>"$_rf"
            fi
            ;;
        global|direct)
            # 全局代理 / 全局直连：不加预设（自定义规则仍优先生效）
            ;;
    esac

    # 5. 默认规则
    case "$routing_mode" in
        direct|returnhome) _def='"outboundTag": "direct"' ;;
        gfwlist) _def='"outboundTag": "direct"' ;;
        global) _def=$(_proxy_target_rule) ;;
        *) _def=$(_proxy_target_rule) ;;
    esac
    printf '{"type": "field", "network": "tcp,udp", %s}\n' "$_def" >>"$_rf"

    printf '  "routing": {\n'
    printf '    "domainStrategy": "AsIs",\n'
    printf '    "rules": [\n'
    join_json_lines "$_rf" '      '
    if _balancer_active; then
        _strat=${balancer_strategy:-leastPing}
        case "$_strat" in leastPing|random) ;; *) _strat=leastPing ;; esac
        printf '    ],\n'
        printf '    "balancers": [\n'
        printf '      {"tag": "auto", "selector": ["node_"], "strategy": {"type": %s}}\n' "$(_q "$_strat")"
        printf '    ]\n'
    else
        printf '    ]\n'
    fi
    printf '  }'
    rm -f "$_rf"
}

# ---------- 可观测性 / 统计 ----------
_gen_api() {
    printf '  "api": {"tag": "api", "listen": "127.0.0.1:%s", "services": ["HandlerService", "StatsService"]},\n' "$api_port"
    printf '  "stats": {},\n'
    printf '  "policy": {"system": {"statsInboundUplink": true, "statsInboundDownlink": true}},\n'
}

_gen_observatory() {
    _balancer_active || return 0
    [ "${balancer_strategy:-leastPing}" = "leastPing" ] || return 0
    printf '  ,"observatory": {"subjectSelector": ["node_"], "probeUrl": "https://www.gstatic.com/generate_204", "probeInterval": "5m", "enableConcurrency": true}\n'
}

# ---------- 汇总 ----------
config_generate() {
    _out=${1:-$CORE_CONF}
    mkdir -p "$TMPDIR" 2>/dev/null

    # 内置核心没有 DoT 实现，禁止生成看似校验通过但实际无法查询的地址。
    case ",$dns_domestic,$dns_remote,$dns_fallback," in
        *tls://*|*tls+local://*) err "当前 Xray 不支持 DoT（tls://），请使用 DoH（https://）"; return 1 ;;
    esac
    for _dns_check in $(printf '%s' "$dns_domestic,$dns_remote,$dns_fallback" | tr ',' ' '); do
        _dns_address_fields "$_dns_check" >/dev/null || { err "DNS 地址或端口无效"; return 1; }
    done

    # 校验节点
    _ids=$(config_node_ids)
    if [ -z "$_ids" ]; then
        err "没有可用节点，请先添加节点并选中（菜单：节点管理）"
        return 1
    fi
    _valid_ids=''
    for _id in $_ids; do
        if node_validate "$_id" >/dev/null 2>&1; then
            _valid_ids="$_valid_ids $_id"
        elif _balancer_active; then
            logger "跳过无效节点：$_id" 31
        else
            node_validate "$_id" 2>/dev/null | head -n 1 | sed 's/^/  /' >&2
            err "当前节点无效，请重新选择或修复节点"
            return 1
        fi
    done
    _valid_ids=$(echo "$_valid_ids" | sed 's/^ //')
    [ -z "$_valid_ids" ] && { err "没有有效节点可用于生成配置"; return 1; }

    _tmp="$_out.tmp.$$"
    (
        printf '{\n'
        case "$log_level" in
            debug|info|warning|error|none) _ll=$log_level ;;
            *) _ll=warning ;;
        esac
        printf '  "log": {"loglevel": %s, "access": "none", "error": %s},\n' "$(_q "$_ll")" "$(_q "$CORE_LOG")"
        _gen_api
        _gen_dns
        _gen_inbounds
        _gen_outbounds || { rm -f "$_of"; return 1; }
        printf ',\n'
        _gen_routing
        _gen_observatory
        printf '\n}\n'
    ) >"$_tmp" 2>"$TMPDIR/.config_err.$$" || {
        err "配置生成失败：$(cat "$TMPDIR/.config_err.$$" 2>/dev/null)"
        rm -f "$_tmp" "$TMPDIR/.config_err.$$"
        return 1
    }
    rm -f "$TMPDIR/.config_err.$$"
    if ! /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" enabled &&
       ! (umask 077; lua "$CRASHDIR/scripts/libs/remote-access.lua" "$CRASHDIR" augment "$_tmp" "${LB_REMOTE_CANDIDATE:-}"); then
        rm -f "$_tmp"
        return 1
    fi
    mv -f "$_tmp" "$_out" || { rm -f "$_tmp"; return 1; }
    chmod 600 "$_out" 2>/dev/null
    logger "已生成 Xray 配置：$_out（模式 $redir_mode，节点 $(echo "$_ids" | tr '\n' ' ')）"
    return 0
}

# 配置摘要
config_summary() {
    say "代理模式：$redir_mode（作用域：$proxy_scope）"
    say "路由模式：$(routing_mode_name)（大陆直连：$cn_direct）"
    say "入站端口：redir=$redir_port tproxy=$tproxy_port dns=$dns_port socks=$socks_port http=$http_port api=$api_port"
    if _balancer_active; then
        say "负载均衡：开启（$balancer_strategy），节点：$(config_node_ids | tr '\n' ' ')"
    else
        say "当前节点：$(config_active_node_name)（$(config_node_ids | head -n 1)）"
    fi
    say "节点数：$(node_count)，订阅数：$(sub_count)，自定义规则数：$(rule_count)"
    if [ -f "$CORE_CONF" ]; then
        say "配置文件：$CORE_CONF（$(fsize "$CORE_CONF") 字节）"
    fi
}

# 路由模式中文名
routing_mode_name() {
    case "${routing_mode:-rule}" in
        rule) echo "大陆白名单（绕过大陆）" ;;
        gfwlist) echo "GFWlist（仅被墙域名走代理）" ;;
        returnhome) echo "回国模式" ;;
        global) echo "全局代理" ;;
        direct) echo "全局直连" ;;
        *) echo "$routing_mode" ;;
    esac
}

config_active_node_name() {
    _id=$(config_node_ids | head -n 1)
    [ -n "$_id" ] && node_name "$_id" || echo "未设置"
}

# 打印配置中的节点 id（一行一个）
config_nodes_used() { config_node_ids; }
