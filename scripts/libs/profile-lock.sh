#!/bin/sh

profile_lock_take() {
    mkdir "$1" 2>/dev/null || return 1
    printf '%s\n' "$$" >"$1/pid" || { rmdir "$1" 2>/dev/null; return 1; }
}

profile_lock_release() {
    [ "$(cat "$1/pid" 2>/dev/null)" = "$$" ] || return 0
    rm -f "$1/pid"
    rmdir "$1"
}

# Caller holds the maintenance lock. Reserve the profile lock before restarting.
profile_lock_recover() {
    local lock owner d cmd age
    lock=$1
    profile_lock_take "$lock" && return 0
    owner=$(cat "$lock/pid" 2>/dev/null || :)
    case "$owner" in
        ''|*[!0-9]*)
            age=$(lua - "$lock" <<'LUA'
local s=require('nixio.fs').stat(arg[1]); print(s and os.time()-s.mtime or 0)
LUA
)
            [ "${age:-0}" -ge 30 ] || return 1
            for d in /proc/[0-9]*/cmdline; do
                cmd=$(tr '\000' ' ' 2>/dev/null <"$d" || :)
                case "$cmd" in
                    *"$2/scripts/libs/refresh-converted.sh"*|*"$2/scripts/libs/install-converter-update.sh"*|*"$2/scripts/libs/local-converter.sh"*|*"$2/scripts/libs/mihomo-profiles.lua"*) return 1 ;;
                esac
            done
            ;;
        *) kill -0 "$owner" 2>/dev/null && return 1 ;;
    esac
    [ "$(cat "$lock/pid" 2>/dev/null)" = "$owner" ] || return 1
    rm -f "$lock/pid" && rmdir "$lock" && profile_lock_take "$lock"
}
