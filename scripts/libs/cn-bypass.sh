#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
LIST="$ROOT/geo/cn-bypass.txt"
SOURCE="$LIST"
case "$1" in
 clean) for s in LB_CN4 LB_CN6 LB_CN4_NEW LB_CN6_NEW;do ipset destroy "$s" 2>/dev/null;done;exit 0;;
 update)
  curl -4 -fsSL --connect-timeout 10 --max-time 90 https://raw.githubusercontent.com/Loyalsoldier/geoip/release/text/cn.txt >"$LIST.new" || exit 1
  [ "$(wc -l <"$LIST.new")" -gt 1000 ] || exit 1
  SOURCE="$LIST.new"
  ;;
 load) ;;
 *) exit 1;;
esac
[ -s "$SOURCE" ] || cp "$ROOT/mosdns/geoip_cn.txt" "$SOURCE" || exit 1
RESTORE=/tmp/LanBridge/cn-ipset.restore
awk '
BEGIN{print "create LB_CN4_NEW hash:net family inet hashsize 16384 maxelem 262144 -exist";print "flush LB_CN4_NEW";print "create LB_CN6_NEW hash:net family inet6 hashsize 16384 maxelem 262144 -exist";print "flush LB_CN6_NEW"}
/^[0-9a-fA-F:.]+\/[0-9]+$/{sub(/\r$/,"");if($0~/\/0$/)exit 1;if(index($0,":"))print "add LB_CN6_NEW " $0;else print "add LB_CN4_NEW " $0}
' "$SOURCE" >"$RESTORE" || exit 1
ipset restore -exist <"$RESTORE" || exit 1
ipset create LB_CN4 hash:net family inet hashsize 16384 maxelem 262144 -exist || exit 1
ipset create LB_CN6 hash:net family inet6 hashsize 16384 maxelem 262144 -exist || exit 1
ipset swap LB_CN4_NEW LB_CN4 && ipset swap LB_CN6_NEW LB_CN6 || exit 1
ipset destroy LB_CN4_NEW;ipset destroy LB_CN6_NEW
[ "$SOURCE" = "$LIST" ] || mv "$SOURCE" "$LIST"
