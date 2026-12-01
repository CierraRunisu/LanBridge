#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
DIR=$(lb_converter_dir)
owned_listener() {
 local listener exe
 listener=$(netstat -lnpt 2>/dev/null | awk '$4=="127.0.0.1:25500" {split($NF,p,"/");print p[1]}')
 case "$listener" in ''|*[!0-9]*) return 1;;esac
 exe=$(readlink "/proc/$listener/exe") || return 1
 case "$exe" in "$DIR/subconverter"|"$DIR"/lib/ld-*) ;;*) return 1;;esac
 tr '\000' '\n' 2>/dev/null <"/proc/$listener/cmdline" | grep -Fxq "$DIR/subconverter" || return 1
 printf '%s\n' "$listener"
}
ready_listener() {
 local listener
 listener=$(owned_listener) || return 1
 curl -sf --connect-timeout 1 --max-time 2 http://127.0.0.1:25500/ACL4SSR_WithGFW.ini >/dev/null || return 1
 mkdir -p "$DIR/logs" &&
  printf '%s\n' "$listener" >"$DIR/logs/engine.pid"
}
if ready_listener;then exit 0;fi
if netstat -lnt 2>/dev/null | awk '$4 ~ /:25500$/ {found=1} END {exit !found}';then
 echo '25500 端口已被占用，或本地转换器尚未提供规则模板';exit 1
fi
[ -f "$DIR/start.sh" ] && [ -x "$DIR/subconverter" ] || { echo '本地subconverter尚未安装，请在网页下载匹配架构的组件';exit 1; }
lua "$ROOT/scripts/libs/architecture.lua" "$ROOT" check "$DIR/subconverter" || { echo 'subconverter架构不匹配，请在网页下载匹配组件';exit 1; }
if [ "$DIR" = "$ROOT/subconverter" ] && [ -f "$DIR/base/.lanbridge-use-pref-ini" ];then
 [ -s "$DIR/base/pref.ini" ] || { echo '迁移的转换器首选项文件不存在';exit 1; }
 export PREF_PATH="$DIR/base/pref.ini"
elif [ "$DIR" = "$ROOT/subconverter" ];then
 rules=$(lb_rules_dir)/current
 [ -f "$DIR/base/pref.example.toml" ] || { echo 'subconverter模板缺失';exit 1; }
 lua "$ROOT/scripts/libs/converter-config.lua" "$ROOT" "$DIR" "$rules" || exit 1
 export PREF_PATH="$DIR/base/lanbridge.toml"
fi
mkdir -p "$DIR/logs" /tmp/LanBridge
(
 trap '' HUP
 cd "$DIR" || exit 1
 export SUBCONVERTER_SKIP_AUTO_UPDATE=1
 exec /bin/sh "$DIR/start.sh"
) </dev/null >>"$DIR/logs/lanbridge.log" 2>&1 &
launch_pid=$!
n=0
while [ "$n" -lt 15 ];do
 if ready_listener;then exit 0;fi
 kill -0 "$launch_pid" 2>/dev/null || break
 sleep 1;n=$((n+1))
done
kill "$launch_pid" 2>/dev/null || :
echo '本地转换服务未能启动，请检查25500端口、存储权限及组件日志';exit 1
