#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
CRASHDIR=$ROOT
. "$ROOT/scripts/libs/update-lock.sh"
BASE="$ROOT/maintenance/tasks"
mkdir -p "$BASE"
if [ "$1" = tick ];then
 for id in $(lua "$ROOT/scripts/libs/web-tasks.lua" "$ROOT" due);do
  lua "$ROOT/scripts/libs/web-tasks.lua" "$ROOT" worker_active "$id" >/dev/null 2>&1 && continue
  rm -f "$BASE/$id.worker.pid"
  start-stop-daemon -S -b -m -p "$BASE/$id.worker.pid" -x /bin/sh -- "$ROOT/scripts/libs/web-task.sh" "$id" scheduled >/dev/null 2>&1
 done
 exit 0
fi
id=$1;case "$id" in t*[!0-9]*|t|'') exit 1;;t*) ;;*) exit 1;;esac
if ! mkdir "$BASE/$id.lock" 2>/dev/null;then
 old=$(cat "$BASE/$id.lock/pid" 2>/dev/null)
 case "$old" in ''|*[!0-9]*) ;;*) oldcmd=$(tr '\000' ' ' <"/proc/$old/cmdline" 2>/dev/null);case "$oldcmd" in *"$ROOT/scripts/libs/web-task.sh $id "*) exit 0;;esac;;esac
 rm -f "$BASE/$id.lock/pid";rmdir "$BASE/$id.lock" 2>/dev/null;mkdir "$BASE/$id.lock" 2>/dev/null || exit 0
fi
echo $$ >"$BASE/$id.lock/pid"
held=0
trap '[ "$held" != 1 ] || { rm -f /tmp/LanBridge/maintenance-write.lock/pid;rmdir /tmp/LanBridge/maintenance-write.lock 2>/dev/null; };rm -f "$BASE/$id.worker.pid" "$BASE/$id.lock/pid";rmdir "$BASE/$id.lock" 2>/dev/null' EXIT
umask 077
started=0
info=$(lua "$ROOT/scripts/libs/web-tasks.lua" "$ROOT" describe "$id") || exit 1
kind=${info%%|*};retries=${info#*|};launch_source=${2:-manual}
exec >"$BASE/$id.log" 2>&1
echo "$(date '+%F %T') 任务开始：$kind"
run_job(){
 if [ "$held" != 1 ];then
  n=0
  while ! mkdir /tmp/LanBridge/maintenance-write.lock 2>/dev/null;do
   owner=$(cat /tmp/LanBridge/maintenance-write.lock/pid 2>/dev/null)
   case "$owner" in ''|*[!0-9]*) ;;*) if ! kill -0 "$owner" 2>/dev/null;then rm -f /tmp/LanBridge/maintenance-write.lock/pid;rmdir /tmp/LanBridge/maintenance-write.lock 2>/dev/null;continue;fi;;esac
   n=$((n+1));[ "$n" -le 60 ] || { echo '等待其他维护操作超时';return 1; };sleep 2
  done
  echo $$ >/tmp/LanBridge/maintenance-write.lock/pid;held=1;LB_MAINTENANCE_HELD=1;export LB_MAINTENANCE_HELD
 fi
 if [ "$started" = 0 ];then
  info=$(lua "$ROOT/scripts/libs/web-tasks.lua" "$ROOT" start "$id" "$launch_source") || { echo '任务已取消、停用或移除，本次不执行';return 2; }
  kind=${info%%|*};retries=${info#*|};started=1
 fi
 case "$kind" in
  subscriptions)
   rc=0
   for f in "$ROOT"/configs/subs/s*.conf;do
    [ -f "$f" ] || continue;s=${f##*/};s=${s%.conf}
    grep -q "^sub_enabled='OFF'" "$f" && continue
    sh "$ROOT/scripts/libs/sub-preview.sh" "$s" auto || rc=1
   done
   return "$rc"
   ;;
  conversion) sh "$ROOT/scripts/libs/refresh-converted.sh" auto;;
  geoip|geosite|cn|converter)
   lb_update_acquire "/tmp/LanBridge/assets/$kind" || { echo '另一个核心或数据更新任务正在进行';return 1; }
   mkdir -p "/tmp/LanBridge/assets/$kind";mkdir "/tmp/LanBridge/assets/$kind/lock" 2>/dev/null || { lb_update_release;return 1; }
   : >"/tmp/LanBridge/assets/$kind/running"
   sh "$ROOT/scripts/libs/assets-update.sh" "$kind";code=$?
   tail -n 8 "/tmp/LanBridge/assets/$kind/log";return "$code"
   ;;
  backup) lua "$ROOT/scripts/libs/config-backup.lua" "$ROOT" create 定时备份;;
  *) echo '任务类型无效';return 1;;
 esac
}
attempt=0;rc=1
while [ "$attempt" -le "$retries" ];do
 attempt=$((attempt+1));echo "第 $attempt 次执行"
 run_job;rc=$?
 [ "$rc" = 0 ] && break
 [ "$rc" != 2 ] || break
 [ "$attempt" -gt "$retries" ] || sleep 5
done
[ "$started" = 0 ] || lua "$ROOT/scripts/libs/web-tasks.lua" "$ROOT" finish "$id" "$rc"
echo "$(date '+%F %T') 结束，返回码 $rc"
exit "$rc"
