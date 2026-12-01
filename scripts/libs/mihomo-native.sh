#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
BASE="$ROOT/configs/mihomo"
BIN="$ROOT/bin/mihomo"
TMP=${LB_TMPDIR:-/tmp/LanBridge}
PID="$TMP/mihomo.pid"
LOG="$TMP/mihomo.log"
mkdir -p "$BASE" "$TMP"
umask 077
alive() {
 [ -s "$PID" ] || return 1
 pid=$(cat "$PID")
 case "$pid" in ''|*[!0-9]*) return 1;; esac
 [ "$(readlink "/proc/$pid/exe")" = "$BIN" ] && kill -0 "$pid" 2>/dev/null || return 1
 cmd=$(tr '\000' ' ' <"/proc/$pid/cmdline" 2>/dev/null)
 case "$cmd" in *"$BASE/config.json"*) return 0;;*) return 1;;esac
}
cleanup_detached_tun_rules() {
 name=$(lb_cfg tun_name)
 name=${name:-xray0}
 case "$name" in *[!A-Za-z0-9._-]*|'') return 0;;esac
 # Mihomo can leave its interface-bound rule after closing the device.
 # Only remove an exact detached rule for this installation's interface.
 for family in -4 -6;do
  ip "$family" rule show 2>/dev/null |
   awk -v name="$name" '$1 ~ /^[0-9]+:$/ && $2=="from" && $3=="all" && $4=="oif" && $5==name && $6=="[detached]" && $7=="lookup" && $8=="2022" {sub(/:$/,"",$1);print $1}' |
   while IFS= read -r priority;do
    ip "$family" rule del pref "$priority" oif "$name" table 2022 2>/dev/null || :
   done
 done
}
stop() {
 if alive;then kill "$pid";n=0;while alive && [ "$n" -lt 15 ];do sleep 1;n=$((n+1));done;if alive;then kill -9 "$pid";sleep 1;alive && return 1;fi;fi
 rm -f "$PID";cleanup_detached_tun_rules;return 0
}
build() {
 [ -s "$BASE/controller.secret" ] || { tr -dc a-f0-9 </dev/urandom | head -c 48 >"$BASE/controller.secret"; }
 ln -sf "$ROOT/geo/geoip.dat" "$BASE/GeoIP.dat"
 ln -sf "$ROOT/geo/geosite.dat" "$BASE/GeoSite.dat"
 ln -sfn "$ROOT/web/zashboard" "$BASE/ui"
 [ -s "$BASE/converted.yaml" ] || { echo '请先通过本地subconverter生成配置';return 1; }
 "$ROOT/bin/yq" eval -o=json '.' "$BASE/converted.yaml" >"$BASE/template.json" || return 1
 input="$BASE/template.json"
 lua "$ROOT/scripts/libs/mihomo-native.lua" "$ROOT" "$input" "$BASE/map.candidate.json" >"$BASE/candidate.json" || return 1
 "$BIN" -t -d "$BASE" -f "$BASE/candidate.json" >"$BASE/validation.log" 2>&1 || { echo 'Mihomo配置校验失败，原配置保持不变';return 1; }
 mv "$BASE/candidate.json" "$BASE/config.json" && mv "$BASE/map.candidate.json" "$BASE/node-map.json"
}
case "$1" in
 build) build;;
 start)
  alive && exit 0
  build || exit 1
  start-stop-daemon -S -b -m -p "$PID" -x "$BIN" -- -d "$BASE" -f "$BASE/config.json" >>"$LOG" 2>&1 || exit 1
  sleep 2
  alive || { echo 'Mihomo未能启动';exit 1; }
  ;;
 stop) stop;;
 status) if alive;then echo running;else echo stopped;fi;;
 delay)
  alive || exit 1
  name=$(lua "$ROOT/scripts/libs/mihomo-control.lua" name "$ROOT" "$2") || exit 1
  secret=$(cat "$BASE/controller.secret")
  curl -sf --get --connect-timeout 3 --max-time 12 -H "Authorization: Bearer $secret" --data-urlencode "url=$3" --data-urlencode timeout=8000 "$(lb_controller_url)/proxies/$name/delay" | lua "$ROOT/scripts/libs/mihomo-control.lua" delay-result
  ;;
 select)
  alive || exit 1
  group=$(lua "$ROOT/scripts/libs/mihomo-control.lua" select-url "$ROOT") || exit 1
  body=$(lua "$ROOT/scripts/libs/mihomo-control.lua" select-body "$ROOT" "$2") || exit 1
  secret=$(cat "$BASE/controller.secret")
  curl -sf --connect-timeout 3 --max-time 8 -X PUT -H 'Content-Type: application/json' -H "Authorization: Bearer $secret" --data "$body" "$(lb_controller_url)/proxies/$group" >/dev/null
  ;;
 *) exit 1;;
esac
