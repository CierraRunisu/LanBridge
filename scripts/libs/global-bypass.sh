#!/bin/sh

lb_bypass_enabled() {
    [ -s "$CRASHDIR/configs/global-bypass.list" ]
}

lb_bypass_domains() {
    lb_bypass_enabled && grep -Eqv '^([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]*:[0-9a-f:]+)(/[0-9]+)?$' "$CRASHDIR/configs/global-bypass.list"
}

lb_bypass_rules() {
    lua "$CRASHDIR/scripts/libs/bypass-rules.lua" "$CRASHDIR" "$@"
}

lb_bypass_sets_load() {
    local commands
    commands=$(lb_bypass_rules ipset) || return 1
    printf '%s\n' "$commands" | _run ipset restore -exist
}

lb_bypass_sets_clean() {
    local set
    for set in LB_BY4 LB_BY6 LB_BY4_NEW LB_BY6_NEW LB_BD4 LB_BD6; do
        _run ipset destroy "$set" >/dev/null 2>&1 || :
    done
}

lb_bypass_dns_running() {
    local pid dir
    dir="$TMPDIR/bypass-dns"
    pid=$(cat "$dir/pid" 2>/dev/null) || return 1
    case "$pid" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$pid/exe" 2>/dev/null)" = "$CRASHDIR/bin/mosdns" ] &&
        tr '\000' '\n' 2>/dev/null <"/proc/$pid/cmdline" | grep -Fxq "$dir/config.yaml"
}

lb_bypass_dns_stop() {
    local pid dir attempt
    dir="$TMPDIR/bypass-dns"
    if lb_bypass_dns_running; then
        pid=$(cat "$dir/pid") || return 1
        kill "$pid" 2>/dev/null || :
        for attempt in 1 2 3; do
            lb_bypass_dns_running || break
            sleep 1
        done
        if lb_bypass_dns_running; then kill -KILL "$pid" 2>/dev/null || return 1; fi
    fi
    rm -f "$dir/pid"
}

lb_bypass_dns_start() {
    local dir upstream attempt
    upstream=$(printf '%s' "$1" | tr '#' ':')
    dir="$TMPDIR/bypass-dns"
    lb_bypass_dns_stop || return 1
    if port_in_use 15157; then
        logger "域名绕过所需的本机 DNS 端口 15157 已被占用" 31
        return 1
    fi
    (umask 077; mkdir -p "$dir" && lb_bypass_rules dns "$upstream" "$dir") || return 1
    (umask 077; start-stop-daemon -S -q -b -m -p "$dir/pid" -x "$CRASHDIR/bin/mosdns" -- \
        start -c "$dir/config.yaml" >"$dir/log" 2>&1) || return 1
    for attempt in 1 2 3 4 5; do
        if lb_bypass_dns_running && port_in_use 15157; then return 0; fi
        sleep 1
    done
    logger "域名绕过 DNS 启动失败，请查看 $dir/log" 31
    lb_bypass_dns_stop
    return 1
}
