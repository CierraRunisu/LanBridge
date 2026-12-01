#!/bin/sh
# One-command offline installation. Proxy services are never started here.
set -eu
SELF=$(CDPATH='' cd "$(dirname "$0")" && pwd)
SOURCE="$SELF/payload"
case "${1:-}" in --check) CHECK_ONLY=1;shift;;*) CHECK_ONLY=0;;esac
[ "$(id -u)" = 0 ] || { echo '请以路由器root身份运行安装器';exit 1; }
[ -x /bin/busybox ] || { echo '此安装器面向OpenWrt，需要 /bin/busybox';exit 1; }
case $(uname -m) in aarch64|arm64) ARCH=arm64;;x86_64|amd64) ARCH=amd64;;*) echo '此包的网页运行环境暂支持ARM64和x86_64/AMD64，已拒绝执行不匹配文件';exit 1;;esac
[ -d "$SOURCE/runtime/$ARCH" ] || { echo '缺少本机架构的管理运行环境';exit 1; }
chmod 755 "$SOURCE/runtime/bin/"* "$SOURCE/runtime/$ARCH/programs/"* "$SOURCE/runtime/$ARCH/lib/"*
ROOT=$SOURCE
. "$ROOT/scripts/libs/runtime.sh"
echo "检查设备架构：$ARCH"
# Verify every published file before copying or touching system settings.
while read -r expected relative;do
 [ -n "$expected" ] || continue
 case "$relative" in ''|/*|*'..'*) echo '清单路径无效';exit 1;;esac
 actual=$(openssl dgst -sha256 "$SOURCE/$relative" | awk '{print $NF}')
 [ "$actual" = "$expected" ] || { echo "文件校验失败：$relative";exit 1; }
done <"$SELF/MANIFEST.sha256"
lua -e "require('cjson');require('nixio');require('nixio.fs')" || { echo '网页运行环境检查失败';exit 1; }
curl --version >/dev/null
openssl version >/dev/null
[ "$CHECK_ONLY" = 0 ] || { echo '离线包校验通过，未安装、未启动代理、未修改系统网络';exit 0; }
[ -f /etc/rc.common ] && command -v uci >/dev/null 2>&1 || { echo '此安装器需要OpenWrt的uci和rc.common环境';exit 1; }
DEST=${1:-$SELF/LanBridge}
case "$DEST" in /*) ;;*) DEST="$PWD/$DEST";;esac
case "$DEST" in /|/etc|/usr|/bin|/sbin|/lib|/mnt|/opt|*'..'*|*[!a-zA-Z0-9_./-]*) echo '安装路径必须是独立目录，且不含空格或特殊字符';exit 1;;esac
[ ! -e "$DEST" ] || { echo "目标已存在，为保护原配置停止安装：$DEST";exit 1; }
PARENT=${DEST%/*};NAME=${DEST##*/};mkdir -p "$PARENT";PARENT=$(CDPATH='' cd "$PARENT" && pwd);DEST="$PARENT/$NAME"
[ "$DEST" != "$SOURCE" ] || exit 1
# Refuse an existing LanBridge boot registration owned by another directory.
if [ -f /etc/init.d/lanbridge ] && ! grep -Fq "$DEST/scripts/starts/general_init.sh" /etc/init.d/lanbridge;then echo '系统已有其他目录的岚桥，请先通过原插件备份和卸载，未覆盖它';exit 1;fi
PORT=${LANBRIDGE_WEB_PORT:-8889};case "$PORT" in ''|*[!0-9]*) echo '网页端口无效';exit 1;;esac
[ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || exit 1
if netstat -lnt 2>/dev/null | grep -q ":$PORT ";then echo "网页端口 $PORT 已占用；可设置 LANBRIDGE_WEB_PORT 后重试";exit 1;fi
BIND=${LANBRIDGE_BIND_IP:-$(uci -q get network.lan.ipaddr | cut -d/ -f1)}
printf '%s\n' "$BIND" | awk -F. 'NF!=4{exit 1}{for(i=1;i<=4;i++)if($i!~/^[0-9]+$/||$i>255)exit 1}' || { echo '无法识别LAN IPv4，请用LANBRIDGE_BIND_IP指定管理地址';exit 1; }
STAGE="$PARENT/.LanBridge-install-$$"
[ ! -e "$STAGE" ] || exit 1
mkdir -m 700 "$STAGE"
cleanup(){ code=$?;if [ -n "${STAGE:-}" ] && [ -d "$STAGE" ];then case "$STAGE" in "$PARENT"/.LanBridge-install-[0-9]*) rm -rf "$STAGE";;esac;fi;exit "$code"; }
trap cleanup EXIT
cp -a "$SOURCE/." "$STAGE/"
ROOT=$STAGE;CRASHDIR=$STAGE;export CRASHDIR
. "$ROOT/scripts/libs/runtime.sh"
lua "$ROOT/scripts/libs/configure-install.lua" "$ROOT" "$DEST" "$ARCH" "$BIND" "$PORT"
/bin/busybox find "$STAGE/scripts" "$STAGE/web/cgi-bin" -type f -name '*.sh' -exec /bin/busybox chmod 755 {} +
chmod 755 "$STAGE/lanbridge.sh" "$STAGE/web" "$STAGE/web/cgi-bin" "$STAGE/web/zashboard"
chmod 644 "$STAGE/web/index.html" "$STAGE/web/zashboard/index.html"
for f in "$STAGE/bin/"*;do [ ! -f "$f" ] || chmod 755 "$f";done
if [ -d "$STAGE/subconverter" ];then /bin/busybox find "$STAGE/subconverter" -type f -name '*.sh' -exec /bin/busybox chmod 755 {} +;fi
# Wrong-architecture payload files are quarantined, never executed.
lua "$ROOT/scripts/libs/configure-install.lua" "$ROOT" quarantine "$ARCH"
: >"$STAGE/.dis_startup"
mv "$STAGE" "$DEST";STAGE=''
ROOT=$DEST;CRASHDIR=$DEST;export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
load_config
. "$ROOT/scripts/libs/service.sh"
mkdir -p "$LOG_DIR" "$TMPDIR"
service_install_initd || { echo '文件已安装，但开机网页注册失败';exit 1; }
/etc/init.d/lanbridge enable >/dev/null 2>&1
sh "$DEST/scripts/manage-web.sh" start || { echo "文件已安装，网页启动失败，请检查 $DEST/logs";exit 1; }
echo "安装完成：http://$BIND:$PORT/"
echo '初始管理员：admin / admin，请从网页修改密码。'
echo '代理保持停止；请先添加节点或生成包含节点和规则的配置，再从网页启动。'
echo '开机延时默认30秒，可在网页自定义0–3600秒；不会绕过手动停止或空配置保护。'
