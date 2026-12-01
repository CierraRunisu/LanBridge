#!/bin/sh
# LanBridge - 安装后初始化（也可用于修复安装）
# 由 install.sh 调用，或手动执行：sh scripts/init.sh

CRASHDIR=${CRASHDIR:-$(cd "$(dirname "$0")/.." && pwd)}
export CRASHDIR
LB_LIB="$CRASHDIR/scripts/libs"

. "$LB_LIB/common.sh"
. "$LB_LIB/detect.sh"
. "$LB_LIB/store.sh"
. "$LB_LIB/json.sh"
. "$LB_LIB/config.sh"
. "$LB_LIB/firewall.sh" 2>/dev/null || true
. "$LB_LIB/dns.sh" 2>/dev/null || true
. "$LB_LIB/service.sh"
. "$LB_LIB/core.sh"
. "$LB_LIB/geo.sh"

detect_arch
load_config
detect_systype
detect_firewall

echo "初始化：架构=$ARCH 系统=$SYSTYPE 防火墙=$FW_BACKEND"

# 1) 持久化变量写入配置
cfg_set version "$(cat "$CRASHDIR/VERSION" 2>/dev/null || echo 1.0.0)"
cfg_set install_dir "$CRASHDIR"
cfg_set systype "$SYSTYPE"
cfg_set arch "$ARCH"
cfg_set core_asset "$CORE_ASSET"
cfg_set fw_backend "$FW_BACKEND"
[ -n "${LB_INSTALL_ALIAS:-}" ] && cfg_set alias "$LB_INSTALL_ALIAS"

# 2) 默认代理模式：
#   - 小米官方固件（BE10000）实测 TPROXY 可用，默认 TPROXY
#   - 不支持 xt_TPROXY 时回退 REDIRECT；TUN 已移除
if grep -q '^redir_mode=' "$CFG_FILE" 2>/dev/null; then
    redir_mode=$(cfg_get redir_mode)
else
    _has_tproxy=0
    if command -v iptables >/dev/null 2>&1 && iptables -j TPROXY -h 2>&1 | grep -q 'TPROXY'; then
        _has_tproxy=1
    fi
    if [ "$_has_tproxy" = "1" ]; then
        cfg_set redir_mode tproxy
        redir_mode=tproxy
        echo "默认代理模式：TPROXY（BE10000 实测可用）"
    else
        cfg_set redir_mode redirect
        redir_mode=redirect
        echo "默认代理模式：REDIRECT（内核不支持 xt_TPROXY，仅代理 TCP）"
    fi
fi
[ -n "$(cfg_get proxy_scope)" ] || cfg_set proxy_scope both
[ -n "$(cfg_get dns_mode)" ] || cfg_set dns_mode split
[ -n "$(cfg_get dns_domestic)" ] || cfg_set dns_domestic 'https://dns.alidns.com/dns-query,https://doh.pub/dns-query'
[ -n "$(cfg_get dns_remote)" ] || cfg_set dns_remote 'https://cloudflare-dns.com/dns-query,https://dns.google/dns-query,https://doh.opendns.com/dns-query'
[ -n "$(cfg_get dns_fallback)" ] || cfg_set dns_fallback 'https://223.5.5.5/dns-query,https://dns.alidns.com/dns-query'
[ -n "$(cfg_get dns_engine)" ] || cfg_set dns_engine mosdns
[ -n "$(cfg_get mosdns_port)" ] || cfg_set mosdns_port 9995
[ -n "$(cfg_get mosdns_api_port)" ] || cfg_set mosdns_api_port 9996
[ -n "$(cfg_get mosdns_cache_size)" ] || cfg_set mosdns_cache_size 65536
[ -n "$(cfg_get mosdns_lazy_ttl)" ] || cfg_set mosdns_lazy_ttl 86400
[ -n "$(cfg_get mosdns_auto_update)" ] || cfg_set mosdns_auto_update ON

# DNS/代理模式迁移：
#  - 旧版 chinadns-ng 已移除；默认/旧 xray 引擎统一迁移到 mosdns（包内自带）
#  - TUN 模式已移除，统一改为 TPROXY
case "$(cfg_get redir_mode)" in
    redirect | tproxy) ;;
    *) cfg_set redir_mode tproxy ;;
esac

# 旧配置迁移：DNS 指向本机/局域网 5053 但实际没有服务监听时，自动恢复推荐 DoH
_dns_legacy="$(cfg_get dns_domestic) $(cfg_get dns_remote)"
case "$_dns_legacy" in
*5053*)
    if ! netstat -ln 2>/dev/null | grep -q ':5053 '; then
        cfg_set dns_domestic 'https://dns.alidns.com/dns-query,https://doh.pub/dns-query'
        cfg_set dns_remote 'https://cloudflare-dns.com/dns-query,https://dns.google/dns-query,https://doh.opendns.com/dns-query'
        cfg_set dns_fallback 'https://223.5.5.5/dns-query,https://dns.alidns.com/dns-query'
        cfg_set dns_mode split
        echo "检测到旧 DNS 指向 5053 但没有服务监听，已自动恢复默认加密 DNS"
    fi
    ;;
esac
[ -n "$(cfg_get routing_mode)" ] || cfg_set routing_mode rule
[ -n "$(cfg_get gfw_tags)" ] || cfg_set gfw_tags 'gfw,greatfire'
[ -n "$(cfg_get cn_direct)" ] || cfg_set cn_direct ON
[ -n "$(cfg_get ipv6_redir)" ] || cfg_set ipv6_redir OFF
[ -n "$(cfg_get block_quic)" ] || cfg_set block_quic ON
[ -n "$(cfg_get vm_redir)" ] || cfg_set vm_redir ON
[ -n "$(cfg_get vm_cidrs)" ] || cfg_set vm_cidrs '172.17.0.0/16 172.18.0.0/16 172.19.0.0/16 172.20.0.0/16'
[ -n "$(cfg_get port_filter)" ] || cfg_set port_filter ON
[ -n "$(cfg_get allow_ports)" ] || cfg_set allow_ports '80,443'
[ -n "$(cfg_get log_level)" ] || cfg_set log_level warning
[ -n "$(cfg_get watchdog)" ] || cfg_set watchdog ON
[ -n "$(cfg_get sub_update_interval)" ] || cfg_set sub_update_interval 12
[ -n "$(cfg_get geo_profile)" ] || { [ -f "$GEO_DIR/.lite" ] && cfg_set geo_profile lite || cfg_set geo_profile full; }
[ -n "$(cfg_get webui_enabled)" ] || cfg_set webui_enabled OFF
[ -n "$(cfg_get webui_port)" ] || cfg_set webui_port 8889
[ -n "$(cfg_get urltest_url)" ] || cfg_set urltest_url 'http://www.gstatic.com/generate_204'

# 默认本地 HTTP/SOCKS 代理端口 7890 / 7891（仅本机/LAN 客户端直连代理用；
# 透明代理按 allow_ports 只接管网页端口，与这两个端口无关）
if ! grep -q '^http_port=' "$CFG_FILE" 2>/dev/null; then
    _hp=7890
    port_in_use 7890 && _hp=7892 && echo "端口 7890 已被占用，HTTP 代理端口自动改为 7892"
    cfg_set http_port "$_hp"
fi
if ! grep -q '^socks_port=' "$CFG_FILE" 2>/dev/null; then
    _sp=7891
    port_in_use 7891 && _sp=7893 && echo "端口 7891 已被占用，SOCKS 代理端口自动改为 7893"
    cfg_set socks_port "$_sp"
fi

# 3) 创建运行目录与权限
mkdir -p "$NODE_DIR" "$SUB_DIR" "$RULE_DIR" "$TASK_DIR" "$GEO_DIR" "$BIN_DIR" "$LOG_DIR" "$CRASHDIR/tools"
chmod 700 "$CRASHDIR/configs" 2>/dev/null
chmod 600 "$NODE_DIR"/*.conf "$SUB_DIR"/*.conf 2>/dev/null
chmod 755 "$CRASHDIR/lanbridge.sh" "$CRASHDIR"/scripts/*.sh "$CRASHDIR"/scripts/starts/*.sh "$CRASHDIR"/scripts/libs/*.sh 2>/dev/null
chmod 755 "$CRASHDIR"/scripts/menus/*.sh "$CRASHDIR"/web/cgi-bin/*.sh 2>/dev/null
chmod 755 "$CRASHDIR/tools/upx" 2>/dev/null

# 4) 核心就绪检查（预置核心已在 install.sh 复制；缺失则尝试联网安装）
if ! core_file_ok "$CORE"; then
    echo "核心不可用，尝试联网安装最新 ${release_type:-stable} 版 Xray..."
    if [ -f "$CORE" ]; then
        echo "  诊断：$CORE 存在，$(wc -c <"$CORE" 2>/dev/null | tr -d ' ') 字节"
        _core_err=$("$CORE" version 2>&1 | head -n 2)
        echo "  执行输出：${_core_err:-（无输出）}"
    else
        echo "  诊断：$CORE 不存在（发布包自带的 bin/xray-*.upx 未被复制）"
    fi
    core_ensure || {
        echo "警告：核心安装失败，请稍后在菜单【更新 Xray 核心】中重试" >&2
        echo "  也可手动执行：cp <发布包>/bin/xray-linux-arm64-v8a.upx $CORE && chmod 755 $CORE" >&2
    }
fi
[ -x "$CORE" ] && echo "Xray 核心：$(core_version 2>/dev/null)（$core_zip_type）"

# 5) 开机自启（init.d/开机钩子/命令别名）
service_autostart_install
service_install_initd >/dev/null 2>&1

# 6) 定时任务同步
task_sync >/dev/null 2>&1

# 7) 备份 SSH 密钥（小米软固化，避免重启后无法登录）
if [ "$SYSTYPE" = "mi_snapshot" ]; then
    [ -f /etc/dropbear/dropbear_rsa_host_key ] && cp -f /etc/dropbear/dropbear_rsa_host_key "$CRASHDIR/tools/" 2>/dev/null
    [ -f /etc/dropbear/authorized_keys ] && cp -f /etc/dropbear/authorized_keys "$CRASHDIR/tools/" 2>/dev/null
    echo "已备份 SSH 密钥（软固化）"
fi

# 8) 首次运行：输出自检
echo ""
echo "初始化完成。运行环境："
echo "  安装目录：$CRASHDIR"
echo "  代理模式：$redir_mode（作用范围 $proxy_scope）"
echo "  开机自启：$(service_autostart_installed && echo 已安装 || echo 未安装)"
echo "  命令别名：$(cfg_get alias) / sx"
echo ""
exit 0
