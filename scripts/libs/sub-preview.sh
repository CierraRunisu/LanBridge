#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
CRASHDIR=$ROOT;export CRASHDIR
for lib in common detect store json uri node clash sub;do . "$ROOT/scripts/libs/$lib.sh";done
load_config
sid=$1;case "$sid" in s*[!0-9]*|s|'') echo '订阅编号无效';exit 1;;s*) ;;*) exit 1;;esac
mkdir -p "$ROOT/maintenance/subscriptions" "$TMPDIR"
mkdir "$TMPDIR/subscription-write.lock" 2>/dev/null || { echo '已有订阅任务进行中';exit 1; }
trap 'rc=$?;if [ "$rc" != 0 ] && [ -f "${stage:-}/preview.json" ];then lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" invalidate "$sid" "$token" >/dev/null;fi;rmdir "$TMPDIR/subscription-write.lock" 2>/dev/null' EXIT
umask 077
token="$(date +%s)-$$"
lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" prepare "$sid" "$token" >"$TMPDIR/sub-prepare.json" || { cat "$TMPDIR/sub-prepare.json";exit 1; }
stage="$ROOT/maintenance/subscriptions/$token"
NODE_DIR="$stage/configs/nodes";SUB_DIR="$stage/configs/subs";RULE_DIR="$stage/configs/rules";CFG_FILE="$stage/configs/lanbridge.conf"
export NODE_DIR
sub_update_raw "$sid" >"$stage/fetch.log" 2>&1 || { echo '订阅下载或解析失败，现有节点未修改';exit 1; }
lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" finish "$sid" "$token" >"$stage/result.json" || { cat "$stage/result.json";exit 1; }
printf '{"outbounds":[' >"$stage/test.json";first=1
for f in "$NODE_DIR"/n*.conf;do
 [ -f "$f" ] || continue;id=${f##*/};id=${id%.conf}
 node_validate "$id" >>"$stage/validation.log" 2>&1 || { lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" invalidate "$sid" "$token";exit 1; }
 [ "$first" = 1 ] || printf ',' >>"$stage/test.json";first=0
 node_outbound_json "$id" >>"$stage/test.json" || exit 1
done
printf ']}' >>"$stage/test.json"
"$ROOT/bin/xray" run -test -c "$stage/test.json" >>"$stage/validation.log" 2>&1 || { lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" invalidate "$sid" "$token";exit 1; }
if [ "${2:-}" = auto ] && lua -e "local j=require('cjson');local f=io.open('$stage/result.json');local d=j.decode(f:read('*a'));os.exit(d.auto_apply and d.valid and 0 or 1)";then
 lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" apply "$sid" "$token" || exit 1
 if [ "$(conf_get "$ROOT/configs/lanbridge.conf" proxy_engine)" != mihomo ];then
  pid=$(cat "$TMPDIR/xray.pid" 2>/dev/null)
  if [ -n "$pid" ] && [ "$(readlink "/proc/$pid/exe")" = "$ROOT/bin/xray" ];then
   sh "$ROOT/scripts/start.sh" restart >"$stage/apply.log" 2>&1 || {
    if ! lua "$ROOT/scripts/libs/sub-preview.lua" "$ROOT" rollback "$sid" "$token" >/dev/null;then
     echo '新订阅启动失败，原节点回退失败';exit 1
    fi
    if sh "$ROOT/scripts/start.sh" restart >>"$stage/apply.log" 2>&1;then
     echo '新订阅启动失败，旧节点及代理服务已恢复'
    else
     echo '原节点已恢复，但代理未能重启'
    fi
    exit 1
   }
  fi
 fi
else cat "$stage/result.json";fi
