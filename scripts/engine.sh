#!/bin/sh
# Serialize core ownership, with rollback to the previously working engine.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CRASHDIR=$ROOT
export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
. "$ROOT/scripts/libs/detect.sh"
. "$ROOT/scripts/libs/store.sh"
. "$ROOT/scripts/libs/config.sh"
. "$ROOT/scripts/libs/json.sh"
. "$ROOT/scripts/libs/firewall.sh"
. "$ROOT/scripts/libs/dns.sh"
. "$ROOT/scripts/libs/service.sh"
. "$ROOT/scripts/libs/task.sh"
detect_arch
load_config
detect_systype
mkdir -p "$TMPDIR"
current=$(cfg_get proxy_engine);current=${current:-xray}
remote_access() { /bin/sh "$ROOT/scripts/libs/remote-access.sh" "$@"; }
remote_settings() ( umask 077; lua "$ROOT/scripts/libs/remote-access.lua" "$ROOT" "$@"; )
three_x_runtime() { /bin/sh "$ROOT/scripts/libs/three-x-runtime.sh" "$@"; }
owned_core_pids() {
 local d exe cmd
 for d in /proc/[0-9]*;do
  exe=$(readlink "$d/exe") || continue
  case "$exe" in "$ROOT/bin/xray"|"$ROOT/bin/mihomo")
   cmd=$(tr '\000' ' ' 2>/dev/null <"$d/cmdline")
   case "$cmd" in *"$ROOT/configs/mihomo/config.json"*|*"$TMPDIR/config.json"*|*"$TMPDIR/remote-xray.json"*|*"$ROOT/three-x-ui/bin/config.json"*) printf '%s\n' "${d#/proc/}";;esac
  ;;esac
 done
}
stop_all() {
 local stop_failed=0 pid attempt
 three_x_runtime stop || stop_failed=1
 remote_settings meter >/dev/null 2>&1 || :
 remote_access stop || stop_failed=1
 /bin/sh "$ROOT/scripts/xray-start.sh" stop >/dev/null 2>&1 || stop_failed=1
 /bin/sh "$ROOT/scripts/libs/mihomo-native.sh" stop >/dev/null 2>&1 || stop_failed=1
 for pid in $(owned_core_pids);do kill "$pid" 2>/dev/null || :;done
 for attempt in 1 2 3;do
  [ -n "$(owned_core_pids)" ] || break
  sleep 1
 done
 [ -z "$(owned_core_pids)" ] || stop_failed=1
 [ "$stop_failed" = 0 ]
}
force_stop_owned_cores() {
 local pid
 for pid in $(owned_core_pids);do
  kill -KILL "$pid" 2>/dev/null || [ ! -e "/proc/$pid/exe" ] || return 1
 done
 return 0
}
native_abort() {
 three_x_runtime stop >/dev/null 2>&1
 remote_access stop >/dev/null 2>&1
 fw_stop >/dev/null 2>&1;dns_stop >/dev/null 2>&1
 /bin/sh "$ROOT/scripts/libs/mihomo-native.sh" stop >/dev/null 2>&1
 ( . "$ROOT/scripts/libs/mosdns.sh";mosdns_stop ) >/dev/null 2>&1
 rm -f "$TMPDIR/fw.applied";cfg_set runtime_active ''
 return 1
}
native_start() {
 cfg_set mihomo_source converted
 detect_lan;detect_reserved;detect_firewall;detect_dnsmasq
 dns_engine=xray
 export dns_engine
 /bin/sh "$ROOT/scripts/libs/mihomo-native.sh" start || return 1
 if ! lb_dnsproxy_enabled && [ "$(lua - "$ROOT" <<'LUA'
local r=arg[1];local m=dofile(r..'/scripts/libs/mihomo-dns.lua');if m.uses_mosdns(r)then print('yes')end
LUA
)" = yes ];then
  ( . "$ROOT/scripts/libs/mosdns.sh";dns_engine=mosdns;dns_mode=split;mosdns_start ) || { native_abort;return 1; }
 fi
 if ! fw_start || ! dns_start;then
  native_abort;return 1
 fi
 if three_x_runtime enabled;then
  if ! three_x_runtime start mihomo;then native_abort;return 1;fi
 elif ! remote_access start;then native_abort;return 1;fi
 rm -f "$ROOT/.dis_startup"
 echo applied >"$TMPDIR/fw.applied"
 cfg_set runtime_active 1
 task_sync >/dev/null 2>&1
 echo '岚桥 Mihomo 模式已启动'
}
preflight() {
 /bin/sh "$ROOT/scripts/libs/readiness.sh" "$1" || return 1
 if ! three_x_runtime enabled;then remote_access check || return 1;fi
 if [ "$1" = mihomo ];then /bin/sh "$ROOT/scripts/libs/mihomo-native.sh" build;return $?;fi
 [ ! -f "$TMPDIR/config.json" ] || cp "$TMPDIR/config.json" "$TMPDIR/config.preflight.previous"
 if /bin/sh "$ROOT/scripts/xray-start.sh" config;then return 0;fi
 [ ! -f "$TMPDIR/config.preflight.previous" ] || cp "$TMPDIR/config.preflight.previous" "$TMPDIR/config.json"
 return 1
}
start_one() {
 if [ "$1" = mihomo ];then native_start;else /bin/sh "$ROOT/scripts/xray-start.sh" start;fi
}
sync_remote_clients() {
 three_x_runtime enabled && return 0
 service_status && remote_settings needs-sync || return 0
 if [ "$current" = mihomo ];then
  remote_access check && remote_access stop && remote_access start
 else
  preflight xray && stop_all && start_one xray
 fi
}
save_remote() (
 if three_x_runtime enabled;then echo '远程入站已交给 3x-ui 原版面板管理';exit 1;fi
 umask 077
 file="$ROOT/configs/remote-access.json"
 draft=$(mktemp -d "$ROOT/configs/.remote-draft.XXXXXX") || exit 1
 trap 'rm -f "$draft/previous" "$draft/candidate" "$draft/plan" "$draft/proof" "$draft/proof.new" "$draft/shared.json";rmdir "$draft"' EXIT
 restore_remote() {
  if [ -f "$draft/previous" ];then mv -f "$draft/previous" "$file";else rm -f "$file";fi
 }
 if [ -f "$file" ];then revision=$(openssl dgst -sha256 <"$file") || exit 1
 else revision=$(openssl dgst -sha256 </dev/null) || exit 1;fi
 [ "${revision##* }" = "$3" ] || { echo '已保存配置被另一个操作修改，请刷新后重做草稿';exit 1; }
 remote_settings validate >"$draft/candidate" || exit 1
 if [ "$1" = apply ];then
  remote_settings meter >/dev/null 2>&1 || :
 fi
 context=stopped
 if service_status;then
  if [ "$current" = mihomo ];then context=mihomo;else context=xray;fi
 elif [ "$current" = mihomo ] && remote_access running;then context=mihomo;fi
 remote_settings plan "$draft" "$context" >"$draft/plan" || exit 1
 token=$(openssl dgst -sha256 <"$draft/proof") || exit 1
 token=${token##* }
 [ "${#token}" = 64 ] || { echo '无法生成应用预览凭据';exit 1; }
 plan_field() { lua -e 'local d=require("cjson").decode(io.read("*a"));print(tostring(d[os.getenv("PLAN_FIELD")]))' <"$draft/plan"; }
 changed=$(PLAN_FIELD=changed plan_field) || exit 1
 impact=$(PLAN_FIELD=impact plan_field) || exit 1
 check_candidate() {
  case "$impact" in
  none) return 0;;
  esac
  remote_access check "$draft/candidate" || return 1
  if [ "$impact" = shared_restart ];then
   /bin/sh "$ROOT/scripts/libs/readiness.sh" xray || return 1
   /bin/sh "$ROOT/scripts/xray-start.sh" config-preview "$draft/shared.json" "$draft/candidate" >"$TMPDIR/remote-xray.log.check" 2>&1 || {
    echo '共享 Xray 未通过候选配置校验，未改动当前服务';return 1;
   }
  fi
 }
 if [ "$1" = preview ];then
  if [ "$changed" = true ];then check_candidate || exit 1;fi
  PLAN_TOKEN=$token lua -e 'local j=require("cjson");local d=j.decode(io.read("*a"));d.token=os.getenv("PLAN_TOKEN");print(j.encode(d))' <"$draft/plan"
  exit $?
 fi
 [ "$token" = "$2" ] || { echo '配置或运行状态已改变，请重新预览再应用';exit 1; }
 [ "$changed" = true ] || { echo '没有需要保存的更改';exit 0; }
 check_candidate || exit 1
 if [ -f "$file" ];then cp -p "$file" "$draft/previous" || exit 1;fi
 mv -f "$draft/candidate" "$file" || exit 1
 case "$impact" in none|deferred) echo '远程接入设置已保存，未重启核心';exit 0;; esac
 if [ "$current" = mihomo ];then
  if remote_access stop && remote_access start;then echo '远程接入设置已应用';exit 0;fi
  remote_access stop
  restore_remote || { echo '应用失败，无法恢复旧设置';exit 1; }
  remote_access start || { echo '旧设置已恢复，远程入站启动失败';exit 1; }
 else
  # The candidate was already tested outside the live config path.
  if stop_all && start_one xray;then echo '远程接入设置已应用';exit 0;fi
  restore_remote || { echo '应用失败，无法恢复旧设置';exit 1; }
  stop_all && start_one xray || { echo '旧设置已恢复，Xray 启动失败';exit 1; }
 fi
 echo '远程接入启动失败，已恢复旧设置'
 exit 1
)
case "${1:-start}" in
 status) service_show_status;exit $?;;
 config) if ! three_x_runtime enabled;then remote_access check || exit 1;fi
  if [ "$current" = mihomo ];then exec /bin/sh "$ROOT/scripts/libs/mihomo-native.sh" build;else exec /bin/sh "$ROOT/scripts/xray-start.sh" config;fi;;
 init) exec /bin/sh "$ROOT/scripts/starts/general_init.sh";;
 recover-network)
  [ ! -f "$ROOT/.dis_startup" ] && service_status || exit 0
  ;;
 watchdog)
  [ ! -f "$ROOT/.dis_startup" ] || exit 0
  if service_status;then
   [ "$current" = mihomo ] || exit 0
   set -- repair-remote
  else
   set -- start
  fi
  ;;
 debug) exec /bin/sh "$ROOT/scripts/xray-start.sh" "$@";;
esac
if ! mkdir "$TMPDIR/engine.lock" 2>/dev/null;then
 owner=$(cat "$TMPDIR/engine.lock/pid" 2>/dev/null)
 busy=0
 case "$owner" in ''|*[!0-9]*)
  age=$(lua - "$TMPDIR/engine.lock" <<'LUA'
local s=require('nixio.fs').stat(arg[1]);print(s and os.time()-s.mtime or 0)
LUA
)
  [ "${age:-0}" -ge 5 ] || busy=1
 ;;*) cmdline=$(tr '\000' ' ' <"/proc/$owner/cmdline" 2>/dev/null);case "$cmdline" in *"$ROOT/scripts/engine.sh"*) busy=1;;esac;;esac
 [ "$busy" = 0 ] || { echo '另一次核心切换正在进行';exit 1; }
 rm -f "$TMPDIR/engine.lock/pid"
 rmdir "$TMPDIR/engine.lock" 2>/dev/null
 mkdir "$TMPDIR/engine.lock" 2>/dev/null || { echo '核心锁正在使用，稍后重试';exit 1; }
fi
echo $$ >"$TMPDIR/engine.lock/pid"
trap 'rm -f "$TMPDIR/engine.lock/pid";rmdir "$TMPDIR/engine.lock" 2>/dev/null' EXIT
case "${1:-start}" in
 remote-preview) save_remote preview "${2:-}" "${3:-}";;
 remote-save) save_remote apply "${2:-}" "${3:-}";;
 remote-reset-usage)
  if three_x_runtime enabled;then echo '请在 3x-ui 客户端页面中重置流量';exit 1;fi
  remote_settings reset-usage && sync_remote_clients && echo '选中客户端的流量已重置'
  ;;
 repair-remote)
  [ ! -f "$ROOT/.dis_startup" ] && [ "$current" = mihomo ] && service_status || exit 0
  if ! three_x_runtime enabled;then remote_access start;fi
  ;;
 recover-network)
  # Recheck under the engine lock: a concurrent stop must remain stopped.
  [ ! -f "$ROOT/.dis_startup" ] && service_status || exit 0
  [ ! -d "$TMPDIR/maintenance-write.lock" ] || exit 0
  remote_settings meter >/dev/null 2>&1 || :
  sync_remote_clients || logger '远程接入的客户端状态更新失败，请检查服务日志' 31
  if [ "$current" = mihomo ];then dns_engine=xray;export dns_engine;fi
  detect_lan;detect_reserved;detect_firewall;detect_dnsmasq
  if fw_status >/dev/null 2>&1 && { ! lb_bypass_domains || lb_bypass_dns_running; };then exit 0;fi
  now=$(date +%s);last=$(cat "$TMPDIR/network-recovery.last" 2>/dev/null)
  case "$last" in ''|*[!0-9]*) last=0;;esac
  [ "$((now-last))" -ge 30 ] || exit 0
  echo "$now" >"$TMPDIR/network-recovery.last"
  logger '检测到透明代理防火墙或策略路由丢失，正在恢复'
  if fw_start && { if lb_bypass_domains;then dns_start;else lb_dnsproxy_start;fi; } &&
     fw_status >/dev/null 2>&1;then
   echo applied >"$TMPDIR/fw.applied"
   logger '透明代理网络规则已自动恢复，核心进程保持运行'
  else
   logger '网络规则自动恢复失败，将在后续检查重试' 31
   exit 1
  fi
  ;;
 install-core)
  core=$2
  case "$core" in xray|mihomo) ;;*) echo '内核类型无效';exit 1;;esac
  input="$TMPDIR/updates/$core/job/candidate.bin"
  [ -s "$input" ] || { echo '候选内核不存在';exit 1; }
  cp "$input" "$ROOT/bin/.$core.update" || exit 1
  chmod 755 "$ROOT/bin/.$core.update"
  had_previous=0
  if [ -f "$ROOT/bin/$core" ];then cp -p "$ROOT/bin/$core" "$ROOT/bin/$core.previous" || exit 1;had_previous=1;fi
  was_running=0
  was_remote=0
 was_three_x=0
  if [ "$current" = "$core" ] && service_status;then was_running=1;stop_all || exit 1;fi
  if [ "$core" = xray ] && [ "$current" = mihomo ] && remote_access running;then
   was_remote=1;remote_access stop || exit 1
  fi
 if [ "$core" = xray ] && [ "$current" = mihomo ] && service_status && three_x_runtime enabled;then
  was_three_x=1;three_x_runtime stop || exit 1
 fi
  mv "$ROOT/bin/.$core.update" "$ROOT/bin/$core" || exit 1
  if [ "$was_running" = 1 ];then
   if ! start_one "$current";then
    stop_all
    cp "$ROOT/bin/$core.previous" "$ROOT/bin/.$core.rollback"
    mv "$ROOT/bin/.$core.rollback" "$ROOT/bin/$core"
    start_one "$current"
    echo '新内核启动失败，已尝试恢复上一版本';exit 1
   fi
  fi
  if [ "$was_remote" = 1 ] && ! remote_access start;then
   remote_access stop
   cp "$ROOT/bin/$core.previous" "$ROOT/bin/.$core.rollback" &&
     mv "$ROOT/bin/.$core.rollback" "$ROOT/bin/$core" && remote_access start
   echo '新 Xray 未能启动远程入站，已尝试恢复上一版本';exit 1
  fi
  if [ "$was_three_x" = 1 ] && ! three_x_runtime start mihomo;then
   three_x_runtime stop
   cp "$ROOT/bin/$core.previous" "$ROOT/bin/.$core.rollback" &&
     mv "$ROOT/bin/.$core.rollback" "$ROOT/bin/$core" && three_x_runtime start mihomo
   echo '新 Xray 未能启动 3x-ui 远程接入，已尝试恢复上一版本';exit 1
  fi
  if [ "$core" = xray ];then
   _v=$("$ROOT/bin/xray" version | head -n 1 | awk '{print $2}');cfg_set core_version "$_v";cfg_set core_zip_type raw
  fi
  echo '内核安装完成' 
  ;;
 stop) stop_all;;
 reload-dnsproxy)
  if lb_dnsproxy_enabled && service_status; then lb_dnsproxy_start || exit 1; fi
  ;;
 force-restart)
  preflight "$current" || exit 1
  : >"$ROOT/.dis_startup" || exit 1
  three_x_runtime stop || exit 1
  force_stop_owned_cores || { echo '无法终止卡死的代理核心'; exit 1; }
  stop_all || { echo '网络规则或 DNS 恢复失败，已停止代理'; exit 1; }
  start_one "$current"
  ;;
 start)
  if service_status;then echo '服务已在运行，未重复应用网络规则';exit 0;fi
  preflight "$current" || exit 1
  stop_all || { echo "停止旧服务失败，启动已取消";exit 1; }
  start_one "$current"
  ;;
 restart)
  preflight "$current" || exit 1
  stop_all || { echo "停止旧服务失败，重启已取消";exit 1; }
  start_one "$current"
  ;;
 switch)
  target=$2
  case "$target" in xray|mihomo) ;;*) echo '内核模式无效';exit 1;;esac
  [ "$target" != "$current" ] || { echo '已选择此内核模式，运行状态保持不变';exit 0; }
  if ! service_status;then
   cfg_set proxy_engine "$target" || exit 1
   : >"$ROOT/.dis_startup"
   load_config;task_sync >/dev/null 2>&1
   echo '模式已切换，代理保持停止；配置就绪后请点击启动';exit 0
  fi
  # Build and test the new configuration while the old engine still serves traffic.
  preflight "$target" || exit 1
  stop_all || { echo "停止旧服务失败，内核切换已取消";exit 1; }
  cfg_set proxy_engine "$target" || exit 1
  load_config
  if start_one "$target";then echo '切换完成';else
   stop_all || { echo "新内核清理失败，未重新启动旧内核";exit 1; }
   cfg_set proxy_engine "$current"
   load_config
   start_one "$current"
   echo '新模式未能启动，已尝试恢复原模式';exit 1
  fi
  ;;
 *) echo '未知服务操作';exit 1;;
esac
