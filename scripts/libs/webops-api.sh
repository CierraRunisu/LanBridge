#!/bin/sh
# Sourced only after session authentication by api.sh.
_webops_lock(){
 if ! mkdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null;then
  _owner=$(cat "$LB_TMPDIR/maintenance-write.lock/pid" 2>/dev/null)
  case "$_owner" in ''|*[!0-9]*) json_err '另一个维护操作正在进行';;*)
   kill -0 "$_owner" 2>/dev/null && json_err '另一个维护操作正在进行'
   rm -f "$LB_TMPDIR/maintenance-write.lock/pid";rmdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null
   mkdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null || json_err '另一个维护操作正在进行'
  ;;esac
 fi
 echo $$ >"$LB_TMPDIR/maintenance-write.lock/pid"
 trap 'if [ -n "${_web_apply_dir:-}" ];then rm -rf "$_web_apply_dir";fi;if [ "${_web_profile_edit_lock:-0}" = 1 ];then profile_lock_release "$LB_TMPDIR/profile-write.lock" 2>/dev/null;fi;rm -f "$LB_TMPDIR/maintenance-write.lock/pid";rmdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null' EXIT
}
_web_run_proxy() {
 (umask 077; /bin/sh "$CRASHDIR/scripts/start.sh" "$1" >"$LB_TMPDIR/web-service.log" 2>&1)
}
_web_apply_snapshot() {
 _webops_lock
 _web_apply_dir=$(mktemp -d "$LB_TMPDIR/web-apply.XXXXXX") || json_err '无法准备配置回退'
 _web_apply_paths="$*"
 for _web_path in "$@";do
  [ -f "$CRASHDIR/configs/$_web_path" ] || continue
  case "$_web_path" in */*) mkdir -p "$_web_apply_dir/${_web_path%/*}" || json_err '无法备份当前设置';;esac
  cp -p "$CRASHDIR/configs/$_web_path" "$_web_apply_dir/$_web_path" || json_err '无法备份当前设置'
 done
}
_web_apply_restart() {
 _web_run_proxy restart && return 0
 [ -n "${_web_apply_dir:-}" ] || json_err '设置已保存，但重启失败，请查看服务操作日志'
 for _web_path in $_web_apply_paths;do
  if [ -f "$_web_apply_dir/$_web_path" ];then
   cp -p "$_web_apply_dir/$_web_path" "$CRASHDIR/configs/$_web_path.new.$$" &&
     mv -f "$CRASHDIR/configs/$_web_path.new.$$" "$CRASHDIR/configs/$_web_path" || json_err '应用失败，旧设置未能完整恢复'
  else
   rm -f "$CRASHDIR/configs/$_web_path" || json_err '应用失败，旧设置未能完整恢复'
  fi
 done
 if web_engine_running || /bin/sh "$CRASHDIR/scripts/start.sh" start >>"$LB_TMPDIR/web-service.log" 2>&1;then
  json_err '应用失败，已恢复旧设置，代理正在运行；请查看服务操作日志'
 fi
 json_err '应用失败，已恢复旧设置，但代理未能重新启动；请查看服务操作日志'
}
_webops_result(){
 _out=$(printf '%s' "$(qget data)" | lua "$CRASHDIR/scripts/libs/$1" "$CRASHDIR" "$2" "$(qget id)" "$(qget token)")
 _rc=$?;[ "$_rc" = 0 ] || json_result "$_out"
}
case "$_action" in
 get_architecture) _webops_result architecture.lua get;json_result "$_out";;
 get_readiness)
  _state=$(/bin/sh "$CRASHDIR/scripts/libs/readiness.sh" "$(_conf_get proxy_engine)" 2>&1);_code=$?
  if [ "$_code" = 0 ];then json_ok ',"ready":true,"msg":"节点与配置已就绪，可手动启动代理"';else json_ok ",\"ready\":false,\"msg\":\"$(jesc "$_state")\"";fi
  ;;
 fetch_components)
  _webops_lock
  lb_update_acquire "$LB_TMPDIR/components" || json_err '另一个核心或规则更新正在进行'
  mkdir -p "$LB_TMPDIR/components";rm -f "$LB_TMPDIR/components/status";: >"$LB_TMPDIR/components/log";: >"$LB_TMPDIR/components/running"
  start-stop-daemon -S -b -m -p "$LB_TMPDIR/components/worker.pid" -x /bin/sh -- "$CRASHDIR/scripts/libs/fetch-components.sh" >/dev/null 2>&1 || { rm -f "$LB_TMPDIR/components/running";rmdir "$LB_TMPDIR/core-update.lock";json_err '组件下载任务启动失败'; }
  json_ok ',"msg":"已启动架构匹配下载；所有组件校验通过后才替换文件"'
  ;;
 get_components_status)
  _out=$(lua "$CRASHDIR/scripts/libs/update-status.lua" "$LB_TMPDIR/components")
  json_result "$_out"
  ;;
 get_conversion_preview) _webops_result conversion-preview.lua get;json_result "$_out";;
 save_conversion_filter) _webops_lock;_webops_result conversion-preview.lua save;json_result "$_out";;
 preview_conversion)
  _out=$(/bin/sh "$CRASHDIR/scripts/libs/refresh-converted.sh" manual 2>"$LB_TMPDIR/conversion-preview-error.log")
  _rc=$?;case "$_out" in \{*) json_result "$_out";;*) [ "$_rc" = 0 ] || json_err "$_out";;esac
  json_result "$_out"
  ;;
 get_backups) _webops_result config-backup.lua list;json_result "$_out";;
 backup_create|backup_delete|backup_preview|backup_apply)
  _webops_lock
  case "$_action" in backup_create) _bc=create;;backup_delete) _bc=delete;;backup_preview) _bc=preview;;backup_apply) _bc=apply;;esac
  if [ "$_bc" = apply ];then
   [ ! -d "$LB_TMPDIR/core-update.lock" ] || lua "$CRASHDIR/scripts/libs/update-job.lua" "$LB_TMPDIR/core-update.lock" reap || json_err '核心或规则更新正在进行，请稍后恢复'
   profile_lock_take "$LB_TMPDIR/profile-write.lock" || json_err '配置转换正在进行'
   trap 'rm -f "$LB_TMPDIR/maintenance-write.lock/pid";profile_lock_release "$LB_TMPDIR/profile-write.lock";rmdir "$LB_TMPDIR/maintenance-write.lock" 2>/dev/null' EXIT
   mkdir "$LB_TMPDIR/subscription-write.lock" 2>/dev/null || json_err '订阅操作正在进行'
   trap 'rm -f "$LB_TMPDIR/maintenance-write.lock/pid";profile_lock_release "$LB_TMPDIR/profile-write.lock";rmdir "$LB_TMPDIR/maintenance-write.lock" "$LB_TMPDIR/subscription-write.lock" 2>/dev/null' EXIT
  fi
  _webops_result config-backup.lua "$_bc";json_result "$_out"
  ;;
 get_device_policies) _webops_result device-policies.lua get;json_result "$_out";;
 save_device_policies)
  _webops_lock;_webops_result device-policies.lua save
  if web_engine_running;then
   if ! /bin/sh "$CRASHDIR/scripts/start.sh" restart >"$LB_TMPDIR/device-apply.log" 2>&1;then
    if [ -s "$CRASHDIR/configs/device-policies.previous.json" ];then cp "$CRASHDIR/configs/device-policies.previous.json" "$CRASHDIR/configs/device-policies.json";else rm -f "$CRASHDIR/configs/device-policies.json";fi
    if /bin/sh "$CRASHDIR/scripts/start.sh" restart >>"$LB_TMPDIR/device-apply.log" 2>&1;then
     json_err '设备策略应用失败，已恢复原策略及代理服务'
    fi
    json_err '设备策略应用失败，原策略已恢复，但代理重启失败，请查看日志' 
   fi
  fi
  json_result "$_out"
  ;;
 get_sub_previews) _webops_result sub-preview.lua list;json_result "$_out";;
 save_sub_filters) _webops_lock;_webops_result sub-preview.lua save_filters;json_result "$_out";;
 preview_subscription)
  _id=$(qget id);valid_sid "$_id" || json_err '订阅编号无效'
  _out=$(/bin/sh "$CRASHDIR/scripts/libs/sub-preview.sh" "$_id" 2>"$LB_TMPDIR/sub-preview-error.log")
  _rc=$?;case "$_out" in \{*) json_result "$_out";;*) [ "$_rc" = 0 ] || json_err "$_out";;esac
  json_result "$_out"
  ;;
 apply_sub_preview|discard_sub_preview)
  _webops_lock
  mkdir "$LB_TMPDIR/subscription-write.lock" 2>/dev/null || json_err '另一个订阅任务正在进行'
  trap 'rm -f "$LB_TMPDIR/maintenance-write.lock/pid";rmdir "$LB_TMPDIR/maintenance-write.lock" "$LB_TMPDIR/subscription-write.lock" 2>/dev/null' EXIT
  _sc=discard;[ "$_action" != apply_sub_preview ] || _sc=apply
  _webops_result sub-preview.lua "$_sc"
  if [ "$_sc" = apply ] && [ "$(_conf_get proxy_engine)" != mihomo ] && web_engine_running;then
   if ! /bin/sh "$CRASHDIR/scripts/start.sh" restart >"$LB_TMPDIR/sub-preview-apply.log" 2>&1;then
    lua "$CRASHDIR/scripts/libs/sub-preview.lua" "$CRASHDIR" rollback "$(qget id)" "$(qget token)" >/dev/null || json_err '新节点应用失败，原节点回退失败，请查看日志'
    if /bin/sh "$CRASHDIR/scripts/start.sh" restart >>"$LB_TMPDIR/sub-preview-apply.log" 2>&1;then
     json_err '新节点应用失败，已恢复原节点及代理服务'
    fi
    json_err '原节点已恢复，但代理重启失败，请查看日志' 
   fi
  fi
  json_result "$_out"
  ;;
 get_web_tasks)
  _new=0;[ -f "$CRASHDIR/configs/web-tasks.json" ] || _new=1
  _webops_result web-tasks.lua get
  [ "$_new" = 0 ] || "$SH" "$_CLI" task sync >/dev/null 2>&1
  json_result "$_out"
  ;;
 save_web_tasks|save_web_task)
  _webops_lock;_task_cmd=save;[ "$_action" != save_web_task ] || _task_cmd=save_one
  _webops_result web-tasks.lua "$_task_cmd"
  "$SH" "$_CLI" task sync >/dev/null 2>&1 || json_err '任务配置已保存，但写入系统计划失败'
  json_result "$_out"
  ;;
 run_web_task)
  _id=$(qget id);case "$_id" in t*[!0-9]*|t|'') json_err '任务编号无效';;t*) ;;*) json_err '任务编号无效';;esac
  _webops_result web-tasks.lua log
  if lua "$CRASHDIR/scripts/libs/web-tasks.lua" "$CRASHDIR" worker_active "$_id" >/dev/null 2>&1;then json_ok ',"msg":"任务已在运行或排队，无需重复执行"';fi
  rm -f "$CRASHDIR/maintenance/tasks/$_id.worker.pid"
  start-stop-daemon -S -b -m -p "$CRASHDIR/maintenance/tasks/$_id.worker.pid" -x /bin/sh -- "$CRASHDIR/scripts/libs/web-task.sh" "$_id" >/dev/null 2>&1 || json_err '任务启动失败'
  json_ok ',"msg":"任务已启动，可查看执行日志"'
  ;;
 get_web_task_log) _webops_result web-tasks.lua log;json_result "$_out";;
 start_diagnostics)
  [ ! -d "$LB_TMPDIR/diagnostic.lock" ] || json_err '诊断正在进行'
  start-stop-daemon -S -b -m -p "$LB_TMPDIR/diagnostic-worker.pid" -x /bin/sh -- "$CRASHDIR/scripts/libs/network-diagnostics.sh" >/dev/null 2>&1 || json_err '诊断启动失败'
  json_ok ',"msg":"诊断已启动，不会修改代理设置"'
  ;;
 get_diagnostics) _webops_result network-diagnostics.lua get;json_result "$_out";;
 explain_route) _webops_result route-explain.lua '';json_result "$_out";;
esac
