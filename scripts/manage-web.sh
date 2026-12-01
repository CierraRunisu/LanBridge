#!/bin/sh
CRASHDIR=$(cd "$(dirname "$0")/.." && pwd)
export CRASHDIR
. "$CRASHDIR/scripts/libs/common.sh"
load_config
. "$CRASHDIR/scripts/libs/web.sh"
mkdir -p "$TMPDIR" "$LOG_DIR"
case "${1:-start}" in start) web_start;;stop) web_stop;;restart) web_stop;web_start;;*) exit 1;;esac
