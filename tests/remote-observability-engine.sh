#!/bin/sh
# Isolated end-to-end preview/apply. Pass the real Lua executable (or wrapper) via LUA.
set -eu
src=$(pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/root/scripts/libs" "$work/root/configs" "$work/run" "$work/tools"
root=$work/root
export TMPDIR=$work/run LB_TMPDIR=$work/run LOG_CALLS=$work/calls
ln -s "${LUA:?set LUA to a Lua 5.1 executable with nixio and cjson}" "$work/tools/lua"
export PATH="$work/tools:$PATH"
printf '#!/bin/sh\nexit 127\n' >"$work/tools/sha256sum"
chmod +x "$work/tools/sha256sum"
cp "$src/scripts/engine.sh" "$root/scripts/engine.sh"
for library in remote-access remote-accounts remote-protocols remote-usage remote-json remote-plan webops-util; do
    cp "$src/scripts/libs/$library.lua" "$root/scripts/libs/"
done
cat >"$root/scripts/libs/common.sh" <<'SH'
detect_arch() { :; }
load_config() { :; }
detect_systype() { :; }
cfg_get() { printf '%s\n' "${MODE:-xray}"; }
service_status() { [ "${RUNNING:-yes}" = yes ]; }
SH
for library in detect store config json firewall dns service task; do : >"$root/scripts/libs/$library.sh"; done
cat >"$root/scripts/libs/three-x-runtime.sh" <<'SH'
[ "$1" != enabled ]
SH
cat >"$root/scripts/libs/remote-access.sh" <<'SH'
printf 'remote %s\n' "$1" >>"$LOG_CALLS"
[ "$1" != running ] && [ "${FAIL_REMOTE:-no}" != "$1" ]
SH
cat >"$root/scripts/libs/readiness.sh" <<'SH'
exit 0
SH
cat >"$root/scripts/xray-start.sh" <<'SH'
printf 'xray %s\n' "$1" >>"$LOG_CALLS"
case "$1" in
 config-preview) [ "${FAIL_CHECK:-no}" != yes ] && [ -s "$3" ] && [ "$(basename "$2")" = shared.json ];;
 start)
   if [ "${FAIL_START:-no}" = yes ] && [ ! -f "$LB_TMPDIR/failed-once" ];then
      : >"$LB_TMPDIR/failed-once";exit 1
   fi;;
esac
SH
cat >"$root/scripts/libs/mihomo-native.sh" <<'SH'
printf 'mihomo %s\n' "$1" >>"$LOG_CALLS"
SH
engine() { /bin/sh "$root/scripts/engine.sh" "$@"; }
field() { FIELD=$1 lua -e 'local j=require("cjson"); print(tostring(j.decode(io.read("*a"))[os.getenv("FIELD")]))'; }
assert_eq() { [ "$1" = "$2" ] || { printf 'Expected %s, got %s\n' "$2" "$1" >&2;exit 1; }; }
starts() { awk '$2=="start" {n++} END {print n+0}' "$LOG_CALLS"; }
file=$root/configs/remote-access.json
revision() { openssl dgst -sha256 <"$file" | awk '{print $NF}'; }
: >"$LOG_CALLS"
cat >"$file" <<'JSON'
{"enabled":true,"inbounds":[{"id":"in1","name":"test inbound","enabled":true,"scope":"wan","outbound":"direct","listen":"127.0.0.1","port":41028,"protocol":"vmess","transport":"raw","security":"none","clients":[{"id":"binding","account_id":"account","name":"test client","credential":"70f32a45-3cd4-49fc-8c5c-e06610e8ee07"}]}],"accounts":[{"id":"account","name":"test client","quota":9007199254740991}]}
JSON
sed 's/test client/renamed client/g' "$file" >"$work/metadata"
sed 's/41028/41029/g' "$file" >"$work/listener"
meta=$work/metadata
listener=$work/listener
rev=$(revision)
plan=$(engine remote-preview '' "$rev" <"$meta")
assert_eq "$(printf %s "$plan" | field impact)" none
assert_eq "$(revision)" "$rev"
assert_eq "$(starts)" 0
key=$(printf %s "$plan" | field token)
if engine remote-save "$key" "$rev" <"$listener"; then exit 1;fi
engine remote-save "$key" "$rev" <"$meta"
assert_eq "$(starts)" 0
lua -e 'assert(require("cjson").decode(io.read("*a")).accounts[1].quota==9007199254740991)' <"$file"
if engine remote-preview '' "$rev" <"$listener";then exit 1;fi
rev=$(revision)
plan=$(engine remote-preview '' "$rev" <"$listener")
assert_eq "$(printf %s "$plan" | field impact)" shared_restart
assert_eq "$(revision)" "$rev"
assert_eq "$(starts)" 0
key=$(printf %s "$plan" | field token)
if MODE=mihomo engine remote-save "$key" "$rev" <"$listener";then exit 1;fi
plan=$(MODE=mihomo engine remote-preview '' "$rev" <"$listener")
assert_eq "$(printf %s "$plan" | field impact)" remote_start
plan=$(RUNNING=no engine remote-preview '' "$rev" <"$listener")
assert_eq "$(printf %s "$plan" | field impact)" deferred
if FAIL_CHECK=yes engine remote-save "$key" "$rev" <"$listener";then exit 1;fi
assert_eq "$(revision)" "$rev"
assert_eq "$(starts)" 0
if FAIL_START=yes engine remote-save "$key" "$rev" <"$listener";then exit 1;fi
assert_eq "$(revision)" "$rev"
assert_eq "$(starts)" 2
engine remote-save "$key" "$rev" <"$listener"
assert_eq "$(starts)" 3
grep -q '41029' "$file"
[ ! -e "$LB_TMPDIR/config.json" ]
[ ! -e "$LB_TMPDIR/engine.lock" ]
remote() { lua "$root/scripts/libs/remote-access.lua" "$root" "$@"; }
assert_eq "$(remote get | field revision)" "$(revision)"
sed 's/"outbound":"direct"/"outbound":"node","node_id":"n1"/' "$file" >"$work/candidate"
assert_eq "$(remote ports "$work/candidate")" 41029
assert_eq "$(remote node-ids "$work/candidate")" n1
sed 's/"expires":0,"id":"in1"/"expires":1,"id":"in1"/' "$work/candidate" >"$work/expired"
sed 's/"enabled":true,"expires":0,"groups"/"enabled":false,"expires":0,"groups"/' "$work/candidate" >"$work/inactive"
for candidate in "$work/expired" "$work/inactive"; do
    ports=$(remote ports "$candidate")
    ids=$(remote node-ids "$candidate")
    assert_eq "$ports" ''
    assert_eq "$ids" ''
done
printf '%s\n' 'PASS: preview/apply integration, metadata without restart, stale preview/revision, hybrid/stopped impact, candidate failure and rollback'
