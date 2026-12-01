#!/bin/sh
# LanBridge - 节点延迟/可用性测试（URLTest + TCPing）
# 依赖：common.sh store.sh node.sh core.sh
#
# 约定：
#   * URLTest：临时启动单节点 Xray 实例 + 本地 socks 入站，通过代理请求测试 URL 计时；
#   * TCPing：直接对节点服务器地址:端口做 TCP 握手计时（不代表代理可用，但快）；
#   * 测试 URL 优先级：函数参数 > $LB_URITEST_URL > configs/urltest_url > 默认 Google 204；
#   * 启动最多等待 ${LB_LAT_WAIT:-8} 秒，然后只请求一次（${LB_LAT_TIMEOUT:-8} 秒）。

LATENCY_DEFAULT_URL="http://www.gstatic.com/generate_204"

# 当前测试 URL
latency_url() {
    _u=${1:-}
    [ -z "$_u" ] && _u=${LB_URITEST_URL:-}
    [ -z "$_u" ] && _u=$(cfg_get urltest_url 2>/dev/null)
    [ -z "$_u" ] && _u=$LATENCY_DEFAULT_URL
    echo "$_u"
}

# 生成临时测试配置：latency_gen_config 节点id 输出文件 socks端口 [http端口]
latency_gen_config() {
    _id=$1
    _out=$2
    _port=$3
    _hport=${4:-}
    _ob=$(NODE_MARK_DEC=$OUT_MARK_DEC node_outbound_json "$_id") || return 1
    {
        printf '{\n'
        printf '  "log": {"loglevel": "none"},\n'
        printf '  "inbounds": [\n'
        printf '    {"tag": "lat-in", "listen": "127.0.0.1", "port": %s, "protocol": "socks", "settings": {"auth": "noauth", "udp": false}}' "$_port"
        if [ -n "$_hport" ]; then
            printf ',\n    {"tag": "lat-http", "listen": "127.0.0.1", "port": %s, "protocol": "http", "settings": {"allowTransparent": false}}' "$_hport"
        fi
        printf '\n  ],\n'
        printf '  "outbounds": [\n'
        printf '    %s,\n' "$_ob"
        printf '    {"tag": "direct", "protocol": "freedom", "settings": {}}\n'
        printf '  ],\n'
        printf '  "routing": {"domainStrategy": "AsIs", "rules": [{"type": "field", "network": "tcp", "outboundTag": "node_%s"}]}\n' "$_id"
        printf '}\n'
    } >"$_out"
}

# 临时目录参与端口选择；锁防止并发测速抢占同一端口。
latency_free_port() {
    _lp_seed=$(printf '%s' "$1" | awk '{s=0; for(i=1;i<=length($0);i++) s=(s*31+index("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz/._-",substr($0,i,1)))%10000; print s}' )
    _lp_port=$((20000 + (_lp_seed % 10000) * 2))
    _lp_i=0
    while [ "$_lp_i" -lt 40 ]; do
        if mkdir "$TMPDIR/.lat_port_$_lp_port" 2>/dev/null; then
            if ! netstat -lnt 2>/dev/null | awk -v p="$_lp_port" '$4 ~ (":" p "$") || $4 ~ (":" (p+1) "$") {found=1} END {exit !found}'; then
                echo "$_lp_port"; return 0
            fi
            rmdir "$TMPDIR/.lat_port_$_lp_port" 2>/dev/null
        fi
        _lp_port=$((_lp_port + 2)); _lp_i=$((_lp_i + 1))
    done
    return 1
}

# 测量一次 HTTP 请求：latency_measure URL socks端口 [http端口]
latency_measure() {
    _url=$1
    _sport=$2
    _hport=${3:-}
    _to=${LB_LAT_TIMEOUT:-8}
    if have curl; then
        _t=$(curl -sf -o /dev/null --socks5-hostname "127.0.0.1:$_sport" \
            --connect-timeout 5 --max-time "$_to" -w '%{time_total}' "$_url" 2>/dev/null) || return 1
        case "$_t" in
            ''|0|0.000000) return 1 ;;
            *) echo "$_t" | awk '{printf "%d", $1*1000}'; return 0 ;;
        esac
    fi
    # 无 curl：用 busybox wget + http 代理入站（要求 wget 支持 http_proxy 环境变量）
    if have wget && [ -n "$_hport" ]; then
        _t0=$(date +%s%N 2>/dev/null)
        case "$_t0" in *N*|'') _t0='' ;; esac
        if http_proxy="http://127.0.0.1:$_hport" wget -q -T "$_to" -O /dev/null "$_url" 2>/dev/null; then
            _t1=$(date +%s%N 2>/dev/null)
            case "$_t1" in *N*|'') _t1='' ;; esac
            if [ -n "$_t0" ] && [ -n "$_t1" ]; then
                echo $(( (_t1 - _t0) / 1000000 ))
            else
                echo 0
            fi
            return 0
        fi
    fi
    return 1
}

# URLTest 单节点：latency_test ID [URL] -> 输出毫秒数 或 timeout
latency_test() (
    _id=$1
    _url=$(latency_url "${2:-}")
    if [ "$(cfg_get proxy_engine)" = mihomo ];then
        _ms=$(/bin/sh "$CRASHDIR/scripts/libs/mihomo-native.sh" delay "$_id" "$_url") && { echo "$_ms";exit 0; }
        echo timeout;exit 1
    fi
    [ -f "$NODE_DIR/$_id.conf" ] || { echo timeout; exit 1; }
    mkdir -p "$TMPDIR"
    _lat_dir=$(mktemp -d "$TMPDIR/.lat_${_id}.XXXXXX") || { echo timeout; exit 1; }
    _cpid=''; _sport=''
    trap '[ -z "$_cpid" ] || { kill "$_cpid" 2>/dev/null; wait "$_cpid" 2>/dev/null; }; rm -f "$_lat_dir/config.json"; rmdir "$_lat_dir" 2>/dev/null; [ -z "$_sport" ] || rmdir "$TMPDIR/.lat_port_$_sport" 2>/dev/null' 0
    trap 'exit 1' 1 2 15
    _cfg="$_lat_dir/config.json"
    _sport=$(latency_free_port "$_lat_dir") || { echo timeout; exit 1; }
    # curl 使用 SOCKS；仅无 curl 时需要 HTTP 入站。
    _hport=''
    if ! have curl; then _hport=$((_sport + 1)); fi
    latency_gen_config "$_id" "$_cfg" "$_sport" "$_hport" || { echo timeout; exit 1; }
    export XRAY_LOCATION_ASSET="$GEO_DIR"
    "$CORE" run -c "$_cfg" >/dev/null 2>&1 &
    _cpid=$!
    _wait=${LB_LAT_WAIT:-8}; _i=0; _ready=0
    while [ "$_i" -lt "$_wait" ]; do
        sleep 1
        pid_alive "$_cpid" || break
        if ! have netstat || netstat -lnt 2>/dev/null | awk -v p="$_sport" '$4 ~ (":" p "$") {found=1} END {exit !found}'; then
            _ready=1; break
        fi
        _i=$((_i + 1))
    done
    if [ "$_ready" = 1 ] && _ms=$(latency_measure "$_url" "$_sport" "$_hport"); then
        echo "$_ms"; exit 0
    fi
    echo timeout
    exit 1
)

# curl 的 time_connect 直接计时 TCP 握手。HTTP HEAD 用于触发连接，
# 不依赖远端 HTTP 响应或退出码（节点通常不是 HTTP 服务）。
# 避免依赖精简 curl 未编译的 telnet 协议和 BusyBox nc 的 -w/-z 参数。
tcping_test() (
    _id=$1
    [ -f "$NODE_DIR/$_id.conf" ] || { echo timeout; exit 1; }
    _host=$(node_field "$_id" addr)
    _port=$(node_field "$_id" port)
    [ -n "$_host" ] && [ -n "$_port" ] || { echo timeout; exit 1; }
    if have curl; then
        case "$_host" in *:*) _host="[$_host]" ;; esac
        _t=$(curl --noproxy '*' --globoff -s -I -o /dev/null --connect-timeout 3 --max-time 3 \
            -w '%{time_connect}' "http://$_host:$_port" </dev/null 2>/dev/null)
        if printf '%s\n' "$_t" | awk '/^[0-9]+([.][0-9]+)?$/ && $1>0 {ok=1; printf "%d\n", $1*1000} END {exit !ok}'; then
            exit 0
        fi
    elif have nc && nc -h 2>&1 | grep -q -- '-z'; then
        _start=$(awk '{printf "%.0f", $1*1000}' /proc/uptime 2>/dev/null)
        if nc -z -w 3 "$_host" "$_port" 2>/dev/null; then
            _end=$(awk '{printf "%.0f", $1*1000}' /proc/uptime 2>/dev/null)
            case "$_start:$_end" in *[!0-9:]*|:*|*:) ;; *) echo $((_end - _start)); exit 0 ;; esac
        fi
    fi
    echo timeout
    exit 1
)

# 机器可读输出（web/CLI 用）：id|name|type|result
latency_machine_line() {
    _id=$1
    _type=$2
    _res=$3
    printf '%s|%s|%s|%s\n' "$_id" "$(node_name "$_id")" "$_type" "$_res"
}

# URLTest 单节点（机器可读）：node_urltest ID [URL]
node_urltest() {
    _id=$1
    _res=$(latency_test "$_id" "${2:-}")
    latency_machine_line "$_id" urltest "$_res"
}

# TCPing 单节点（机器可读）
node_tcping() {
    _id=$1
    _res=$(tcping_test "$_id")
    latency_machine_line "$_id" tcping "$_res"
}

# 全部节点 URLTest（机器可读）
urltest_all() {
    _url=$(latency_url "${1:-}")
    for _id in $(list_ids "$NODE_DIR" n); do
        _res=$(latency_test "$_id" "$_url")
        latency_machine_line "$_id" urltest "$_res"
    done
}

# 全部节点 TCPing（机器可读）
tcping_all() {
    for _id in $(list_ids "$NODE_DIR" n); do
        _res=$(tcping_test "$_id")
        latency_machine_line "$_id" tcping "$_res"
    done
}

# 延迟展示着色
latency_color() {
    _v=$1
    case "$_v" in
        timeout|ERR) printf '\033[31m%s\033[0m' "超时" ;;
        tcp:*) printf '\033[33m%s\033[0m' "TCP ${_v#tcp:}ms" ;;
        *)
            if [ "$_v" -lt 500 ] 2>/dev/null; then
                printf '\033[32m%s\033[0m' "${_v}ms"
            elif [ "$_v" -lt 1500 ] 2>/dev/null; then
                printf '\033[33m%s\033[0m' "${_v}ms"
            else
                printf '\033[31m%s\033[0m' "${_v}ms"
            fi
            ;;
    esac
}

# 全部节点 URLTest（人类可读）
latency_all() {
    _url=$(latency_url "${1:-}")
    _ids=$(list_ids "$NODE_DIR" n)
    [ -z "$_ids" ] && { warn "没有节点"; return 1; }
    title "URLTest（$_url）"
    for _id in $_ids; do
        printf '  %-30s ... ' "$(node_name "$_id")"
        _ms=$(latency_test "$_id" "$_url")
        printf '%s\n' "$(latency_color "$_ms")"
    done
    say ""
}

# 全部节点 TCPing（人类可读）
tcping_all_human() {
    _ids=$(list_ids "$NODE_DIR" n)
    [ -z "$_ids" ] && { warn "没有节点"; return 1; }
    title "TCPing（节点服务器 TCP 握手）"
    for _id in $_ids; do
        printf '  %-30s ... ' "$(node_name "$_id")"
        _ms=$(tcping_test "$_id")
        printf '%s\n' "$(latency_color "$_ms")"
    done
    say ""
}

# 单节点测速展示（默认 URLTest）
latency_show_one() {
    _id=$1
    _url=$(latency_url "${2:-}")
    printf '  %s：' "$(node_name "$_id")"
    _ms=$(latency_test "$_id" "$_url")
    printf '%s\n' "$(latency_color "$_ms")"
}

# 自动选择最快节点：node_best [URL] -> 输出 "id|name|ms" 并切换
node_best() {
    _url=$(latency_url "${1:-}")
    _ids=$(list_ids "$NODE_DIR" n)
    [ -z "$_ids" ] && return 1
    _best_id=''
    _best_ms=''
    _title_done=''
    for _id in $_ids; do
        if [ -z "$_title_done" ]; then
            title "自动测速选择最快节点（$_url）" >&2
            _title_done=1
        fi
        printf '  %-30s ... ' "$(node_name "$_id")" >&2
        _ms=$(latency_test "$_id" "$_url")
        printf '%s\n' "$(latency_color "$_ms")" >&2
        case "$_ms" in
            ''|timeout|ERR|*[!0-9]*) continue ;;
        esac
        if [ -z "$_best_ms" ] || [ "$_ms" -lt "$_best_ms" ]; then
            _best_ms=$_ms
            _best_id=$_id
        fi
    done
    if [ -z "$_best_id" ]; then
        err "所有节点测速均失败，未切换"
        return 1
    fi
    active_node_set "$_best_id" || return 1
    cfg_set balancer OFF || return 1
    if command -v reload_if_running >/dev/null 2>&1; then
        reload_if_running >&2 || { err "节点已保存，但服务切换失败"; return 1; }
    fi
    printf '%s|%s|%s\n' "$_best_id" "$(node_name "$_best_id")" "$_best_ms"
    green "已切换到最快节点：$(node_name "$_best_id")（${_best_ms}ms）" >&2
    return 0
}

# 故障自动切换：先用 TCPing 快速检查当前节点，失败后 URLTest 选最快可用节点
node_autoswitch() {
    [ "$(cfg_get proxy_engine)" != mihomo ] || return 0
    _active=$(active_node_get)
    if [ -z "$_active" ]; then
        logger "自动切换：没有当前节点，跳过" 31
        return 1
    fi
    _url=$(latency_url)
    # 日常用 TCPing 快速健康检查，避免频繁启动临时核心
    _tcp=$(tcping_test "$_active")
    case "$_tcp" in
        ''|timeout|ERR)
            logger "自动切换：当前节点 $(node_name "$_active") TCPing 失败，尝试 URLTest 选择最快节点" 31
            if ! _out=$(node_best "$_url"); then
                logger "自动切换：没有可用节点" 31
                return 1
            fi
            _as_ms=${_out##*|}; _as_rest=${_out%|*}; _as_name=${_as_rest#*|}
            logger "自动切换完成：$_as_name（${_as_ms}ms）"
            echo "$_out"
            return 0
            ;;
        *)
            logger "自动切换：当前节点 $(node_name "$_active") TCPing 正常（${_tcp}ms）"
            return 0
            ;;
    esac
}
