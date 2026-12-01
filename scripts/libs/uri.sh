#!/bin/sh
# LanBridge - URI / URL / Base64 工具库
# ---------------------------------------------------------------------------
# 纯 POSIX sh（BusyBox ash 兼容），仅依赖 awk/sed/tr/printf 与
# base64 或 openssl 之一；不依赖 bash/jq/python/perl。
#
# 对外函数：
#   url_decode STR       百分号解码（UTF-8 安全，'+' 解码为空格）
#   url_encode STR       RFC3986 百分号编码（UTF-8 按字节编码）
#   b64_encode STR       标准 Base64 编码（无换行）
#   b64_decode STR       Base64 解码，兼容：
#                          - 标准/URL-safe 字母表（-_ 与 +/）
#                          - 缺失 '=' padding
#                          - 含空白/换行
#                          - busybox `base64 -d` / GNU `base64 -d` / `openssl base64 -d -A`
#   kv_get QUERY KEY     解析 a=b&c=d，输出 URL 解码后的值；不存在返回 1
#   parse_hostport STR   解析 host:port / [ipv6]:port，输出 "host port"
#
# 错误处理：返回非 0 并尽量通过 _uri_log 输出中文提示，不 exit。
# 注意：本文件只定义函数，不做任何全局状态修改。
# ---------------------------------------------------------------------------

# 内部：中文提示（优先 logger；未加载 common.sh 时输出到 stderr）
_uri_log() {
  if command -v logger >/dev/null 2>&1; then
    logger "[uri] $1" 2>/dev/null || printf '%s\n' "[uri] $1" >&2
  else
    printf '%s\n' "[uri] $1" >&2
  fi
}

# url_decode STR
# 说明：按字节处理 %XX；'+' -> ' '（application/x-www-form-urlencoded 语义）。
#       LC_ALL=C 保证 gawk/busybox awk 下 sprintf("%c", n) 输出单字节。
url_decode() {
  printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { hex = "0123456789abcdef"; out = "" }
    {
      if (NR > 1) out = out "\n"
      line = $0
      n = length(line)
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        if (c == "%" && i + 2 <= n) {
          h1 = tolower(substr(line, i + 1, 1))
          h2 = tolower(substr(line, i + 2, 1))
          p1 = index(hex, h1) - 1
          p2 = index(hex, h2) - 1
          if (p1 >= 0 && p2 >= 0 && h1 != "" && h2 != "") {
            out = out sprintf("%c", p1 * 16 + p2)
            i += 2
            continue
          }
        }
        if (c == "+") c = " "
        out = out c
      }
    }
    END { printf "%s", out }'
}

# url_encode STR
# 说明：只保留 RFC3986 unreserved 字符 [A-Za-z0-9-._~]，其余按字节 %XX 编码。
#       awk 内建 ord 表（sprintf %c 生成）避免依赖 od；LC_ALL=C 保证字节语义。
url_encode() {
  printf '%s' "$1" | LC_ALL=C awk '
    BEGIN {
      for (i = 1; i <= 255; i++) ord[sprintf("%c", i)] = i
      out = ""
    }
    {
      if (NR > 1) out = out "%0A"
      line = $0
      n = length(line)
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        b = (c in ord) ? ord[c] : -1
        if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || \
            (b >= 97 && b <= 122) || b == 45 || b == 46 || b == 95 || b == 126)
          out = out c
        else if (b >= 0)
          out = out sprintf("%%%02X", b)
        else
          out = out c
      }
    }
    END { printf "%s", out }'
}

# b64_encode STR
# 说明：优先 coreutils/busybox base64，其次 openssl；输出单行无换行。
b64_encode() {
  _b64_in=$1
  if command -v base64 >/dev/null 2>&1; then
    if _b64_out=$(printf '%s' "$_b64_in" | base64 2>/dev/null | tr -d '\r\n'); then
      if [ -n "$_b64_out" ] || [ -z "$_b64_in" ]; then
        printf '%s' "$_b64_out"
        return 0
      fi
    fi
  fi
  if command -v openssl >/dev/null 2>&1; then
    if _b64_out=$(printf '%s' "$_b64_in" | openssl base64 -A 2>/dev/null); then
      if [ -n "$_b64_out" ] || [ -z "$_b64_in" ]; then
        printf '%s' "$_b64_out"
        return 0
      fi
    fi
  fi
  _uri_log "错误：缺少 base64 编码工具（base64/openssl）"
  return 1
}

# b64_decode STR
# 说明：预处理空白/URL-safe/缺失 padding 后依次尝试 base64 -d、openssl base64 -d -A。
b64_decode() {
  # 去空白与换行（vmess:// 的 base64 里常带换行/空格）
  _b64_in=$(printf '%s' "$1" | tr -d ' \t\r\n')
  if [ -z "$_b64_in" ]; then
    printf '%s' ""
    return 0
  fi
  # URL-safe 字母表 -> 标准字母表
  _b64_in=$(printf '%s' "$_b64_in" | tr '_-' '/+')
  # 补 padding
  _b64_len=${#_b64_in}
  _b64_rem=$((_b64_len % 4))
  case $_b64_rem in
    0) ;;
    2) _b64_in="${_b64_in}==" ;;
    3) _b64_in="${_b64_in}=" ;;
    *)
      _uri_log "错误：无效的 base64 长度（${_b64_len}）"
      return 1
      ;;
  esac
  # GNU coreutils / BusyBox base64
  if command -v base64 >/dev/null 2>&1; then
    if _b64_out=$(printf '%s' "$_b64_in" | base64 -d 2>/dev/null); then
      printf '%s' "$_b64_out"
      return 0
    fi
  fi
  # openssl（需要 -A 单行模式）
  if command -v openssl >/dev/null 2>&1; then
    if _b64_out=$(printf '%s' "$_b64_in" | openssl base64 -d -A 2>/dev/null); then
      printf '%s' "$_b64_out"
      return 0
    fi
  fi
  _uri_log "错误：base64 解码失败（缺少可用解码器或内容非法）"
  return 1
}

# kv_get QUERY KEY
# 说明：QUERY 形如 "a=b&c=d"（可带前导 ?）；输出第一个匹配 KEY 的 URL 解码值。
#       值中的 '=' 会保留（仅按第一个 '=' 分割）。
kv_get() {
  _kv_query=$1
  _kv_key=$2
  case $_kv_query in
    \?*) _kv_query=${_kv_query#\?} ;;
  esac
  while [ -n "$_kv_query" ]; do
    _kv_pair=${_kv_query%%&*}
    case $_kv_query in
      *'&'*) _kv_query=${_kv_query#*&} ;;
      *) _kv_query= ;;
    esac
    [ -n "$_kv_pair" ] || continue
    _kv_k=${_kv_pair%%=*}
    case $_kv_pair in
      *'='*) _kv_v=${_kv_pair#*=} ;;
      *) _kv_v= ;;
    esac
    if [ "$_kv_k" = "$_kv_key" ]; then
      url_decode "$_kv_v"
      return 0
    fi
  done
  return 1
}

# parse_hostport STR
# 说明：支持 "host:port"、"[2001:db8::1]:443"、"[::1]" 与无端口 "host"。
#       输出 "host port"（端口可能为空）；host 为空时返回 1。
parse_hostport() {
  _hp_s=$1
  case $_hp_s in
    \[*\]:*)
      _hp_host=${_hp_s%%]*}
      _hp_host=${_hp_host#[}
      _hp_port=${_hp_s##*]:}
      ;;
    \[*\])
      _hp_host=${_hp_s%%]*}
      _hp_host=${_hp_host#[}
      _hp_port=
      ;;
    *:*)
      _hp_host=${_hp_s%:*}
      _hp_port=${_hp_s##*:}
      ;;
    *)
      _hp_host=$_hp_s
      _hp_port=
      ;;
  esac
  [ -n "$_hp_host" ] || return 1
  printf '%s %s\n' "$_hp_host" "$_hp_port"
}
