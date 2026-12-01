#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
CRASHDIR=${1:-$ROOT};export CRASHDIR
for l in common detect store json uri node config;do . "$ROOT/scripts/libs/$l.sh";done
LB_CONFIG_AS_DATA=1 load_config || exit 1
TMPDIR=/tmp/LanBridge/check-$$;mkdir -p "$TMPDIR";export TMPDIR
trap 'rm -f "$TMPDIR"/*;rmdir "$TMPDIR"' EXIT
CORE="$ROOT/bin/xray";GEO_DIR="$ROOT/geo";XRAY_LOCATION_ASSET=$GEO_DIR;export XRAY_LOCATION_ASSET
if [ "${proxy_engine:-xray}" = mihomo ];then
 "$ROOT/bin/yq" eval -o=json . "$CRASHDIR/configs/mihomo/converted.yaml" >"$TMPDIR/base.json" || exit 1
 lua "$ROOT/scripts/libs/mihomo-native.lua" "$CRASHDIR" "$TMPDIR/base.json" "$TMPDIR/map.json" converted >"$TMPDIR/runtime.json" || exit 1
 "$ROOT/bin/mihomo" -t -d "$ROOT/configs/mihomo" -f "$TMPDIR/runtime.json"
else
 config_generate "$TMPDIR/runtime.json" || exit 1
 "$ROOT/bin/xray" run -test -c "$TMPDIR/runtime.json"
fi
