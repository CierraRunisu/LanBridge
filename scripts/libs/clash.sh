#!/bin/sh
# LanBridge - Clash / mihomo YAML 导入库（节点 + 分流规则）
# ---------------------------------------------------------------------------
# 纯 POSIX sh + awk/sed/grep/tr，无 jq/python/yaml 库依赖，可在 BusyBox ash 下运行。
#
# 背景：Xray 26.10.10 的 `xray convert` 只支持 pb/json，其 YAML 是 Xray 自身配置格式，
# 不认 Clash/mihomo 语义；因此这里自研 Clash YAML 解析器，替代外部 subconverter。
#
# 对外函数：
#   clash_is_yaml FILE
#       判断是否 Clash/mihomo YAML（顶层含 proxies: / proxy-groups: / rules: /
#       proxy-providers:）。0=是，1=否。
#   clash_import_file FILE [SOURCE]
#       解析 proxies: 列表并写入 $NODE_DIR/<id>.conf（可安全 source，字段与 node.sh 一致）。
#       成功 stdout 每行输出 `id|name|type|server:port`；至少导入 1 个返回 0，
#       文件无效/全部失败返回 1。不支持的代理类型跳过并 logger 提示。
#   clash_import_rules FILE [DEST]
#       解析 rules: 列表，生成 LanBridge 自定义规则行（`类型:值 动作`，动作
#       direct/proxy/block）。DEST 为文件路径时**整组替换**写入（先写临时文件再原子
#       替换；目录自动创建；订阅更新的规则文件因此不会重复累积），DEST 为 "-" 或省略
#       时仅 stdout。stdout 同时输出每条生成的规则行供上层计数；ignore/skip 提示走
#       logger。至少 1 条返回 0，否则返回 1。
#
# 依赖（建议按 INTERFACES 加载顺序，在本库之前已 source）：
#   common.sh（logger / sanitize_value / gen_id / conf_get 等，可选）
#   uri.sh、node.sh（复用 _node_sanitize / _node_gen_id / _node_import_check /
#   _node_write_conf_file，保证节点的 conf 格式、字段校验与 node.sh 完全一致）
#   若 node.sh 未加载，本库内置等价兜底实现（仅写 conf，不生成 outbound）。
#
# 支持的 Clash/mihomo 子集：
#   - proxies 列表：块式（含嵌套 map 的缩进块）与 flow 式（{...}，可跨行），
#     顶层 `proxies: [{...}, ...]` 也支持；块式与 flow 嵌套可混用。
#   - 标量：单/双引号（含 \" \\ \n \t、单引号 '' 转义）、行内注释（# 在引号内不注释）、
#     行尾注释、空行、CRLF、UTF-8、数字/布尔值、YAML 文档标记 --- / ...。
#   - 代理类型：ss、vmess、vless、trojan、socks5/socks、http；其余（ssr、hysteria、
#     hysteria2、tuic、wireguard、snell、anytls、mieru 等）跳过并 logger 警告。
#   - 传输：network=tcp/ws/grpc；ws-opts{path, headers.Host, max-early-data}、
#     grpc-opts{grpc-service-name}；h2/http 传输可导入但 Xray 26 已移除（logger 警告）。
#   - TLS/REALITY：tls、servername/sni、skip-cert-verify、alpn、client-fingerprint、
#     reality-opts{public-key, short-id}。
#   - ss plugin：plugin=v2ray-plugin 且 plugin-opts.mode=websocket 映射为 ws+tls；
#     其余 plugin（obfs/kcptun 等）警告后仅导入基础节点。
#   - rules 类型映射：DOMAIN/DOMAIN-SUFFIX→domain:、DOMAIN-KEYWORD→keyword:、
#     DOMAIN-REGEX→regexp:、IP-CIDR/IP-CIDR6→ip:、GEOIP→geoip:、GEOSITE→geosite:。
#     动作：DIRECT→direct、REJECT*/REJECT-DROP→block、其余（PROXY/组名/节点名）→proxy。
#     忽略 MATCH/FINAL（默认规则由路由模式决定）；PROCESS-*/SCRIPT/RULE-SET/逻辑规则/
#     不支持的规则类型跳过并 logger 提示；自动去掉 no-resolve 等选项后缀。
#
# 已知限制（详见汇报）：
#   - YAML 锚点/别名（&x / *x）不解析（值留空），多行块标量 |/> 不支持；
#   - DOMAIN-REGEX 模式里若含逗号会被误当分隔符（Clash 正则一般不含逗号）；
#   - 规则参数按逗号切分（域名/IP 值本身不含逗号）；RULE-SET 不展开；
#   - h2/http 传输节点可入库，但 node_validate/node_outbound_json 会拒绝（Xray 26）。
# ---------------------------------------------------------------------------

# 内部：中文日志（优先 common.sh/系统 logger，否则 stderr）
_clash_log() {
  if command -v logger >/dev/null 2>&1; then
    logger "[clash] $1" 2>/dev/null || printf '%s\n' "[clash] $1" >&2
  else
    printf '%s\n' "[clash] $1" >&2
  fi
}

# 内部：节点目录
_clash_init_paths() {
  if command -v _node_init_paths >/dev/null 2>&1; then
    _node_init_paths
    _clash_dir=${_node_dir:-${NODE_DIR:-.}}
    return 0
  fi
  if [ -n "${NODE_DIR:-}" ]; then
    _clash_dir=$NODE_DIR
  elif [ -n "${CRASHDIR:-}" ]; then
    _clash_dir=$CRASHDIR/configs/nodes
  else
    _clash_dir=./configs/nodes
  fi
}

# 内部：sanitize（优先 node.sh/common.sh，兜底与 common.sh sanitize_value 语义一致）
_clash_sanitize() {
  if command -v _node_sanitize >/dev/null 2>&1; then
    _node_sanitize "$1"
    return 0
  fi
  if command -v sanitize_value >/dev/null 2>&1; then
    sanitize_value "$1"
    return 0
  fi
  printf '%s' "${1:-}" | tr -d '\r\n' |
    sed -e "s/'/’/g" -e 's/`//g' -e 's/[$](//g' -e 's/[$][{]//g' |
    cut -c1-512
}

# 内部：小写
_clash_lc() {
  printf '%s' "${1:-}" | tr 'A-Z' 'a-z'
}

# 内部：bool 值归一化（true/yes/on/1 -> 1，false/no/off/0/空 -> 0）
_clash_bool() {
  case $(_clash_lc "${1:-}") in
    1|true|yes|on|y) printf '1' ;;
    *) printf '0' ;;
  esac
}

# 内部：下一节点 id
_clash_gen_id() {
  _clash_init_paths
  if command -v _node_gen_id >/dev/null 2>&1; then
    _node_gen_id
    return $?
  fi
  if command -v gen_id >/dev/null 2>&1; then
    _cg_id=$(gen_id "$_clash_dir" n 2>/dev/null) || _cg_id=
    if [ -n "$_cg_id" ]; then
      printf '%s\n' "$_cg_id"
      return 0
    fi
  fi
  _cg_i=1
  while [ -e "$_clash_dir/n$_cg_i.conf" ] || [ -e "$_clash_dir/n$_cg_i.json" ]; do
    _cg_i=$((_cg_i + 1))
    [ "$_cg_i" -le 9999 ] || return 1
  done
  printf 'n%s\n' "$_cg_i"
  return 0
}

# 内部：单引号安全引用（兜底写入用）
_clash_sq() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# 内部：兜底写节点 conf（node.sh 未加载时；字段顺序/格式与 node.sh 保持一致）
_clash_fb_write_conf() {
  _cw_id=$(printf '%s' "$1" | tr -d '\r\n')
  case $_cw_id in
    ''|*[!A-Za-z0-9_-]*) return 1 ;;
  esac
  mkdir -p "$_clash_dir" 2>/dev/null || return 1
  _cw_tmp="$_clash_dir/.${_cw_id}.conf.tmp.$$"
  {
    printf 'node_id=%s\n' "$(_clash_sq "$_cw_id")"
    for _cw_pair in \
      node_name=NODE_NAME node_type=NODE_TYPE node_addr=NODE_ADDR node_port=NODE_PORT \
      node_uuid=NODE_UUID node_alter_id=NODE_ALTER_ID \
      node_vmess_security=NODE_VMESS_SECURITY node_password=NODE_PASSWORD \
      node_username=NODE_USERNAME node_method=NODE_METHOD node_flow=NODE_FLOW \
      node_network=NODE_NETWORK node_path=NODE_PATH node_host=NODE_HOST \
      node_service_name=NODE_SERVICE_NAME node_header_type=NODE_HEADER_TYPE \
      node_early_data=NODE_EARLY_DATA node_security=NODE_SECURITY node_sni=NODE_SNI \
      node_alpn=NODE_ALPN node_fp=NODE_FP node_pbk=NODE_PBK node_sid=NODE_SID \
      node_spx=NODE_SPX node_skip_cert=NODE_SKIP_CERT node_mode=NODE_MODE \
      node_grpc_multi=NODE_GRPC_MULTI node_source=NODE_SOURCE \
      node_remark=NODE_REMARK node_group=NODE_GROUP; do
      _cw_key=${_cw_pair%%=*}
      _cw_var=${_cw_pair#*=}
      eval "_cw_val=\${$_cw_var:-}"
      _cw_val=$(_clash_sanitize "$_cw_val")
      [ -n "$_cw_val" ] || continue
      printf '%s=%s\n' "$_cw_key" "$(_clash_sq "$_cw_val")"
    done
  } >"$_cw_tmp" || {
    rm -f "$_cw_tmp" 2>/dev/null
    return 1
  }
  mv -f "$_cw_tmp" "$_clash_dir/$_cw_id.conf" || {
    rm -f "$_cw_tmp" 2>/dev/null
    return 1
  }
  chmod 600 "$_clash_dir/$_cw_id.conf" 2>/dev/null
  return 0
}

# 内部：写节点 conf（优先复用 node.sh，字段与校验完全一致）
_clash_write_conf() {
  if command -v _node_write_conf_file >/dev/null 2>&1; then
    _node_write_conf_file "$1"
    return $?
  fi
  _clash_fb_write_conf "$1"
  return $?
}

# 内部：节点必填项校验（优先复用 node.sh 的 _node_import_check）
_clash_check_node() {
  if command -v _node_import_check >/dev/null 2>&1; then
    _node_import_check
    return $?
  fi
  case ${NODE_TYPE:-} in
    vmess|vless|trojan|shadowsocks|socks|http) ;;
    *) _clash_log "错误：节点类型缺失或不受支持（${NODE_TYPE:-}）"; return 1 ;;
  esac
  [ -n "${NODE_ADDR:-}" ] || {
    _clash_log "错误：节点地址为空（${NODE_NAME:-}）"
    return 1
  }
  _cc_port=${NODE_PORT:-}
  case $_cc_port in
    ''|*[!0-9]*) _clash_log "错误：节点端口非法（${NODE_NAME:-}）"; return 1 ;;
  esac
  while [ ${#_cc_port} -gt 1 ] && [ "${_cc_port#0}" != "$_cc_port" ]; do
    _cc_port=${_cc_port#0}
  done
  if [ "$_cc_port" -lt 1 ] || [ "$_cc_port" -gt 65535 ]; then
    _clash_log "错误：节点端口越界（${NODE_NAME:-}）"
    return 1
  fi
  NODE_PORT=$_cc_port
  case ${NODE_TYPE} in
    vmess|vless) [ -n "${NODE_UUID:-}" ] || return 1 ;;
    trojan) [ -n "${NODE_PASSWORD:-}" ] || return 1 ;;
    shadowsocks)
      [ -n "${NODE_METHOD:-}" ] || return 1
      [ -n "${NODE_PASSWORD:-}" ] || return 1
      ;;
  esac
  return 0
}

# 内部：临时文件路径（调用方负责删除）
_clash_tmpfile() {
  _ct_dir=${TMPDIR:-/tmp}
  mkdir -p "$_ct_dir" 2>/dev/null || _ct_dir=.
  printf '%s/.clash_%s.$$' "$_ct_dir" "$1"
}

# ===========================================================================
# clash_is_yaml FILE
# ===========================================================================
clash_is_yaml() {
  _cy_file=${1:-}
  if [ -z "$_cy_file" ] || [ ! -r "$_cy_file" ]; then
    return 1
  fi
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function strip_comment(s,   i, n, c, q, esc, out) {
      n = length(s); q = ""; esc = 0; out = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") {
          out = out c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          continue
        }
        if (q == "'"'"'") {
          out = out c
          if (c == "'"'"'") q = ""
          continue
        }
        if (c == "\"" || c == "'"'"'") { q = c; out = out c; continue }
        if (c == "#" && (i == 1 || substr(s, i - 1, 1) == " " || substr(s, i - 1, 1) == "\t")) break
        out = out c
      }
      return out
    }
    {
      line = $0
      sub(/\r$/, "", line)
      if (NR == 1) sub(/^\357\273\277/, "", line)
      t = trim(strip_comment(line))
      if (t == "" || t ~ /^#/) next
      if (t ~ /^(proxies|proxy-groups|rules|proxy-providers):/) { found = 1; exit }
    }
    END { exit(found ? 0 : 1) }
  ' "$_cy_file"
  return $?
}

# ===========================================================================
# 内部：Clash YAML proxies 解析器（awk 状态机）
# 输出记录（stdout）：
#   @@P
#   <小写路径键>=<值>
#   ...
#   @@E
# 值均为单行（内部已把换行/制表替换为空格）；键路径如 name / ws-opts.path /
# ws-opts.headers.host / reality-opts.public-key。
# ===========================================================================
_clash_parse_proxies() {
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function indent(s,   i) { i = 1; while (i <= length(s) && substr(s, i, 1) == " ") i++; return i - 1 }
    function strip_comment(s,   i, n, c, q, esc, out) {
      n = length(s); q = ""; esc = 0; out = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") {
          out = out c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          continue
        }
        if (q == "'"'"'") {
          out = out c
          if (c == "'"'"'") {
            if (substr(s, i + 1, 1) == "'"'"'") { out = out "'"'"'"; i++ }
            else q = ""
          }
          continue
        }
        if (c == "\"" || c == "'"'"'") { q = c; out = out c; continue }
        if (c == "#" && (i == 1 || substr(s, i - 1, 1) == " " || substr(s, i - 1, 1) == "\t")) break
        out = out c
      }
      return out
    }
    function hex4(h,   i, v, d) {
      v = 0
      for (i = 1; i <= 4; i++) {
        d = index("0123456789abcdef", tolower(substr(h, i, 1))) - 1
        if (d < 0) return -1
        v = v * 16 + d
      }
      return v
    }
    function unq_dquote(s,   out, i, n, c, nx, u, v) {
      out = ""; n = length(s); i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\\") {
          nx = substr(s, i + 1, 1); i += 2
          if (nx == "n" || nx == "r" || nx == "t") out = out " "
          else if (nx == "b" || nx == "f") out = out ""
          else if (nx == "u") {
            u = substr(s, i, 4); i += 4
            v = hex4(u)
            if (v >= 32 && v < 127) out = out sprintf("%c", v)
            else out = out "\\u" u
          } else out = out nx
          continue
        }
        out = out c; i++
      }
      return out
    }
    function unq_squote(s,   out, p) {
      out = ""
      while ((p = index(s, "'"'"''"'"'")) > 0) {
        out = out substr(s, 1, p - 1) "'"'"'"
        s = substr(s, p + 2)
      }
      out = out s
      return out
    }
    function key_norm(k,   c) {
      k = trim(k)
      c = substr(k, 1, 1)
      if (c == "\"") {
        k = substr(k, 2)
        if (substr(k, length(k), 1) == "\"") k = substr(k, 1, length(k) - 1)
        k = unq_dquote(k)
      } else if (c == "'"'"'") {
        k = substr(k, 2)
        if (substr(k, length(k), 1) == "'"'"'") k = substr(k, 1, length(k) - 1)
        k = unq_squote(k)
      }
      gsub(/[ \t]+/, " ", k)
      return tolower(trim(k))
    }
    function scalar_val(s,   c) {
      s = trim(s)
      if (s == "") return ""
      c = substr(s, 1, 1)
      if (c == "\"") {
        s = substr(s, 2)
        if (substr(s, length(s), 1) == "\"") s = substr(s, 1, length(s) - 1)
        return unq_dquote(s)
      }
      if (c == "'"'"'") {
        s = substr(s, 2)
        if (substr(s, length(s), 1) == "'"'"'") s = substr(s, 1, length(s) - 1)
        return unq_squote(s)
      }
      if (c == "&") { sub(/^&[^ \t]+[ \t]*/, "", s); return scalar_val(s) }
      if (c == "*") return ""
      if (s == "~" || tolower(s) == "null") return ""
      if (s == "|" || s == ">") return ""
      return s
    }
    function find_colon(s,   i, n, c, q, esc, dep) {
      n = length(s); q = ""; esc = 0; dep = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") { if (esc) esc = 0; else if (c == "\\") esc = 1; else if (c == "\"") q = ""; continue }
        if (q == "'"'"'") { if (c == "'"'"'") q = ""; continue }
        if (c == "\"" || c == "'"'"'") { q = c; continue }
        if (c == "{" || c == "[") dep++
        else if (c == "}" || c == "]") dep--
        else if (c == ":" && dep == 0) return i
      }
      return 0
    }
    function flow_balanced(s,   i, n, c, q, esc, dep) {
      n = length(s); q = ""; esc = 0; dep = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") { if (esc) esc = 0; else if (c == "\\") esc = 1; else if (c == "\"") q = ""; continue }
        if (q == "'"'"'") { if (c == "'"'"'") q = ""; continue }
        if (c == "\"" || c == "'"'"'") { q = c; continue }
        if (c == "{" || c == "[") dep++
        else if (c == "}" || c == "]") dep--
      }
      return (dep <= 0)
    }
    function split_top(s,   i, n, c, q, esc, dep, cur) {
      SPLITN = 0; cur = ""; q = ""; esc = 0; dep = 0; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") {
          cur = cur c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          continue
        }
        if (q == "'"'"'") {
          cur = cur c
          if (c == "'"'"'") q = ""
          continue
        }
        if (c == "\"" || c == "'"'"'") { q = c; cur = cur c; continue }
        if (c == "{" || c == "[") { dep++; cur = cur c; continue }
        if (c == "}" || c == "]") { dep--; cur = cur c; continue }
        if (c == "," && dep == 0) { SPLIT[++SPLITN] = cur; cur = ""; continue }
        cur = cur c
      }
      SPLIT[++SPLITN] = cur
    }
    function flow_seq_join(s,   body, i, v, out) {
      body = trim(s)
      if (substr(body, 1, 1) == "[") body = substr(body, 2)
      if (substr(body, length(body), 1) == "]") body = substr(body, 1, length(body) - 1)
      split_top(body)
      out = ""
      for (i = 1; i <= SPLITN; i++) {
        v = scalar_val(trim(SPLIT[i]))
        if (v == "") continue
        out = (out == "" ? v : out "," v)
      }
      return out
    }
    function parse_flow_entry(entry, prefix,   cp, k, v, full) {
      if (trim(entry) == "") return
      cp = find_colon(entry)
      if (cp == 0) return
      k = key_norm(substr(entry, 1, cp - 1))
      if (k == "") return
      v = trim(substr(entry, cp + 1))
      full = (prefix == "" ? k : prefix "." k)
      if (substr(v, 1, 1) == "{") { parse_flow_map(v, full); return }
      if (substr(v, 1, 1) == "[") { rec[full] = flow_seq_join(v); return }
      rec[full] = scalar_val(v)
    }
    function parse_flow_map(s, prefix,   body, n, i, c, q, esc, dep, cur) {
      body = trim(s)
      if (substr(body, 1, 1) == "{") body = substr(body, 2)
      if (substr(body, length(body), 1) == "}") body = substr(body, 1, length(body) - 1)
      n = length(body); i = 1; q = ""; esc = 0; dep = 0; cur = ""
      while (i <= n) {
        c = substr(body, i, 1)
        if (q == "\"") {
          cur = cur c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          i++
          continue
        }
        if (q == SQ) {
          cur = cur c
          if (c == SQ) {
            if (substr(body, i + 1, 1) == SQ) { cur = cur SQ; i++ }
            else q = ""
          }
          i++
          continue
        }
        if (c == "\"" || c == SQ) { q = c; cur = cur c; i++; continue }
        if (c == "{" || c == "[") { dep++; cur = cur c; i++; continue }
        if (c == "}" || c == "]") { dep--; cur = cur c; i++; continue }
        if (c == "," && dep == 0) { parse_flow_entry(cur, prefix); cur = ""; i++; continue }
        cur = cur c
        i++
      }
      parse_flow_entry(cur, prefix)
    }
    function handle_flow_item(part) {
      flush_item()
      have = 1
      stack_n = 0
      parse_flow_map(part, "")
      flush_item()
    }
    function parse_proxies_flow_list(s,   body, n, i, c, q, esc, dep, cur, part) {
      body = trim(s)
      if (substr(body, 1, 1) == "[") body = substr(body, 2)
      if (substr(body, length(body), 1) == "]") body = substr(body, 1, length(body) - 1)
      n = length(body); i = 1; q = ""; esc = 0; dep = 0; cur = ""
      while (i <= n) {
        c = substr(body, i, 1)
        if (q == "\"") {
          cur = cur c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          i++
          continue
        }
        if (q == SQ) {
          cur = cur c
          if (c == SQ) {
            if (substr(body, i + 1, 1) == SQ) { cur = cur SQ; i++ }
            else q = ""
          }
          i++
          continue
        }
        if (c == "\"" || c == SQ) { q = c; cur = cur c; i++; continue }
        if (c == "{" || c == "[") { dep++; cur = cur c; i++; continue }
        if (c == "}" || c == "]") { dep--; cur = cur c; i++; continue }
        if (c == "," && dep == 0) {
          part = trim(cur); cur = ""
          if (substr(part, 1, 1) == "{") handle_flow_item(part)
          i++
          continue
        }
        cur = cur c
        i++
      }
      part = trim(cur)
      if (substr(part, 1, 1) == "{") handle_flow_item(part)
    }
    function parse_mapping_line(line, li,   parent, full, cp, k, v) {
      while (stack_n > 0 && stack_indent[stack_n] >= li) stack_n--
      parent = (stack_n > 0 ? stack_path[stack_n] : "")
      cp = find_colon(line)
      if (cp == 0) return
      k = key_norm(substr(line, 1, cp - 1))
      if (k == "") return
      v = trim(substr(line, cp + 1))
      full = (parent == "" ? k : parent "." k)
      if (v == "") {
        stack_n++
        stack_indent[stack_n] = li
        stack_path[stack_n] = full
        return
      }
      if (substr(v, 1, 1) == "{") { parse_flow_map(v, full); return }
      if (substr(v, 1, 1) == "[") { rec[full] = flow_seq_join(v); return }
      rec[full] = scalar_val(v)
    }
    function clear_rec(   k) { for (k in rec) delete rec[k] }
    function flush_item(   k, v) {
      if (!have) return
      nitem++
      print "@@P"
      for (k in rec) {
        v = rec[k]
        gsub(/[\t\r\n]+/, " ", v)
        print k "=" v
      }
      print "@@E"
      have = 0
      stack_n = 0
      clear_rec()
    }
    function start_item(content, ci) {
      flush_item()
      have = 1
      stack_n = 0
      if (substr(content, 1, 1) == "{") parse_flow_map(content, "")
      else if (content != "") parse_mapping_line(content, ci)
    }
    BEGIN {
      SQ = sprintf("%c", 39)
      in_prox = 0; have = 0; item_indent = -1; stack_n = 0; nitem = 0
      in_flow = 0; flow_acc = ""; flow_kind = ""
    }
    {
      line = $0
      sub(/\r$/, "", line)
      if (NR == 1) sub(/^\357\273\277/, "", line)
      clean = strip_comment(line)
      t = trim(clean)
      ind = indent(clean)
      if (in_flow) {
        flow_acc = flow_acc " " t
        if (flow_balanced(flow_acc)) {
          if (flow_kind == "list") parse_proxies_flow_list(flow_acc)
          else { start_item(trim(flow_acc), 0); flush_item() }
          in_flow = 0; flow_acc = ""; flow_kind = ""
        }
        next
      }
      if (!in_prox) {
        if (ind == 0 && t ~ /^proxies:/) {
          rest = trim(substr(t, index(t, ":") + 1))
          if (rest == "") {
            in_prox = 1
          } else if (substr(rest, 1, 1) == "[") {
            if (flow_balanced(rest)) parse_proxies_flow_list(rest)
            else { in_flow = 1; flow_kind = "list"; flow_acc = rest }
          }
          next
        }
        next
      }
      if (t == "" || t ~ /^#/) next
      if (t ~ /^(---|\.\.\.)$/) next
      if (ind == 0 && t ~ /^[A-Za-z0-9_-]+:/) { flush_item(); in_prox = 0; next }
      if (t ~ /^-/) {
        content = trim(substr(t, 2))
        ci = ind + 1
        if (content == "") { ci = ind + 2 }
        else {
          _sp = 0
          while (substr(t, _sp + 2, 1) == " ") _sp++
          ci = ind + 1 + _sp
        }
        if (item_indent < 0 || ind <= item_indent) {
          item_indent = ind
          start_item(content, ci)
          if (content != "" && substr(content, 1, 1) == "{" && !flow_balanced(content)) {
            have = 1; stack_n = 0; clear_rec()
            in_flow = 1; flow_kind = "item"; flow_acc = content
          }
          next
        }
        if (stack_n > 0) {
          _p = stack_path[stack_n]
          _v = scalar_val(trim(substr(t, 2)))
          if (_v != "") {
            if (rec[_p] == "") rec[_p] = _v
            else rec[_p] = rec[_p] "," _v
          }
        }
        next
      }
      if (have) {
        if (ind <= item_indent) { flush_item(); next }
        parse_mapping_line(clean, ind)
      }
    }
    END { flush_item() }
  ' "$1"
}

# ===========================================================================
# 内部：Clash YAML rules 解析器 + 规则映射（awk）
# 输出行：
#   RULE <已映射规则行>
#   SKIP <类型> <原因>
#   IGNORE <类型>
# ===========================================================================
_clash_parse_rules() {
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function indent(s,   i) { i = 1; while (i <= length(s) && substr(s, i, 1) == " ") i++; return i - 1 }
    function strip_comment(s,   i, n, c, q, esc, out) {
      n = length(s); q = ""; esc = 0; out = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") {
          out = out c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          continue
        }
        if (q == "'"'"'") { out = out c; if (c == "'"'"'") q = ""; continue }
        if (c == "\"" || c == "'"'"'") { q = c; out = out c; continue }
        if (c == "#" && (i == 1 || substr(s, i - 1, 1) == " " || substr(s, i - 1, 1) == "\t")) break
        out = out c
      }
      return out
    }
    function unq_dquote(s,   out, i, n, c, nx) {
      out = ""; n = length(s); i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\\") {
          nx = substr(s, i + 1, 1); i += 2
          if (nx == "n" || nx == "r" || nx == "t") out = out " "
          else out = out nx
          continue
        }
        out = out c; i++
      }
      return out
    }
    function unq_squote(s,   out, p) {
      out = ""
      while ((p = index(s, "'"'"''"'"'")) > 0) {
        out = out substr(s, 1, p - 1) "'"'"'"
        s = substr(s, p + 2)
      }
      out = out s
      return out
    }
    function scalar_val(s,   c) {
      s = trim(s)
      if (s == "") return ""
      c = substr(s, 1, 1)
      if (c == "\"") {
        s = substr(s, 2)
        if (substr(s, length(s), 1) == "\"") s = substr(s, 1, length(s) - 1)
        return unq_dquote(s)
      }
      if (c == "'"'"'") {
        s = substr(s, 2)
        if (substr(s, length(s), 1) == "'"'"'") s = substr(s, 1, length(s) - 1)
        return unq_squote(s)
      }
      if (s == "~" || tolower(s) == "null") return ""
      return s
    }
    function flow_balanced(s,   i, n, c, q, esc, dep) {
      n = length(s); q = ""; esc = 0; dep = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") { if (esc) esc = 0; else if (c == "\\") esc = 1; else if (c == "\"") q = ""; continue }
        if (q == "'"'"'") { if (c == "'"'"'") q = ""; continue }
        if (c == "\"" || c == "'"'"'") { q = c; continue }
        if (c == "{" || c == "[") dep++
        else if (c == "}" || c == "]") dep--
      }
      return (dep <= 0)
    }
    function split_top(s,   i, n, c, q, esc, dep, cur) {
      SPLITN = 0; cur = ""; q = ""; esc = 0; dep = 0; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\"") {
          cur = cur c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") q = ""
          continue
        }
        if (q == "'"'"'") { cur = cur c; if (c == "'"'"'") q = ""; continue }
        if (c == "\"" || c == "'"'"'") { q = c; cur = cur c; continue }
        if (c == "{" || c == "[") { dep++; cur = cur c; continue }
        if (c == "}" || c == "]") { dep--; cur = cur c; continue }
        if (c == "," && dep == 0) { SPLIT[++SPLITN] = cur; cur = ""; continue }
        cur = cur c
      }
      SPLIT[++SPLITN] = cur
    }
    function map_rule(raw,   n, i, actidx, act, ua, type, prefix, payload, np, u, cnt, v, out) {
      raw = trim(raw)
      if (raw == "") return
      n = split(raw, PARTS, ",")
      if (n < 2) {
        print "SKIP 无法识别的规则：" raw
        return
      }
      for (i = 1; i <= n; i++) PARTS[i] = trim(PARTS[i])
      type = toupper(PARTS[1])
      # 默认规则由路由模式决定：忽略 MATCH/FINAL
      if (type == "MATCH" || type == "FINAL") {
        print "IGNORE " type
        return
      }
      if (type == "RULE-SET") {
        print "SKIP RULE-SET 引用外部规则集，未展开（跳过：" raw "）"
        return
      }
      if (type == "PROCESS-NAME" || type == "PROCESS-PATH" || type == "PROCESS-NAME-REGEX" || type == "PROCESS-PATH-REGEX" || type == "SCRIPT" || type == "SUB-RULE" || type == "AND" || type == "OR" || type == "NOT" || type == "NETWORK" || type == "SRC-IP-CIDR" || type == "SRC-PORT" || type == "DST-PORT" || type == "IN-PORT" || type == "IN-TYPE" || type == "IN-USER" || type == "IN-NAME" || type == "UID" || type == "IP-SUFFIX" || type == "DSCP") {
        print "SKIP " type " 不支持该规则类型"
        return
      }
      actidx = 0
      for (i = 3; i <= n; i++) {
        u = toupper(PARTS[i])
        if (u == "DIRECT" || u == "PROXY" || u == "PASS" || substr(u, 1, 6) == "REJECT") { actidx = i; break }
      }
      if (actidx == 0) actidx = n
      payload = ""
      np = 0
      for (i = 2; i < actidx; i++) {
        u = toupper(PARTS[i])
        if (u == "NO-RESOLVE" || u == "SRC" || u == "EXTENDED-MATCHING") continue
        payload = (np++ ? payload "," : "") PARTS[i]
      }
      act = (actidx >= 1 && actidx <= n ? PARTS[actidx] : "PROXY")
      if (actidx < 3 || payload == "") {
        print "SKIP " type " 规则缺少目标或动作"
        return
      }
      ua = toupper(act)
      if (ua == "DIRECT") act = "direct"
      else if (substr(ua, 1, 6) == "REJECT") act = "block"
      else act = "proxy"
      if (type == "DOMAIN" || type == "DOMAIN-SUFFIX") prefix = "domain:"
      else if (type == "DOMAIN-KEYWORD") prefix = "keyword:"
      else if (type == "DOMAIN-REGEX") prefix = "regexp:"
      else if (type == "IP-CIDR" || type == "IP-CIDR6") prefix = "ip:"
      else if (type == "GEOIP") prefix = "geoip:"
      else if (type == "GEOSITE") prefix = "geosite:"
      else {
        print "SKIP " type " 不支持的规则类型"
        return
      }
      cnt = split(payload, T2, ",")
      out = ""
      for (i = 1; i <= cnt; i++) {
        v = trim(T2[i])
        if (v == "") continue
        if (prefix == "geoip:" || prefix == "geosite:") v = tolower(v)
        if (prefix == "geoip:" && v == "lan") v = "private"
        if (prefix == "domain:") {
          sub(/^[*][.]/, "", v)
          sub(/^[+][.]/, "", v)
          sub(/^[.]/, "", v)
          sub(/[.]$/, "", v)
        }
        if (v ~ /[ \t]/) {
          print "SKIP " type " 值含空白，无法写入规则：" v
          return
        }
        out = (out == "" ? v : out "," v)
      }
      if (out == "") {
        print "SKIP " type " 值为空"
        return
      }
      print "RULE " prefix out " " act
    }
    function parse_rules_flow_list(s,   body, i, v) {
      body = trim(s)
      if (substr(body, 1, 1) == "[") body = substr(body, 2)
      if (substr(body, length(body), 1) == "]") body = substr(body, 1, length(body) - 1)
      split_top(body)
      for (i = 1; i <= SPLITN; i++) {
        v = trim(SPLIT[i])
        if (v == "") continue
        map_rule(scalar_val(v))
      }
    }
    BEGIN { in_rules = 0; in_flow = 0; flow_acc = "" }
    {
      line = $0
      sub(/\r$/, "", line)
      if (NR == 1) sub(/^\357\273\277/, "", line)
      clean = strip_comment(line)
      t = trim(clean)
      ind = indent(clean)
      if (in_flow) {
        flow_acc = flow_acc " " t
        if (flow_balanced(flow_acc)) { parse_rules_flow_list(flow_acc); in_flow = 0; flow_acc = "" }
        next
      }
      if (!in_rules) {
        if (ind == 0 && t ~ /^rules:/) {
          rest = trim(substr(t, index(t, ":") + 1))
          if (rest == "") in_rules = 1
          else if (substr(rest, 1, 1) == "[") {
            if (flow_balanced(rest)) parse_rules_flow_list(rest)
            else { in_flow = 1; flow_acc = rest }
          }
          next
        }
        next
      }
      if (t == "" || t ~ /^#/) next
      if (t ~ /^(---|\.\.\.)$/) next
      if (ind == 0 && t ~ /^[A-Za-z0-9_-]+:/) { in_rules = 0; next }
      if (t ~ /^-/) {
        v = scalar_val(trim(substr(t, 2)))
        if (v != "") map_rule(v)
        next
      }
    }
    END { }
  ' "$1"
}

# ===========================================================================
# 内部：把当前解析记录（_cf_* 变量）映射为 node.sh 的 NODE_* 字段
# 返回 0=可导入，1=跳过（已 logger 原因）
# ===========================================================================
_clash_reset_fields() {
  _cf_name=; _cf_type=; _cf_server=; _cf_port=; _cf_uuid=; _cf_alterid=
  _cf_cipher=; _cf_password=; _cf_username=; _cf_network=; _cf_tls=
  _cf_sni=; _cf_servername=; _cf_skipcert=; _cf_alpn=; _cf_fp=; _cf_flow=
  _cf_plugin=; _cf_po_mode=; _cf_po_host=; _cf_po_path=; _cf_po_tls=
  _cf_ws_path=; _cf_ws_host=; _cf_ws_early=; _cf_grpc_svc=
  _cf_reality_pbk=; _cf_reality_sid=; _cf_h2_path=; _cf_h2_host=
}

# 内部：记录 key=value -> _cf_* 字段（key 已由 awk 归一化为小写路径）
_clash_set_field() {
  case $1 in
    name) _cf_name=$2 ;;
    type) _cf_type=$2 ;;
    server) _cf_server=$2 ;;
    port) _cf_port=$2 ;;
    uuid) _cf_uuid=$2 ;;
    alterid|alter-id) _cf_alterid=$2 ;;
    cipher) _cf_cipher=$2 ;;
    password) _cf_password=$2 ;;
    username) _cf_username=$2 ;;
    network) _cf_network=$2 ;;
    tls) _cf_tls=$2 ;;
    sni) _cf_sni=$2 ;;
    servername|server-name) _cf_servername=$2 ;;
    skip-cert-verify) _cf_skipcert=$2 ;;
    alpn) _cf_alpn=$2 ;;
    client-fingerprint) _cf_fp=$2 ;;
    flow) _cf_flow=$2 ;;
    plugin) _cf_plugin=$2 ;;
    'plugin-opts.mode') _cf_po_mode=$2 ;;
    'plugin-opts.host') _cf_po_host=$2 ;;
    'plugin-opts.path') _cf_po_path=$2 ;;
    'plugin-opts.tls') _cf_po_tls=$2 ;;
    'ws-opts.path') _cf_ws_path=$2 ;;
    'ws-opts.headers.host') _cf_ws_host=$2 ;;
    'ws-opts.headers.Host') _cf_ws_host=$2 ;;
    'ws-opts.max-early-data') _cf_ws_early=$2 ;;
    'grpc-opts.grpc-service-name') _cf_grpc_svc=$2 ;;
    'grpc-opts.service-name') _cf_grpc_svc=$2 ;;
    'reality-opts.public-key') _cf_reality_pbk=$2 ;;
    'reality-opts.short-id') _cf_reality_sid=$2 ;;
  esac
}

# 内部：重置 node.sh 的 NODE_* 字段（优先复用 node.sh）
_clash_reset_node() {
  if command -v _node_reset >/dev/null 2>&1; then
    _node_reset
    return 0
  fi
  NODE_ID=; NODE_NAME=; NODE_TYPE=; NODE_ADDR=; NODE_PORT=; NODE_UUID=
  NODE_ALTER_ID=; NODE_VMESS_SECURITY=; NODE_PASSWORD=; NODE_USERNAME=
  NODE_METHOD=; NODE_FLOW=; NODE_NETWORK=tcp; NODE_PATH=; NODE_HOST=
  NODE_SERVICE_NAME=; NODE_HEADER_TYPE=; NODE_EARLY_DATA=; NODE_SECURITY=none
  NODE_SNI=; NODE_ALPN=; NODE_FP=; NODE_PBK=; NODE_SID=; NODE_SPX=
  NODE_SKIP_CERT=; NODE_MODE=; NODE_GRPC_MULTI=; NODE_SOURCE=manual
  NODE_REMARK=; NODE_GROUP=default
}

# 内部：映射并落盘一个 proxy
_clash_map_node() {
  _clash_reset_node
  NODE_NAME=$_cf_name
  NODE_TYPE=$(_clash_lc "$_cf_type")
  NODE_ADDR=$_cf_server
  NODE_PORT=$_cf_port
  NODE_SOURCE=$(_clash_sanitize "${_clash_source:-manual}")
  [ -n "$NODE_SOURCE" ] || NODE_SOURCE=manual
  _cn_type=$NODE_TYPE
  case $_cn_type in
    ss|shadowsocks)
      NODE_TYPE=shadowsocks
      NODE_METHOD=$_cf_cipher
      NODE_PASSWORD=$_cf_password
      ;;
    vmess)
      NODE_TYPE=vmess
      NODE_UUID=$_cf_uuid
      NODE_ALTER_ID=$_cf_alterid
      [ -n "$NODE_ALTER_ID" ] || NODE_ALTER_ID=0
      [ -n "$_cf_cipher" ] || _cf_cipher=auto
      NODE_VMESS_SECURITY=$_cf_cipher
      ;;
    vless)
      NODE_TYPE=vless
      NODE_UUID=$_cf_uuid
      NODE_FLOW=$_cf_flow
      ;;
    trojan)
      NODE_TYPE=trojan
      NODE_PASSWORD=$_cf_password
      ;;
    socks5|socks)
      NODE_TYPE=socks
      NODE_USERNAME=$_cf_username
      NODE_PASSWORD=$_cf_password
      ;;
    http|https)
      NODE_TYPE=http
      NODE_USERNAME=$_cf_username
      NODE_PASSWORD=$_cf_password
      ;;
    ssr|hysteria|hysteria2|tuic|wireguard|snell|anytls|mieru|ssh|trojan-go|vless-xtls|naive)
      _cn_badtype=$(_clash_lc "$_cf_type")
      _clash_log "跳过不支持的代理类型 '$_cn_badtype'（${_cf_name:-未命名}）"
      return 1
      ;;
    *)
      _cn_badtype=$(_clash_lc "$_cf_type")
      _clash_log "跳过不支持的代理类型 '$_cn_badtype'（${_cf_name:-未命名}）"
      return 1
      ;;
  esac
  [ -n "$NODE_ADDR" ] || {
    _clash_log "跳过节点（缺少 server）：${_cf_name:-未命名}"
    return 1
  }
  [ -n "$NODE_PORT" ] || {
    _clash_log "跳过节点（缺少 port）：${_clash_name:-$NODE_NAME}"
    return 1
  }
  [ -n "$NODE_NAME" ] || NODE_NAME="$NODE_ADDR:$NODE_PORT"

  # ---- 传输层 ----
  _cn_net=$(_clash_lc "$_cf_network")
  case $_cn_net in
    ''|tcp|raw)
      NODE_NETWORK=tcp
      ;;
    ws)
      NODE_NETWORK=ws
      NODE_PATH=$_cf_ws_path
      NODE_HOST=$_cf_ws_host
      [ -n "$_cf_ws_early" ] && NODE_EARLY_DATA=$_cf_ws_early
      ;;
    grpc)
      NODE_NETWORK=grpc
      NODE_SERVICE_NAME=$_cf_grpc_svc
      ;;
    h2|http)
      NODE_NETWORK=h2
      _clash_log "提示：h2/http 传输已被 Xray 26 移除（节点 ${_cf_name:-$NODE_NAME}），请在客户端改用 xhttp"
      ;;
    httpupgrade)
      NODE_NETWORK=httpupgrade
      NODE_PATH=$_cf_ws_path
      NODE_HOST=$_cf_ws_host
      ;;
    *)
      _clash_log "提示：节点 ${_cf_name:-$NODE_NAME} 的传输 '$_cn_net' 不受支持，已按 tcp 导入"
      NODE_NETWORK=tcp
      ;;
  esac

  # ---- ss plugin（v2ray-plugin websocket 可映射为 ws）----
  if [ "$_cn_type" = ss ] || [ "$_cn_type" = shadowsocks ]; then
    _cn_plugin=$(_clash_lc "$_cf_plugin")
    case $_cn_plugin in
      '')
        ;;
      v2ray-plugin)
        _cn_mode=$(_clash_lc "$_cf_po_mode")
        if [ "$_cn_mode" = websocket ]; then
          NODE_NETWORK=ws
          NODE_PATH=$_cf_po_path
          NODE_HOST=$_cf_po_host
        else
          _clash_log "警告：ss plugin v2ray-plugin mode='${_cf_po_mode:-}' 不支持（仅 websocket），节点 ${_cf_name:-$NODE_NAME} 仅导入基础参数"
        fi
        ;;
      *)
        _clash_log "警告：不支持 ss plugin '${_cf_plugin}'，节点 ${_cf_name:-$NODE_NAME} 仅导入基础参数"
        ;;
    esac
  fi

  # ---- TLS / REALITY ----
  NODE_SNI=$(printf '%s' "$_cf_servername")
  if [ -z "$NODE_SNI" ]; then
    NODE_SNI=$_cf_sni
  fi
  NODE_ALPN=$_cf_alpn
  NODE_FP=$_cf_fp
  if [ "$(_clash_bool "$_cf_skipcert")" = "1" ]; then
    NODE_SKIP_CERT=1
  fi
  if [ -n "$_cf_reality_pbk" ]; then
    NODE_SECURITY=reality
    NODE_PBK=$_cf_reality_pbk
    NODE_SID=$_cf_reality_sid
    [ -n "$NODE_SNI" ] || NODE_SNI=$_cf_ws_host
  else
    _cn_tls=$(_clash_bool "$_cf_tls")
    _cn_potls=$(_clash_bool "$_cf_po_tls")
    _cn_tlslc=$(_clash_lc "$_cf_tls")
    # Clash 的 trojan 默认启用 TLS（通常不写 tls: true）；显式 false/0/off 才视为明文
    _cn_trojan_tls=1
    case $_cn_tlslc in
      false|no|off|0) _cn_trojan_tls=0 ;;
    esac
    if [ "$_cn_tls" = "1" ] || [ "$_cn_potls" = "1" ]; then
      NODE_SECURITY=tls
    elif [ "$_cn_type" = trojan ] && [ "$_cn_trojan_tls" = "1" ]; then
      NODE_SECURITY=tls
    else
      NODE_SECURITY=none
    fi
  fi
  # ss v2ray-plugin 的 host 在 ws 场景下也作为 sni 兜底
  [ -n "$NODE_SNI" ] || {
    if [ "$NODE_SECURITY" = tls ] && [ -n "$NODE_HOST" ]; then
      NODE_SNI=$NODE_HOST
    fi
  }

  # ---- 校验 + 落盘 ----
  if ! _clash_check_node; then
    return 1
  fi
  _clash_init_paths
  mkdir -p "$_clash_dir" 2>/dev/null || {
    _clash_log "错误：无法创建节点目录（$_clash_dir）"
    return 1
  }
  _cn_id=$(_clash_gen_id) || {
    _clash_log "错误：生成节点 id 失败"
    return 1
  }
  [ -n "$_cn_id" ] || {
    _clash_log "错误：生成节点 id 为空"
    return 1
  }
  NODE_ID=$_cn_id
  if ! _clash_write_conf "$_cn_id"; then
    _clash_log "错误：节点配置写入失败（${_cf_name:-$NODE_NAME}）"
    return 1
  fi
  _clash_last_id=$_cn_id
  return 0
}

# ===========================================================================
# clash_import_file FILE [SOURCE]
# ===========================================================================
clash_import_file() {
  _ci_file=${1:-}
  _clash_source=${2:-manual}
  _clash_init_paths
  if [ -z "$_ci_file" ] || [ ! -r "$_ci_file" ]; then
    _clash_log "错误：Clash 配置文件不存在或不可读（${_ci_file:-}）"
    return 1
  fi
  if ! clash_is_yaml "$_ci_file"; then
    _clash_log "错误：不是可识别的 Clash/mihomo YAML（缺少顶层 proxies:/proxy-groups:/rules:）"
    return 1
  fi
  mkdir -p "$_clash_dir" 2>/dev/null || {
    _clash_log "错误：无法创建节点目录（$_clash_dir）"
    return 1
  }
  _ci_tmp=$(_clash_tmpfile proxies)
  if ! _clash_parse_proxies "$_ci_file" >"$_ci_tmp" 2>/dev/null; then
    rm -f "$_ci_tmp" 2>/dev/null
    _clash_log "错误：Clash proxies 解析失败"
    return 1
  fi
  _ci_ok=0
  _ci_seen=0
  _clash_reset_fields
  _clash_last_id=
  while IFS= read -r _ci_line; do
    case $_ci_line in
      '@@P')
        _ci_seen=$((_ci_seen + 1))
        _clash_reset_fields
        ;;
      '@@E')
        if _clash_map_node; then
          _ci_ok=$((_ci_ok + 1))
          _cn_disp=$(_clash_sanitize "${_cf_name:-$NODE_ADDR:$NODE_PORT}")
          _cn_disp=$(printf '%s' "$_cn_disp" | tr '|' ' ')
          printf '%s|%s|%s|%s:%s\n' "$_clash_last_id" "$_cn_disp" "$(_clash_lc "$_cf_type")" "${_cf_server:-}" "${_cf_port:-}"
        fi
        _clash_last_id=
        ;;
      *)
        _ci_key=${_ci_line%%=*}
        if [ "$_ci_key" = "$_ci_line" ]; then
          continue
        fi
        _ci_val=${_ci_line#*=}
        _clash_set_field "$_ci_key" "$_ci_val"
        ;;
    esac
  done <"$_ci_tmp"
  rm -f "$_ci_tmp" 2>/dev/null
  if [ "$_ci_ok" -eq 0 ]; then
    _clash_log "错误：未从 Clash YAML 导入任何节点（共发现 $_ci_seen 个 proxy）"
    return 1
  fi
  _clash_log "Clash 导入完成：成功 $_ci_ok / 发现 $_ci_seen 个 proxy"
  return 0
}

# ===========================================================================
# clash_import_rules FILE [DEST]
# ===========================================================================
clash_import_rules() {
  _cr_file=${1:-}
  _cr_dest=${2:-}
  _cr_write=0
  _cr_out_tmp=
  if [ -z "$_cr_file" ] || [ ! -r "$_cr_file" ]; then
    _clash_log "错误：Clash 配置文件不存在或不可读（${_cr_file:-}）"
    return 1
  fi
  if ! clash_is_yaml "$_cr_file"; then
    _clash_log "错误：不是可识别的 Clash/mihomo YAML（缺少顶层规则段）"
    return 1
  fi
  if [ -n "$_cr_dest" ] && [ "$_cr_dest" != "-" ]; then
    _cr_write=1
    _cr_dir=$(dirname "$_cr_dest" 2>/dev/null) || _cr_dir=
    if [ -n "$_cr_dir" ] && [ ! -d "$_cr_dir" ]; then
      mkdir -p "$_cr_dir" 2>/dev/null || {
        _clash_log "错误：无法创建规则目录（$_cr_dir）"
        return 1
      }
    fi
    _cr_out_tmp="${_cr_dest}.tmp.$$"
    : >"$_cr_out_tmp" 2>/dev/null || {
      rm -f "$_cr_out_tmp" 2>/dev/null
      _clash_log "错误：无法写入规则目标（$_cr_dest）"
      return 1
    }
  fi
  _cr_tmp=$(_clash_tmpfile rules)
  if ! _clash_parse_rules "$_cr_file" >"$_cr_tmp" 2>/dev/null; then
    rm -f "$_cr_tmp" "$_cr_out_tmp" 2>/dev/null
    _clash_log "错误：Clash rules 解析失败"
    return 1
  fi
  _cr_ok=0
  _cr_skip=0
  _cr_ignore=0
  _cr_wfail=0
  while IFS= read -r _cr_line; do
    case $_cr_line in
      'RULE '*)
        _cr_rule=${_cr_line#RULE }
        [ -n "$_cr_rule" ] || continue
        if [ "$_cr_write" = "1" ]; then
          if ! printf '%s\n' "$_cr_rule" >>"$_cr_out_tmp" 2>/dev/null; then
            _clash_log "错误：规则写入失败（$_cr_dest）"
            _cr_wfail=1
            break
          fi
        fi
        printf '%s\n' "$_cr_rule"
        _cr_ok=$((_cr_ok + 1))
        ;;
      'SKIP '*)
        _cr_skip=$((_cr_skip + 1))
        _clash_log "跳过规则：${_cr_line#SKIP }"
        ;;
      'IGNORE '*)
        _cr_ignore=$((_cr_ignore + 1))
        ;;
    esac
  done <"$_cr_tmp"
  rm -f "$_cr_tmp" 2>/dev/null
  if [ "$_cr_wfail" = "1" ] || [ "$_cr_ok" -eq 0 ]; then
    rm -f "$_cr_out_tmp" 2>/dev/null
    if [ "$_cr_wfail" != "1" ]; then
      _clash_log "错误：未从 Clash YAML 生成任何规则"
    fi
    return 1
  fi
  # DEST 语义：整组替换（订阅规则文件随订阅更新整体替换，避免重复累积）
  if [ "$_cr_write" = "1" ]; then
    if ! mv -f "$_cr_out_tmp" "$_cr_dest" 2>/dev/null; then
      rm -f "$_cr_out_tmp" 2>/dev/null
      _clash_log "错误：规则文件落盘失败（$_cr_dest）"
      return 1
    fi
  fi
  _clash_log "Clash 规则导入完成：生成 $_cr_ok 条，跳过 $_cr_skip 条，忽略 $_cr_ignore 条"
  return 0
}
