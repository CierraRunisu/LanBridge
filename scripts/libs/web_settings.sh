#!/bin/sh
# 网页主要设置白名单：key|label|type|options/range|default|group
web_settings_schema() {
    cat <<'EOF'
sniffing|域名嗅探（两模式共用）|select|ON,OFF|ON|代理与分流
skip_cert_verify|Mihomo 跳过节点证书验证（Xray当前版不支持）|select|OFF,ON|OFF|代理与分流
redir_mode|代理模式|select|tproxy,redirect|tproxy|代理与分流
proxy_scope|代理作用范围（both=LAN+本机）|select|both,lan,local|both|代理与分流
routing_mode|Xray 分流模式|select|rule,gfwlist,global,returnhome,direct|rule|代理与分流
cn_direct|大陆IP直连（绕过内核，两模式共用）|select|ON,OFF|ON|代理与分流
udp_proxy|TPROXY 的 UDP 代理|select|ON,OFF|ON|代理与分流
ipv6_redir|IPv6 透明代理|select|ON,OFF|OFF|代理与分流
block_quic|未代理 UDP 时阻断 QUIC|select|ON,OFF|ON|代理与分流
balancer|Xray 多节点负载均衡|select|ON,OFF|OFF|代理与分流
balancer_strategy|Xray 负载均衡策略|select|leastPing,random|leastPing|代理与分流
vm_redir|Docker/虚拟网络代理|select|ON,OFF|ON|代理与分流
vm_cidrs|容器 IPv4 网段（空格分隔）|cidrs||172.17.0.0/16 172.18.0.0/16 172.19.0.0/16 172.20.0.0/16|代理与分流
redir_port|REDIRECT 内部端口|number|1024,65535|12345|内部端口
tproxy_port|TPROXY 内部端口|number|1024,65535|12346|内部端口
dns_port|Xray DNS 入站端口|number|1024,65535|1053|内部端口
controller_port|Mihomo 控制器端口|number|1024,65535|19090|内部端口
api_port|Xray 统计 API 端口|number|1024,65535|10085|内部端口
mosdns_port|mosdns DNS 监听端口|number|1024,65535|9995|内部端口
mosdns_api_port|mosdns 本机 API 端口|number|1024,65535|9996|内部端口
log_level|日志级别|select|warning,info,debug,error,none|warning|运行与更新
boot_delay|开机代理延时启动（秒，0为不延时）|number|0,3600|30|运行与更新
watchdog|服务看门狗|select|ON,OFF|ON|运行与更新
auto_switch|节点故障自动切换|select|ON,OFF|OFF|运行与更新
auto_switch_interval|自动切换检查间隔（分钟）|number|1,59|10|运行与更新
sub_update_interval|订阅更新间隔（小时）|number|1,24|12|运行与更新
sub_converter|订阅转换后端 URL（可选）|url|||运行与更新
fw_wan_block|代理端口 WAN 防护|select|ON,OFF|ON|兼容设置
ecm_fix|qca-nss/网桥修复（会改系统行为）|select|OFF,ON|OFF|兼容设置
EOF
}
web_setting_valid() {
    _ws_row=$(web_settings_schema | awk -F'|' -v key="$1" '$1==key{print;exit}')
    [ -n "$_ws_row" ] || return 1
    _ws_type=$(printf '%s' "$_ws_row" | cut -d'|' -f3)
    _ws_options=$(printf '%s' "$_ws_row" | cut -d'|' -f4)
    _ws_val=$2
    [ "${#_ws_val}" -le 512 ] || return 1
    case "$_ws_type" in
        select) case ",$_ws_options," in *",$_ws_val,"*) [ -n "$_ws_val" ] ;; *) return 1 ;; esac ;;
        number)
            case "$_ws_val" in ''|*[!0-9]*) return 1 ;; esac
            [ "${#_ws_val}" -le 5 ] && [ "$_ws_val" -ge "${_ws_options%,*}" ] && [ "$_ws_val" -le "${_ws_options#*,}" ] ;;
        url)
            [ -z "$_ws_val" ] && return 0
            case "$_ws_val" in http://*|https://*) ;; *) return 1 ;; esac
            case "$_ws_val" in *"'"*|*'"'*|*'`'*|*'$'*|*'\'*|*[[:space:]]*) return 1 ;; esac ;;
        cidrs)
            [ -n "$_ws_val" ] || return 1
            printf '%s\n' "$_ws_val" | awk '{for(i=1;i<=NF;i++){
              if(split($i,p,"/")!=2 || p[2]!~/^[0-9]+$/ || p[2]>32)exit 1
              if(split(p[1],a,".")!=4)exit 1
              for(j=1;j<=4;j++)if(a[j]!~/^[0-9]+$/ || a[j]>255)exit 1
            }}' ;;
        *) return 1 ;;
    esac
}
web_settings_write() (
    [ "$(($# % 2))" = 0 ] && [ "$#" -gt 0 ] || exit 1
    _ws_tmp="$CFG_FILE.web-settings.$$"
    trap 'rm -f "$_ws_tmp" "$_ws_tmp.tmp.$$"' 0
    (umask 077; cp "$CFG_FILE" "$_ws_tmp") || exit 1
    while [ "$#" -gt 0 ]; do
        web_setting_valid "$1" "$2" || exit 1
        conf_set "$_ws_tmp" "$1" "$2" || exit 1
        shift 2
    done
    # 所有监听端口不可重复；包括另一个表单里的 HTTP/SOCKS/Web 端口。
    _ws_ports=' '
    for _ws_pair in redir_port:12345 tproxy_port:12346 dns_port:1053 api_port:10085 http_port:7890 socks_port:7891 mosdns_port:9995 mosdns_api_port:9996 controller_port:19090 webui_port:8889; do
        _ws_p=$(conf_get "$_ws_tmp" "${_ws_pair%:*}")
        _ws_p=${_ws_p:-${_ws_pair#*:}}
        [ "$_ws_p" != 25500 ] || exit 1
        case "$_ws_ports" in *" $_ws_p "*) exit 1 ;; esac
        _ws_ports="$_ws_ports$_ws_p "
    done
    mv -f "$_ws_tmp" "$CFG_FILE"
)
