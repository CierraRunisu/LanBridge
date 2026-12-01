#!/bin/sh
# LanBridge - geo 规则库管理（geosite.dat / geoip.dat）
# Xray 通过环境变量 XRAY_LOCATION_ASSET=$GEO_DIR 读取
#
# 两种模式：
#   lite  ：发布包内置的精简规则库（geosite 2.5MB + geoip 73KB），无需联网，适合小空间
#   full  ：Loyalsoldier 完整规则库（约 20MB），规则更全，下载需要空间/网络
# 安装包会把 lite 文件同时备份到 $CRASHDIR/geo_lite/，可随时恢复。

GEO_SITE_URL_DEFAULT="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat"
GEO_IP_URL_DEFAULT="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat"
GEO_MIN_SIZE=1048576
GEO_FULL_IP_MIN=65536
GEO_LITE_SITE_MIN=1048576
GEO_LITE_IP_MIN=20480
GEO_LITE_BACKUP="$CRASHDIR/geo_lite"

# 当前是否精简模式（以 geo/.lite 标记为准）
geo_is_lite() {
    [ -f "$GEO_DIR/.lite" ]
}

# 精简规则库备份是否可用
geo_lite_available() {
    [ -s "$GEO_LITE_BACKUP/geosite.dat" ] && [ -s "$GEO_LITE_BACKUP/geoip.dat" ]
}

# ruleset 是否就绪
geo_ready() {
    [ -s "$GEO_DIR/geosite.dat" ] && [ -s "$GEO_DIR/geoip.dat" ] || return 1
    _gsz=$(fsize "$GEO_DIR/geosite.dat")
    _giz=$(fsize "$GEO_DIR/geoip.dat")
    if geo_is_lite; then
        [ "$_gsz" -ge "$GEO_LITE_SITE_MIN" ] || return 1
        [ "$_giz" -ge "$GEO_LITE_IP_MIN" ] || return 1
    else
        [ "$_gsz" -ge "$GEO_MIN_SIZE" ] || return 1
        # 完整包 / geoip-only-cn-private 约 233KB；完整官方 geoip 约 16MB，两者都应接受
        [ "$_giz" -ge "$GEO_FULL_IP_MIN" ] || return 1
    fi
    return 0
}

# 恢复安装包内置的精简规则库（无需联网）
geo_restore_lite() {
    if ! geo_lite_available; then
        err "未找到内置精简规则库备份（$GEO_LITE_BACKUP）"
        return 1
    fi
    mkdir -p "$GEO_DIR"
    cp -f "$GEO_LITE_BACKUP/geosite.dat" "$GEO_DIR/geosite.dat" || return 1
    cp -f "$GEO_LITE_BACKUP/geoip.dat" "$GEO_DIR/geoip.dat" || return 1
    : >"$GEO_DIR/.lite"
    cfg_set geo_profile lite
    cfg_set geo_version "$(date +%Y%m%d)"
    cfg_set geo_last_update "$(date '+%Y-%m-%d %H:%M:%S')"
    say "已恢复内置精简规则库（geosite $(fsize "$GEO_DIR/geosite.dat") 字节 / geoip $(fsize "$GEO_DIR/geoip.dat") 字节）"
    return 0
}

# 下载单个规则文件：geo_download_file 类型(site|ip) 输出文件
geo_download_file() {
    _kind=$1
    _gd_out=$2
    _gd_tmp="${_gd_out}.tmp"
    mkdir -p "$(dirname "$_gd_out")" 2>/dev/null
    if [ "$_kind" = "site" ]; then
        _urls="${geo_site_url:-$GEO_SITE_URL_DEFAULT} https://testingcf.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/geosite.dat https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/geosite.dat"
    else
        _urls="${geo_ip_url:-$GEO_IP_URL_DEFAULT} https://testingcf.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/geoip.dat https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/geoip.dat"
    fi
    rm -f "$_gd_tmp" "$_gd_tmp.tmp" 2>/dev/null
    for _u in $_urls; do
        logger "下载规则库（$_kind）：$_u"
        if webget "$_u" "$_gd_tmp" 240 quiet; then
            if [ "$(fsize "$_gd_tmp")" -ge "$GEO_MIN_SIZE" ]; then
                mv -f "$_gd_tmp" "$_gd_out"
                return 0
            fi
            warn "下载文件过小，可能无效，尝试下一个源"
        fi
        rm -f "$_gd_tmp"
    done
    return 1
}

# 确保规则库存在（缺失则下载）
geo_ensure() {
    mkdir -p "$GEO_DIR"
    if geo_ready; then
        return 0
    fi
    if [ "$(cfg_get geo_profile)" = "lite" ] && geo_lite_available; then
        say "规则库缺失，正在恢复内置精简规则库（无需联网）..."
        geo_restore_lite && return 0
    fi
    say "规则库缺失或损坏，正在下载完整规则库（geosite/geoip 约 20MB）..."
    if geo_download_file site "$GEO_DIR/geosite.dat"; then
        green "geosite.dat 下载完成（$(fsize "$GEO_DIR/geosite.dat") 字节）"
    else
        err "geosite.dat 下载失败（路由中的 geosite 规则将不可用）"
        return 1
    fi
    if geo_download_file ip "$GEO_DIR/geoip.dat"; then
        green "geoip.dat 下载完成（$(fsize "$GEO_DIR/geoip.dat") 字节）"
    else
        err "geoip.dat 下载失败（路由中的 geoip 规则将不可用）"
        return 1
    fi
    rm -f "$GEO_DIR/.lite"
    cfg_set geo_profile full
    cfg_set geo_version "$(date +%Y%m%d)"
    return 0
}

# 更新规则库：geo_update [lite|full]（默认按当前模式）
geo_update() {
    _mode=${1:-$(cfg_get geo_profile)}
    mkdir -p "$GEO_DIR" 2>/dev/null
    # 清理历史失败留下的临时文件（含旧版变量名冲突产生的 .tmp.tmp）
    rm -f "$GEO_DIR"/*.tmp "$GEO_DIR"/*.tmp.tmp 2>/dev/null
    case "$_mode" in
        lite)
            say "正在恢复内置精简规则库（无需联网）..."
            geo_restore_lite && return 0
            ;; 
        full|'')
            ;;
        *)
            err "用法：update geo [lite|full]"
            return 1
            ;;
    esac
    say "开始更新完整规则库（geosite 约 11MB + geoip，需要空间与网络）..."
    if geo_download_file site "$GEO_DIR/geosite.dat"; then
        green "geosite.dat 更新完成（$(fsize "$GEO_DIR/geosite.dat") 字节）"
    else
        err "geosite.dat 更新失败"
        return 1
    fi
    if geo_download_file ip "$GEO_DIR/geoip.dat"; then
        green "geoip.dat 更新完成（$(fsize "$GEO_DIR/geoip.dat") 字节）"
    else
        err "geoip.dat 更新失败"
        return 1
    fi
    rm -f "$GEO_DIR/.lite"
    cfg_set geo_profile full
    cfg_set geo_version "$(date +%Y%m%d)"
    cfg_set geo_last_update "$(date '+%Y-%m-%d %H:%M:%S')"
    return 0
}

geo_status() {
    if geo_ready; then
        if geo_is_lite; then
            say "规则库模式：精简（随发布包，无需联网）"
        else
            say "规则库模式：完整（Loyalsoldier）"
        fi
        say "geosite.dat：$(fsize "$GEO_DIR/geosite.dat") 字节"
        say "geoip.dat  ：$(fsize "$GEO_DIR/geoip.dat") 字节"
        say "更新时间   ：$(cfg_get geo_last_update)"
    else
        say "规则库：未安装或损坏（可在「更新」菜单选择精简/完整）"
    fi
}
