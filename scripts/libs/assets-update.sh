#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
. "$ROOT/scripts/libs/update-lock.sh"
kind=$1
operation=${2:-update}
T=${LB_TMPDIR:-/tmp/LanBridge}
BASE="$T/assets/$kind"
own_maintenance=0
mkdir -p "$BASE"
exec >>"$BASE/log" 2>&1
finish(){
 rc=$?
 if [ "$own_maintenance" = 1 ];then rm -f "$T/maintenance-write.lock/pid";rmdir "$T/maintenance-write.lock" 2>/dev/null;fi
 if [ -n "${work:-}" ];then rm -f "$work" "$work.clean";fi
 ledger="$ROOT/maintenance/assets"
 if mkdir -p "$ledger"; then
  printf '%s %s %s\n' "$(date +%s)" "$rc" "$operation" >"$ledger/$kind.new" && mv -f "$ledger/$kind.new" "$ledger/$kind.last"
  if [ "$rc" = 0 ] && [ "$operation" = update ]; then
   cp "$ledger/$kind.last" "$ledger/$kind.success"
  fi
  if [ "$rc" != 0 ];then
   grep -Ei 'curl:|失败|无法|无效|未通过|error' "$BASE/log" | tail -n 4 >"$ledger/$kind.error"
  else
   rm -f "$ledger/$kind.error"
  fi
 fi
 echo "$rc" >"$BASE/status";rm -f "$BASE/running";rmdir "$BASE/lock" 2>/dev/null;lb_update_release;exit "$rc"
}
trap finish EXIT
lb_update_claim "$BASE"
case "$kind" in
 geoip|geosite)
  CRASHDIR=$ROOT;export CRASHDIR
  . "$ROOT/scripts/libs/common.sh"
  . "$ROOT/scripts/libs/geo.sh"
  load_config
  if [ "$kind" = geoip ];then what=ip;else what=site;fi
  file="$ROOT/geo/$kind.dat"
  candidate="$ROOT/geo/.$kind.candidate"
  geo_download_file "$what" "$candidate" || exit 1
  if [ "${LB_MAINTENANCE_HELD:-0}" != 1 ];then
   mkdir "$T/maintenance-write.lock" 2>/dev/null || { echo '另一个配置维护正在进行，原Geo文件未修改';rm -f "$candidate";exit 1; }
   echo $$ >"$T/maintenance-write.lock/pid";own_maintenance=1
  fi
  . "$ROOT/scripts/libs/service.sh";load_config
  was_running=0;service_status && was_running=1
  had_file=0
  if [ -s "$file" ];then cp -p "$file" "$file.previous" || exit 1;had_file=1;fi
  mv "$candidate" "$file" || exit 1
  if [ "$was_running" = 1 ];then
   if ! /bin/sh "$ROOT/scripts/start.sh" restart;then
    if [ "$had_file" = 1 ];then
     cp "$file.previous" "$file" || { echo '新数据应用失败，原Geo文件恢复失败';exit 1; }
     if service_status || /bin/sh "$ROOT/scripts/start.sh" start;then
      echo '新数据应用失败，已恢复原Geo文件及代理服务'
     else
      echo '原Geo文件已恢复，但代理未能启动'
     fi
    else echo '数据已下载，但服务应用失败，原先没有Geo文件可回退';fi
    exit 1
   fi
  fi
  echo '共享Geo数据已更新'
  ;;
 cn) /bin/sh "$ROOT/scripts/libs/cn-bypass.sh" update || exit 1;echo '大陆IPv4与IPv6文本名单已更新';;
 cndns)
  url=https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/direct-list.txt
  file="$ROOT/geo/dns-cn-domains.txt"
  work="$file.download.$$"
  curl -4 -fsSL --connect-timeout 10 --max-time 90 --retry 1 "$url" -o "$work" || exit 1
  awk '
   {sub(/\r$/,"")}
   /^[[:space:]]*(#|$)/ {next}
   /^(domain:|full:)?[A-Za-z0-9_.-]+$/ {if ($0 !~ /:/) $0="domain:"$0;print;total++;next}
   /^(regexp|keyword):/ {skipped++;next}
   {exit 1}
   END {if (total<1000) exit 1;printf "保留 %d 条后缀和完整域名，跳过 %d 条正则或关键词\n",total,skipped >"/dev/stderr"}
  ' "$work" >"$work.clean" || { rm -f "$work.clean";exit 1; }
  if [ "${LB_MAINTENANCE_HELD:-0}" != 1 ];then
   mkdir "$T/maintenance-write.lock" 2>/dev/null || { rm -f "$work.clean";echo '配置维护进行中，原名单保留';exit 1; }
   own_maintenance=1;echo $$ >"$T/maintenance-write.lock/pid"
  fi
  if [ -s "$file" ];then cp -p "$file" "$file.previous" || exit 1;else rm -f "$file.previous";fi
  mv "$work.clean" "$file" || exit 1
  if ! sh "$ROOT/scripts/start.sh" reload-dnsproxy;then
   if [ -f "$file.previous" ];then mv "$file.previous" "$file";else rm -f "$file";fi
   sh "$ROOT/scripts/start.sh" reload-dnsproxy || echo '旧名单已恢复，但 dnsproxy 未能重启'
   echo '新大陆域名名单未能生效，已恢复旧名单';exit 1
  fi
  echo "大陆 DNS 域名名单已更新：$url"
  ;;
 converter)
  history="$ROOT/scripts/libs/converter-rules-history.lua"
  if [ "$operation" = rollback ];then
   lua "$history" "$ROOT" rollback >/dev/null || exit 1
  else
   lua "$ROOT/scripts/libs/update-converter-rules.lua" "$ROOT" || exit 1
  fi
  reload_converter() {
   converter=$(lb_converter_dir)
   p=$(netstat -lnpt 2>/dev/null | awk '$4=="127.0.0.1:25500" {split($NF,a,"/");print a[1]}')
   case "$p" in ''|*[!0-9]*) ;;*)
    if tr '\000' '\n' 2>/dev/null <"/proc/$p/cmdline" | grep -Fxq "$converter/subconverter";then
     kill "$p" 2>/dev/null || return 1
     for wait in 1 2 3 4 5;do
      kill -0 "$p" 2>/dev/null || break
      sleep 1
     done
    fi;;
   esac
   /bin/sh "$ROOT/scripts/libs/converter-service.sh" ensure || return 1
   curl -fsS --max-time 5 http://127.0.0.1:25500/ACL4SSR_WithGFW.ini |
       cmp -s - "$(lb_rules_dir)/current/ACL4SSR_WithGFW.ini"
  }
  if ! reload_converter; then
   lua "$history" "$ROOT" rollback >/dev/null && reload_converter && echo '版本切换失败，已恢复此前的规则及转换服务'
   exit 1
  fi
  [ "$operation" != rollback ] || echo '本地转换模板及规则已回退，转换器验证通过'
  ;;

 *) exit 1;;
esac
