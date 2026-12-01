#!/bin/sh
# LanBridge - Xray 核心管理（安装/升级/校验/UPX 压缩）
# 依赖：common.sh detect.sh

CORE_REPO="XTLS/Xray-core"

# 判断核心文件是否可执行且能输出版本
core_file_ok() {
    _f=$1
    [ -f "$_f" ] && [ -s "$_f" ] || return 1
    # 测试钩子：CI/Windows 无法执行目标架构 ELF 时，可用 LB_TEST_CORE_OK 跳过可执行性检查
    if [ "${LB_TEST_CORE_OK:-0}" = "1" ]; then
        return 0
    fi
    chmod +x "$_f" 2>/dev/null
    _v=$("$_f" version 2>/dev/null | head -n 1) || return 1
    case "$_v" in *Xray*|*xray*) return 0 ;; esac
    return 1
}

# 当前核心版本号（如 26.3.27）
core_version() {
    if [ -n "${LB_TEST_CORE_VERSION:-}" ]; then
        echo "$LB_TEST_CORE_VERSION"
        return 0
    fi
    [ -x "$CORE" ] || return 1
    "$CORE" version 2>/dev/null | head -n 1 | awk '{for(i=1;i<=NF;i++) if($i ~ /^v?[0-9]+\.[0-9]+/){gsub(/^v/,"",$i); print $i; exit}}'
}

# 核心详细信息
core_info() {
    if [ ! -x "$CORE" ]; then
        say "核心：未安装"
        return 1
    fi
    say "核心：$CORE"
    say "版本：$(core_version 2>/dev/null)"
    say "大小：$(fsize "$CORE") 字节（$([ "${core_zip_type:-upx}" = "upx" ] && echo 'UPX 压缩' || echo '原始二进制')）"
    say "架构：$ARCH"
}

# 校验配置：core_test [配置文件]
core_test() {
    _cfg=${1:-$CORE_CONF}
    [ -x "$CORE" ] || { err "核心未安装"; return 1; }
    [ -f "$_cfg" ] || { err "配置文件不存在：$_cfg"; return 1; }
    XRAY_LOCATION_ASSET="$GEO_DIR" "$CORE" -test -c "$_cfg" 2>&1
}

# 安装核心文件（FILE 可为 UPX 压缩后的 ELF，可直接运行）
core_install_local() {
    _src=$1
    [ -f "$_src" ] || { err "核心文件不存在：$_src"; return 1; }
    mkdir -p "$BIN_DIR"
    _dst="$BIN_DIR/.xray.inst.$$"
    cp -f "$_src" "$_dst" || return 1
    chmod 755 "$_dst"
    if ! core_file_ok "$_dst"; then
        rm -f "$_dst"
        err "核心文件无法运行（架构不匹配或文件损坏）：$_src"
        return 1
    fi
    # 判断是否为 UPX 压缩（魔数检测：UPX! 字符串）
    if grep -qa 'UPX!' "$_dst" 2>/dev/null; then
        core_zip_type=upx
    else
        core_zip_type=raw
    fi
    mv -f "$_dst" "$CORE"
    chmod 755 "$CORE"
    _v=$(core_version)
    cfg_set core_version "$_v"
    cfg_set core_zip_type "$core_zip_type"
    logger "核心安装成功：$CORE（版本 $_v，$core_zip_type）"
    return 0
}

# 在本地预置目录中寻找匹配架构的核心
core_find_local() {
    for _c in "$CRASHDIR/bin/xray-linux-$ARCH"*.upx "$CRASHDIR/bin/$CORE_ASSET" "$CRASHDIR/bin/xray" "$CRASHDIR/bin/xray-linux-$ARCH"*; do
        [ -f "$_c" ] || continue
        case "$_c" in *".tmp."*|*".inst."*) continue ;; esac
        echo "$_c"
        return 0
    done
    return 1
}

# 查找 UPX 可执行文件（用于设备端压缩）
core_find_upx() {
    if [ -x "$CRASHDIR/tools/upx" ]; then
        echo "$CRASHDIR/tools/upx"
        return 0
    fi
    if have upx; then
        command -v upx
        return 0
    fi
    return 1
}

# 用 UPX 压缩核心：core_pack_upx 源文件 输出文件
core_pack_upx() {
    _src=$1
    _out=$2
    _upx=$(core_find_upx) || { logger "未找到 upx，跳过压缩"; return 1; }
    logger "正在用 UPX 压缩核心（可能需要 1-2 分钟）..."
    cp -f "$_src" "$_out" || return 1
    if "$_upx" -q -9 "$_out" >/dev/null 2>&1; then
        # 校验压缩包完整性
        if "$_upx" -t -q "$_out" >/dev/null 2>&1; then
            if core_file_ok "$_out"; then
                logger "UPX 压缩完成：$(fsize "$_src") -> $(fsize "$_out") 字节"
                return 0
            fi
            logger "UPX 压缩后核心无法运行，回退原始文件"
        else
            logger "UPX 压缩校验失败，回退原始文件"
        fi
    else
        logger "UPX 压缩失败（可能内存/空间不足），回退原始文件"
    fi
    cp -f "$_src" "$_out"
    return 1
}

# 下载指定版本核心：core_download [版本tag] [channel]
core_download() {
    _tag=$1
    _channel=${2:-$release_type}
    _asset=$(xray_release_asset)
    [ -n "$_asset" ] || { err "当前架构不支持自动下载：$ARCH"; return 1; }
    if [ -z "$_tag" ]; then
        say "正在查询 Xray 最新版本（$_channel）..."
        _tag=$(gh_latest_tag "$CORE_REPO" "$_channel")
        [ -z "$_tag" ] && { err "无法获取 Xray 版本信息（网络问题？）"; return 1; }
    fi
    say "准备下载 Xray $_tag（$_asset）..."
    _dl="$BIN_DIR/.xray-dl.$$"
    _pkg="$BIN_DIR/.xray-pkg.$$"
    rm -rf "$_pkg"
    mkdir -p "$_pkg"

    _urls="https://github.com/$CORE_REPO/releases/download/$_tag/$_asset"
    if [ -n "${XRAY_MIRROR:-}" ]; then
        _urls="$XRAY_MIRROR/https://github.com/$CORE_REPO/releases/download/$_tag/$_asset $_urls"
    fi
    _ok=1
    for _u in $_urls; do
        if webget "$_u" "$_dl" 300 quiet; then
            _ok=0
            break
        fi
        logger "下载失败，尝试下一个源：$_u"
    done
    if [ "$_ok" != "0" ]; then
        rm -rf "$_dl" "$_pkg"
        err "核心下载失败，请检查网络/代理，或使用本地上传安装"
        return 1
    fi
    case "$_asset" in
        *.zip)
            unzip_file "$_dl" "$_pkg" || { rm -rf "$_dl" "$_pkg"; return 1; }
            _bin=$(find "$_pkg" -type f -name 'xray' 2>/dev/null | head -n 1)
            [ -z "$_bin" ] && _bin=$(find "$_pkg" -type f -size +5M 2>/dev/null | head -n 1)
            ;;
        *)
            _bin=$_dl
            ;;
    esac
    if [ -z "$_bin" ] || [ ! -f "$_bin" ]; then
        rm -rf "$_dl" "$_pkg"
        err "核心压缩包内未找到 xray 可执行文件"
        return 1
    fi
    chmod +x "$_bin"
    if ! core_file_ok "$_bin"; then
        rm -rf "$_dl" "$_pkg"
        err "下载的核心无法运行（架构不匹配）"
        return 1
    fi
    # USB安装不做UPX压缩，保留官方包内二进制。
    _final="$BIN_DIR/.xray-final.$$"
    cp -f "$_bin" "$_final" || return 1
    core_zip_type=raw
    mv -f "$_final" "$CORE"
    chmod 755 "$CORE"
    rm -rf "$_dl" "$_pkg"
    _v=$(core_version)
    cfg_set core_version "$_v"
    cfg_set core_zip_type "$core_zip_type"
    logger "核心更新完成：Xray $_tag（$core_zip_type，$(fsize "$CORE") 字节）"
    green "核心已更新：$_v（$core_zip_type）"
    return 0
}

# 确保核心可用（必要时从本地预置/网络安装）
core_ensure() {
    if core_file_ok "$CORE"; then
        return 0
    fi
    logger "核心不可用，尝试从本地预置包安装"
    _local=$(core_find_local)
    if [ -n "$_local" ]; then
        say "使用本地核心：$_local"
        if core_install_local "$_local"; then
            return 0
        fi
    fi
    say "未找到可用本地核心，尝试从网络安装..."
    core_download || return 1
    return 0
}

# 更新核心：[版本tag|stable|prerelease] [channel]；支持 stable/prerelease 作为第一个参数
core_update() {
    _ver=${1:-}
    _channel=${2:-$release_type}
    case "$_ver" in
        stable|prerelease) _channel=$_ver; _ver='' ;;
        --force|-f) _ver='' ;;
    esac
    [ -z "$_channel" ] && _channel=stable
    core_download "$_ver" "$_channel" || return 1
    return 0
}

# 查询远端最新版本 tag：core_latest_tag [stable|prerelease]
core_latest_tag() {
    _channel=${1:-stable}
    gh_latest_tag "$CORE_REPO" "$_channel"
}

# 核心自检
core_selfcheck() {
    _ok=0
    if core_file_ok "$CORE"; then
        green "核心可执行：$(core_version)"
    else
        err "核心不可执行"
        _ok=1
    fi
    if [ -f "$CORE_CONF" ]; then
        if core_test "$CORE_CONF" >/dev/null 2>&1; then
            green "配置校验通过：$CORE_CONF"
        else
            err "配置校验失败"
            core_test "$CORE_CONF" 2>&1 | tail -n 3 | sed 's/^/  /'
            _ok=1
        fi
    fi
    return $_ok
}

# 清理下载残留
core_clean() {
    rm -rf "$BIN_DIR"/.xray-* "$BIN_DIR"/.pkg.* 2>/dev/null
}
