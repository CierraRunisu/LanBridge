#!/bin/sh
# LanBridge - 轻量 Web 面板（busybox httpd / uhttpd / lighttpd + CGI）
# 默认关闭；开启后使用管理员密码登录

WEB_DIR="$CRASHDIR/web"
WEB_PID="$TMPDIR/httpd.pid"
WEB_PORT_FILE="$TMPDIR/httpd.port"
WEB_ENV_FILE="$CRASHDIR/configs/web_env.sh"
. "$CRASHDIR/scripts/libs/web-gateway.sh"

# 生成/读取面板 token
web_token() {
    _t=$(cfg_get webui_token)
    if [ -z "$_t" ]; then
        _t=$(rand_str 24)
        cfg_set webui_token "$_t"
    fi
    echo "$_t"
}

# 写 CGI 环境文件（放在 web 根目录之外）
web_write_env() {
    mkdir -p "$CRASHDIR/configs" 2>/dev/null
    cat >"$WEB_ENV_FILE" <<EOF
# LanBridge Web 面板 CGI 环境（自动生成）
CRASHDIR="$CRASHDIR"
LB_TMPDIR="$TMPDIR"
LB_WEB_GATEWAY="${_web_use_gateway:-0}"
EOF
    chmod 600 "$WEB_ENV_FILE" 2>/dev/null
    chmod +x "$WEB_DIR/cgi-bin/api.sh" "$WEB_DIR/cgi-bin/backup.sh" 2>/dev/null
    rm -f "$WEB_DIR/cgi-bin/env.sh" 2>/dev/null
}

# 检测可用的 HTTP 服务：busybox / uhttpd / lighttpd / none
web_server_kind() {
    if have httpd; then
        echo busybox
    elif have uhttpd; then
        echo uhttpd
    elif have lighttpd; then
        echo lighttpd
    else
        echo none
    fi
}

# 启动对应 HTTP 服务（返回后台 pid）
web_spawn_server() {
    _kind=$1
    _port=$2
    local bind_host="${3:-$(lb_lan_ip)}"
    case "$_kind" in
    busybox)
        # busybox httpd：-f 前台、-p 监听、-h 根目录
        httpd -f -p "$bind_host:$_port" -h "$WEB_DIR" >/dev/null 2>&1 &
        echo $!
        ;;
    uhttpd)
        # OpenWrt uhttpd：-f 前台、-t 脚本超时（升级/测速可能较久）、-D 禁止目录列表、-S 禁止符号链接逃逸
        uhttpd -f -p "$bind_host:$_port" -h "$WEB_DIR" -x /cgi-bin -t 300 -D -S >/dev/null 2>&1 &
        echo $!
        ;;
    lighttpd)
        _conf="$TMPDIR/lighttpd-web.conf"
        cat >"$_conf" <<EOF
server.document-root = "$WEB_DIR"
server.port = $_port
server.bind = "$bind_host"
server.modules = ("mod_cgi", "mod_access", "mod_accesslog")
cgi.assign = (".sh" => "/bin/sh")
url.access-deny = ("env.sh")
index-file.names = ("index.html")
server.pid-file = "$WEB_PID"
accesslog.filename = "/dev/null"
EOF
        lighttpd -D -f "$_conf" >/dev/null 2>&1 &
        echo $!
        ;;
    esac
}

# 启动 Web 面板
web_start() {
    if [ ! -f "$WEB_DIR/index.html" ]; then
        err "Web 面板文件缺失：$WEB_DIR/index.html"
        return 1
    fi
    _port=${webui_port:-8889}
    local public_port="$_port" backend_port="$_port" backend_host
    local _web_use_gateway=0
    backend_host=$(lb_lan_ip)
    if web_gateway_needed;then
        _web_use_gateway=1
        backend_port=$WEB_PRIVATE_PORT
        backend_host=127.0.0.1
    fi

    # 已在运行且端口未变：只刷新环境文件，不 stop/start。
    # 否则“保存设置 → 自动重启服务 → afstart 再启动 Web”会杀掉正在处理保存请求的
    # CGI 进程，浏览器就会看到 502 Bad Gateway。
    if [ -f "$WEB_PID" ] && pid_alive "$(cat "$WEB_PID" 2>/dev/null)"; then
        _wp_cmd=$(tr '\0' ' ' <"/proc/$(cat "$WEB_PID" 2>/dev/null)/cmdline" 2>/dev/null)
        case "$_wp_cmd" in
        *"$WEB_DIR"*)
            if [ "$(cat "$WEB_PORT_FILE" 2>/dev/null)" = "$public_port" ] &&
               [ "$(cat "$WEB_PORT_FILE.backend" 2>/dev/null)" = "$backend_host:$backend_port" ] &&
               { { [ "$_web_use_gateway" = 1 ] && web_gateway_running; } ||
                 { [ "$_web_use_gateway" = 0 ] && ! web_gateway_running; }; }; then
                web_write_env
                logger "Web 面板已在运行（端口 $_port），跳过重启"
                return 0
            fi
            ;;
        esac
    fi

    _kind=$(web_server_kind)
    if [ "$_kind" = "none" ]; then
        err "当前系统没有可用的 HTTP 服务（httpd / uhttpd / lighttpd 均未找到），Web 面板无法启用"
        echo "  → 所有功能仍可通过 SSH 菜单/CLI 使用，例如："
        echo "      lanbridge node list       节点/订阅/测速"
        echo "      lanbridge dns status      DNS 设置"
        echo "      lanbridge convert ...     本地订阅转换"
        echo "  → 如需 Web：安装 busybox httpd、uhttpd 或 lighttpd 后重试"
        return 1
    fi
    if [ "$_web_use_gateway" = 1 ];then
        web_gateway_test "$public_port" || return 1
    fi
    web_stop >/dev/null 2>&1 || return 1
    web_write_env
    mkdir -p "$TMPDIR" "$WEB_DIR/acl" "$WEB_DIR/subscribe"
    chmod 755 "$WEB_DIR/acl" "$WEB_DIR/subscribe" 2>/dev/null
    _pid=$(web_spawn_server "$_kind" "$backend_port" "$backend_host")
    [ -n "$_pid" ] && echo "$_pid" >"$WEB_PID"
    echo "$public_port" >"$WEB_PORT_FILE"
    sleep 1
    _ok=0
    if port_in_use "$backend_port"; then
        _ok=1
    elif [ -n "$_pid" ] && pid_alive "$_pid"; then
        _ok=1
    fi
    # uhttpd 不同版本对 -f 支持不一致：失败时再试不带 -f（守护进程模式）
    if [ "$_ok" = "0" ] && [ "$_kind" = "uhttpd" ]; then
        [ -n "$_pid" ] && kill "$_pid" 2>/dev/null
        uhttpd -p "$backend_host:$backend_port" -h "$WEB_DIR" -x /cgi-bin >/dev/null 2>&1 &
        _pid=$!
        echo "$_pid" >"$WEB_PID"
        sleep 1
        if port_in_use "$backend_port" || { [ -n "$_pid" ] && pid_alive "$_pid"; }; then
            _ok=1
        fi
    fi
    if [ "$_ok" = 1 ] && [ "$_web_use_gateway" = 1 ];then
        if ! curl -fsS --max-time 3 --noproxy '*' "http://127.0.0.1:$backend_port/" >/dev/null ||
           ! web_gateway_start;then
            _ok=0
        fi
    fi
    if [ "$_ok" = "1" ]; then
        printf '%s\n' "$backend_host:$backend_port" >"$WEB_PORT_FILE.backend"
        logger "Web 面板已启动：$_kind，端口 $public_port"
        green "Web 面板：http://<路由器IP>:$public_port/"
        return 0
    fi
    [ -n "$_pid" ] && kill "$_pid" 2>/dev/null
    rm -f "$WEB_PID"
    err "Web 面板启动失败（$_kind，端口 $public_port 可能被占用或启动参数不兼容）"
    return 1
}

# 停止 Web 面板
web_stop() {
    web_gateway_stop || return 1
    if [ -f "$WEB_PID" ]; then
        _p=$(cat "$WEB_PID" 2>/dev/null)
        case "$_p" in ''|*[!0-9]*) ;;*) _wc=$(tr '\0' ' ' <"/proc/$_p/cmdline" 2>/dev/null);case "$_wc" in *"$WEB_DIR"*) kill "$_p" 2>/dev/null;;esac;;esac
        rm -f "$WEB_PID"
    fi
    # 兜底：结束由本目录提供服务的 httpd/uhttpd/lighttpd
    if have pidof; then
        for _n in httpd uhttpd lighttpd; do
            for _p in $(pidof "$_n" 2>/dev/null); do
                _cmd=$(tr '\0' ' ' <"/proc/$_p/cmdline" 2>/dev/null)
                case "$_cmd" in *"$WEB_DIR"*) kill "$_p" 2>/dev/null ;; esac
            done
        done
    fi
    rm -f "$WEB_PORT_FILE.backend"
    logger "Web 面板已停止"
    return 0
}

web_status() {
    if [ -f "$WEB_PID" ] && pid_alive "$(cat "$WEB_PID" 2>/dev/null)" &&
       { ! web_gateway_needed || web_gateway_running; }; then
        _port=$(cat "$WEB_PORT_FILE" 2>/dev/null)
        say "Web 面板：运行中（端口 ${_port:-$webui_port}）"
        say "访问地址：http://<路由器IP>:${_port:-$webui_port}/（管理员密码登录）"
        return 0
    fi
    say "Web 面板：未运行"
    return 1
}
