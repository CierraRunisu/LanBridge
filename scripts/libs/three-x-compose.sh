#!/bin/sh
# Invoked by the upstream 3x-ui process with its own generated JSON on stdin.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
manifest=${LANBRIDGE_3X_MANIFEST:?缺少融合配置路径}
lua "$ROOT/scripts/libs/three-x-merge.lua" "$ROOT" "$manifest"
