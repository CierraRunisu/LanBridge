#!/bin/sh
# LanBridge - mosdns DNS 引擎（可选，默认）
# 端口 9995：国内加密 DNS + 国外加密 DNS（国外 DoH 经 Xray SOCKS 代理）
# 缓存 + 乐观缓存（lazy cache），规则文件由 mosdns update / 定时任务自动更新。
# Xray 的 DNS 只把查询转发到 127.0.0.1:9995，分流与防污染全部由 mosdns 完成。

MOSDNS_BIN="$CRASHDIR/bin/mosdns"
MOSDNS_CFG="$CRASHDIR/configs/mosdns/config.yaml"
MOSDNS_PID="$TMPDIR/mosdns.pid"
MOSDNS_LOG="$LOG_DIR/mosdns.log"
MOSDNS_DATA="$CRASHDIR/mosdns"
MOSDNS_CACHE_DIR="$CRASHDIR/configs/mosdns"
MOSDNS_TPL="$CRASHDIR/scripts/starts/mosdns.yaml.tpl"
. "${LB_LIB:-$CRASHDIR/scripts/libs}/mosdns_settings.sh"

mosdns_available() {
    # 测试模式不启动真实进程，视为可用，避免 CI 依赖 mosdns 资产
    [ "${LB_TEST_MODE:-0}" = "1" ] && return 0
    [ -x "$MOSDNS_BIN" ] || return 1
    [ -f "$MOSDNS_TPL" ] || return 1
    [ -s "$MOSDNS_DATA/geosite_cn.txt" ] || return 1
    [ -s "$MOSDNS_DATA/geosite_proxy.txt" ] || return 1
    [ -s "$MOSDNS_DATA/geoip_cn.txt" ] || return 1
    return 0
}

mosdns_configured() {
    if command -v lb_dnsproxy_enabled >/dev/null 2>&1 && lb_dnsproxy_enabled; then return 1; fi
    [ "${dns_engine:-mosdns}" = "mosdns" ] || return 1
    [ "${dns_mode:-split}" != "remote" ] || return 1
    return 0
}

mosdns_pid() {
    if [ -f "$MOSDNS_PID" ]; then
        _mp=$(cat "$MOSDNS_PID" 2>/dev/null)
        if pid_alive "$_mp" && [ "$(readlink "/proc/$_mp/exe")" = "$MOSDNS_BIN" ]; then
            echo "$_mp"
            return 0
        fi
    fi
    return 1
}

# 生成 mosdns 配置（每次启动刷新，确保路径/端口/规则文件存在）
mosdns_write_config() {
    mkdir -p "$MOSDNS_CACHE_DIR" "$LOG_DIR" "$TMPDIR" 2>/dev/null
    _m_socks=${socks_port:-7891}
    _m_port=${mosdns_port:-9995}
    _m_api=${mosdns_api_port:-9996}
    _m_cache=${mosdns_cache_size:-65536}
    _m_lazy=${mosdns_lazy_ttl:-86400}
    _m_out=$(( ${out_mark:-0x20000000} ))
    mosdns_settings_save mosdns_cache_size "$_m_cache" mosdns_lazy_ttl "$_m_lazy" \
        mosdns_concurrent "${mosdns_concurrent:-2}" mosdns_fallback_threshold "${mosdns_fallback_threshold:-800}" \
        mosdns_auto_update "${mosdns_auto_update:-ON}" mosdns_domestic_upstreams "${mosdns_domestic_upstreams:-}" \
        mosdns_remote_upstreams "${mosdns_remote_upstreams:-}" || { err "mosdns 参数无效"; return 1; }
    sed -e "s|@CRASHDIR@|$CRASHDIR|g" \
        -e "s|@SOCKS_PORT@|$_m_socks|g" \
        -e "s|@MOSDNS_PORT@|$_m_port|g" \
        -e "s|@API_PORT@|$_m_api|g" \
        -e "s|@CACHE_SIZE@|$_m_cache|g" \
        -e "s|@LAZY_TTL@|$_m_lazy|g" \
        -e "s|@OUT_MARK_DEC@|$_m_out|g" \
        -e "s|@CONCURRENT@|${mosdns_concurrent:-2}|g" \
        -e "s|@FALLBACK_THRESHOLD@|${mosdns_fallback_threshold:-800}|g" \
        "$MOSDNS_TPL" >"$MOSDNS_CFG.tmp.$$" || return 1
    # 保留默认上游；有手动配置时只替换相应 forward 的 upstreams。
    : >"$MOSDNS_CFG.domestic.$$"
    : >"$MOSDNS_CFG.remote.$$"
    [ -z "${mosdns_domestic_upstreams:-}" ] || mosdns_upstream_yaml "$mosdns_domestic_upstreams" domestic "$_m_out" >"$MOSDNS_CFG.domestic.$$"
    [ -z "${mosdns_remote_upstreams:-}" ] || mosdns_upstream_yaml "$mosdns_remote_upstreams" remote "$_m_out" >"$MOSDNS_CFG.remote.$$"
    awk -v domestic="$MOSDNS_CFG.domestic.$$" -v remote="$MOSDNS_CFG.remote.$$" -v use_d="${mosdns_domestic_upstreams:-}" -v use_r="${mosdns_remote_upstreams:-}" '
      /^  - tag:/ {skip=0; side=""; if($0~/forward_domestic$/)side="d"; if($0~/forward_overseas$/)side="r"}
      /      upstreams:/ {print; file=""; if(side=="d" && use_d!="")file=domestic; if(side=="r" && use_r!="")file=remote;
        if(file!=""){while((getline line <file)>0)print line; close(file); skip=1} next}
      !skip {print}' "$MOSDNS_CFG.tmp.$$" >"$MOSDNS_CFG.final.$$" || return 1
    mv -f "$MOSDNS_CFG.final.$$" "$MOSDNS_CFG.tmp.$$" || return 1
    rm -f "$MOSDNS_CFG.domestic.$$" "$MOSDNS_CFG.remote.$$"
    # size=0 在 mosdns 内代表默认大小；要关闭缓存必须移除调用。
    if [ "$_m_cache" = 0 ]; then
        sed '/exec: \$cache_all/d' "$MOSDNS_CFG.tmp.$$" >"$MOSDNS_CFG.final.$$" || return 1
        mv -f "$MOSDNS_CFG.final.$$" "$MOSDNS_CFG.tmp.$$" || return 1
    fi
    mv -f "$MOSDNS_CFG.tmp.$$" "$MOSDNS_CFG" || return 1
    return 0
}

mosdns_start() {
    if ! mosdns_configured; then
        return 0
    fi
    if [ "${_MOSDNS_UPDATE_ACTIVE:-0}" != 1 ]; then
        _mosdns_update_busy && { err "mosdns 规则正在更新，暂不启动"; return 1; }
        if [ -f "$MOSDNS_DATA/.update-backup/pending" ]; then
            mosdns_stop
            _mosdns_update_restore || { err "mosdns 旧规则恢复失败，保留备份"; return 1; }
        fi
    fi
    if ! mosdns_available; then
        err "已选择 mosdns 引擎，但缺少 bin/mosdns 或 mosdns 规则文件；请重装完整包，或切回 Xray DNS：lanbridge dns engine xray"
        return 1
    fi
    if mosdns_pid >/dev/null 2>&1; then
        return 0
    fi
    [ "${LB_TEST_MODE:-0}" = "1" ] && return 0
    mkdir -p "$LOG_DIR" "$TMPDIR" "$MOSDNS_CACHE_DIR" 2>/dev/null
    mosdns_write_config || { err "生成 mosdns 配置失败"; return 1; }
    : >"$MOSDNS_LOG" 2>/dev/null
    if have start-stop-daemon; then
        start-stop-daemon -S -q -b -m -p "$MOSDNS_PID" -x "$MOSDNS_BIN" -- start -c "$MOSDNS_CFG" >>"$MOSDNS_LOG" 2>&1
    else
        ( "$MOSDNS_BIN" start -c "$MOSDNS_CFG" </dev/null >>"$MOSDNS_LOG" 2>&1 & echo $! >"$MOSDNS_PID" )
    fi
    _ms_i=0
    while [ "$_ms_i" -lt 15 ]; do
        if mosdns_pid >/dev/null 2>&1 && port_in_use "${mosdns_port:-9995}"; then
            logger "mosdns 已启动：0.0.0.0:${mosdns_port:-9995}（缓存+乐观缓存，规则自动更新）"
            return 0
        fi
        sleep 1
        _ms_i=$((_ms_i + 1))
    done
    err "mosdns 启动失败（端口 ${mosdns_port:-9995}），日志：$MOSDNS_LOG"
    tail -n 8 "$MOSDNS_LOG" 2>/dev/null | sed 's/^/  /'
    mosdns_stop >/dev/null 2>&1
    return 1
}

mosdns_stop() {
    _mp=$(mosdns_pid 2>/dev/null)
    if [ -n "$_mp" ]; then
        kill "$_mp" 2>/dev/null
        sleep 1
        pid_alive "$_mp" && kill -9 "$_mp" 2>/dev/null
    fi
    rm -f "$MOSDNS_PID" 2>/dev/null
    return 0
}

mosdns_status() {
    if command -v lb_dnsproxy_enabled >/dev/null 2>&1 && lb_dnsproxy_enabled; then
        if _lb_dp_alive domestic && _lb_dp_alive foreign; then
            say "DNS 引擎：双 dnsproxy 运行中"
        else
            yellow "DNS 引擎：双 dnsproxy 未就绪"
        fi
        return 0
    fi
    if [ "${dns_engine:-mosdns}" != "mosdns" ]; then
        say "DNS 引擎：Xray 内置"
        return 0
    fi
    if mosdns_configured; then
        if _mp=$(mosdns_pid 2>/dev/null); then
            say "DNS 引擎：mosdns 运行中（pid=$_mp，监听 ${mosdns_port:-9995}，缓存+乐观缓存）"
        else
            yellow "DNS 引擎：mosdns 未运行（监听 ${mosdns_port:-9995}）"
        fi
    else
        yellow "DNS 引擎：mosdns 未就绪（缺少 bin/mosdns 或 mosdns/ 规则文件）"
    fi
}

# 更新锁放在 /tmp，重启自然释放；异常退出后检查 owner PID 清理陈旧锁。
_mosdns_update_busy() {
    _mb_lock="$TMPDIR/mosdns-update.lock"
    [ -d "$_mb_lock" ] || return 1
    _mb_pid=$(cat "$_mb_lock/pid" 2>/dev/null)
    # 刚创建、尚未写 PID 的锁也视为占用，避免并发更新抢锁。
    [ -n "$_mb_pid" ] || return 0
    pid_alive "$_mb_pid" && return 0
    rm -f "$_mb_lock/pid"
    rmdir "$_mb_lock" 2>/dev/null || return 0
    return 1
}

# 恢复整组旧规则；中途失败保留备份，下次启动可再次恢复。
_mosdns_update_restore() {
    _mr_backup="$MOSDNS_DATA/.update-backup"
    [ -f "$_mr_backup/pending" ] || return 0
    for _mr_file in geosite_cn.txt geosite_proxy.txt geoip_cn.txt; do
        [ -s "$_mr_backup/$_mr_file" ] || return 1
        cp -f "$_mr_backup/$_mr_file" "$MOSDNS_DATA/$_mr_file.restore" || return 1
        mv -f "$MOSDNS_DATA/$_mr_file.restore" "$MOSDNS_DATA/$_mr_file" || return 1
    done
    rm -rf "$_mr_backup" || return 1
    logger "mosdns：已恢复整组旧规则"
}

# 用实际 mosdns 解析器检查域名（含 regexp）和 CIDR；不监听端口、不发查询。
mosdns_validate_rules() (
    _mv_data=$1
    _mv_pid=''
    trap '[ -z "$_mv_pid" ] || { kill "$_mv_pid" 2>/dev/null; wait "$_mv_pid" 2>/dev/null; }' 0
    trap 'exit 1' 1 2 15
    {
        printf 'log:\n  level: info\nplugins:\n'
        for _mv_pair in 'domain_set geosite_cn.txt' 'domain_set geosite_proxy.txt' 'ip_set geoip_cn.txt'; do
            set -- $_mv_pair
            printf '  - tag: check_%s\n    type: %s\n    args:\n      files:\n        - "%s/%s"\n' "$2" "$1" "$_mv_data" "$2"
        done
    } >"$_mv_data/check.yaml" || exit 1
    "$MOSDNS_BIN" start -c "$_mv_data/check.yaml" >"$_mv_data/check.log" 2>&1 &
    _mv_pid=$!
    _mv_i=0
    while [ "$_mv_i" -lt 15 ]; do
        if grep -q 'all plugins are loaded' "$_mv_data/check.log" && pid_alive "$_mv_pid"; then
            exit 0
        fi
        pid_alive "$_mv_pid" || break
        sleep 1
        _mv_i=$((_mv_i + 1))
    done
    tail -n 8 "$_mv_data/check.log" >&2
    exit 1
)

# 子 shell 隔离临时变量和 trap，失败/信号退出时统一回滚并解锁。
mosdns_update() (
    mkdir -p "$TMPDIR" "$MOSDNS_DATA" || exit 1
    _mosdns_update_busy && { err "mosdns 规则已有更新任务，跳过"; exit 1; }
    mkdir "$TMPDIR/mosdns-update.lock" 2>/dev/null || exit 1
    _MOSDNS_UPDATE_ACTIVE=1
    _mu_running=0
    _mu_changed=0
    _mu_committed=0
    _mu_dir="$TMPDIR/mosdns-update.$$"
    _mu_cleanup() {
        _mu_rc=$?
        trap - 0 1 2 15
        if [ "$_mu_committed" != 1 ] && [ "$_mu_changed" = 1 ]; then
            mosdns_stop
            if _mosdns_update_restore; then
                if [ "$_mu_running" = 1 ]; then
                    mosdns_start || err "mosdns：旧规则已恢复，但旧服务启动失败，请检查日志"
                fi
            else
                err "mosdns：规则恢复失败，备份保留在 $MOSDNS_DATA/.update-backup"
            fi
            _mu_rc=1
        fi
        rm -rf "$_mu_dir"
        rm -f "$TMPDIR/mosdns-update.lock/pid"
        rmdir "$TMPDIR/mosdns-update.lock" 2>/dev/null
        exit "$_mu_rc"
    }
    trap '_mu_cleanup' 0
    trap 'exit 1' 1 2 15
    printf '%s\n' "$$" >"$TMPDIR/mosdns-update.lock/pid" || exit 1
    # 上次掉电/进程中断留下未提交事务，先恢复再下载。
    if [ -f "$MOSDNS_DATA/.update-backup/pending" ]; then
        err "mosdns 存在未完成更新，请先重启服务恢复旧规则后重试"
        exit 1
    fi
    mkdir -p "$_mu_dir" || exit 1
    _mu_ok=1
    _mu_get() { # URL1 URL2 OUT
        webget "$1" "$3" 90 quiet && return 0
        webget "$2" "$3" 90 quiet && return 0
        return 1
    }
    logger "mosdns：开始更新规则（国内域名/国外域名/大陆 IP）"
    _mu_get "https://testingcf.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/direct-list.txt" \
        "https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/direct-list.txt" "$_mu_dir/direct.txt" || _mu_ok=0
    _mu_get "https://testingcf.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/proxy-list.txt" \
        "https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/proxy-list.txt" "$_mu_dir/proxy.txt" || _mu_ok=0
    _mu_get "https://testingcf.jsdelivr.net/gh/Loyalsoldier/geoip@release/text/cn.txt" \
        "https://raw.githubusercontent.com/Loyalsoldier/geoip/release/text/cn.txt" "$_mu_dir/cnip.txt" || _mu_ok=0
    if [ "$_mu_ok" != 1 ]; then
        err "mosdns 规则下载失败（网络/GitHub 不可达），保留旧规则"
        exit 1
    fi
    _mu_dsz=$(fsize "$_mu_dir/direct.txt")
    _mu_psz=$(fsize "$_mu_dir/proxy.txt")
    _mu_isz=$(fsize "$_mu_dir/cnip.txt")
    if [ "$_mu_dsz" -lt 500000 ] || [ "$_mu_psz" -lt 100000 ] || [ "$_mu_isz" -lt 50000 ]; then
        err "mosdns 规则文件过小（direct=$_mu_dsz proxy=$_mu_psz cnip=$_mu_isz），已放弃更新"
        exit 1
    fi
    # 域名列表加 domain: 前缀（mosdns domain_set 后缀匹配）
    awk '{sub(/\r$/, "")} NF && $0 !~ /^#/ { if ($0 ~ /^(domain|full|keyword|regexp):/) print $0; else print "domain:"$0 }' "$_mu_dir/direct.txt" >"$_mu_dir/geosite_cn.txt" || exit 1
    awk '{sub(/\r$/, "")} NF && $0 !~ /^#/ { if ($0 ~ /^(domain|full|keyword|regexp):/) print $0; else print "domain:"$0 }' "$_mu_dir/proxy.txt" >"$_mu_dir/geosite_proxy.txt" || exit 1
    tr -d '\r' <"$_mu_dir/cnip.txt" >"$_mu_dir/geoip_cn.txt" || exit 1
    mosdns_validate_rules "$_mu_dir" || { err "mosdns 候选规则校验失败，保留旧规则及运行服务"; exit 1; }
    _mu_backup="$MOSDNS_DATA/.update-backup"
    mkdir -p "$_mu_backup" || exit 1
    for _mu_file in geosite_cn.txt geosite_proxy.txt geoip_cn.txt; do
        [ -s "$MOSDNS_DATA/$_mu_file" ] || exit 1
        cp -f "$MOSDNS_DATA/$_mu_file" "$_mu_backup/$_mu_file" || exit 1
    done
    : >"$_mu_backup/pending" || exit 1
    mosdns_pid >/dev/null 2>&1 && _mu_running=1
    _mu_changed=1
    # 同一目录内 rename；三文件是可恢复事务，并非跨文件原子切换。
    for _mu_file in geosite_cn.txt geosite_proxy.txt geoip_cn.txt; do
        cp -f "$_mu_dir/$_mu_file" "$MOSDNS_DATA/$_mu_file.new" || exit 1
        mv -f "$MOSDNS_DATA/$_mu_file.new" "$MOSDNS_DATA/$_mu_file" || exit 1
    done
    if [ "$_mu_running" = 1 ]; then
        say "mosdns 规则已更新，正在重启 mosdns 生效..."
        mosdns_stop
        mosdns_start || { err "mosdns 新规则启动失败，正在回滚"; exit 1; }
    fi
    rm -f "$_mu_backup/pending" || exit 1
    _mu_committed=1
    rm -rf "$_mu_backup"
    logger "mosdns：规则更新完成（direct=${_mu_dsz}B proxy=${_mu_psz}B cnip=${_mu_isz}B）"
    exit 0
)
