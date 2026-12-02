#!/bin/sh
# LanBridge - 核心进程服务管理（启动/停止/状态/开机自启）
# 依赖：common.sh detect.sh config.sh store.sh

INITD=/etc/init.d/lanbridge

# 测试模式：禁止系统级写入（供 CI/本地测试）
_sx_skip_system_write() {
    [ "${LB_TEST_MODE:-0}" = "1" ] || return 1
    logger "测试模式：跳过系统级写入（$1）"
    return 0
}
PROFILE_FILES="/etc/profile"
[ -d /etc/profile.d ] && PROFILE_FILES="$PROFILE_FILES /etc/profile.d/lanbridge.sh"

# ---------- 进程 ----------
# 读取 pid（优先 pid 文件，其次按进程名匹配）
service_pid() {
    if [ "$(cfg_get proxy_engine)" = mihomo ];then
        _p=$(cat "$TMPDIR/mihomo.pid" 2>/dev/null)
        case "$_p" in ''|*[!0-9]*) return 1;;esac
        [ "$(readlink "/proc/$_p/exe")" = "$CRASHDIR/bin/mihomo" ] && pid_alive "$_p" || return 1
        echo "$_p";return 0
    fi
    if [ -f "$CORE_PID" ]; then
        _p=$(cat "$CORE_PID" 2>/dev/null)
        if pid_alive "$_p" && [ "$(readlink "/proc/$_p/exe")" = "$CORE" ]; then
            echo "$_p"
            return 0
        fi
    fi
    # 通过 /proc 匹配（仅匹配运行正式配置的进程，避免误伤测速临时实例）
    for _d in /proc/[0-9]*; do
        [ -r "$_d/cmdline" ] || continue
        [ "$(readlink "$_d/exe")" = "$CORE" ] || continue
        _cmd=$(tr '\0' ' ' <"$_d/cmdline" 2>/dev/null)
        case "$_cmd" in
            *"$CORE run -c $CORE_CONF"*|*"$CORE"-c*) echo "${_d#/proc/}"; return 0 ;;
        esac
    done
    return 1
}

# 进程运行时长（秒）
service_uptime() {
    _pid=$(service_pid) || return 1
    if [ -r "/proc/$_pid/stat" ]; then
        _btime=$(awk '/^btime/{print $2}' /proc/stat 2>/dev/null)
        _st=$(awk '{print $22}' "/proc/$_pid/stat" 2>/dev/null)
        _now=$(date +%s)
        if [ -n "$_btime" ] && [ -n "$_st" ]; then
            echo $((_now - _btime - _st / 100))
            return 0
        fi
    fi
    echo 0
}

# 是否运行中（进程存活即算运行；TUN 接口状态在状态展示里单独提示，避免误报未运行）
service_status() {
    _pid=$(service_pid) || return 1
    [ -n "$_pid" ] || return 1
    return 0
}

# 等待核心就绪：$1=超时秒
service_wait_ready() {
    _max=${1:-25}
    _i=0
    while [ "$_i" -lt "$_max" ]; do
        if service_status; then
            # 端口监听检测（有 netstat/ss 时）
            if have netstat; then
                netstat -lntu 2>/dev/null | grep -q ":$socks_port " && return 0
            elif have ss; then
                ss -lntu 2>/dev/null | grep -q ":$socks_port " && return 0
            else
                sleep 2
                service_status && return 0
            fi
        fi
        sleep 1
        _i=$((_i + 1))
    done
    return 1
}

# ---------- 启动方式 ----------
# 统一由 start.sh 管理核心进程（nohup + pid）；开机由 init.d/开机钩子调用 start.sh start。
service_start_method() {
    echo legacy
}

# A dedicated include handles firewall reloads without running boot initialization.
service_install_firewall_recovery() {
    have uci || return 0
    uci -q get firewall >/dev/null 2>&1 || return 0
    uci set firewall.lanbridge_recovery=include
    uci set firewall.lanbridge_recovery.type='script'
    uci set firewall.lanbridge_recovery.path="$CRASHDIR/scripts/libs/firewall-event.sh"
    uci set firewall.lanbridge_recovery.enabled='1'
    uci set firewall.lanbridge_recovery.reload='1'
    uci commit firewall
}

# 安装/更新开机 init.d 脚本（简单 rc.common 脚本，非 procd：确保整条启动链执行）
service_install_initd() {
    _sx_skip_system_write install_initd && return 0
    service_install_firewall_recovery
    [ -f /etc/rc.common ] || return 1
    cat >"$INITD" <<EOF
#!/bin/sh /etc/rc.common
# LanBridge 开机启动脚本（由 LanBridge 自动生成）
START=99
STOP=10

start() {
    ( n=0;while [ ! -f "$CRASHDIR/scripts/starts/general_init.sh" ] && [ \$n -lt 60 ];do sleep 2;n=\$((n+1));done;/bin/sh "$CRASHDIR/scripts/starts/general_init.sh" >>"$LOG_DIR/boot.log" 2>&1 ) &
}

stop() {
    /bin/sh "$CRASHDIR/scripts/start.sh" stop >>"$LOG_DIR/boot.log" 2>&1
}

restart() {
    stop
    start
}

boot() {
    start "\$@"
}
EOF
    chmod 755 "$INITD"
    logger "已安装开机启动脚本：$INITD"
    return 0
}

service_remove_initd() {
    _sx_skip_system_write remove_initd && return 0
    if [ -x "$INITD" ]; then
        "$INITD" disable >/dev/null 2>&1
    fi
    rm -f "$INITD"
    logger "已移除开机启动脚本"
}

# ---------- 启停 ----------
service_start() {
    if service_status; then
        logger "服务已在运行（pid=$(service_pid)）"
        return 0
    fi
    mkdir -p "$TMPDIR" "$LOG_DIR"
    if /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" enabled;then
        /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" start xray "$CORE_CONF"
        return $?
    fi
    logger "启动 Xray 核心（pid 文件：$CORE_PID）"
    rm -f "$CORE_PID"
    (
        export XRAY_LOCATION_ASSET="$GEO_DIR"
        cd "$CRASHDIR" || exit 1
        # 路由器 BusyBox 可能没有 nohup/setsid；优先 start-stop-daemon（OpenWrt 自带），
        # 再回退 nohup / setsid / 普通后台（忽略 HUP，stdin 指向 /dev/null）
        _spawned=0
        if have start-stop-daemon; then
            start-stop-daemon -S -q -b -m -p "$CORE_PID" -x "$CORE" -- run -c "$CORE_CONF" \
                </dev/null >>"$CORE_LOG" 2>&1 && _spawned=1
        fi
        if [ "$_spawned" = "0" ] && have nohup; then
            nohup "$CORE" run -c "$CORE_CONF" </dev/null >>"$CORE_LOG" 2>&1 &
            echo $! >"$CORE_PID"
            _spawned=1
        elif [ "$_spawned" = "0" ] && have setsid; then
            setsid "$CORE" run -c "$CORE_CONF" </dev/null >>"$CORE_LOG" 2>&1 &
            echo $! >"$CORE_PID"
            _spawned=1
        elif [ "$_spawned" = "0" ]; then
            ( trap '' HUP; exec "$CORE" run -c "$CORE_CONF" </dev/null >>"$CORE_LOG" 2>&1 ) &
            echo $! >"$CORE_PID"
        fi
    )
    _i=0
    while [ "$_i" -lt 10 ]; do
        sleep 1
        if service_status; then
            # 先取到变量再写文件：避免重定向先截断 pid 文件导致读到空值
            _ready_pid=$(service_pid 2>/dev/null)
            [ -n "$_ready_pid" ] && printf '%s\n' "$_ready_pid" >"$CORE_PID"
            logger "Xray 核心已启动（pid=${_ready_pid:-?}）"
            return 0
        fi
        _i=$((_i + 1))
    done
    err "Xray 核心启动失败，请查看日志：$CORE_LOG"
    tail -n 15 "$CORE_LOG" 2>/dev/null | sed 's/^/  /'
    return 1
}

service_stop() {
    if /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" enabled;then
        /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" stop || return 1
    fi
    _pid=$(service_pid)
    if [ -z "$_pid" ]; then
        rm -f "$CORE_PID"
        return 0
    fi
    logger "停止 Xray 核心（pid=$_pid）"
    kill "$_pid" 2>/dev/null
    _i=0
    while [ "$_i" -lt 8 ]; do
        sleep 1
        _pid=$(service_pid) || break
        _i=$((_i + 1))
    done
    if _pid=$(service_pid); then
        [ -n "$_pid" ] && kill -9 "$_pid" 2>/dev/null
        sleep 1
    fi
    rm -f "$CORE_PID"
    return 0
}

service_restart() {
    # 节点/规则变化必须重新生成配置并同步 DNS/防火墙，不能只重启旧配置进程。
    sh "$CRASHDIR/scripts/start.sh" restart
}

# 生成运行环境变量文件（供 init.d 使用）
service_write_env() {
    _env="$TMPDIR/env.sh"
    {
        echo "export CRASHDIR='$CRASHDIR'"
        echo "export TMPDIR='$TMPDIR'"
        echo "export XRAY_LOCATION_ASSET='$GEO_DIR'"
        echo "export PATH=\"\$PATH:$CRASHDIR/tools\""
    } >"$_env"
    chmod 600 "$_env"
}

# ---------- 状态展示 ----------
# 通过 xray api 获取统计（失败静默）
service_api_stats() {
    [ -x "$CORE" ] || return 1
    _pid=$(service_pid) || return 1
    "$CORE" api statssys --server="127.0.0.1:$api_port" 2>/dev/null
}

service_api_traffic() {
    [ -x "$CORE" ] || return 1
    _pid=$(service_pid) || return 1
    "$CORE" api statsquery --server="127.0.0.1:$api_port" 2>/dev/null
}

# 汇总流量（输出 "上行字节 下行字节"；无数据输出空）
service_traffic_sum() {
    if [ "$(cfg_get proxy_engine)" = mihomo ];then
        _secret=$(cat "$CRASHDIR/configs/mihomo/controller.secret" 2>/dev/null)
        curl -sf --max-time 3 -H "Authorization: Bearer $_secret" $(lb_controller_url)/connections | lua "$CRASHDIR/scripts/libs/mihomo-control.lua" traffic
        return
    fi
    _txt=$(service_api_traffic 2>/dev/null) || return 0
    [ -n "$_txt" ] || return 0
    echo "$_txt" | awk '
        /"name"/ {
            line=$0
            if (line ~ /uplink/) {mode="up"; next}
            if (line ~ /downlink/) {mode="down"; next}
        }
        /"value"/ {
            v=$0; sub(/.*"value"[ \t]*:[ \t]*/,"",v); sub(/[^0-9].*/,"",v)
            if (mode=="up") up+=v; else if (mode=="down") down+=v
        }
        END {if (up+down>0) printf "%d %d\n", up, down}'
}

# 友好流量格式
fmt_traffic() {
    awk -v b="${1:-0}" 'BEGIN{
        split("B KB MB GB TB",u," ");
        i=1;
        while (b>=1024 && i<5) {b/=1024; i++}
        printf "%.2f %s", b, u[i]
    }'
}

# 状态页面文本
service_show_status() {
    title "运行状态"
    say "  安装目录 ：$CRASHDIR"
    if service_status; then
        _pid=$(service_pid)
        _up=$(service_uptime 2>/dev/null)
        green "● 服务运行中"
        say "  进程 PID ：$_pid"
        [ -n "$_up" ] && say "  运行时长 ：$(awk -v s="$_up" 'BEGIN{h=int(s/3600);m=int((s%3600)/60);printf "%d小时%d分",h,m}')"
        say "  代理模式 ：$redir_mode（$proxy_scope）"
        say "  当前节点 ：$(config_active_node_name)"
        if [ "$redir_mode" = "tun" ]; then
            if have ip && ip link show "$tun_name" >/dev/null 2>&1; then
                ip link show "$tun_name" 2>/dev/null | head -n 1 | sed 's/^/  TUN 接口 ：/'
            else
                yellow "  TUN 接口 ：未就绪（核心进程在运行但 $tun_name 不存在，网络可能不通；建议切 tproxy）"
            fi
        fi
        say "  监听端口 ：dns=$dns_port socks=$socks_port http=$http_port api=$api_port"
        _pf=$(cfg_get port_filter)
        [ -z "$_pf" ] && _pf=ON
        say "  端口过滤 ：$_pf（放行：$(cfg_get allow_ports)）"
        _stats=$(service_api_stats 2>/dev/null)
        if [ -n "$_stats" ]; then
            _sys=$(echo "$_stats" | awk -F'[:,]' '/"Sys"/{gsub(/[^0-9]/,"",$2);print $2}')
            _gor=$(echo "$_stats" | awk -F'[:,]' '/"NumGoroutine"/{gsub(/[^0-9]/,"",$2);print $2}')
            [ -n "$_sys" ] && say "  内存占用 ：$((_sys / 1024 / 1024)) MB"
            [ -n "$_gor" ] && say "  Goroutine：$_gor"
        fi
        _tr=$(service_traffic_sum 2>/dev/null)
        if [ -n "$_tr" ]; then
            _upb=$(echo "$_tr" | awk '{print $1}')
            _dnb=$(echo "$_tr" | awk '{print $2}')
            say "  累计流量 ：↑ $(fmt_traffic "$_upb")  ↓ $(fmt_traffic "$_dnb")"
        fi
    else
        red "○ 服务未运行"
    fi
    say "  核心版本 ：$(core_version 2>/dev/null || echo '未知')"
    say "  规则库   ：$([ -s "$GEO_DIR/geosite.dat" ] && echo "已安装（$(fsize "$GEO_DIR/geosite.dat") 字节）" || echo '未安装')"
    command -v mosdns_status >/dev/null 2>&1 && mosdns_status
}

# ---------- 开机自启 ----------
# 清理旧的 LanBridge 配置行（多版本安装叠加时会残留多条 PATH/alias）
_profile_clean_sx() {
    _pc_pf=$1
    _pc_tmp="$_pc_pf.tmp.$$"
    awk '
        /^#lanbridge$/ { next }
        /^alias (lanbridge|sx)=/ { next }
        /^export CRASHDIR=.*LanBridge/ { next }
        /^export PATH=.*LanBridge\/bin/ { next }
        { print }
    ' "$_pc_pf" >"$_pc_tmp" 2>/dev/null && mv -f "$_pc_tmp" "$_pc_pf" 2>/dev/null
    rm -f "$_pc_tmp" 2>/dev/null
}

# 写 lanbridge 命令别名到 profile（先清理旧行，避免重复）
service_write_profile() { return 0; }
service_remove_profile() { return 0; }

# Xiaomi 官方（镜像化系统）开机钩子：/data/lanbridge_init.sh + uci firewall include
service_install_xiaomi_hook() {
    _sx_skip_system_write install_xiaomi_hook && return 0
    _tpl="$CRASHDIR/scripts/starts/snapshot_init.sh"
    [ -f "$_tpl" ] || { err "缺少 snapshot_init.sh 模板"; return 1; }
    _hook=/data/lanbridge_init.sh
    sed -e "s|@CRASHDIR@|$CRASHDIR|g" -e "s|@TMPDIR@|$TMPDIR|g" "$_tpl" >"$_hook.tmp.$$" || return 1
    chmod 755 "$_hook.tmp.$$"
    mv -f "$_hook.tmp.$$" "$_hook"
    if have uci; then
        uci -q delete firewall.lanbridge >/dev/null 2>&1
        uci set firewall.lanbridge=include
        uci set firewall.lanbridge.type='script'
        uci set firewall.lanbridge.path="$_hook"
        uci set firewall.lanbridge.enabled='1'
        uci commit firewall
        logger "已写入 uci firewall 开机钩子：$_hook"
    else
        warn "缺少 uci，无法写入 firewall include，将使用 rc.local 兜底"
        service_install_rclocal
    fi
    return 0
}

service_remove_xiaomi_hook() {
    _sx_skip_system_write remove_xiaomi_hook && return 0
    if have uci; then
        uci -q delete firewall.lanbridge >/dev/null 2>&1
        uci commit firewall 2>/dev/null
    fi
    rm -f /data/lanbridge_init.sh
    logger "已移除小米开机钩子"
}

# rc.local 兜底
service_install_rclocal() {
    _sx_skip_system_write install_rclocal && return 0
    _rc=/etc/rc.local
    [ -f "$_rc" ] || return 1
    grep -q 'lanbridge' "$_rc" 2>/dev/null && return 0
    # 在 exit 0 之前插入
    _tmp="$_rc.tmp.$$"
    awk -v cmd="(sleep 20; $CRASHDIR/lanbridge.sh start) & #lanbridge" '
        /^[[:space:]]*exit[[:space:]]+0/ && !done {print cmd; done=1}
        {print}
        END{if (!done) print cmd}' "$_rc" >"$_tmp" && mv -f "$_tmp" "$_rc"
    chmod 755 "$_rc" 2>/dev/null
    logger "已写入 /etc/rc.local 自启"
}

service_remove_rclocal() {
    _sx_skip_system_write remove_rclocal && return 0
    [ -f /etc/rc.local ] || return 0
    grep -q 'lanbridge' /etc/rc.local || return 0
    _tmp=/etc/rc.local.tmp.$$
    grep -v 'lanbridge' /etc/rc.local >"$_tmp" 2>/dev/null
    mv -f "$_tmp" /etc/rc.local
}

# systemd 服务（标准 Linux）
service_install_systemd() {
    _sx_skip_system_write install_systemd && return 0
    [ -d /etc/systemd/system ] || return 1
    _unit=/etc/systemd/system/lanbridge.service
    cat >"$_unit" <<EOF
[Unit]
Description=LanBridge (Xray transparent proxy)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh $CRASHDIR/scripts/start.sh start
ExecStop=/bin/sh $CRASHDIR/scripts/start.sh stop
TimeoutStartSec=120

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload 2>/dev/null
    systemctl enable lanbridge >/dev/null 2>&1
    logger "已安装 systemd 服务"
}

service_remove_systemd() {
    _sx_skip_system_write remove_systemd && return 0
    [ -f /etc/systemd/system/lanbridge.service ] || return 0
    systemctl disable lanbridge >/dev/null 2>&1
    rm -f /etc/systemd/system/lanbridge.service
    systemctl daemon-reload 2>/dev/null
}

# 安装全部自启
service_autostart_install() {
    service_write_env
    service_write_profile
    case "$SYSTYPE" in
        mi_snapshot)
            service_install_xiaomi_hook
            service_install_initd
            ;;
        openwrt)
            service_install_initd
            [ -x "$INITD" ] && "$INITD" enable >/dev/null 2>&1
            ;;
        systemd)
            service_install_systemd
            ;;
        *)
            if [ -f /etc/rc.common ]; then
                service_install_initd
                [ -x "$INITD" ] && "$INITD" enable >/dev/null 2>&1
            else
                service_install_rclocal
            fi
            ;;
    esac
    logger "开机自启配置完成"
}

service_autostart_remove() {
    if have uci;then uci -q delete firewall.lanbridge_recovery;uci commit firewall 2>/dev/null;fi
    service_remove_xiaomi_hook
    service_remove_initd
    service_remove_rclocal
    service_remove_systemd
    service_remove_profile
    logger "开机自启已移除"
}

# 判断自启是否已安装
service_autostart_enabled() {
    for link in /etc/rc.d/S*lanbridge; do
        [ -L "$link" ] && [ "$(readlink -f "$link")" = "$INITD" ] && return 0
    done
    if have uci && [ "$(uci -q get firewall.lanbridge.path)" = /data/lanbridge_init.sh ] &&
       [ "$(uci -q get firewall.lanbridge.enabled)" = 1 ] && [ -f /data/lanbridge_init.sh ]; then
        return 0
    fi
    if have systemctl && systemctl is-enabled --quiet lanbridge 2>/dev/null; then return 0; fi
    grep -q '#lanbridge$' /etc/rc.local 2>/dev/null
}

service_autostart_installed() {
    [ -f /data/lanbridge_init.sh ] && return 0
    [ -f "$INITD" ] && return 0
    [ -f /etc/systemd/system/lanbridge.service ] && return 0
    grep -q 'lanbridge' /etc/rc.local 2>/dev/null && return 0
    return 1
}
