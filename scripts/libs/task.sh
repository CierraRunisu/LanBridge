#!/bin/sh
# LanBridge - 定时任务管理（crontab 集成）
# 依赖：common.sh sub.sh geo.sh core.sh
# 任务文件：configs/task/cron，每行：cron表达式|执行内容|说明
# 执行内容以 @builtin: 开头表示内置任务：sub_update / geo_update / core_check / log_clean

TASK_CRON="$TASK_DIR/cron"
CRON_MARK_BEGIN="# >>> lanbridge >>>"
CRON_MARK_END="# <<< lanbridge <<<"

# 初始化任务文件
task_init() {
    mkdir -p "$TASK_DIR"
    [ -f "$TASK_CRON" ] || : >"$TASK_CRON"
}

# 添加任务：task_add "0 */12 * * *" "@builtin:sub_update" "订阅更新"
task_add() {
    task_init
    _sched=$(printf '%s' "$1" | sed 's/|/ /g')
    _cmd=$2
    _desc=$3
    printf '%s|%s|%s\n' "$_sched" "$_cmd" "$_desc" >>"$TASK_CRON"
}

# 任务列表（带序号）
task_list() {
    task_init
    awk -F'|' '{printf "%d|%s|%s|%s\n", NR, $1, $2, $3}' "$TASK_CRON"
}

# 删除任务（按列表序号）
task_del() {
    _num=$1
    task_init
    _tmp="$TASK_CRON.tmp.$$"
    awk -v n="$_num" 'NR!=n' "$TASK_CRON" >"$_tmp" && mv -f "$_tmp" "$TASK_CRON"
}

# 清空系统里 LanBridge 的 crontab 块
task_cron_strip() {
    _have_cron=0
    have crontab && _have_cron=1
    if [ "$_have_cron" = "1" ]; then
        crontab -l 2>/dev/null | awk -v b="$CRON_MARK_BEGIN" -v e="$CRON_MARK_END" '
            $0==b{skip=1;next}
            $0==e{skip=0;next}
            skip{next}
            # ShellCrash may remove comment-only block markers while clearing
            # legacy tasks. Keep ownership recoverable without inline comments.
            index($0, " LB_TASK=1 "){next}
            {print}'
    elif [ -w /etc/crontabs/root ]; then
        awk -v b="$CRON_MARK_BEGIN" -v e="$CRON_MARK_END" '
            $0==b{skip=1;next}
            $0==e{skip=0;next}
            skip{next}
            index($0, " LB_TASK=1 "){next}
            {print}' /etc/crontabs/root 2>/dev/null
    fi
}

# 应用 crontab（写入 LanBridge 块）
task_cron_apply() {
    _block=$1
    _base=$(task_cron_strip)
    {
        [ -n "$_base" ] && printf '%s\n' "$_base"
        printf '%s\n' "$CRON_MARK_BEGIN"
        printf '%s\n' "$_block"
        printf '%s\n' "$CRON_MARK_END"
    } >"$TMPDIR/.crontab.$$"
    if have crontab; then
        crontab "$TMPDIR/.crontab.$$" 2>/dev/null || {
            err "写入 crontab 失败"
            rm -f "$TMPDIR/.crontab.$$"
            return 1
        }
    elif [ -w /etc/crontabs/root ]; then
        cp -f "$TMPDIR/.crontab.$$" /etc/crontabs/root
        chmod 600 /etc/crontabs/root
    else
        warn "当前系统不支持 crontab，定时任务未安装"
        rm -f "$TMPDIR/.crontab.$$"
        return 1
    fi
    rm -f "$TMPDIR/.crontab.$$"
    return 0
}

# 生成一行 crontab
task_cron_line() {
    _sched=$1
    _cmd=$2
    _desc=$3
    _entry=""
    case "$_cmd" in
        @builtin:local_convert) _entry="sh $CRASHDIR/scripts/libs/refresh-converted.sh" ;;
        @builtin:sub_update) _entry="sh $CRASHDIR/lanbridge.sh sub update --all" ;;
        @builtin:core_check) _entry="sh $CRASHDIR/lanbridge.sh core check" ;;
        @builtin:log_clean) _entry="rm -f $LOG_FILE.1 $CORE_LOG; : > $CORE_LOG" ;;
        @builtin:watchdog) _entry="sh $CRASHDIR/scripts/start.sh watchdog" ;;
        @builtin:autoswitch) _entry="sh $CRASHDIR/lanbridge.sh node autoswitch" ;;
        @builtin:mosdns_update) _entry="sh $CRASHDIR/lanbridge.sh mosdns update" ;;
        *) _entry=$_cmd ;;
    esac
    [ -n "$_entry" ] || return 0
    # Do not append "# description": ShellCrash treats unfamiliar commented
    # cron entries as legacy tasks and its legacy-task cleanup deletes lines
    # containing '#'. The environment marker keeps ownership identifiable if
    # another manager removes our comment-only block delimiters.
    printf '%s LB_TASK=1 sh -c %s >/dev/null 2>&1\n' "$_sched" "$(printf "'%s'" "$_entry")"
}

# 根据配置生成默认任务（若任务文件中没有）
task_ensure_defaults() {
    task_init
    # 配置控制的任务每次重建，确保关闭开关和修改周期真正更新已存在的条目。
    # 其余自定义任务、核心检查和日志清理保持原样。
    awk -F'|' '$2 != "@builtin:local_convert" && $2 != "@builtin:sub_update" && $2 != "@builtin:geo_update" && $2 != "@builtin:watchdog" && $2 != "@builtin:autoswitch" && $2 != "@builtin:mosdns_update"' "$TASK_CRON" >"$TASK_CRON.tmp.$$" && mv -f "$TASK_CRON.tmp.$$" "$TASK_CRON" || return 1
    if [ ! -f "$CRASHDIR/configs/web-tasks.json" ] && [ -s "$CRASHDIR/configs/mihomo/source-links.txt" ];then
        task_add "10 */${sub_update_interval:-12} * * *" "@builtin:local_convert" "Mihomo本地订阅转换自动更新"
    fi
    _has_sub=0
    [ "$(sub_count)" -gt 0 ] && _has_sub=1
    if [ ! -f "$CRASHDIR/configs/web-tasks.json" ] && [ "$_has_sub" = "1" ] && ! grep -q '@builtin:sub_update' "$TASK_CRON" 2>/dev/null; then
        task_add "0 */${sub_update_interval:-12} * * *" "@builtin:sub_update" "订阅自动更新"
    fi
    if ! grep -q '@builtin:log_clean' "$TASK_CRON" 2>/dev/null; then
        task_add "0 3 * * *" "@builtin:log_clean" "日志清理"
    fi
    if is_on "$watchdog" && ! grep -q '@builtin:watchdog' "$TASK_CRON" 2>/dev/null; then
        task_add "*/5 * * * *" "@builtin:watchdog" "服务看门狗"
    fi
    if [ "$(cfg_get proxy_engine)" != mihomo ] && is_on "$auto_switch" && ! grep -q '@builtin:autoswitch' "$TASK_CRON" 2>/dev/null; then
        _as_int=${auto_switch_interval:-10}
        case "$_as_int" in ''|*[!0-9]*) _as_int=10 ;; esac
        task_add "*/$_as_int * * * *" "@builtin:autoswitch" "节点故障自动切换"
    fi
    if [ "$(cfg_get proxy_engine)" != mihomo ] && [ "${dns_engine:-mosdns}" = "mosdns" ] && is_on "${mosdns_auto_update:-ON}" && ! grep -q '@builtin:mosdns_update' "$TASK_CRON" 2>/dev/null; then
        task_add "30 4 * * *" "@builtin:mosdns_update" "mosdns 规则自动更新"
    fi
}

# 同步任务到 crontab
task_sync() {
    task_init
    task_ensure_defaults || return 1
    _block=""
    while IFS='|' read -r _sched _cmd _desc; do
        [ -z "$_sched" ] && continue
        _line=$(task_cron_line "$_sched" "$_cmd" "$_desc")
        [ -n "$_line" ] && _block="$_block
$_line"
    done <"$TASK_CRON"
    if [ -f "$CRASHDIR/configs/web-tasks.json" ];then _block="$_block
* * * * * LB_TASK=1 sh $CRASHDIR/scripts/libs/web-task.sh tick >/dev/null 2>&1";fi
    # Independent of the process watchdog switch: never starts a stopped core.
    _block="$_block
* * * * * LB_TASK=1 sh $CRASHDIR/scripts/start.sh recover-network >/dev/null 2>&1"
    _block=$(printf '%s' "$_block" | sed '/^$/d')
    if [ -z "$_block" ]; then
        task_cron_strip >"$TMPDIR/.crontab.$$" 2>/dev/null
        if have crontab; then crontab "$TMPDIR/.crontab.$$" 2>/dev/null; fi
        rm -f "$TMPDIR/.crontab.$$"
        return 0
    fi
    task_cron_apply "$_block"
}

# 移除 crontab 中 LanBridge 的任务
task_remove_all() {
    _base=$(task_cron_strip)
    {
        [ -n "$_base" ] && printf '%s\n' "$_base"
    } >"$TMPDIR/.crontab.$$"
    if have crontab; then
        crontab "$TMPDIR/.crontab.$$" 2>/dev/null
    elif [ -w /etc/crontabs/root ]; then
        cp -f "$TMPDIR/.crontab.$$" /etc/crontabs/root
    fi
    rm -f "$TMPDIR/.crontab.$$"
}

# 执行内置任务
task_run_builtin() {
    _name=$1
    case "$_name" in
        sub_update) sh "$CRASHDIR/lanbridge.sh" sub update --all ;;
        geo_update) geo_update ;;
        core_check)
            _new=$(gh_latest_tag "$CORE_REPO" stable)
            _cur=$(core_version)
            if [ -n "$_new" ] && [ "$_new" != "v$_cur" ] && [ "$_new" != "$_cur" ]; then
                logger "发现新版本核心：$_new（当前 $_cur），可手动更新"
            fi
            ;;
        log_clean)
            : >"$CORE_LOG"
            rm -f "$LOG_FILE.1"
            ;;
        watchdog)
            sh "$CRASHDIR/scripts/start.sh" watchdog
            ;;
        autoswitch)
            sh "$CRASHDIR/lanbridge.sh" node autoswitch
            ;;
        *) err "未知内置任务：$_name"; return 1 ;;
    esac
}

# 任务状态展示
task_show() {
    title "定时任务"
    if ! have crontab && [ ! -w /etc/crontabs/root ]; then
        warn "当前系统不支持 crontab，定时任务不可用"
    fi
    _n=0
    task_list >"$TMPDIR/.tasklist.$$" 2>/dev/null
    while IFS='|' read -r _num _sched _cmd _desc; do
        [ -z "$_sched" ] && continue
        _n=$((_n + 1))
        say " $_num) $_desc"
        say "    $_sched  $_cmd"
    done <"$TMPDIR/.tasklist.$$"
    rm -f "$TMPDIR/.tasklist.$$"
    [ "$_n" = "0" ] && say " （无自定义任务）"
    say ""
    if have crontab; then
        say "系统 crontab 中的 LanBridge 任务："
        crontab -l 2>/dev/null | awk -v b="$CRON_MARK_BEGIN" -v e="$CRON_MARK_END" '$0==b{s=1;next} $0==e{s=0;next} s{print "  "$0}'
    fi
}
