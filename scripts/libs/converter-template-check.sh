#!/bin/sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
[ -x "$ROOT/bin/mihomo" ] && [ -x "$ROOT/bin/yq" ] || { echo '请先安装 Mihomo 和 yq';exit 1; }
work=$(mktemp -d /tmp/lb-template-check.XXXXXX)
folder="$(readlink -f "$(lb_rules_dir)/current")/lanbridge-generated"
name="check-$(date +%s)-$$.ini"
trap 'rm -f "$folder/$name";rm -rf "$work"' EXIT
mkdir -p "$folder"
umask 077
cat >"$folder/$name"
/bin/sh "$ROOT/scripts/libs/converter-service.sh" ensure >/dev/null || { echo '本地转换服务不可用';exit 1; }
# The documentation-only address is included in generated YAML and never connected to.
curl -fsS --get --connect-timeout 4 --max-time 30 --data-urlencode target=clash \
 --data-urlencode 'url=ss://YWVzLTI1Ni1nY206Zml4dHVyZQ@192.0.2.1:443#LanBridgeCheck' \
 --data-urlencode "config=http://127.0.0.1:25500/lanbridge-generated/$name" \
 --data-urlencode expand=true --data-urlencode insert=false --data-urlencode new_name=true \
 http://127.0.0.1:25500/sub -o "$work/output.yaml" || { echo 'subconverter 未能生成配置';exit 1; }
"$ROOT/bin/yq" eval -o=json . "$work/output.yaml" >"$work/base.json" || { echo '生成结果不是有效 YAML';exit 1; }
lua - "$ROOT" "$work/base.json" <<'LUA'
local root,path=arg[1],arg[2]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local d=U.load(path,{})
local nodes=dofile(root..'/scripts/libs/mihomo-nodes.lua')
assert(nodes.count(d)>0 and type(d.rules)=='table' and #d.rules>0,'生成结果缺少测试节点或有效分流规则')
LUA
ln -s "$ROOT/geo/geoip.dat" "$work/GeoIP.dat"
ln -s "$ROOT/geo/geosite.dat" "$work/GeoSite.dat"
"$ROOT/bin/yq" eval -i '.["geodata-mode"] = true | .["geo-auto-update"] = false' "$work/output.yaml"
"$ROOT/bin/mihomo" -t -d "$work" -f "$work/output.yaml" >/dev/null 2>&1 ||
 { echo '生成的策略组或规则未通过 Mihomo 配置校验';exit 1; }
