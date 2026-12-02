#!/bin/sh
# The compiled upstream panel owns the Xray process in managed mode.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CRASHDIR=$ROOT
export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
umask 077
home="$ROOT/three-x-ui"
panel="$home/x-ui"
pidfile="$TMPDIR/three-x-panel/panel.pid"
manifest="$TMPDIR/three-x-panel/manifest.json"
state() { lua "$ROOT/scripts/libs/three-x-state.lua" "$ROOT" "$@"; }
is_panel() {
    case "$1" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$1/exe" 2>/dev/null)" = "$panel" ]
}
core_owned() {
    case "$1" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$1/exe" 2>/dev/null)" = "$CORE" ] || return 1
    tr '\000' '\n' <"/proc/$1/cmdline" 2>/dev/null | grep -Fxq "$home/bin/config.json"
}
stop_panel() {
    p=$(cat "$pidfile" 2>/dev/null)
    if is_panel "$p";then
        kill "$p" 2>/dev/null || :
        for n in 1 2 3 4 5 6 7 8;do
            is_panel "$p" || break
            sleep 1
        done
        is_panel "$p" && return 1
    fi
    for f in "$CORE_PID" "$TMPDIR/remote-xray.pid";do
        child=$(cat "$f" 2>/dev/null)
        if core_owned "$child";then
            kill "$child" 2>/dev/null || :
            sleep 1
            core_owned "$child" && return 1
        fi
    done
    rm -f "$pidfile"
}

start_panel() {
    mode=$1
    candidate=${2:-}
    state enabled || return 1
    if [ ! -x "$panel" ] || [ ! -f "$home/db/x-ui.db" ];then
        echo '请先准备融合版 3x-ui 和已初始化的数据库'
        return 1
    fi
    stop_panel || return 1
    mkdir -p "$TMPDIR/three-x-panel" "$home/bin" "$home/logs" || return 1
    port=$(state port) || return 1
    addr=127.0.0.1
    if [ "$mode" = xray ];then
        [ -s "$candidate" ] || return 1
        cp "$candidate" "$TMPDIR/three-x-panel/base.json" || return 1
        LANBRIDGE_3X_PID=$CORE_PID
    else
        LANBRIDGE_3X_PID="$TMPDIR/remote-xray.pid"
    fi
    state manifest "$mode" "$TMPDIR/three-x-panel/base.json" >"$manifest.new" &&
        mv "$manifest.new" "$manifest" || return 1
    XUI_DB_FOLDER="$home/db"
    XUI_BIN_FOLDER="$home/bin"
    XUI_LOG_FOLDER="$home/logs"
    XUI_PORT=$port
    export XUI_DB_FOLDER XUI_BIN_FOLDER XUI_LOG_FOLDER XUI_PORT LANBRIDGE_3X_PID
    "$panel" setting -listenIP "$addr" -port "$port" -webBasePath /lanbridge-3x/ >"$TMPDIR/three-x-panel/settings.log" 2>&1 || return 1
    LANBRIDGE_3X_CORE=$CORE
    LANBRIDGE_3X_CONFIG="$ROOT/scripts/libs/three-x-compose.sh"
    LANBRIDGE_3X_MANIFEST=$manifest
    export LANBRIDGE_3X_CORE LANBRIDGE_3X_CONFIG LANBRIDGE_3X_MANIFEST
    cd "$home" || return 1
    start-stop-daemon -S -b -m -p "$pidfile" -x "$panel" >"$TMPDIR/three-x-panel/panel.log" 2>&1 </dev/null || return 1
    for n in 1 2 3 4 5 6 7 8;do
        child=$(cat "$LANBRIDGE_3X_PID" 2>/dev/null)
        if core_owned "$child" && curl -fsS --max-time 1 "http://$addr:$port/lanbridge-3x/" >/dev/null 2>&1;then return 0;fi
        sleep 1
    done
    stop_panel
    echo '3x-ui 或共享 Xray 启动失败，请查看融合服务日志'
    return 1
}
case "${1:-}" in
    enabled) state enabled;;
    start) start_panel "$2" "${3:-}";;
    stop) stop_panel;;
    entry) state entry "$2";;
    *) exit 1;;
esac
