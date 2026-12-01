#!/bin/sh
# LanBridge - 脚本自身更新
# 需要 update_url 指向发布根目录（该目录下应有 lanbridge.tar.gz 与 VERSION）

# 下载并解压发布包到临时目录，输出解压后的目录
_update_fetch() {
    _url=$1
    _tmp=$2
    rm -rf "$_tmp"
    mkdir -p "$_tmp" || return 1
    _pkg="$_tmp/lanbridge.tar.gz"
    if ! webget "$_url/lanbridge.tar.gz" "$_pkg" 300 quiet; then
        err "下载更新包失败：$_url/lanbridge.tar.gz"
        rm -rf "$_tmp"
        return 1
    fi
    if ! tar -tzf "$_pkg" >/dev/null 2>&1; then
        err "更新包不是有效的 tar.gz"
        rm -rf "$_tmp"
        return 1
    fi
    tar -xzf "$_pkg" -C "$_tmp" || return 1
    _dir=$(find "$_tmp" -maxdepth 2 -name VERSION -type f 2>/dev/null | head -n 1)
    [ -n "$_dir" ] || { err "更新包结构不正确（缺少 VERSION）"; return 1; }
    echo "${_dir%/VERSION}"
}

# 更新脚本与文档（保留配置/节点/核心/规则库）
script_update() {
    _url=$(cfg_get update_url)
    if [ -z "$_url" ]; then
        err "未配置更新源（update_url）"
        say "如需脚本在线更新，请把发布包放到可访问的 HTTP 服务器后，设置："
        say "  update_url = https://你的地址/发布目录"
        say "也可以在菜单【系统设置】中修改，或手动上传新版本覆盖安装（保留配置）。"
        return 1
    fi
    title "更新 LanBridge 脚本"
    say "更新源：$_url"
    _tmp="/tmp/sx-update.$$"
    _new=$(_update_fetch "$_url" "$_tmp")
    [ -z "$_new" ] && { rm -rf "$_tmp"; return 1; }
    _old_ver=$(cat "$CRASHDIR/VERSION" 2>/dev/null)
    _new_ver=$(cat "$_new/VERSION" 2>/dev/null)
    say "当前版本：$_old_ver  →  最新版本：$_new_ver"
    [ "$_old_ver" = "$_new_ver" ] && { green "已是最新版本"; rm -rf "$_tmp"; return 0; }
    confirm "确认更新？更新过程不会影响配置文件和核心" "y" || { rm -rf "$_tmp"; return 0; }

    # 备份关键脚本
    _bak="/tmp/sx-backup-$(date +%Y%m%d%H%M).tar.gz"
    tar -czf "$_bak" -C "$CRASHDIR" lanbridge.sh scripts 2>/dev/null

    # 覆盖脚本/文档/Web（不覆盖 configs/bin/geo/logs/tools）
    for _d in scripts web docs; do
        [ -d "$_new/$_d" ] && { rm -rf "$CRASHDIR/$_d"; cp -a "$_new/$_d" "$CRASHDIR/"; }
    done
    for _f in lanbridge.sh uninstall.sh install.sh VERSION README.md LICENSE; do
        [ -f "$_new/$_f" ] && cp -f "$_new/$_f" "$CRASHDIR/"
    done
    chmod +x "$CRASHDIR/lanbridge.sh" "$CRASHDIR"/scripts/*.sh 2>/dev/null
    chmod +x "$CRASHDIR"/scripts/libs/*.sh "$CRASHDIR"/scripts/menus/*.sh "$CRASHDIR"/scripts/starts/*.sh 2>/dev/null
    chmod +x "$CRASHDIR"/web/cgi-bin/*.sh 2>/dev/null
    cfg_set version "$_new_ver"
    cfg_set update_last "$(date '+%Y-%m-%d %H:%M')"

    # 同步定时任务/开机脚本路径（防止脚本重排后失效）
    task_sync >/dev/null 2>&1
    green "脚本更新完成：$_new_ver（备份：$_bak）"
    say "建议执行：lanbridge restart"
    rm -rf "$_tmp"
    return 0
}

# 检查是否有新版本（不下载）
script_check_update() {
    _url=$(cfg_get update_url)
    [ -z "$_url" ] && return 1
    _remote=$(webget_text "$_url/VERSION" 2>/dev/null)
    _local=$(cat "$CRASHDIR/VERSION" 2>/dev/null)
    if [ -n "$_remote" ] && [ "$_remote" != "$_local" ]; then
        say "发现新版本：$_remote（当前 $_local）"
    else
        say "当前已是最新版本（$_local）"
    fi
}
