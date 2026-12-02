#!/bin/sh

lb_dnsproxy_enabled() {
    [ -n "${CRASHDIR:-}" ] && grep -q '"enabled":[[:space:]]*true' "$CRASHDIR/configs/dnsproxy.json" 2>/dev/null
}

_lb_dp_dir() {
    printf '%s/dnsproxy' "${TMPDIR:-/tmp/LanBridge}"
}

_lb_dp_alive() {
    local dp_dir dp_pid
    dp_dir=$(_lb_dp_dir)
    dp_pid=$(cat "$dp_dir/$1.pid" 2>/dev/null)
    case "$dp_pid" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$dp_pid/exe")" = "$dp_dir/dnsproxy" ] && kill -0 "$dp_pid" 2>/dev/null
}

lb_dnsproxy_stop() {
    local dp_dir dp_side dp_pid dp_wait
    dp_dir=$(_lb_dp_dir)
    for dp_side in foreign foreign_upstream domestic; do
        if _lb_dp_alive "$dp_side"; then
            dp_pid=$(cat "$dp_dir/$dp_side.pid")
            kill "$dp_pid" 2>/dev/null
            dp_wait=0
            while _lb_dp_alive "$dp_side" && [ "$dp_wait" -lt 5 ]; do
                sleep 1
                dp_wait=$((dp_wait+1))
            done
            if _lb_dp_alive "$dp_side"; then
                kill -KILL "$dp_pid" 2>/dev/null || return 1
            fi
        fi
        rm -f "$dp_dir/$dp_side.pid"
    done
    return 0
}

_lb_dp_launch() {
    local dp_dir dp_side dp_uid dp_port dp_host dp_arg
    dp_dir=$(_lb_dp_dir)
    dp_side=$1; dp_uid=$2; dp_port=$3; dp_host=${4:-127.0.0.1}
    set -- -l "$dp_host" -p "$dp_port" -u "$dp_dir/$dp_side.upstreams"
    set -- "$@" --timeout="$(cat "$dp_dir/$dp_side.timeout")"
    if [ -s "$dp_dir/$dp_side.fallback" ]; then
        set -- "$@" -f "$dp_dir/$dp_side.fallback"
    fi
    while IFS= read -r dp_arg; do set -- "$@" "$dp_arg"; done <"$dp_dir/$dp_side.options"
    if [ "$dp_side" = domestic ]; then
        while IFS= read -r dp_arg; do set -- "$@" -b "$dp_arg"; done <"$dp_dir/bootstrap"
    else
        set -- "$@" -b 127.0.0.1:15153
    fi
    start-stop-daemon -S -q -b -m -p "$dp_dir/$dp_side.pid" -x "$(command -v lua)" -- \
        "$CRASHDIR/scripts/libs/dnsproxy-exec.lua" "$dp_uid" "$dp_dir/dnsproxy" \
        "$@" --output="$dp_dir/$dp_side.log"
}

_lb_dp_foreign_hop_ready() {
    [ ! -f "$(_lb_dp_dir)/foreign_upstream.upstreams" ] && return 0
    _lb_dp_alive foreign_upstream && netstat -lntu 2>/dev/null | awk '
        $4=="127.0.0.2:15154" { if ($1=="tcp") tcp=1; if ($1=="udp") udp=1 }
        END { exit !(tcp && udp) }'
}

lb_dnsproxy_start() {
    local dp_dir dp_side dp_uid dp_wait dp_engine
    lb_dnsproxy_enabled || return 0
    dp_dir=$(_lb_dp_dir)
    [ -x "$CRASHDIR/bin/dnsproxy" ] || { logger "缺少 dnsproxy 组件" 31; return 1; }
    lb_dnsproxy_stop || return 1
    # Refuse identities registered to an unrelated service. These two UIDs are
    # scoped to the DNS processes and matched by LanBridge firewall rules.
    if awk -F: '$3==61256 || $3==61257 {found=1} END {exit !found}' /etc/passwd; then
        logger "dnsproxy 服务 UID 已被占用" 31
        return 1
    fi
    (umask 077; mkdir -p "$dp_dir") && chmod 711 "$dp_dir" || return 1
    if ! cmp -s "$CRASHDIR/bin/dnsproxy" "$dp_dir/dnsproxy"; then
        cp "$CRASHDIR/bin/dnsproxy" "$dp_dir/dnsproxy.new" &&
            chmod 755 "$dp_dir/dnsproxy.new" &&
            mv -f "$dp_dir/dnsproxy.new" "$dp_dir/dnsproxy" || return 1
    fi
    dp_engine=$(cfg_get proxy_engine)
    (
        umask 077
        for dp_side in domestic foreign foreign_upstream; do
            rm -f "$dp_dir/$dp_side.upstreams" "$dp_dir/$dp_side.fallback" \
                "$dp_dir/$dp_side.timeout" "$dp_dir/$dp_side.options" "$dp_dir/$dp_side.log"
        done
        rm -f "$dp_dir/options" "$dp_dir/bootstrap"
        lua "$CRASHDIR/scripts/libs/dnsproxy-command.lua" "$CRASHDIR" render "$dp_dir" "${TMPDIR:-/tmp/LanBridge}" "$dp_engine" || exit 1
        for dp_side in domestic foreign foreign_upstream; do
            [ -f "$dp_dir/$dp_side.upstreams" ] || continue
            case "$dp_side" in domestic) dp_uid=61256;; *) dp_uid=61257;; esac
            : >"$dp_dir/$dp_side.log"
            chown "$dp_uid:$dp_uid" "$dp_dir/$dp_side.upstreams" "$dp_dir/$dp_side.fallback" "$dp_dir/$dp_side.log" || exit 1
        done
    ) || return 1
    if ! _lb_dp_launch domestic 61256 15153 ||
       { [ -f "$dp_dir/foreign_upstream.upstreams" ] && ! _lb_dp_launch foreign_upstream 61257 15154 127.0.0.2; } ||
       ! _lb_dp_launch foreign 61257 15154; then
        lb_dnsproxy_stop
        return 1
    fi
    dp_wait=0
    while [ "$dp_wait" -lt 8 ]; do
        if _lb_dp_alive domestic && _lb_dp_alive foreign &&
           port_in_use 15153 && port_in_use 15154 && _lb_dp_foreign_hop_ready; then
            logger "双 dnsproxy 已启动"
            return 0
        fi
        sleep 1
        dp_wait=$((dp_wait+1))
    done
    logger "双 dnsproxy 启动失败，请检查 $dp_dir 下的日志" 31
    lb_dnsproxy_stop
    return 1
}
