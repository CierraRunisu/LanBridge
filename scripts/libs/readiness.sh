#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
CRASHDIR=$ROOT;export CRASHDIR
for l in common store uri node;do . "$ROOT/scripts/libs/$l.sh";done
load_config
engine=${1:-${proxy_engine:-xray}}
check(){ lua "$ROOT/scripts/libs/architecture.lua" "$ROOT" check "$1"; }
. "$ROOT/scripts/libs/dnsproxy.sh"
. "$ROOT/scripts/libs/global-bypass.sh"
if lb_bypass_enabled;then lb_bypass_rules check || exit 1;fi
if lb_dnsproxy_enabled;then
 check "$ROOT/bin/dnsproxy" || { echo '尚未安装与设备架构匹配的 dnsproxy，请到「设备架构与匹配组件」下载';exit 1; }
 lua - "$ROOT" <<'LUA' || exit 1
local root=arg[1]
local m=dofile(root..'/scripts/libs/dnsproxy-policy.lua')
local ok,d=pcall(function() return m.validate(root,m.get(root)) end)
if not ok then
 io.stderr:write('双 dnsproxy 设置无效：',tostring(d):gsub('^.-:%d+: ',''),'\n')
 os.exit(1)
end
if d.mode=='split' and not require('nixio.fs').access(m.cn_rules_path(root),'r') then
 io.stderr:write('缺少大陆 DNS 域名名单，请先从工具页更新\n');os.exit(1)
end
LUA
fi
valid_proxy(){
 node_validate "$1" >/dev/null 2>&1 || return 1
 node_outbound_json "$1" | lua -e 'local j=require("cjson");local ok,d=pcall(j.decode,io.read("*a"));local allowed={vless=true,vmess=true,trojan=true,shadowsocks=true,socks=true,http=true};os.exit(ok and allowed[d.protocol] and 0 or 1)' 2>/dev/null
}
case "$engine" in
 mihomo)
  check "$ROOT/bin/mihomo" && check "$ROOT/bin/yq" || { echo '尚未安装与设备架构匹配的Mihomo/yq，请到网页的架构与组件页面下载';exit 1; }
  [ -s "$ROOT/configs/mihomo/converted.yaml" ] || { echo '尚未生成Mihomo配置，请先填写订阅或节点链接，并用本地subconverter生成带节点和规则的配置';exit 1; }
  "$ROOT/bin/yq" eval -o=json . "$ROOT/configs/mihomo/converted.yaml" | lua "$ROOT/scripts/libs/readiness.lua" "$ROOT" || exit 1
  ;;
 xray)
  check "$ROOT/bin/xray" || { echo '尚未安装与设备架构匹配的Xray，请到网页的架构与组件页面下载';exit 1; }
  found=0
  if [ "${balancer:-OFF}" = ON ];then
   for f in "$NODE_DIR"/n*.conf;do [ -f "$f" ] || continue;id=${f##*/};id=${id%.conf};valid_proxy "$id" && found=1;done
  else
   id=${active_node:-};case "$id" in n*[!0-9]*|n|'') ;;n*) valid_proxy "$id" && found=1;;esac
  fi
  [ "$found" = 1 ] || { echo '尚无有效的Xray节点，请先在网页添加订阅或节点并选择使用';exit 1; }
  ;;
 *) echo '代理模式无效';exit 1;;
esac
