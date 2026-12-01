#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
T=${LB_TMPDIR:-/tmp/LanBridge}
if [ "${1:-}" != worker ];then
 # Detach so firewall reload never waits on our recovery or calls itself.
 ( trap '' HUP;exec /bin/sh "$ROOT/scripts/libs/firewall-event.sh" worker ) </dev/null >/dev/null 2>&1 &
 exit 0
fi
mkdir -p "$T"
if ! mkdir "$T/firewall-event.lock" 2>/dev/null;then
 old=$(cat "$T/firewall-event.lock/pid" 2>/dev/null)
 case "$old" in ''|*[!0-9]*) exit 0;;*)
 cmd=$(tr '\000' ' ' <"/proc/$old/cmdline" 2>/dev/null)
 case "$cmd" in *"$ROOT/scripts/libs/firewall-event.sh worker"*) exit 0;;esac;;esac
 rm -f "$T/firewall-event.lock/pid";rmdir "$T/firewall-event.lock" 2>/dev/null
 mkdir "$T/firewall-event.lock" 2>/dev/null || exit 0
fi
echo $$ >"$T/firewall-event.lock/pid"
trap 'rm -f "$T/firewall-event.lock/pid";rmdir "$T/firewall-event.lock" 2>/dev/null' EXIT
sleep 8
mkdir -p "$ROOT/logs"
sh "$ROOT/scripts/start.sh" recover-network >>"$ROOT/logs/network-recovery.log" 2>&1
