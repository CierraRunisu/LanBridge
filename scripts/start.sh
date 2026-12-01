#!/bin/sh
ROOT=$(cd "$(dirname "$0")/.." && pwd)
exec /bin/sh "$ROOT/scripts/engine.sh" "$@"
