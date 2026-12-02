#!/bin/sh
# Manages the inbound-only Xray instance used while Mihomo runs.
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CRASHDIR=$ROOT
export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
umask 077
mkdir -p "$TMPDIR" || exit 1
REMOTE_CORE_CONF="$TMPDIR/remote-xray.json"
REMOTE_PID="$TMPDIR/remote-xray.pid"
REMOTE_LOG="$TMPDIR/remote-xray.log"
data() { lua "$ROOT/scripts/libs/remote-access.lua" "$ROOT" "$@"; }

owns_process() {
    case "$1" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$1/exe" 2>/dev/null)" = "$CORE" ] || return 1
    tr '\000' '\n' <"/proc/$1/cmdline" 2>/dev/null | grep -Fxq "$2"
}

running() {
    pid=$(cat "$REMOTE_PID" 2>/dev/null) || return 1
    owns_process "$pid" "$REMOTE_CORE_CONF"
}

stop_remote() {
    if running; then
        kill "$pid" 2>/dev/null || :
        for attempt in 1 2 3 4 5; do
            running || break
            sleep 1
        done
        if running; then kill -KILL "$pid" 2>/dev/null || :; sleep 1; fi
        running && return 1
    fi
    rm -f "$REMOTE_PID"
}

audit_ports() {
    ports=$(data ports "$1") || return 1
    [ -n "$ports" ] || return 0
    sockets=$(netstat -lntup 2>/dev/null) || {
        echo '无法检查入站端口是否被占用'
        return 1
    }
    for port in $ports; do
        owners=$(printf '%s\n' "$sockets" | awk -v suffix=":$port" '$1 ~ /^(tcp|udp)/ && substr($4,length($4)-length(suffix)+1)==suffix {print $NF}')
        for owner in $owners; do
            owner_pid=${owner%%/*}
            if owns_process "$owner_pid" "$REMOTE_CORE_CONF" || owns_process "$owner_pid" "$CORE_CONF"; then
                continue
            fi
            printf '入站端口 %s 已被其他服务占用，请先停止占用服务或改用其他端口\n' "$port"
            return 1
        done
    done
}

build_remote() {
    profile=$1
    destination=$2
    ids=$(data node-ids "$profile") || return 1
    if [ -n "$ids" ]; then
        for library in store json uri node; do . "$ROOT/scripts/libs/$library.sh"; done
        load_config
        NODE_MARK_DEC=$OUT_MARK_DEC
        export NODE_MARK_DEC
    fi
    for id in $ids; do
        node_validate "$id" >/dev/null 2>&1 && node_outbound_json "$id" || {
            echo '远程入站绑定的 Xray 节点不存在或无效' >&2
            return 1
        }
    done >"$destination.nodes" || return 1
    data standalone "$profile" <"$destination.nodes" >"$destination"
    result=$?
    rm -f "$destination.nodes"
    [ "$result" = 0 ] || return 1
    [ -s "$destination" ] || return 0
    if [ ! -x "$CORE" ]; then
        echo '请先从「工具与日志」安装 Xray 核心'
        return 1
    fi
    "$CORE" run -test -format=json -c "$destination" >"$REMOTE_LOG.check" 2>&1 || {
        echo 'Xray 未通过远程入站校验，请检查端口、协议和密钥'
        return 1
    }
}

case "${1:-}" in
    check|start)
        if [ "$1" = start ] && running; then exit 0; fi
        work=$(mktemp -d "$TMPDIR/remote-runtime.XXXXXX") || exit 1
        candidate="$work/config.json"
        trap 'rm -f "$candidate" "$candidate.nodes";rmdir "$work"' EXIT
        audit_ports "${2:-}" && build_remote "${2:-}" "$candidate" || exit 1
        [ "$1" = start ] || exit 0
        [ -s "$candidate" ] || exit 0
        mv -f "$candidate" "$REMOTE_CORE_CONF" || exit 1
        start-stop-daemon -S -b -m -p "$REMOTE_PID" -x "$CORE" -- run -c "$REMOTE_CORE_CONF" >"$REMOTE_LOG" 2>&1 || exit 1
        sleep 1
        running || { echo '远程入站 Xray 启动失败'; exit 1; }
        ;;
    stop) stop_remote;;
    running) running;;
    *) exit 1;;
esac
