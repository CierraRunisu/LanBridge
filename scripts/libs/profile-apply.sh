#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CRASHDIR=$ROOT;export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
. "$ROOT/scripts/libs/store.sh"
. "$ROOT/scripts/libs/service.sh"
load_config
id=$1
was_running=0
[ "${proxy_engine:-xray}" != mihomo ] || { service_status && was_running=1; }
out=$(lua "$ROOT/scripts/libs/mihomo-profiles.lua" "$ROOT" activate "$id") || { printf '%s\n' "$out";exit 1; }
case "$out" in *'"changed":false'*) printf '%s\n' "$out";exit 0;;esac
if [ "$was_running" = 1 ];then
 if ! sh "$ROOT/scripts/start.sh" restart >"$TMPDIR/profile-activate.log" 2>&1;then
  if lua "$ROOT/scripts/libs/mihomo-profiles.lua" "$ROOT" rollback "$id" >"$TMPDIR/profile-rollback.log" 2>&1;then
   if sh "$ROOT/scripts/start.sh" restart >>"$TMPDIR/profile-rollback.log" 2>&1;then
    echo '{"ok":false,"error":"新配置启动失败，已恢复上一配置及代理服务"}'
   else echo '{"ok":false,"error":"已恢复上一配置，但代理启动失败，请查看配置切换日志"}';fi
  else echo '{"ok":false,"error":"新配置启动失败且自动回退失败，请从配置备份恢复"}';fi
  exit 1
 fi
fi
printf '%s\n' "$out"
