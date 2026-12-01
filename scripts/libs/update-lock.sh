#!/bin/sh
# Common lock for web core, asset, and component updates.
_lb_update_lock="${LB_TMPDIR:-/tmp/LanBridge}/core-update.lock"

lb_update_release() {
 rm -f "$_lb_update_lock/job" "$_lb_update_lock/pid"
 rmdir "$_lb_update_lock" 2>/dev/null
}

lb_update_acquire() {
 _lb_new_job=$1
 if ! mkdir "$_lb_update_lock" 2>/dev/null;then
  lua "$CRASHDIR/scripts/libs/update-job.lua" "$_lb_update_lock" reap || return 1
  mkdir "$_lb_update_lock" 2>/dev/null || return 1
 fi
 printf '%s\n' "$_lb_new_job" >"$_lb_update_lock/job" || { lb_update_release;return 1; }
}

lb_update_claim() {
 printf '%s\n' "$$" >"$_lb_update_lock/pid"
 printf '%s\n' "$$" >"$1/worker.pid"
}
