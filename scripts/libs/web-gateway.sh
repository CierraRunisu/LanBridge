#!/bin/sh
# One LAN management listener, with separate loopback backends and cookie scopes.
WEB_GATEWAY_DIR="$TMPDIR/web-gateway"
WEB_GATEWAY_CONF="$WEB_GATEWAY_DIR/nginx.conf"
WEB_GATEWAY_PID="$WEB_GATEWAY_DIR/nginx.pid"
WEB_PRIVATE_PORT=18889

web_gateway_needed() {
    /bin/sh "$CRASHDIR/scripts/libs/three-x-runtime.sh" enabled
}

web_gateway_running() {
    _gw_pid=$(cat "$WEB_GATEWAY_PID" 2>/dev/null) || return 1
    case "$_gw_pid" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$_gw_pid/exe" 2>/dev/null)" = "$(readlink -f "$(command -v nginx)" 2>/dev/null)" ] ||
        return 1
    tr '\000' ' ' <"/proc/$_gw_pid/cmdline" 2>/dev/null | grep -Fq "$WEB_GATEWAY_CONF"
}

web_gateway_test() {
    local public="$1" host panel
    have nginx || { err '共用管理端口需要 nginx';return 1; }
    host=$(lb_lan_ip)
    case "$host" in ''|*[!0-9.]*) err '无法识别管理网关的 LAN IPv4';return 1;; esac
    case "$public" in ''|*[!0-9]*) err '管理端口无效';return 1;; esac
    panel=$(lua "$CRASHDIR/scripts/libs/three-x-state.lua" "$CRASHDIR" port) || return 1
    if [ "$public" = "$WEB_PRIVATE_PORT" ] || [ "$panel" = "$WEB_PRIVATE_PORT" ] || [ "$panel" = "$public" ];then
        err '管理端口与内部 HTTP 后端端口冲突'
        return 1
    fi
    mkdir -p "$WEB_GATEWAY_DIR" || return 1
    cat >"$WEB_GATEWAY_CONF.next" <<EOF
worker_processes 1;
pid "$WEB_GATEWAY_PID";
error_log "$WEB_GATEWAY_DIR/error.log" warn;
events { worker_connections 256; }
http {
    access_log off;
    client_max_body_size 64m;
    client_body_temp_path "$WEB_GATEWAY_DIR/body";
    proxy_temp_path "$WEB_GATEWAY_DIR/proxy";
    server {
        listen $host:$public;
        set \$lanbridge_upgrade close;
        if (\$http_upgrade != "") { set \$lanbridge_upgrade upgrade; }
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Host \$http_host;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Port \$server_port;
        proxy_set_header Forwarded "";
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$lanbridge_upgrade;
        proxy_read_timeout 360s;
        proxy_buffering off;
        proxy_request_buffering off;
        proxy_redirect off;
        location = /lanbridge-3x { return 302 /lanbridge-3x/; }
        location ^~ /lanbridge-3x/ { proxy_pass http://127.0.0.1:$panel; }
        location / { proxy_pass http://127.0.0.1:$WEB_PRIVATE_PORT; }
    }
}
EOF
    nginx -t -p "$WEB_GATEWAY_DIR/" -c "$WEB_GATEWAY_CONF.next" >"$WEB_GATEWAY_DIR/check.log" 2>&1 || {
        err '管理网关配置校验失败'
        return 1
    }
    mv -f "$WEB_GATEWAY_CONF.next" "$WEB_GATEWAY_CONF"
}

web_gateway_start() {
    nginx -p "$WEB_GATEWAY_DIR/" -c "$WEB_GATEWAY_CONF" >"$WEB_GATEWAY_DIR/start.log" 2>&1 &&
        web_gateway_running
}

web_gateway_stop() {
    if web_gateway_running;then
        kill "$_gw_pid" 2>/dev/null || return 1
        for _gw_wait in 1 2 3;do
            web_gateway_running || return 0
            sleep 1
        done
        return 1
    fi
}
