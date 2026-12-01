#!/bin/sh
# LanBridge - 公共函数库（POSIX sh / BusyBox ash）
# 本文件被所有脚本在设置好 CRASHDIR 后 source

# ---------- 路径 ----------
if [ -z "${CRASHDIR:-}" ]; then
    _sx_self_dir=$(cd "$(dirname "$0")" && pwd)
    case "$_sx_self_dir" in
        */scripts|*/scripts/*) CRASHDIR=$(cd "$_sx_self_dir/.." && pwd) ;;
        *) CRASHDIR=$_sx_self_dir ;;
    esac
    unset _sx_self_dir
fi
[ -z "${CRASHDIR:-}" ] && CRASHDIR=$(pwd)
export CRASHDIR
[ ! -f "$CRASHDIR/scripts/libs/runtime.sh" ] || . "$CRASHDIR/scripts/libs/runtime.sh"

TMPDIR=${LB_TMPDIR:-/tmp/LanBridge}
CFG_FILE="$CRASHDIR/configs/lanbridge.conf"
NODE_DIR="$CRASHDIR/configs/nodes"
SUB_DIR="$CRASHDIR/configs/subs"
RULE_DIR="$CRASHDIR/configs/rules"
TASK_DIR="$CRASHDIR/configs/task"
GEO_DIR="$CRASHDIR/geo"
BIN_DIR="$CRASHDIR/bin"
LOG_DIR="$CRASHDIR/logs"
LOG_FILE="$LOG_DIR/lanbridge.log"
CORE="$BIN_DIR/xray"
CORE_CONF="$TMPDIR/config.json"
CORE_PID="$TMPDIR/xray.pid"
CORE_LOG=${LB_CORE_LOG:-$TMPDIR/xray.log}
START_LOG="$TMPDIR/start.log"
FW_STATE="$TMPDIR/fw.state"
DNS_STATE="$CRASHDIR/configs/dns.state"
WEB_TOKEN_FILE="$TMPDIR/web.token"
export TMPDIR CRASHDIR CORE_CONF CORE CORE_PID GEO_DIR

# 兼容：Xray 读取规则库目录
export XRAY_LOCATION_ASSET="$GEO_DIR"

# ---------- 颜色输出 ----------
if [ -n "${NO_COLOR:-}" ]; then
    _C_RED=''; _C_GREEN=''; _C_YELLOW=''; _C_CYAN=''; _C_BOLD=''; _C_OFF=''
else
    _C_RED='\033[31m'; _C_GREEN='\033[32m'; _C_YELLOW='\033[33m'
    _C_CYAN='\033[36m'; _C_BOLD='\033[1m'; _C_OFF='\033[0m'
fi

# 解析颜色代码并输出一行
cecho() { printf '%b\n' "$*"; }
red() { printf "${_C_RED}%s${_C_OFF}\n" "$*"; }
green() { printf "${_C_GREEN}%s${_C_OFF}\n" "$*"; }
yellow() { printf "${_C_YELLOW}%s${_C_OFF}\n" "$*"; }
cyan() { printf "${_C_CYAN}%s${_C_OFF}\n" "$*"; }
bold() { printf "${_C_BOLD}%s${_C_OFF}\n" "$*"; }

# 普通输出
say() { printf '%s\n' "$*"; }
# 错误输出
err() { printf "${_C_RED}错误：%s${_C_OFF}\n" "$*" >&2; }
warn() { printf "${_C_YELLOW}提示：%s${_C_OFF}\n" "$*" >&2; }
# 分区标题
title() {
    say ""
    printf "${_C_CYAN}==== %s ====${_C_OFF}\n" "$*"
    say ""
}

# ---------- 日志 ----------
logger() {
    _msg=$1
    _lvl=${2:-0}
    _ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
    mkdir -p "$LOG_DIR" 2>/dev/null
    if [ -f "$LOG_FILE" ] && [ "$(wc -c <"$LOG_FILE" 2>/dev/null)" -gt 262144 ] 2>/dev/null; then
        mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null
    fi
    printf '[%s] %s\n' "$_ts" "$_msg" >>"$LOG_FILE" 2>/dev/null
    if [ "$_lvl" = "31" ]; then
        err "$_msg"
    elif [ -n "${LB_VERBOSE:-}" ]; then
        say "$_msg"
    fi
}

# 简化：同时输出与记录
msg() { say "$*"; logger "$*"; }

# ---------- 交互 ----------
# ask VAR "提示" [默认值]
ask() {
    _var=$1
    _prompt=$2
    _def=${3:-}
    if [ -t 0 ]; then
        if [ -n "$_def" ]; then
            printf '%s（默认 %s）> ' "$_prompt" "$_def"
        else
            printf '%s > ' "$_prompt"
        fi
        read -r _ans
    else
        _ans=$_def
    fi
    [ -z "$_ans" ] && _ans=$_def
    eval "$_var=\$_ans"
}

# confirm "提示" [默认y]
confirm() {
    _prompt=$1
    _def=${2:-y}
    if [ ! -t 0 ]; then
        case "$_def" in y|Y|yes) return 0 ;; *) return 1 ;; esac
    fi
    printf '%s [%s] ' "$_prompt" "$_def"
    read -r _ans
    [ -z "$_ans" ] && _ans=$_def
    case "$_ans" in
        y|Y|yes|YES|1) return 0 ;;
        *) return 1 ;;
    esac
}

# 暂停等待回车
pause() {
    [ -t 0 ] || return 0
    printf '按回车继续...'
    read -r _dummy
}

# ---------- 基础工具 ----------
have() { command -v "$1" >/dev/null 2>&1; }

# 是否开启（ON/on/1/true/yes）
is_on() {
    case "${1:-}" in
        ON|on|On|1|true|TRUE|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

# PID 是否存活
pid_alive() {
    [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null
}

# 端口是否已被监听：port_in_use 端口
port_in_use() {
    _piu_p=${1:-}
    case "$_piu_p" in ''|*[!0-9]*) return 1 ;; esac
    if have ss; then
        ss -lntu 2>/dev/null | awk -v p=":$_piu_p" '
            { for (i = 1; i <= NF; i++) if ($i ~ (p "$")) found = 1 }
            END { exit !found }'
    elif have netstat; then
        netstat -lntu 2>/dev/null | awk -v p=":$_piu_p" '
            { for (i = 1; i <= NF; i++) if ($i ~ (p "$")) found = 1 }
            END { exit !found }'
    else
        return 1
    fi
}

# 去掉首尾空白
trim() {
    printf '%s' "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# 文件大小（字节），失败/不存在输出 0（避免空值参与算术导致 sh: out of range）
fsize() {
    if [ ! -f "$1" ]; then
        printf '0\n'
        return 0
    fi
    _fsz=$(wc -c <"$1" 2>/dev/null | tr -d ' ')
    printf '%s\n' "${_fsz:-0}"
}

# 剩余空间（KB）
free_kb() {
    df -k "$1" 2>/dev/null | awk 'NR==2{print $4; exit}'
}

# 随机字符串
rand_str() {
    _n=${1:-16}
    if [ -r /dev/urandom ] && have tr; then
        tr -dc 'a-f0-9' </dev/urandom 2>/dev/null | head -c "$_n"
    else
        date +%s%N 2>/dev/null | sha256sum 2>/dev/null | cut -c1-"$_n"
    fi
}

# ---------- 配置读写 ----------
# 值净化：单行、去危险字符、去单引号（配置统一用单引号包裹，避免注入）
sanitize_value() {
    printf '%s' "${1:-}" | tr -d '\r\n' | sed -e "s/'/’/g" -e 's/`//g' -e 's/\$(//g' -e 's/\${//g' | cut -c1-512
}

# JSON 字符串转义（不含外层引号）
json_escape() {
    printf '%s' "${1:-}" | tr -d '\r\n' | awk 'BEGIN{ORS=""}{gsub(/\\/,"\\\\\\\\"); gsub(/"/,"\\\\\""); gsub(/\t/,"\\t"); print}'
}

# conf_get 文件 键
conf_get() {
    [ -f "$1" ] || return 1
    sed -n "s/^$2='\(.*\)'\$/\\1/p" "$1" 2>/dev/null | head -n 1
}

# conf_set 文件 键 值（原子写入，值自动净化+单引号包裹）
conf_set() {
    _f=$1; _k=$2; _v=$(sanitize_value "$3")
    [ -f "$_f" ] || : >"$_f"
    _tmp="$_f.tmp.$$"
    grep -v "^${_k}=" "$_f" >"$_tmp" 2>/dev/null || : >"$_tmp"
    printf "%s='%s'\n" "$_k" "$_v" >>"$_tmp"
    mv -f "$_tmp" "$_f" || { rm -f "$_tmp"; return 1; }
    chmod 600 "$_f" 2>/dev/null
    return 0
}

# conf_del 文件 键
conf_del() {
    [ -f "$1" ] || return 0
    _tmp="$1.tmp.$$"
    grep -v "^$2=" "$1" >"$_tmp" 2>/dev/null || : >"$_tmp"
    mv -f "$_tmp" "$1"
}

# 生成下一个可用 id：gen_id 目录 前缀
gen_id() {
    _max=0
    for _f in "$1"/"$2"*.conf "$1"/"$2"*.json; do
        [ -e "$_f" ] || continue
        _n=${_f##*/}
        _n=${_n#"$2"}
        _n=${_n%.conf}
        _n=${_n%.json}
        case "$_n" in
            ''|*[!0-9]*) continue ;;
        esac
        [ "$_n" -gt "$_max" ] && _max=$_n
    done
    echo "$2$((_max + 1))"
}

# 数值 id 排序列表：list_ids 目录 前缀 -> 每行 id
list_ids() {
    for _f in "$1"/"$2"*.conf; do
        [ -e "$_f" ] || continue
        _n=${_f##*/}
        _n=${_n%.conf}
        echo "$_n"
    done | sed "s/^$2//" | grep '^[0-9][0-9]*$' | sort -n | sed "s/^/$2/"
}

# ---------- 全局设置 ----------
# cfg_get KEY
cfg_get() { conf_get "$CFG_FILE" "$1"; }
# cfg_set KEY VALUE
cfg_set() { conf_set "$CFG_FILE" "$1" "$2"; }

# 加载配置并填充默认值（需在检测架构后调用；缺失文件不报错）
load_config() {
    if [ -f "$CFG_FILE" ];then
        if [ "${LB_CONFIG_AS_DATA:-0}" = 1 ];then
            while IFS= read -r _lb_line || [ -n "$_lb_line" ];do
                _lb_key=${_lb_line%%=*}
                _lb_value=${_lb_line#*=}
                case "$_lb_key" in [a-z]*) ;;*) continue;;esac
                case "$_lb_key" in *[!a-z0-9_]*) continue;;esac
                case "$_lb_value" in \'*\') _lb_value=${_lb_value#\'};_lb_value=${_lb_value%\'};;*) continue;;esac
                export "$_lb_key=$_lb_value" || return 1
            done <"$CFG_FILE"
        else
            . "$CFG_FILE"
        fi
    fi

    # 基础
    version=${version:-1.0.0}
    alias=${alias:-lanbridge}
    systype=${systype:-unknown}
    arch=${arch:-$(detect_arch_value 2>/dev/null)}
    init_type=${init_type:-legacy}
    [ -z "${install_dir:-}" ] && install_dir=$CRASHDIR

    # 核心
    core_type=${core_type:-xray}
    core_version=${core_version:-}
    core_zip_type=${core_zip_type:-upx}
    core_asset=${core_asset:-}

    # 代理模式
    case "${redir_mode:-}" in
        redirect | tproxy) ;;
        *) redir_mode=tproxy ;;
    esac
    proxy_scope=${proxy_scope:-both}
    udp_proxy=${udp_proxy:-OFF}
    ipv6_redir=${ipv6_redir:-OFF}
    block_quic=${block_quic:-ON}
    tun_name=${tun_name:-xray0}
    tun_gateway=${tun_gateway:-10.0.0.1/16}
    tun_gateway6=${tun_gateway6:-fc00::1/64}
    tun_mtu=${tun_mtu:-1400}
    # Docker/虚拟网络容器代理
    vm_redir=${vm_redir:-ON}
    vm_cidrs=${vm_cidrs:-172.17.0.0/16 172.18.0.0/16 172.19.0.0/16 172.20.0.0/16}
    # 透明代理端口过滤（类似 ShellCrash「过滤非常用端口」）：
    #   ON 时只代理 allow_ports 里的目标端口，其它端口直连；OFF 时代理所有端口
    port_filter=${port_filter:-ON}
    allow_ports=${allow_ports:-80,443}
    # 小米 qca-nss-ecm / bridge-nf 兼容修复（默认关闭，避免改动系统防火墙/网桥行为；
    # TPROXY 确实无法上网时再设为 ON，会在停止服务时还原）
    ecm_fix=${ecm_fix:-OFF}

    # 端口 / mark
    redir_port=${redir_port:-12345}
    tproxy_port=${tproxy_port:-12346}
    dns_port=${dns_port:-1053}
    socks_port=${socks_port:-7891}
    http_port=${http_port:-7890}
    api_port=${api_port:-10085}
    mark=${mark:-0x40000000}
    out_mark=${out_mark:-0x20000000}
    route_table=${route_table:-233}
    MARK_DEC=$((mark))
    OUT_MARK_DEC=$((out_mark))

    # 路由
    routing_mode=${routing_mode:-rule}
    cn_direct=${cn_direct:-ON}
    gfw_tags=${gfw_tags:-gfw,greatfire}
    active_node=${active_node:-}
    balancer=${balancer:-OFF}
    balancer_strategy=${balancer_strategy:-leastPing}

    # DNS
    dns_mode=${dns_mode:-split}
    dns_domestic=${dns_domestic:-https://dns.alidns.com/dns-query,https://doh.pub/dns-query}
    dns_remote=${dns_remote:-https://cloudflare-dns.com/dns-query,https://dns.google/dns-query,https://doh.opendns.com/dns-query}
    dns_fallback=${dns_fallback:-https://223.5.5.5/dns-query,https://dns.alidns.com/dns-query}
    # DNS 引擎：xray=内置 DoH/DoT；mosdns=mosdns（国内/国外加密 DNS + 缓存/乐观缓存，默认）
    dns_engine=${dns_engine:-mosdns}
    mosdns_port=${mosdns_port:-9995}
    mosdns_api_port=${mosdns_api_port:-9996}
    mosdns_cache_size=${mosdns_cache_size:-65536}
    mosdns_lazy_ttl=${mosdns_lazy_ttl:-86400}
    mosdns_auto_update=${mosdns_auto_update:-ON}
    mosdns_concurrent=${mosdns_concurrent:-2}
    mosdns_fallback_threshold=${mosdns_fallback_threshold:-800}
    mosdns_domestic_upstreams=${mosdns_domestic_upstreams:-}
    mosdns_remote_upstreams=${mosdns_remote_upstreams:-}
    dns_query_strategy=${dns_query_strategy:-UseIP}
    dns_disable_cache=${dns_disable_cache:-OFF}

    # 访问控制 / 日志 / 防火墙
    mac_filter_type=${mac_filter_type:-off}
    log_level=${log_level:-warning}
    fw_backend=${fw_backend:-iptables}
    fw_wan_block=${fw_wan_block:-ON}

    # 更新 / 任务
    sub_update_interval=${sub_update_interval:-12}
    boot_delay=${boot_delay:-30}
    watchdog=${watchdog:-ON}
    auto_switch=${auto_switch:-OFF}
    auto_switch_interval=${auto_switch_interval:-10}
    urltest_url=${urltest_url:-http://www.gstatic.com/generate_204}
    update_url=${update_url:-}
    release_type=${release_type:-prerelease}

    # Web 面板
    webui_enabled=${webui_enabled:-OFF}
    webui_port=${webui_port:-8889}
    webui_token=${webui_token:-}

    # 运行时目录
    mkdir -p "$TMPDIR" "$NODE_DIR" "$SUB_DIR" "$RULE_DIR" "$RULE_DIR/clash" "$TASK_DIR" "$GEO_DIR" "$BIN_DIR" "$LOG_DIR" 2>/dev/null
    # 当前节点
    CURRENT_NODE=${active_node:-}
    if [ -z "$CURRENT_NODE" ]; then
        CURRENT_NODE=$(list_ids "$NODE_DIR" n | head -n 1)
    fi
}

# 判断代理作用域
scope_lan() {
    case "$proxy_scope" in lan|both) return 0 ;; *) return 1 ;; esac
}
scope_local() {
    case "$proxy_scope" in local|both) return 0 ;; *) return 1 ;; esac
}

# 运行中则热重载（配置变化后调用）
reload_if_running() {
    if service_status >/dev/null 2>&1; then
        logger "配置已变更，正在重启服务..."
        service_restart
    fi
}

# ---------- 网络下载 ----------
# webget URL 输出文件 [超时秒] [不显示进度]
# 注意：内部变量统一用 _wg_ 前缀，避免覆盖调用方的 _url/_out 等全局变量
webget() {
    _wg_url=$1
    _wg_out=$2
    _wg_to=${3:-60}
    _wg_quiet=${4:-}
    mkdir -p "$(dirname "$_wg_out")" 2>/dev/null
    _wg_tls=''; _wg_wget_tls=''
    if [ "${LB_INSECURE:-0}" = 1 ]; then _wg_tls=-k; _wg_wget_tls=--no-check-certificate; fi
    if have curl; then
        if [ -n "$_wg_quiet" ]; then
            curl $_wg_tls -fsSL --connect-timeout 15 --max-time "$_wg_to" -o "$_wg_out" "$_wg_url" 2>/dev/null
        else
            curl $_wg_tls -fL --connect-timeout 15 --max-time "$_wg_to" -o "$_wg_out" "$_wg_url" 2>/dev/null
        fi
    elif have wget; then
        if [ -n "$_wg_quiet" ]; then
            wget -q $_wg_wget_tls --timeout="$_wg_to" -O "$_wg_out" "$_wg_url" 2>/dev/null
        else
            wget $_wg_wget_tls --timeout="$_wg_to" -O "$_wg_out" "$_wg_url" 2>/dev/null
        fi
    else
        err "缺少 curl/wget，无法下载"
        return 1
    fi
    [ -s "$_wg_out" ]
}

# webget_text URL -> stdout（失败返回 1）
webget_text() {
    _wt_url=$1
    _wt_tmp="$TMPDIR/.webget.$$"
    if webget "$_wt_url" "$_wt_tmp" 45 quiet; then
        cat "$_wt_tmp"
        rm -f "$_wt_tmp"
        return 0
    fi
    rm -f "$_wt_tmp"
    return 1
}

# GitHub API：获取最新 release 的 tag（channel=stable|prerelease）
# 需要能访问 api.github.com；输出 tag 名
gh_latest_tag() {
    _repo=$1
    _channel=${2:-stable}
    if [ "$_channel" = "prerelease" ]; then
        _url="https://api.github.com/repos/$_repo/releases?per_page=1"
        _json=$(webget_text "$_url") || return 1
        echo "$_json" | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/'
    else
        _url="https://api.github.com/repos/$_repo/releases/latest"
        _json=$(webget_text "$_url") || return 1
        echo "$_json" | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/'
    fi
}

    # 解压 zip（busybox unzip / unzip / bsdtar）
unzip_file() {
    _zip=$1
    _dir=$2
    mkdir -p "$_dir"
    if have unzip; then
        unzip -o -q "$_zip" -d "$_dir"
    elif have busybox && busybox unzip -o -q "$_zip" -d "$_dir" 2>/dev/null; then
        return 0
    elif have bsdtar; then
        bsdtar -xf "$_zip" -C "$_dir"
    else
        err "缺少 unzip，无法解压核心包（可安装 unzip，或使用发布包自带的预压缩核心）"
        echo "  提示：发布包 bin/ 目录已自带 xray-linux-arm64-v8a.upx；"
        echo "  也可在电脑下载核心后用「更新核心 → 本地文件」上传安装。"
        return 1
    fi
}

