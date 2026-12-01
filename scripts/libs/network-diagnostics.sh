#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
mkdir -p "$ROOT/maintenance"
mkdir /tmp/LanBridge/diagnostic.lock 2>/dev/null || exit 1
trap 'rm -f /tmp/LanBridge/diagnostic-worker.pid;rmdir /tmp/LanBridge/diagnostic.lock 2>/dev/null' EXIT
lua "$ROOT/scripts/libs/network-diagnostics.lua" "$ROOT" run >"$ROOT/maintenance/diagnostic-worker.log" 2>&1
