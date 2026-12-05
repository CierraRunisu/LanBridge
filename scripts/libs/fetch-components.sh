#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
. "$ROOT/scripts/libs/update-lock.sh"
BASE=/tmp/LanBridge/components
mkdir -p "$BASE"
exec >>"$BASE/log" 2>&1
umask 077
maint_owned=0
finish(){ rc=$?;if [ "$maint_owned" = 1 ];then rm -f /tmp/LanBridge/maintenance-write.lock/pid;rmdir /tmp/LanBridge/maintenance-write.lock 2>/dev/null;fi;echo "$rc" >"$BASE/status";rm -f "$BASE/running" /tmp/LanBridge/core-update.lock/pid;lb_update_release;exit "$rc"; }
trap finish EXIT
lb_update_claim "$BASE"
arch=$(lua "$ROOT/scripts/libs/architecture.lua" "$ROOT" host)
case "$arch" in arm64|amd64) ;;*) echo '此架构暂不支持自动下载';exit 1;;esac
mkdir -p "$ROOT/downloads"
WORK="$ROOT/downloads/components-$(date +%s)-$$"
mkdir -p "$WORK"
# Prepare every component before replacing any installed file.
binary_components="xray mihomo dnsproxy mosdns yq"
for kind in $binary_components subconverter;do
 release=latest
 case "$kind" in xray) repo=XTLS/Xray-core;;mihomo) repo=MetaCubeX/mihomo;;dnsproxy) repo=AdguardTeam/dnsproxy;;mosdns) repo=IrineSistiana/mosdns;release=tags/v5.3.4;;yq) repo=mikefarah/yq;;subconverter) repo=Aethersailor/SubConverter-Extended;;esac
 mkdir -p "$WORK/$kind";D="$WORK/$kind"
 echo "获取 $kind 的 $arch 官方版本"
 curl -4 -fsSL --connect-timeout 15 --max-time 60 --retry 2 "https://api.github.com/repos/$repo/releases/$release" >"$D/api.json" || exit 1
 lua "$ROOT/scripts/libs/component-catalog.lua" "$kind" "$arch" "$D" <"$D/api.json" || exit 1
 url=$(cat "$D/url");expected=$(cat "$D/sha256")
 curl -4 -fsSL --http1.1 --connect-timeout 15 --max-time 600 --retry 2 "$url" -o "$D/package" || exit 1
 actual=$(openssl dgst -sha256 "$D/package" | awk '{print $NF}')
 [ "$actual" = "$expected" ] || { echo "$kind 的SHA256校验失败，已保留原文件";exit 1; }
 case "$kind" in
  xray|mosdns)
   lua "$ROOT/scripts/libs/extract-xray-zip.lua" "$D/package" "$D/entry.gz" "$kind" || exit 1
   gzip -dc "$D/entry.gz" >"$D/candidate" || exit 1
   ;;
  mihomo) gzip -dc "$D/package" >"$D/candidate" || exit 1;;
  yq) cp "$D/package" "$D/candidate" || exit 1;;
  dnsproxy)
   mkdir "$D/unpack" || exit 1
   tar -tzf "$D/package" >"$D/entries" || exit 1
   lua "$ROOT/scripts/libs/check-archive-paths.lua" <"$D/entries" || exit 1
   entry=$(awk -v p="linux-$arch/dnsproxy" '$0==p || $0=="./" p {print}' "$D/entries")
   [ -n "$entry" ] || { echo 'dnsproxy 安装包里缺少对应架构的二进制';exit 1; }
   tar -xzf "$D/package" -C "$D/unpack" "$entry" || exit 1
   cp "$D/unpack/linux-$arch/dnsproxy" "$D/candidate" || exit 1
   ;;
  subconverter)
   mkdir "$D/unpack"
   # Hash-verified official portable package; extraction remains inside a private staging directory.
   tar -tzf "$D/package" >"$D/entries" || exit 1
   lua "$ROOT/scripts/libs/check-archive-paths.lua" <"$D/entries" || exit 1
   tar -xzf "$D/package" -C "$D/unpack" || exit 1
   [ -f "$D/unpack/SubConverter-Extended/subconverter" ] || exit 1
   cp "$D/unpack/SubConverter-Extended/subconverter" "$D/candidate" || exit 1
   ;;
 esac
 chmod 755 "$D/candidate"
 lua "$ROOT/scripts/libs/architecture.lua" "$ROOT" check "$D/candidate" || { echo "$kind 的ELF架构不匹配";exit 1; }
 case "$kind" in
  xray|mosdns) "$D/candidate" version >/dev/null || exit 1;;
  mihomo) "$D/candidate" -v >/dev/null || exit 1;;
  dnsproxy) "$D/candidate" --version >/dev/null || exit 1;;
  yq) "$D/candidate" --version >/dev/null || exit 1;;
 esac
 echo "$kind $(cat "$D/version") 下载及校验通过"
done
# Coordinate commits with settings/restore operations.
mkdir /tmp/LanBridge/maintenance-write.lock 2>/dev/null || { echo '其他配置维护正在进行，下载保留，原程序未修改';exit 1; }
maint_owned=1
echo $$ >/tmp/LanBridge/maintenance-write.lock/pid
committed=0;was_running=0
CRASHDIR=$ROOT;export CRASHDIR
. "$ROOT/scripts/libs/common.sh";. "$ROOT/scripts/libs/store.sh";. "$ROOT/scripts/libs/service.sh"
load_config
service_status && was_running=1
if [ "$was_running" = 1 ];then sh "$ROOT/scripts/libs/validate-settings.sh" "$ROOT" >"$BASE/preflight.log" 2>&1 || { echo '当前配置未通过校验，原组件和运行状态保持不变';exit 1; };fi
[ "$was_running" = 0 ] || sh "$ROOT/scripts/start.sh" stop || exit 1
mkdir -p "$ROOT/bin" "$ROOT/downloads"
rollback(){
 for kind in $binary_components;do
  if [ -f "$WORK/$kind/old" ];then cp "$WORK/$kind/old" "$ROOT/bin/.$kind.rollback";chmod 755 "$ROOT/bin/.$kind.rollback";mv "$ROOT/bin/.$kind.rollback" "$ROOT/bin/$kind";elif [ -f "$WORK/$kind/installed" ];then rm -f "$ROOT/bin/$kind";fi
 done
}
commit_ok=1
for kind in $binary_components;do
 [ ! -f "$ROOT/bin/$kind" ] || cp -p "$ROOT/bin/$kind" "$WORK/$kind/old" || { commit_ok=0;break; }
 cp "$WORK/$kind/candidate" "$ROOT/bin/.$kind.new" && chmod 755 "$ROOT/bin/.$kind.new" && mv "$ROOT/bin/.$kind.new" "$ROOT/bin/$kind" || { commit_ok=0;break; }
 : >"$WORK/$kind/installed"
done
if [ "$commit_ok" = 0 ];then rollback;[ "$was_running" = 0 ] || sh "$ROOT/scripts/start.sh" start;echo '安装失败，已回退原组件';rc=1
elif [ "$was_running" = 1 ] && ! sh "$ROOT/scripts/start.sh" start;then
 sh "$ROOT/scripts/start.sh" stop || { echo '停止新核心失败，原二进制备份仍在下载目录';exit 1; }
 rollback
 if sh "$ROOT/scripts/start.sh" start;then echo '新组件未能启动，已回退并启动原组件';else echo '原组件已回退，但代理未恢复';fi
 rc=1
elif ! LB_MAINTENANCE_HELD=1 /bin/sh "$ROOT/scripts/libs/install-converter-update.sh" "$WORK/subconverter/package" "$(cat "$WORK/subconverter/version")";then
 if [ "$was_running" = 1 ];then
  sh "$ROOT/scripts/start.sh" stop || { echo '停止新核心失败，原二进制备份仍在下载目录';exit 1; }
 fi
 rollback
 [ "$was_running" = 0 ] || sh "$ROOT/scripts/start.sh" start
 echo '转换器安装失败，已回退其他组件';rc=1
else
 # Only delete wrong-architecture files owned by this installation after successful commit.
 lua "$ROOT/scripts/libs/cleanup-components.lua" "$ROOT" "$WORK"
 echo '匹配架构的组件已安装；未配置节点/规则时仍保持代理停止。';rc=0
fi
rm -f /tmp/LanBridge/maintenance-write.lock/pid;rmdir /tmp/LanBridge/maintenance-write.lock 2>/dev/null
exit "$rc"
