#!/bin/sh
# Install a SHA256-verified portable release prepared by update-core.sh.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
. "$ROOT/scripts/libs/profile-lock.sh"
archive=$1
tag=$2
target=$(lb_converter_dir)
parent=$(dirname "$ROOT")
case "$target" in "$ROOT/subconverter"|"$parent/subconverter") ;;*)
 echo '自定义转换器路径请使用其自带的更新工具。';exit 1;;
esac
if [ ! -e "$target" ] && [ "$(lb_cfg converter_dir)" != "$target" ];then target="$ROOT/subconverter";fi
if [ -e "$target" ];then
 [ "$(readlink -f "$target")" = "$target" ] && [ -f "$target/BUILD-INFO.json" ] &&
 [ -x "$target/subconverter" ] || { echo '当前转换器不是可识别的独立便携版，停止更新。';exit 1; }
fi
umask 077
work=$(mktemp -d "$(dirname "$target")/.lanbridge-converter-update.XXXXXX")
candidate="$work/SubConverter-Extended"
check_pid=''
maintenance=0
profile_lock=0
keep_previous=0
finish() {
 result=$?
 if [ -n "$check_pid" ];then kill "$check_pid" 2>/dev/null || :;wait "$check_pid" 2>/dev/null || :;fi
 if [ "$profile_lock" = 1 ];then profile_lock_release "$LB_TMPDIR/profile-write.lock" 2>/dev/null || :;fi
 if [ "$maintenance" = 1 ];then
  rm -f "$LB_TMPDIR/maintenance-write.lock/pid"
  rmdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null || :
 fi
 if [ "$keep_previous" = 0 ] && [ ! -d "$work/previous" ];then rm -rf "$work";fi
 exit "$result"
}
trap finish EXIT
trap 'exit 1' INT TERM HUP
tar -tzf "$archive" >"$work/entries"
lua "$ROOT/scripts/libs/check-archive-paths.lua" <"$work/entries"
awk '/^SubConverter-Extended\// {next} {exit 1}' "$work/entries"
tar -tvzf "$archive" | awk 'substr($0,1,1)!="-" && substr($0,1,1)!="d" {exit 1}'
tar -xzf "$archive" -C "$work"
lua "$ROOT/scripts/libs/architecture.lua" "$ROOT" check "$candidate/subconverter"
lua - "$candidate/BUILD-INFO.json" "$tag" <<'LUA'
local f=assert(io.open(arg[1],'r'));local d=require('cjson').decode(f:read('*a'));f:close()
assert(d.version==arg[2],'发布信息与包内版本不符')
LUA
[ -x "$candidate/subconverter" ] && [ -f "$candidate/start.sh" ]
rules=$(lb_rules_dir)/current
[ -f "$rules/ACL4SSR_WithGFW.ini" ]
port=32550
while netstat -lnt 2>/dev/null | awk '{print $4}' | grep -q ":$port$";do
 port=$((port+1));[ "$port" -le 32565 ] || exit 1
done
lua "$ROOT/scripts/libs/converter-config.lua" "$ROOT" "$candidate" "$rules" "$port"
(
 cd "$candidate"
 export PREF_PATH="$candidate/base/lanbridge.toml" SUBCONVERTER_UPDATE_VALIDATION=1
 export SUBCONVERTER_RUNTIME_STATE_FILE="$work/probe-runtime.json"
 exec /bin/sh "$candidate/start.sh"
) </dev/null >"$work/probe.log" 2>&1 &
check_pid=$!
ready=0
for attempt in 1 2 3 4 5 6 7 8 9 10;do
 kill -0 "$check_pid" 2>/dev/null || break
 if curl -fsS --max-time 2 "http://127.0.0.1:$port/ACL4SSR_WithGFW.ini" >"$work/probe.ini" &&
    cmp -s "$work/probe.ini" "$rules/ACL4SSR_WithGFW.ini";then ready=1;break;fi
 sleep 1
done
[ "$ready" = 1 ] || { echo '候选引擎未通过独立端口检查，原引擎保持不变。';tail -n 8 "$work/probe.log";exit 1; }
kill "$check_pid" 2>/dev/null || :
wait "$check_pid" 2>/dev/null || :
check_pid=''
rm -f "$candidate/base/lanbridge.toml"
echo "候选引擎 $tag 校验通过。"
if [ "${LB_MAINTENANCE_HELD:-0}" != 1 ]; then
 mkdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null || { echo '另一个配置维护正在进行，请稍后重试。';exit 1; }
 maintenance=1
 printf '%s\n' "$$" >"$LB_TMPDIR/maintenance-write.lock/pid"
fi
profile_lock_take "$LB_TMPDIR/profile-write.lock" || { echo '正在转换订阅，请等待转换完成后重试。';exit 1; }
profile_lock=1
# Keep existing preferences and state at their original paths after the swap.
for rel in base/.lanbridge-use-pref-ini base/pref.toml base/pref.yml base/pref.yaml base/pref.ini base/generate.ini base/gistconf.ini base/lanbridge.toml base/profiles base/stats base/cache pref.toml pref.yml pref.yaml pref.ini profiles stats cache logs;do
 if [ -e "$target/$rel" ];then
  rm -rf "$candidate/$rel"
  mkdir -p "$(dirname "$candidate/$rel")"
  cp -a "$target/$rel" "$candidate/$rel"
 fi
done
converter_pids() {
 for proc in /proc/[0-9]*;do
  [ -r "$proc/cmdline" ] || continue
  if (tr '\000' '\n' <"$proc/cmdline") 2>/dev/null | grep -Fxq "$target/subconverter";then
   echo "${proc##*/}"
  fi
 done
}
stop_converter() {
 pids=$(converter_pids)
 for pid in $pids;do kill "$pid" 2>/dev/null || :;done
 for attempt in 1 2 3 4 5 6 7 8 9 10;do
  [ -n "$(converter_pids)" ] || return 0
  sleep 1
 done
 return 1
}
was_running=0
[ -z "$(converter_pids)" ] || was_running=1
if [ "$was_running" = 1 ];then
 stop_converter || { echo '旧转换进程未能退出，程序未替换。';exit 1; }
fi
if [ -d "$target" ];then
 if ! mv "$target" "$work/previous";then
  [ "$was_running" = 0 ] || /bin/sh "$ROOT/scripts/libs/converter-service.sh" ensure || :
  echo '无法保留旧引擎，安装中止。';exit 1
 fi
fi
if mv "$candidate" "$target";then
 if [ "$was_running" = 0 ] || /bin/sh "$ROOT/scripts/libs/converter-service.sh" ensure;then
  if [ -d "$work/previous" ];then keep_previous=1;echo "上一版本备份：$work/previous";fi
  echo "subconverter 已安装 $tag。"
  exit 0
 fi
 stop_converter || { echo "新转换器未通过检查且进程未退出，旧引擎保留在 $work/previous";exit 1; }
 mv "$target" "$work/failed" || { echo "无法移走新引擎，旧引擎保留在 $work/previous";exit 1; }
fi
if [ -d "$work/previous" ];then
 mv "$work/previous" "$target" || { echo "自动回退失败，旧引擎保留在 $work/previous";exit 1; }
 if [ "$was_running" = 1 ] && ! /bin/sh "$ROOT/scripts/libs/converter-service.sh" ensure;then
  echo '已恢复旧引擎文件，但转换服务未能启动。';exit 1
 fi
 echo '安装失败，已恢复旧引擎及此前服务状态。'
fi
exit 1
