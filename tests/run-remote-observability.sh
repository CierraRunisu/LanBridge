#!/bin/sh
# Linux/WSL: sh tests/run-remote-observability.sh /path/to/offline/build/common/runtime/amd64
set -eu
export LB_TEST_RUNTIME
LB_TEST_RUNTIME=$(cd "${1:?pass the unpacked Linux amd64 LanBridge runtime}" && pwd)
export LUA_PATH="$LB_TEST_RUNTIME/lua/?.lua;$LB_TEST_RUNTIME/lua/?/init.lua"
export LUA_CPATH="$LB_TEST_RUNTIME/lua/?.so"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat >"$work/lua" <<'SH'
#!/bin/sh
exec "$LB_TEST_RUNTIME/lib/ld-musl-x86_64.so.1" --library-path "$LB_TEST_RUNTIME/lib" "$LB_TEST_RUNTIME/programs/lua" "$@"
SH
chmod +x "$work/lua"
"$work/lua" tests/remote-observability.lua
LUA="$work/lua" sh tests/remote-observability-engine.sh
