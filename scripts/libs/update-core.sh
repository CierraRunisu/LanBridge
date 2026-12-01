#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
. "$ROOT/scripts/libs/update-lock.sh"
CORE=$1
ACTION=$2
case "$CORE" in xray) REPO=XTLS/Xray-core;;mihomo) REPO=MetaCubeX/mihomo;;subconverter) REPO=Aethersailor/SubConverter-Extended;;*) echo '内核类型无效';exit 1;;esac
BASE=/tmp/LanBridge/updates/$CORE
mkdir -p "$BASE"
umask 077
fetch_metadata() {
 dest=$1
 mkdir -p "$dest"
 parser="$ROOT/scripts/libs/release-metadata.lua"
 if curl -fsSL --connect-timeout 5 --max-time 12 "https://api.github.com/repos/$REPO/releases?per_page=30" >"$dest/api.json" &&
    lua "$parser" "$CORE" api "$dest" <"$dest/api.json";then
  return 0
 fi
 echo 'GitHub API 查询失败，尝试官方发布源。' >&2
 curl -fsSL --connect-timeout 5 --max-time 12 "https://github.com/$REPO/releases.atom" >"$dest/releases.atom" || return 1
 release_tag=$(lua "$parser" "$CORE" feed "$dest" <"$dest/releases.atom") || return 1
 curl -fsSL --connect-timeout 5 --max-time 12 "https://github.com/$REPO/releases/expanded_assets/$release_tag" >"$dest/assets.html" || return 1
 lua "$parser" "$CORE" assets "$dest" "$release_tag" <"$dest/assets.html"
}
if [ "$ACTION" = info ];then
 check=$(mktemp -d "$BASE/check.XXXXXX") || exit 1
 trap 'rm -rf "$check"' EXIT
 latest=$(fetch_metadata "$check" 2>/dev/null) || latest=''
 lua "$ROOT/scripts/libs/core-local-info.lua" "$ROOT" "$CORE" "$latest"
 exit $?
fi
[ "$ACTION" = latest ] || { echo '更新命令无效';exit 1; }
exec >>"$BASE/log" 2>&1
WORK="$BASE/job"
mkdir -p "$WORK"
finish() {
 result=$?
 printf '%s\n' "$result" >"$BASE/status"
 rm -f "$BASE/running" "$WORK/candidate.bin" "$WORK/xray-stream.gz" "$WORK/package.zip" "$WORK/package.gz" "$WORK/converter.tar.gz"
 lb_update_release
 exit "$result"
}
trap finish EXIT
lb_update_claim "$BASE"
set -e
echo "正在查询 $CORE 官方最新发布版…"
fetch_metadata "$WORK" >"$WORK/version"
tag=$(cat "$WORK/release.tag")
url=$(cat "$WORK/release.url")
expected=$(cat "$WORK/release.sha256")
echo "准备下载 $CORE $tag；不使用UPX。"
case "$CORE" in
 xray) package="$WORK/package.zip";;
 mihomo) package="$WORK/package.gz";;
 subconverter) package="$WORK/converter.tar.gz";;
esac
downloaded=0
for attempt in 1 2 3;do
 echo "下载尝试 $attempt/3（支持断点续传）…"
 if curl -fsSL --http1.1 --connect-timeout 15 --max-time 300 --retry 1 -C - -o "$package" "$url";then downloaded=1;break;fi
 partial=$(openssl dgst -sha256 "$package" 2>/dev/null | awk '{print $NF}')
 if [ "$partial" = "$expected" ];then downloaded=1;break;fi
 sleep 2
done
[ "$downloaded" = 1 ] || { echo '下载未完成，原内核未修改';exit 1; }
actual=$(openssl dgst -sha256 "$package" | awk '{print $NF}')
[ "$actual" = "$expected" ] || { echo '官方SHA256校验不匹配，原内核未修改';exit 1; }
echo '官方SHA256校验通过。'
if [ "$CORE" = subconverter ];then
 /bin/sh "$ROOT/scripts/libs/install-converter-update.sh" "$package" "$tag"
 exit $?
fi
if [ "$CORE" = xray ];then
 lua "$ROOT/scripts/libs/extract-xray-zip.lua" "$package" "$WORK/xray-stream.gz"
 busybox gunzip -c "$WORK/xray-stream.gz" >"$WORK/candidate.bin"
else
 busybox gunzip -c "$package" >"$WORK/candidate.bin"
fi
chmod 755 "$WORK/candidate.bin"
if [ "$CORE" = xray ];then
 "$WORK/candidate.bin" version | head -n 1
 if [ -f /tmp/LanBridge/config.json ];then XRAY_LOCATION_ASSET="$ROOT/geo" "$WORK/candidate.bin" run -test -c /tmp/LanBridge/config.json;fi
else
 "$WORK/candidate.bin" -v | head -n 1
 if [ -f "$ROOT/configs/mihomo/config.json" ];then "$WORK/candidate.bin" -t -d "$ROOT/configs/mihomo" -f "$ROOT/configs/mihomo/config.json";fi
fi
echo '候选内核与配置校验通过，开始安装。'
/bin/sh "$ROOT/scripts/start.sh" install-core "$CORE"
echo "$CORE 更新完成；旧内核保存在 bin/$CORE.previous。"
