#!/bin/sh
# LanBridge - JSON 构造辅助（POSIX sh / BusyBox ash）
# 仅用于生成配置文件；复杂字段仍由 config.sh 直接 printf。

# JSON 字符串（带引号）
jstr() {
    printf '"%s"' "$(json_escape "${1:-}")"
}

# JSON 数字（非法回退 0）
jnum() {
    case "${1:-}" in
        ''|*[!0-9-]*) printf '0' ;;
        *) printf '%s' "$1" ;;
    esac
}

# JSON 布尔（ON/true/1 => true）
jbool() {
    if is_on "${1:-}"; then printf 'true'; else printf 'false'; fi
}

# 逗号分隔字符串 -> JSON 数组；jarr "a,b,c"
jarr() {
    _s=${1:-}
    printf '['
    echo "$_s" | awk -F',' '{
        for (i = 1; i <= NF; i++) {
            gsub(/^[ \t]+|[ \t]+$/, "", $i)
            if ($i == "") continue
            gsub(/\\/, "\\\\", $i); gsub(/"/, "\\\"", $i)
            printf "%s\"%s\"", (n++ ? "," : ""), $i
        }
    }'
    printf ']'
}

# 多行文本按行输出为 JSON 字符串数组（忽略空行/注释行）
jarr_from_file() {
    _f=${1:-}
    printf '['
    [ -f "$_f" ] && awk '
        /^[ \t]*#/ {next}
        /^[ \t]*$/ {next}
        {
            s=$0
            gsub(/^[ \t]+|[ \t]+$/, "", s)
            if (s == "") next
            gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s)
            printf "%s\"%s\"", (n++ ? "," : ""), s
        }' "$_f"
    printf ']'
}

# 关联数组风格的 hosts：输入 "domain ip" 行文件，输出 {"domain":"ip",...}
jhosts_from_file() {
    _f=${1:-}
    printf '{'
    [ -f "$_f" ] && awk '
        /^[ \t]*#/ {next}
        /^[ \t]*$/ {next}
        {
            d=$1; ip=$2
            if (d == "" || ip == "") next
            gsub(/\\/, "\\\\", d); gsub(/"/, "\\\"", d)
            gsub(/\\/, "\\\\", ip); gsub(/"/, "\\\"", ip)
            printf "%s\"%s\":\"%s\"", (n++ ? "," : ""), d, ip
        }' "$_f"
    printf '}'
}

# 将多行 JSON 对象（每行一个完整对象）用逗号连接并缩进输出
# join_json_lines 文件 缩进
join_json_lines() {
    _f=$1
    _ind=${2:-    }
    [ -f "$_f" ] || return 0
    awk -v ind="$_ind" 'NR==1{printf "%s%s", ind, $0; next} {printf ",\n%s%s", ind, $0} END{if (NR) printf "\n"}' "$_f"
}
