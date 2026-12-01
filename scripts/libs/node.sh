#!/bin/sh
# LanBridge - 节点导入/存储/outbound JSON 生成库
# ---------------------------------------------------------------------------
# 纯 POSIX sh（BusyBox ash 兼容），仅依赖 awk/sed/tr 与 uri.sh；不依赖 jq/python。
#
# 对外函数：
#   node_import_uri URI [SOURCE]      解析 vmess/vless/trojan/ss/socks/http URI，
#                                     落盘 $NODE_DIR/<id>.conf，stdout 输出新节点 id
#   node_import_xray_json FILE [SRC]  从完整 Xray 配置提取 outbounds（白名单协议），
#                                     落盘 <id>.json（原始片段）+ <id>.conf（元数据），
#                                     stdout 每行输出一个导入的 id
#   node_outbound_json ID             stdout 输出该节点的 Xray outbound JSON（单行），
#                                     tag=node_<id>；错误走 logger，不污染 stdout
#   node_delete ID                    删除节点文件并清理 active_node
#   node_validate ID                  0=有效；失败时 stdout 输出中文原因
#
# 存储格式（见 docs/dev/INTERFACES.md 第 2 节）：key='value'，值经 sanitize 与单引号转义，
# 可安全 `.` source。Xray JSON 导入节点额外保存 <id>.json 原始 outbound 片段。
#
# 约定：
# - 不 exit；函数失败 return 非 0 并 logger 中文提示。
# - 所有外部输入（URI 字段、节点名、source、tag）写盘前经 _node_sanitize() 处理。
# - 生成 outbound 时不硬编码 mark；仅当环境变量 NODE_MARK_DEC（或兼容 MARK_DEC）为
#   十进制数字时输出 streamSettings.sockopt.mark。
# - Xray 26.3.27 实测：旧键 network/tlsSettings/publicKey 仍被接受；tlsSettings
#   allowInsecure=true 已被移除（-test 失败），因此绝不输出 true，node_skip_cert=1
#   仅保留字段并 logger 提示；h2/http 传输已移除（迁移 xhttp），生成时报错；
#   mKCP header/seed 已移除，仅输出基础 kcpSettings。
# ---------------------------------------------------------------------------

# 内部：初始化节点目录（NODE_DIR 优先，其次 $CRASHDIR/configs/nodes）
_node_init_paths() {
  if [ -n "${NODE_DIR:-}" ]; then
    _node_dir=$NODE_DIR
  elif [ -n "${CRASHDIR:-}" ]; then
    _node_dir=$CRASHDIR/configs/nodes
  else
    _node_dir=./configs/nodes
  fi
}

# 内部：中文日志（优先 common.sh 的 logger 函数/系统 logger，否则 stderr）
_node_log() {
  if command -v logger >/dev/null 2>&1; then
    logger "[node] $1" 2>/dev/null || printf '%s\n' "[node] $1" >&2
  else
    printf '%s\n' "[node] $1" >&2
  fi
}

# 内部：小写
_node_lc() {
  printf '%s' "$1" | tr 'A-Z' 'a-z'
}

# 内部：ON/1/true -> 1，其余 -> 0
_node_flag() {
  case $(_node_lc "$1") in
    1|on|true|yes) printf '1' ;;
    *) printf '0' ;;
  esac
}

# 内部：取无符号十进制（剥离前导 0，避免 JSON 前导零非法）；失败 return 1
_node_uint() {
  _nu=$1
  case $_nu in
    ''|*[!0-9]*) return 1 ;;
  esac
  while [ ${#_nu} -gt 1 ] && [ "${_nu#0}" != "$_nu" ]; do
    _nu=${_nu#0}
  done
  printf '%s' "$_nu"
  return 0
}

# 内部：sanitize（去换行/反引号/$()/${，单引号替换为 ’）。
# 优先使用 common.sh 的 sanitize_value（保证与 store.sh 的 conf_get 往返一致）；
# 未加载 common.sh 时用语义一致的内置实现，使本库可独立测试。
_node_sanitize() {
  if command -v sanitize_value >/dev/null 2>&1; then
    sanitize_value "$1"
    return 0
  fi
  printf '%s' "$1" | tr -d '\r\n' |
    sed -e "s/'/’/g" -e 's/`//g' -e 's/[$](//g' -e 's/[$][{]//g' |
    cut -c1-512
}

# 内部：JSON 字符串转义（不含外层引号）
_node_esc() {
  printf '%s' "$1" | tr -d '\r\n' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g'
}

# 内部：单引号安全引用（用于 conf 值）
_node_sq() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# 内部：输出 key='sanitized value' 行；空值不写
_node_kv() {
  [ -n "$2" ] || return 0
  _kv_s=$(_node_sanitize "$2")
  [ -n "$_kv_s" ] || return 0
  printf "%s=%s\n" "$1" "$(_node_sq "$_kv_s")"
}

# 内部：生成下一个可用节点 id（优先 common.sh 的 gen_id，否则内置扫描）
_node_gen_id() {
  _node_init_paths
  if command -v gen_id >/dev/null 2>&1; then
    _ng_id=$(gen_id "$_node_dir" n 2>/dev/null) || _ng_id=
    if [ -n "$_ng_id" ]; then
      printf '%s\n' "$_ng_id"
      return 0
    fi
  fi
  _ng_i=1
  while [ -e "$_node_dir/n$_ng_i.conf" ] || [ -e "$_node_dir/n$_ng_i.json" ]; do
    _ng_i=$((_ng_i + 1))
    if [ "$_ng_i" -gt 9999 ]; then
      return 1
    fi
  done
  printf 'n%s\n' "$_ng_i"
  return 0
}

# 内部：拼接 URI 各部分 -> _sp_body（scheme:// 之后、?/# 之前）、_sp_query、_sp_frag
_node_split_uri() {
  _sp_s=$1
  case $_sp_s in
    *://*) _sp_body=${_sp_s#*://} ;;
    *) _sp_body=$_sp_s ;;
  esac
  case $_sp_body in
    *\#*)
      _sp_frag=${_sp_body#*\#}
      _sp_body=${_sp_body%%\#*}
      ;;
    *) _sp_frag= ;;
  esac
  case $_sp_body in
    *\?*)
      _sp_query=${_sp_body#*\?}
      _sp_body=${_sp_body%%\?*}
      ;;
    *) _sp_query= ;;
  esac
}

# 内部：拆分 userinfo@hostport -> _sa_user、_sa_hostport（去尾部 /）
_node_split_authority() {
  _sa_s=$1
  case $_sa_s in
    *@*)
      _sa_user=${_sa_s%@*}
      _sa_hostport=${_sa_s##*@}
      ;;
    *)
      _sa_user=
      _sa_hostport=$_sa_s
      ;;
  esac
  case $_sa_hostport in
    */) _sa_hostport=${_sa_hostport%/} ;;
  esac
}

# 内部：解析 hostport 并写入 NODE_ADDR/NODE_PORT
_node_apply_hostport() {
  _ah_hp=$(parse_hostport "$1") || return 1
  NODE_ADDR=${_ah_hp%% *}
  NODE_PORT=${_ah_hp##* }
  [ -n "$NODE_ADDR" ] || return 1
  return 0
}

# 内部：URL query 取值（不存在时输出空）
_node_qv() {
  kv_get "${_sp_query:-}" "$1" 2>/dev/null || true
}

# 内部：传输类型归一化
_node_net_norm() {
  _nn=$(_node_lc "$1")
  case $_nn in
    ''|tcp|raw) printf 'tcp' ;;
    ws|websocket) printf 'ws' ;;
    grpc) printf 'grpc' ;;
    httpupgrade) printf 'httpupgrade' ;;
    xhttp) printf 'xhttp' ;;
    kcp|mkcp) printf 'kcp' ;;
    h2|http) printf 'h2' ;;
    *) printf '%s' "$_nn" ;;
  esac
}

# 内部：传输安全归一化
_node_sec_norm() {
  _sn=$(_node_lc "$1")
  case $_sn in
    ''|none) printf 'none' ;;
    tls|xtls) printf 'tls' ;;
    reality) printf 'reality' ;;
    *) printf '%s' "$_sn" ;;
  esac
}

# 内部：重置导入用全局字段
_node_reset() {
  NODE_ID=
  NODE_NAME=
  NODE_TYPE=
  NODE_ADDR=
  NODE_PORT=
  NODE_UUID=
  NODE_ALTER_ID=
  NODE_VMESS_SECURITY=
  NODE_PASSWORD=
  NODE_USERNAME=
  NODE_METHOD=
  NODE_FLOW=
  NODE_NETWORK=tcp
  NODE_PATH=
  NODE_HOST=
  NODE_SERVICE_NAME=
  NODE_HEADER_TYPE=
  NODE_EARLY_DATA=
  NODE_SECURITY=none
  NODE_SNI=
  NODE_ALPN=
  NODE_FP=
  NODE_PBK=
  NODE_SID=
  NODE_SPX=
  NODE_SKIP_CERT=
  NODE_MODE=
  NODE_GRPC_MULTI=
  NODE_SOURCE=manual
  NODE_REMARK=
  NODE_GROUP=default
}

# 内部：从 fragment 补默认名字；ws path 里的 ?ed=N 拆成早期数据
_node_finish_parse() {
  if [ -z "${NODE_NAME:-}" ] && [ -n "${_sp_frag:-}" ]; then
    NODE_NAME=$(url_decode "$_sp_frag")
  fi
  if [ -z "${NODE_NAME:-}" ]; then
    NODE_NAME="${NODE_ADDR:-}:${NODE_PORT:-}"
  fi
  [ -n "${NODE_GROUP:-}" ] || NODE_GROUP=default
  if [ "${NODE_NETWORK:-}" = ws ] && [ -n "${NODE_PATH:-}" ]; then
    case $NODE_PATH in
      *\?*)
        _fp_sub=${NODE_PATH#*\?}
        NODE_PATH=${NODE_PATH%%\?*}
        [ -n "$NODE_PATH" ] || NODE_PATH=/
        if [ -z "${NODE_EARLY_DATA:-}" ]; then
          _fp_ed=$(kv_get "$_fp_sub" ed 2>/dev/null) || _fp_ed=
          if [ -n "$_fp_ed" ]; then
            NODE_EARLY_DATA=$_fp_ed
          fi
        fi
        ;;
    esac
  fi
  return 0
}

# 内部：解析成功后校验必填字段（宽松版：允许 h2 入库，生成/validate 时才拒绝）
_node_import_check() {
  case ${NODE_TYPE:-} in
    vmess|vless|trojan|shadowsocks|socks|http) ;;
    *)
      _node_log "错误：节点类型缺失或不受支持（${NODE_TYPE:-}）"
      return 1
      ;;
  esac
  [ -n "${NODE_ADDR:-}" ] || {
    _node_log "错误：节点地址为空"
    return 1
  }
  _ic_port=$(_node_uint "${NODE_PORT:-}") || {
    _node_log "错误：节点端口不是数字（${NODE_PORT:-}）"
    return 1
  }
  if [ "$_ic_port" -lt 1 ] || [ "$_ic_port" -gt 65535 ]; then
    _node_log "错误：节点端口超出范围（$_ic_port）"
    return 1
  fi
  NODE_PORT=$_ic_port
  case ${NODE_NETWORK:-tcp} in
    tcp|ws|grpc|httpupgrade|xhttp|kcp|h2) ;;
    *)
      _node_log "错误：不支持的传输类型（${NODE_NETWORK}）"
      return 1
      ;;
  esac
  case ${NODE_SECURITY:-none} in
    none|tls|reality) ;;
    *)
      _node_log "错误：不支持的传输安全类型（${NODE_SECURITY}）"
      return 1
      ;;
  esac
  if [ "${NODE_SECURITY:-none}" = reality ] && [ -z "${NODE_PBK:-}" ]; then
    _node_log "错误：REALITY 节点缺少 pbk（publicKey）"
    return 1
  fi
  case ${NODE_TYPE} in
    vmess)
      [ -n "${NODE_UUID:-}" ] || {
        _node_log "错误：vmess 节点缺少 UUID"
        return 1
      }
      _ic_aid=$(_node_uint "${NODE_ALTER_ID:-0}") || _ic_aid=0
      NODE_ALTER_ID=$_ic_aid
      [ -n "${NODE_VMESS_SECURITY:-}" ] || NODE_VMESS_SECURITY=auto
      ;;
    vless)
      [ -n "${NODE_UUID:-}" ] || {
        _node_log "错误：vless 节点缺少 UUID"
        return 1
      }
      ;;
    trojan)
      [ -n "${NODE_PASSWORD:-}" ] || {
        _node_log "错误：trojan 节点缺少密码"
        return 1
      }
      ;;
    shadowsocks)
      [ -n "${NODE_METHOD:-}" ] || {
        _node_log "错误：shadowsocks 节点缺少加密方法"
        return 1
      }
      ;;
  esac
  return 0
}

# 内部：原子写节点 conf（使用当前 NODE_* 全局字段）
_node_write_conf_file() {
  _node_init_paths
  _wd_id_s=$(_node_sanitize "$1")
  case $_wd_id_s in
    ''|*[!A-Za-z0-9_-]*)
      _node_log "错误：非法节点 id（$1）"
      return 1
      ;;
  esac
  mkdir -p "$_node_dir" 2>/dev/null || {
    _node_log "错误：无法创建节点目录（$_node_dir）"
    return 1
  }
  _wd_tmp="$_node_dir/.${_wd_id_s}.conf.tmp.$$"
  {
    printf "node_id=%s\n" "$(_node_sq "$_wd_id_s")"
    _node_kv node_name "${NODE_NAME:-}"
    _node_kv node_type "${NODE_TYPE:-}"
    _node_kv node_addr "${NODE_ADDR:-}"
    _node_kv node_port "${NODE_PORT:-}"
    _node_kv node_uuid "${NODE_UUID:-}"
    _node_kv node_alter_id "${NODE_ALTER_ID:-}"
    _node_kv node_vmess_security "${NODE_VMESS_SECURITY:-}"
    _node_kv node_password "${NODE_PASSWORD:-}"
    _node_kv node_username "${NODE_USERNAME:-}"
    _node_kv node_method "${NODE_METHOD:-}"
    _node_kv node_flow "${NODE_FLOW:-}"
    _node_kv node_network "${NODE_NETWORK:-}"
    _node_kv node_path "${NODE_PATH:-}"
    _node_kv node_host "${NODE_HOST:-}"
    _node_kv node_service_name "${NODE_SERVICE_NAME:-}"
    _node_kv node_header_type "${NODE_HEADER_TYPE:-}"
    _node_kv node_early_data "${NODE_EARLY_DATA:-}"
    _node_kv node_security "${NODE_SECURITY:-}"
    _node_kv node_sni "${NODE_SNI:-}"
    _node_kv node_alpn "${NODE_ALPN:-}"
    _node_kv node_fp "${NODE_FP:-}"
    _node_kv node_pbk "${NODE_PBK:-}"
    _node_kv node_sid "${NODE_SID:-}"
    _node_kv node_spx "${NODE_SPX:-}"
    _node_kv node_skip_cert "${NODE_SKIP_CERT:-}"
    _node_kv node_mode "${NODE_MODE:-}"
    _node_kv node_grpc_multi "${NODE_GRPC_MULTI:-}"
    _node_kv node_source "${NODE_SOURCE:-}"
    _node_kv node_remark "${NODE_REMARK:-}"
    _node_kv node_group "${NODE_GROUP:-}"
  } >"$_wd_tmp" || {
    rm -f "$_wd_tmp" 2>/dev/null
    _node_log "错误：节点配置写入失败（$1）"
    return 1
  }
  mv -f "$_wd_tmp" "$_node_dir/$_wd_id_s.conf" || {
    rm -f "$_wd_tmp" 2>/dev/null
    _node_log "错误：节点配置落盘失败（$1）"
    return 1
  }
  chmod 600 "$_node_dir/$_wd_id_s.conf" 2>/dev/null
  return 0
}

# ===========================================================================
# vmess://BASE64(JSON) 解析
# 字段顺序（固定输出行号）：1 v, 2 ps, 3 add, 4 port, 5 id, 6 aid, 7 scy,
# 8 net, 9 type, 10 host, 11 path, 12 tls, 13 sni, 14 alpn, 15 fp；第 16 行 END。
# 兼容：无 padding/URL-safe base64、\\/ 转义、缺失字段、旧版 aid、scy/security 别名。
# ===========================================================================
_node_vmess_fields() {
  printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { S = "" }
    { if (NR > 1) S = S "\n"; S = S $0 }
    function readstr(   o, ch, nx, u, v) {
      I++
      o = ""
      while (I <= N) {
        ch = substr(S, I, 1)
        if (ch == "\\") {
          nx = substr(S, I + 1, 1)
          I += 2
          if (nx == "\"") o = o "\""
          else if (nx == "\\") o = o "\\"
          else if (nx == "/") o = o "/"
          else if (nx == "n" || nx == "r" || nx == "t" || nx == "b" || nx == "f") o = o " "
          else if (nx == "u") {
            u = substr(S, I, 4)
            I += 4
            v = hex4(u)
            if (v >= 32 && v < 127) o = o sprintf("%c", v)
            else o = o "\\u" u
          } else o = o nx
          continue
        }
        if (ch == "\"") { I++; return o }
        o = o ch
        I++
      }
      return o
    }
    function hex4(u,   i, v, d) {
      v = 0
      for (i = 1; i <= 4; i++) {
        d = index("0123456789abcdef", tolower(substr(u, i, 1))) - 1
        if (d < 0) return -1
        v = v * 16 + d
      }
      return v
    }
    function skipws(   c) {
      while (I <= N) {
        c = substr(S, I, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") I++
        else return
      }
    }
    function readtoken(   st, c) {
      st = I
      while (I <= N) {
        c = substr(S, I, 1)
        if (c == "," || c == "}" || c == "]" || c == " " || c == "\t" || c == "\n" || c == "\r") break
        I++
      }
      return substr(S, st, I - st)
    }
    function skipvalue(   c, d, instr) {
      c = substr(S, I, 1)
      if (c == "\"") { readstr(); return }
      if (c == "{" || c == "[") {
        d = 0
        instr = 0
        while (I <= N) {
          c = substr(S, I, 1)
          if (instr) {
            if (c == "\\") I += 2
            else { if (c == "\"") instr = 0; I++ }
            continue
          }
          if (c == "\"") { instr = 1; I++; continue }
          if (c == "{" || c == "[") d++
          else if (c == "}" || c == "]") {
            d--
            I++
            if (d == 0) return
            continue
          }
          I++
        }
        return
      }
      readtoken()
      return
    }
    END {
      N = length(S)
      I = index(S, "{")
      if (I == 0) exit 1
      I++
      while (I <= N) {
        skipws()
        if (I > N) break
        c = substr(S, I, 1)
        if (c == "}") break
        if (c == ",") { I++; continue }
        if (c != "\"") { I++; continue }
        key = readstr()
        skipws()
        if (substr(S, I, 1) == ":") I++
        skipws()
        c = substr(S, I, 1)
        if (c == "\"") { val = readstr() }
        else if (c == "{" || c == "[") { skipvalue(); continue }
        else { val = readtoken() }
        if (!(key in gv)) gv[key] = val
      }
      if (!("scy" in gv) && ("security" in gv)) gv["scy"] = gv["security"]
      if (!("aid" in gv) && ("alterId" in gv)) gv["aid"] = gv["alterId"]
      if (!("add" in gv) && ("address" in gv)) gv["add"] = gv["address"]
      printf "%s\n", gv["v"]
      printf "%s\n", gv["ps"]
      printf "%s\n", gv["add"]
      printf "%s\n", gv["port"]
      printf "%s\n", gv["id"]
      printf "%s\n", gv["aid"]
      printf "%s\n", gv["scy"]
      printf "%s\n", gv["net"]
      printf "%s\n", gv["type"]
      printf "%s\n", gv["host"]
      printf "%s\n", gv["path"]
      printf "%s\n", gv["tls"]
      printf "%s\n", gv["sni"]
      printf "%s\n", gv["alpn"]
      printf "%s\n", gv["fp"]
      printf "END\n"
    }'
}

# 内部：取 _node_vmess_fields 输出的第 N 行
_node_vmess_line() {
  printf '%s\n' "$_vm_out" | LC_ALL=C sed -n "$1p"
}

# 内部：解析 vmess://
_node_parse_vmess() {
  _node_split_uri "$1"
  _vm_b64=${_sp_body:-}
  if [ -z "$_vm_b64" ]; then
    _node_log "错误：vmess URI 缺少 base64 内容"
    return 1
  fi
  _vm_json=$(b64_decode "$_vm_b64") || {
    _node_log "错误：vmess base64 解码失败"
    return 1
  }
  if [ -z "$_vm_json" ]; then
    _node_log "错误：vmess base64 解码结果为空"
    return 1
  fi
  _vm_out=$(_node_vmess_fields "$_vm_json") || {
    _node_log "错误：vmess JSON 解析失败（不是合法 JSON 对象）"
    return 1
  }
  NODE_TYPE=vmess
  NODE_ADDR=$(_node_vmess_line 3)
  NODE_PORT=$(_node_vmess_line 4)
  NODE_UUID=$(_node_vmess_line 5)
  _vm_aid=$(_node_vmess_line 6)
  _vm_scy=$(_node_vmess_line 7)
  _vm_net=$(_node_vmess_line 8)
  _vm_type=$(_node_vmess_line 9)
  NODE_HOST=$(_node_vmess_line 10)
  NODE_PATH=$(_node_vmess_line 11)
  _vm_tls=$(_node_vmess_line 12)
  NODE_SNI=$(_node_vmess_line 13)
  NODE_ALPN=$(_node_vmess_line 14)
  NODE_FP=$(_node_vmess_line 15)
  NODE_ALTER_ID=$(_node_uint "$_vm_aid") || NODE_ALTER_ID=0
  [ -n "$_vm_scy" ] || _vm_scy=auto
  NODE_VMESS_SECURITY=$_vm_scy
  NODE_NETWORK=$(_node_net_norm "$_vm_net")
  NODE_HEADER_TYPE=$(_node_lc "$_vm_type")
  NODE_SECURITY=$(_node_sec_norm "$_vm_tls")
  NODE_NAME=$(_node_vmess_line 2)
  return 0
}

# ===========================================================================
# vless://uuid@host:port?query#name
# ===========================================================================
_node_parse_vless() {
  _node_split_uri "$1"
  _node_split_authority "${_sp_body:-}"
  if [ -z "${_sa_user:-}" ]; then
    _node_log "错误：vless URI 缺少 UUID"
    return 1
  fi
  NODE_UUID=$(url_decode "$_sa_user")
  _node_apply_hostport "${_sa_hostport:-}" || {
    _node_log "错误：vless URI 地址/端口缺失或非法"
    return 1
  }
  NODE_TYPE=vless
  NODE_NETWORK=$(_node_net_norm "$(_node_qv type)")
  NODE_SECURITY=$(_node_sec_norm "$(_node_qv security)")
  NODE_FLOW=$(_node_qv flow)
  NODE_SNI=$(_node_qv sni)
  NODE_FP=$(_node_qv fp)
  NODE_ALPN=$(_node_qv alpn)
  NODE_PBK=$(_node_qv pbk)
  NODE_SID=$(_node_qv sid)
  NODE_SPX=$(_node_qv spx)
  NODE_HOST=$(_node_qv host)
  NODE_PATH=$(_node_qv path)
  NODE_SERVICE_NAME=$(_node_qv serviceName)
  if [ -z "$NODE_SERVICE_NAME" ]; then
    NODE_SERVICE_NAME=$(_node_qv service)
  fi
  NODE_HEADER_TYPE=$(_node_lc "$(_node_qv headerType)")
  NODE_EARLY_DATA=$(_node_qv ed)
  case "$(_node_flag "$(_node_qv allowInsecure)")$(_node_flag "$(_node_qv insecure)")" in
    *1*) NODE_SKIP_CERT=1 ;;
  esac
  case $NODE_NETWORK in
    grpc)
      if [ "$(_node_lc "$(_node_qv mode)")" = "multi" ]; then
        NODE_GRPC_MULTI=1
      fi
      ;;
    xhttp)
      NODE_MODE=$(_node_qv mode)
      if [ -n "$(_node_qv extra)" ]; then
        _node_log "提示：xhttp 的 extra 参数暂不支持，已忽略"
      fi
      ;;
  esac
  return 0
}

# ===========================================================================
# trojan://password@host:port?query#name
# ===========================================================================
_node_parse_trojan() {
  _node_split_uri "$1"
  _node_split_authority "${_sp_body:-}"
  if [ -z "${_sa_user:-}" ]; then
    _node_log "错误：trojan URI 缺少密码"
    return 1
  fi
  NODE_PASSWORD=$(url_decode "$_sa_user")
  _node_apply_hostport "${_sa_hostport:-}" || {
    _node_log "错误：trojan URI 地址/端口缺失或非法"
    return 1
  }
  NODE_TYPE=trojan
  _tr_sec=$(_node_qv security)
  if [ -n "$_tr_sec" ]; then
    NODE_SECURITY=$(_node_sec_norm "$_tr_sec")
  else
    NODE_SECURITY=tls
  fi
  NODE_NETWORK=$(_node_net_norm "$(_node_qv type)")
  NODE_SNI=$(_node_qv sni)
  NODE_FP=$(_node_qv fp)
  NODE_ALPN=$(_node_qv alpn)
  NODE_PBK=$(_node_qv pbk)
  NODE_SID=$(_node_qv sid)
  NODE_SPX=$(_node_qv spx)
  NODE_HOST=$(_node_qv host)
  NODE_PATH=$(_node_qv path)
  NODE_SERVICE_NAME=$(_node_qv serviceName)
  if [ -z "$NODE_SERVICE_NAME" ]; then
    NODE_SERVICE_NAME=$(_node_qv service)
  fi
  NODE_HEADER_TYPE=$(_node_lc "$(_node_qv headerType)")
  NODE_EARLY_DATA=$(_node_qv ed)
  case "$(_node_flag "$(_node_qv allowInsecure)")$(_node_flag "$(_node_qv insecure)")" in
    *1*) NODE_SKIP_CERT=1 ;;
  esac
  case $NODE_NETWORK in
    grpc)
      if [ "$(_node_lc "$(_node_qv mode)")" = "multi" ]; then
        NODE_GRPC_MULTI=1
      fi
      ;;
    xhttp)
      NODE_MODE=$(_node_qv mode)
      ;;
  esac
  return 0
}

# ===========================================================================
# ss:// 两种格式：
#   SIP002: ss://BASE64(method:password)@host:port?plugin=..#name
#           （也支持 userinfo 为 URL 编码的明文 method:password）
#   旧式:   ss://BASE64(method:password@host:port)#name
# plugin 不支持：提示后仅导入基础参数。
# ===========================================================================
_node_parse_ss() {
  _node_split_uri "$1"
  _ss_body=${_sp_body:-}
  if [ -z "$_ss_body" ]; then
    _node_log "错误：ss URI 内容为空"
    return 1
  fi
  _ss_userinfo=
  _ss_hostport=
  case $_ss_body in
    *@*)
      # SIP002：userinfo@host:port
      _ss_userinfo=${_ss_body%@*}
      _ss_hostport=${_ss_body##*@}
      case $_ss_hostport in
        */) _ss_hostport=${_ss_hostport%/} ;;
      esac
      _ss_user_dec=$(url_decode "$_ss_userinfo")
      case $_ss_user_dec in
        *:*)
          _ss_up=$_ss_user_dec
          ;;
        *)
          _ss_up=$(b64_decode "$_ss_user_dec") || {
            _node_log "错误：ss SIP002 userinfo base64 解码失败"
            return 1
          }
          ;;
      esac
      _node_apply_hostport "$_ss_hostport" || {
        _node_log "错误：ss URI 地址/端口缺失或非法"
        return 1
      }
      ;;
    *)
      # 旧式：整个 body 为 base64
      _ss_dec=$(b64_decode "$_ss_body") || {
        _node_log "错误：ss 旧式 URI base64 解码失败"
        return 1
      }
      case $_ss_dec in
        *@*)
          _ss_up=${_ss_dec%@*}
          _ss_hostport=${_ss_dec##*@}
          ;;
        *)
          _node_log "错误：ss URI 解码后缺少 @host:port"
          return 1
          ;;
      esac
      _node_apply_hostport "$_ss_hostport" || {
        _node_log "错误：ss URI 地址/端口缺失或非法"
        return 1
      }
      ;;
  esac
  case $_ss_up in
    *:*) ;;
    *)
      _node_log "错误：ss URI 缺少 method:password"
      return 1
      ;;
  esac
  NODE_TYPE=shadowsocks
  NODE_METHOD=${_ss_up%%:*}
  NODE_PASSWORD=${_ss_up#*:}
  NODE_NETWORK=tcp
  NODE_SECURITY=none
  _ss_plugin=$(_node_qv plugin)
  if [ -n "$_ss_plugin" ]; then
    _node_log "警告：不支持 ss plugin（$_ss_plugin），已忽略插件，仅导入基础参数"
  fi
  return 0
}

# ===========================================================================
# socks:// / socks5:// / socks5h:// [user:pass@]host:port#name
# ===========================================================================
_node_parse_socks() {
  _node_split_uri "$1"
  _node_split_authority "${_sp_body:-}"
  _node_apply_hostport "${_sa_hostport:-}" || {
    _node_log "错误：socks URI 地址/端口缺失或非法"
    return 1
  }
  NODE_TYPE=socks
  NODE_NETWORK=tcp
  NODE_SECURITY=none
  if [ -n "${_sa_user:-}" ]; then
    _sa_user_dec=$(url_decode "$_sa_user")
    case $_sa_user_dec in
      *:*)
        NODE_USERNAME=${_sa_user_dec%%:*}
        NODE_PASSWORD=${_sa_user_dec#*:}
        ;;
      *)
        NODE_USERNAME=$_sa_user_dec
        NODE_PASSWORD=
        ;;
    esac
  fi
  return 0
}

# ===========================================================================
# http:// / https:// [user:pass@]host:port#name
# ===========================================================================
_node_parse_http() {
  _node_split_uri "$1"
  _node_split_authority "${_sp_body:-}"
  _node_apply_hostport "${_sa_hostport:-}" || {
    _node_log "错误：http URI 地址/端口缺失或非法"
    return 1
  }
  NODE_TYPE=http
  NODE_NETWORK=tcp
  NODE_SECURITY=none
  NODE_SNI=$(_node_qv sni)
  NODE_FP=$(_node_qv fp)
  NODE_ALPN=$(_node_qv alpn)
  _ht_sec=$(_node_qv security)
  if [ -n "$_ht_sec" ]; then
    NODE_SECURITY=$(_node_sec_norm "$_ht_sec")
  elif [ "$2" = "https" ]; then
    NODE_SECURITY=tls
  fi
  if [ -n "${_sa_user:-}" ]; then
    _sa_user_dec=$(url_decode "$_sa_user")
    case $_sa_user_dec in
      *:*)
        NODE_USERNAME=${_sa_user_dec%%:*}
        NODE_PASSWORD=${_sa_user_dec#*:}
        ;;
      *)
        NODE_USERNAME=$_sa_user_dec
        NODE_PASSWORD=
        ;;
    esac
  fi
  return 0
}

# ===========================================================================
# 对外：node_import_uri URI [SOURCE]
# 成功 stdout 输出节点 id；失败 return 1（提示走 logger）。
# ===========================================================================
node_import_uri() {
  _node_init_paths
  _imp_uri=$1
  _imp_source=${2:-manual}
  case $_imp_uri in
    *://*) ;;
    *)
      _node_log "错误：无效的节点 URI（缺少 scheme://）"
      return 1
      ;;
  esac
  _imp_scheme=$(printf '%s' "${_imp_uri%%://*}" | tr 'A-Z' 'a-z')
  _node_reset
  NODE_SOURCE=$(_node_sanitize "$_imp_source")
  [ -n "$NODE_SOURCE" ] || NODE_SOURCE=manual
  case $_imp_scheme in
    vmess) _node_parse_vmess "$_imp_uri" || return 1 ;;
    vless) _node_parse_vless "$_imp_uri" || return 1 ;;
    trojan) _node_parse_trojan "$_imp_uri" || return 1 ;;
    ss) _node_parse_ss "$_imp_uri" || return 1 ;;
    socks|socks5|socks5h) _node_parse_socks "$_imp_uri" "$_imp_scheme" || return 1 ;;
    http|https) _node_parse_http "$_imp_uri" "$_imp_scheme" || return 1 ;;
    *)
      _node_log "错误：不支持的 URI 协议（支持 vmess/vless/trojan/ss/socks/http）：$_imp_scheme"
      return 1
      ;;
  esac
  _node_finish_parse
  _node_import_check || return 1
  mkdir -p "$_node_dir" 2>/dev/null || {
    _node_log "错误：无法创建节点目录（$_node_dir）"
    return 1
  }
  _imp_id=$(_node_gen_id) || {
    _node_log "错误：生成节点 id 失败"
    return 1
  }
  if [ -z "$_imp_id" ]; then
    _node_log "错误：生成节点 id 为空"
    return 1
  fi
  NODE_ID=$_imp_id
  _node_write_conf_file "$_imp_id" || return 1
  printf '%s\n' "$_imp_id"
  return 0
}

# ===========================================================================
# node_import_xray_json FILE [SOURCE]
# awk 状态机从完整配置中提取 outbounds 数组元素（支持嵌套/转义引号），
# 白名单协议 + 跳过 direct/block/dns；原始片段存 <id>.json，元数据存 <id>.conf。
# ===========================================================================
node_import_xray_json() {
  _node_init_paths
  _ij_file=$1
  _ij_source=${2:-manual}
  if [ -z "$_ij_file" ] || [ ! -r "$_ij_file" ]; then
    _node_log "错误：Xray 配置文件不存在或不可读（${_ij_file:-}）"
    return 1
  fi
  mkdir -p "$_node_dir" 2>/dev/null || {
    _node_log "错误：无法创建节点目录（$_node_dir）"
    return 1
  }
  _ij_tmp="$_node_dir/.import.$$"
  rm -rf "$_ij_tmp" 2>/dev/null
  mkdir -p "$_ij_tmp" 2>/dev/null || {
    _node_log "错误：无法创建临时目录（$_ij_tmp）"
    return 1
  }
  _ij_meta="$_ij_tmp/meta.txt"
  awk '
    BEGIN { S = "" }
    { if (NR > 1) S = S "\n"; S = S $0 }
    function skipws(   c) {
      while (I <= N) {
        c = substr(S, I, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") I++
        else return
      }
    }
    function readstr(   o, ch) {
      I++
      o = ""
      while (I <= N) {
        ch = substr(S, I, 1)
        if (ch == "\\") { o = o ch substr(S, I + 1, 1); I += 2; continue }
        if (ch == "\"") { I++; return o }
        o = o ch
        I++
      }
      return o
    }
    function readtoken(   st, ch) {
      st = I
      while (I <= N) {
        ch = substr(S, I, 1)
        if (ch == "," || ch == "}" || ch == "]" || ch == " " || ch == "\t" || ch == "\n" || ch == "\r") break
        I++
      }
      return substr(S, st, I - st)
    }
    function skipvalue(   c, d, instr) {
      c = substr(S, I, 1)
      if (c == "\"") { readstr(); return }
      if (c == "{" || c == "[") {
        d = 0
        instr = 0
        while (I <= N) {
          c = substr(S, I, 1)
          if (instr) {
            if (c == "\\") I += 2
            else { if (c == "\"") instr = 0; I++ }
            continue
          }
          if (c == "\"") { instr = 1; I++; continue }
          if (c == "{" || c == "[") d++
          else if (c == "}" || c == "]") {
            d--
            I++
            if (d == 0) return
            continue
          }
          I++
        }
        return
      }
      readtoken()
      return
    }
    function hex4(u,   i, v, d) {
      v = 0
      for (i = 1; i <= 4; i++) {
        d = index("0123456789abcdef", tolower(substr(u, i, 1))) - 1
        if (d < 0) return -1
        v = v * 16 + d
      }
      return v
    }
    function unesc(str,   o, i, n, ch, nx, u, v) {
      o = ""
      n = length(str)
      for (i = 1; i <= n; i++) {
        ch = substr(str, i, 1)
        if (ch != "\\") { o = o ch; continue }
        nx = substr(str, i + 1, 1)
        i++
        if (nx == "n" || nx == "r" || nx == "t") o = o " "
        else if (nx == "b" || nx == "f") o = o ""
        else if (nx == "u") {
          u = substr(str, i + 1, 4)
          i += 4
          v = hex4(u)
          if (v >= 32 && v < 127) o = o sprintf("%c", v)
          else o = o "\\u" u
        } else o = o nx
      }
      return o
    }
    # 元素内部的顶层标量字段（protocol/tag）
    function xskipws(   c) {
      while (XI <= XN) {
        c = substr(X, XI, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") XI++
        else return
      }
    }
    function xreadstr(   o, ch, nx) {
      XI++
      o = ""
      while (XI <= XN) {
        ch = substr(X, XI, 1)
        if (ch == "\\") { nx = substr(X, XI + 1, 1); o = o nx; XI += 2; continue }
        if (ch == "\"") { XI++; return o }
        o = o ch
        XI++
      }
      return o
    }
    function xreadtoken(   st, ch) {
      st = XI
      while (XI <= XN) {
        ch = substr(X, XI, 1)
        if (ch == "," || ch == "}" || ch == "]" || ch == " " || ch == "\t" || ch == "\n" || ch == "\r") break
        XI++
      }
      return substr(X, st, XI - st)
    }
    function xskipobj(   c, d, instr) {
      c = substr(X, XI, 1)
      if (c == "\"") { xreadstr(); return }
      if (c == "{" || c == "[") {
        d = 0
        instr = 0
        while (XI <= XN) {
          c = substr(X, XI, 1)
          if (instr) {
            if (c == "\\") XI += 2
            else { if (c == "\"") instr = 0; XI++ }
            continue
          }
          if (c == "\"") { instr = 1; XI++; continue }
          if (c == "{" || c == "[") d++
          else if (c == "}" || c == "]") {
            d--
            XI++
            if (d == 0) return
            continue
          }
          XI++
        }
        return
      }
      xreadtoken()
      return
    }
    function top_scalar(str, key,   want, k, c, v) {
      X = str
      XN = length(str)
      XI = index(str, "{")
      if (XI == 0) return ""
      XI++
      want = 1
      while (XI <= XN) {
        xskipws()
        if (XI > XN) break
        c = substr(X, XI, 1)
        if (c == "}") break
        if (c == ",") { XI++; want = 1; continue }
        if (!want) { XI++; continue }
        if (c != "\"") { XI++; continue }
        k = xreadstr()
        xskipws()
        if (substr(X, XI, 1) == ":") XI++
        xskipws()
        c = substr(X, XI, 1)
        if (c == "\"") {
          v = xreadstr()
          if (k == key) return v
          want = 0
          continue
        }
        if (c == "{" || c == "[") { xskipobj(); want = 0; continue }
        v = xreadtoken()
        if (k == key) return v
        want = 0
      }
      return ""
    }
    # 任意深度首次出现的标量字段（address/port 位于 settings 内部）
    function deep_scalar(str, key,   ii, nn, ch, ch2, k, val, esc, j, m, c, s) {
      s = str
      nn = length(str)
      ii = 1
      while (ii <= nn) {
        ch = substr(s, ii, 1)
        if (ch == "\\") { ii += 2; continue }
        if (ch != "\"") { ii++; continue }
        j = ii + 1
        k = ""
        esc = 0
        while (j <= nn) {
          ch2 = substr(s, j, 1)
          if (esc) { k = k ch2; esc = 0; j++; continue }
          if (ch2 == "\\") { esc = 1; j++; continue }
          if (ch2 == "\"") { j++; break }
          k = k ch2
          j++
        }
        m = j
        while (m <= nn && index(" \t\r\n", substr(s, m, 1)) > 0) m++
        if (substr(s, m, 1) != ":") { ii = j; continue }
        m++
        while (m <= nn && index(" \t\r\n", substr(s, m, 1)) > 0) m++
        c = substr(s, m, 1)
        if (c == "\"") {
          val = ""
          esc = 0
          j = m + 1
          while (j <= nn) {
            ch2 = substr(s, j, 1)
            if (esc) { val = val ch2; esc = 0; j++; continue }
            if (ch2 == "\\") { esc = 1; j++; continue }
            if (ch2 == "\"") { j++; break }
            val = val ch2
            j++
          }
          if (k == key) return val
          ii = j
          continue
        } else if (c == "{" || c == "[") { ii = m; continue }
        else {
          val = ""
          j = m
          while (j <= nn) {
            ch2 = substr(s, j, 1)
            if (index(" \t\r\n,]}", ch2) > 0) break
            val = val ch2
            j++
          }
          if (k == key) return val
          ii = j
          continue
        }
      }
      return ""
    }
    function handle_element(elem,   proto, tag, addr, port, net, sec) {
      proto = tolower(unesc(top_scalar(elem, "protocol")))
      if (proto != "vmess" && proto != "vless" && proto != "trojan" && proto != "shadowsocks" && proto != "socks" && proto != "http") return
      tag = unesc(top_scalar(elem, "tag"))
      if (tolower(tag) == "direct" || tolower(tag) == "block" || tolower(tag) == "dns") return
      addr = unesc(deep_scalar(elem, "address"))
      port = unesc(deep_scalar(elem, "port"))
      net = unesc(deep_scalar(elem, "network"))
      sec = unesc(deep_scalar(elem, "security"))
      if (net == "") net = "tcp"
      if (sec == "") sec = "none"
      gsub(/[\r\n]+/, " ", elem)
      printf "@@LB_NODE\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n", proto, tag, addr, port, net, sec, elem
    }
    function extract_outbounds(   c, start, d, instr, elem) {
      I++
      while (I <= N) {
        skipws()
        if (I > N) return
        c = substr(S, I, 1)
        if (c == "]") { I++; return }
        if (c == ",") { I++; continue }
        if (c == "{") {
          start = I
          d = 0
          instr = 0
          while (I <= N) {
            c = substr(S, I, 1)
            if (instr) {
              if (c == "\\") I += 2
              else { if (c == "\"") instr = 0; I++ }
              continue
            }
            if (c == "\"") { instr = 1; I++; continue }
            if (c == "{") d++
            else if (c == "}") {
              d--
              I++
              if (d == 0) break
              continue
            }
            I++
          }
          elem = substr(S, start, I - start)
          handle_element(elem)
          continue
        }
        skipvalue()
      }
    }
    END {
      N = length(S)
      I = index(S, "{")
      if (I == 0) exit 2
      I++
      while (I <= N) {
        skipws()
        if (I > N) break
        c = substr(S, I, 1)
        if (c == "}") break
        if (c == ",") { I++; continue }
        if (c != "\"") { I++; continue }
        key = readstr()
        skipws()
        if (substr(S, I, 1) == ":") I++
        skipws()
        if (key == "outbounds") {
          if (substr(S, I, 1) != "[") exit 3
          extract_outbounds()
          break
        }
        skipvalue()
      }
      exit 0
    }' "$_ij_file" >"$_ij_meta" 2>/dev/null
  _ij_rc=$?
  if [ "$_ij_rc" -ne 0 ]; then
    rm -rf "$_ij_tmp" 2>/dev/null
    _node_log "错误：Xray 配置解析失败（文件不是合法 JSON 或缺少 outbounds）"
    return 1
  fi
  _ij_ids=
  _ij_n=0
  while IFS= read -r _ij_line; do
    [ "$_ij_line" = "@@LB_NODE" ] || continue
    IFS= read -r _ij_proto
    IFS= read -r _ij_tag
    IFS= read -r _ij_addr
    IFS= read -r _ij_port
    IFS= read -r _ij_net
    IFS= read -r _ij_sec
    IFS= read -r _ij_json
    if [ -z "$_ij_json" ]; then
      continue
    fi
    _ij_id=$(_node_gen_id) || {
      _node_log "错误：生成节点 id 失败"
      break
    }
    if [ -z "$_ij_id" ]; then
      _node_log "错误：生成节点 id 为空"
      break
    fi
    printf '%s\n' "$_ij_json" >"$_ij_tmp/$_ij_id.json" || {
      _node_log "错误：写入临时 JSON 失败（$_ij_id）"
      continue
    }
    mv -f "$_ij_tmp/$_ij_id.json" "$_node_dir/$_ij_id.json" || {
      _node_log "错误：保存节点 JSON 失败（$_ij_id）"
      continue
    }
    _node_reset
    NODE_ID=$_ij_id
    NODE_TYPE=$_ij_proto
    NODE_NAME=$_ij_tag
    [ -n "$NODE_NAME" ] || NODE_NAME="${_ij_proto}-${_ij_id}"
    NODE_ADDR=$_ij_addr
    NODE_PORT=$_ij_port
    NODE_NETWORK=$(_node_net_norm "$_ij_net")
    NODE_SECURITY=$(_node_sec_norm "$_ij_sec")
    NODE_SOURCE=$(_node_sanitize "$_ij_source")
    [ -n "$NODE_SOURCE" ] || NODE_SOURCE=manual
    if ! _node_write_conf_file "$_ij_id"; then
      rm -f "$_node_dir/$_ij_id.json" 2>/dev/null
      continue
    fi
    _ij_ids="$_ij_ids $_ij_id"
    _ij_n=$((_ij_n + 1))
  done <"$_ij_meta"
  rm -rf "$_ij_tmp" 2>/dev/null
  if [ "$_ij_n" -eq 0 ]; then
    _node_log "错误：配置中未找到可导入的 outbound（协议白名单 vmess/vless/trojan/shadowsocks/socks/http，且跳过 direct/block/dns）"
    return 1
  fi
  for _ij_line in $_ij_ids; do
    printf '%s\n' "$_ij_line"
  done
  return 0
}

# ===========================================================================
# outbound JSON 生成（在 source 了节点 conf 的子 shell 中执行，使用小写 node_* 字段）
# ===========================================================================

# 内部：端口（规范十进制，1-65535）
_node_port_num() {
  _pn=$(_node_uint "${node_port:-}") || return 1
  if [ "$_pn" -lt 1 ] || [ "$_pn" -gt 65535 ]; then
    return 1
  fi
  printf '%s' "$_pn"
  return 0
}

# 内部：mark 十进制（仅 NODE_MARK_DEC/MARK_DEC 非空时返回数值）
_node_mark_dec() {
  _md=${NODE_MARK_DEC:-${MARK_DEC:-}}
  [ -n "$_md" ] || return 0
  case $_md in
    0x*|0X*)
      _md_hex=${_md#0[xX]}
      case $_md_hex in
        ''|*[!0-9A-Fa-f]*) return 1 ;;
      esac
      _md=$((0x$_md_hex))
      ;;
    *[!0-9]*) return 1 ;;
  esac
  _md=$(_node_uint "$_md") || return 1
  printf '%s' "$_md"
  return 0
}

# 内部：tlsSettings（Xray 26.3.27：不输出 allowInsecure=true）
_node_json_tls_settings() {
  _tls_sni=${node_sni:-}
  [ -n "$_tls_sni" ] || _tls_sni=${node_host:-}
  [ -n "$_tls_sni" ] || _tls_sni=${node_addr:-}
  _tls_body="\"serverName\":\"$(_node_esc "$_tls_sni")\""
  case ${node_skip_cert:-0} in
    1|on|ON|true)
      _node_log "提示：节点 ${node_id:-$1} 设置了 skip-cert，但 Xray 26 已移除 allowInsecure，该设置被忽略"
      ;;
  esac
  _tls_alpn=
  for _tls_a in $(printf '%s' "${node_alpn:-}" | tr ',' ' '); do
    [ -n "$_tls_a" ] || continue
    if [ -n "$_tls_alpn" ]; then
      _tls_alpn="$_tls_alpn,"
    fi
    _tls_alpn="$_tls_alpn\"$(_node_esc "$_tls_a")\""
  done
  if [ -n "$_tls_alpn" ]; then
    _tls_body="$_tls_body,\"alpn\":[$_tls_alpn]"
  fi
  if [ -n "${node_fp:-}" ]; then
    _tls_body="$_tls_body,\"fingerprint\":\"$(_node_esc "${node_fp}")\""
  fi
  printf '{%s}' "$_tls_body"
  return 0
}

# 内部：realitySettings（空值不输出；publicKey 用 26.x 仍接受的旧名）
_node_json_reality_settings() {
  _rl_sni=${node_sni:-}
  [ -n "$_rl_sni" ] || _rl_sni=${node_addr:-}
  _rl_pbk=${node_pbk:-}
  if [ -z "$_rl_pbk" ]; then
    _node_log "错误：REALITY 节点缺少 publicKey（pbk）"
    return 1
  fi
  _rl_body="\"serverName\":\"$(_node_esc "$_rl_sni")\""
  if [ -n "${node_fp:-}" ]; then
    _rl_body="$_rl_body,\"fingerprint\":\"$(_node_esc "${node_fp}")\""
  fi
  _rl_body="$_rl_body,\"publicKey\":\"$(_node_esc "$_rl_pbk")\""
  if [ -n "${node_sid:-}" ]; then
    _rl_body="$_rl_body,\"shortId\":\"$(_node_esc "${node_sid}")\""
  fi
  if [ -n "${node_spx:-}" ]; then
    _rl_body="$_rl_body,\"spiderX\":\"$(_node_esc "${node_spx}")\""
  fi
  printf '{%s}' "$_rl_body"
  return 0
}

# 内部：tcpSettings（仅 header.type=http；其他 header 类型忽略）
_node_json_tcp_settings() {
  case ${node_header_type:-none} in
    ''|none) return 0 ;;
    http)
      _tcp_path=${node_path:-}
      [ -n "$_tcp_path" ] || _tcp_path=/
      _tcp_body="\"header\":{\"type\":\"http\",\"request\":{\"path\":[\"$(_node_esc "$_tcp_path")\"]"
      if [ -n "${node_host:-}" ]; then
        _tcp_body="$_tcp_body,\"headers\":{\"Host\":[\"$(_node_esc "${node_host}")\"]}"
      fi
      printf '{%s}}}' "$_tcp_body"
      return 0
      ;;
    *)
      _node_log "提示：TCP header 类型 '${node_header_type}' 不受 Xray 支持，已忽略"
      return 0
      ;;
  esac
}

# 内部：wsSettings（path 默认 /；headers.Host；maxEarlyData）
_node_json_ws_settings() {
  _ws_path=${node_path:-}
  [ -n "$_ws_path" ] || _ws_path=/
  _ws_body="\"path\":\"$(_node_esc "$_ws_path")\""
  if [ -n "${node_host:-}" ]; then
    _ws_body="$_ws_body,\"headers\":{\"Host\":\"$(_node_esc "${node_host}")\"}"
  fi
  if [ -n "${node_early_data:-}" ]; then
    _ws_ed=$(_node_uint "${node_early_data}") || _ws_ed=
    if [ -n "$_ws_ed" ]; then
      _ws_body="$_ws_body,\"maxEarlyData\":$_ws_ed"
    else
      _node_log "提示：ws earlyData 参数非数字（${node_early_data}），已忽略"
    fi
  fi
  printf '{%s}' "$_ws_body"
  return 0
}

# 内部：grpcSettings
_node_json_grpc_settings() {
  _grpc_body="\"serviceName\":\"$(_node_esc "${node_service_name:-}")\""
  case ${node_grpc_multi:-0} in
    1|on|ON|true) _grpc_body="$_grpc_body,\"multiMode\":true" ;;
  esac
  printf '{%s}' "$_grpc_body"
  return 0
}

# 内部：httpupgradeSettings
_node_json_httpupgrade_settings() {
  _hu_path=${node_path:-}
  [ -n "$_hu_path" ] || _hu_path=/
  _hu_body="\"path\":\"$(_node_esc "$_hu_path")\""
  if [ -n "${node_host:-}" ]; then
    _hu_body="$_hu_body,\"host\":\"$(_node_esc "${node_host}")\""
  fi
  printf '{%s}' "$_hu_body"
  return 0
}

# 内部：xhttpSettings（path 默认 /；host；mode 白名单）
_node_json_xhttp_settings() {
  _xh_path=${node_path:-}
  [ -n "$_xh_path" ] || _xh_path=/
  _xh_body="\"path\":\"$(_node_esc "$_xh_path")\""
  if [ -n "${node_host:-}" ]; then
    _xh_body="$_xh_body,\"host\":\"$(_node_esc "${node_host}")\""
  fi
  if [ -n "${node_mode:-}" ]; then
    case $(_node_lc "${node_mode}") in
      auto|packet-up|stream-up|stream-one)
        _xh_body="$_xh_body,\"mode\":\"$(_node_lc "${node_mode}")\""
        ;;
      *)
        _node_log "错误：xhttp mode 非法（${node_mode}），应为 auto/packet-up/stream-up/stream-one"
        return 1
        ;;
    esac
  fi
  printf '{%s}' "$_xh_body"
  return 0
}

# 内部：kcpSettings（Xray 26 已移除 header/seed，仅基础参数）
_node_json_kcp_settings() {
  case ${node_header_type:-none} in
    ''|none) ;;
    *)
      _node_log "提示：mKCP header/seed 已在 Xray 26 移除（finalmask 替代），已忽略 headerType=${node_header_type}"
      ;;
  esac
  printf '{"mtu":1350,"tti":50,"uplinkCapacity":5,"downlinkCapacity":20,"congestion":false,"readBufferSize":1,"writeBufferSize":1}'
  return 0
}

# 内部：完整 streamSettings 片段
_node_json_stream_settings() {
  _ss_net=${node_network:-tcp}
  case $_ss_net in
    ''|none) _ss_net=tcp ;;
  esac
  _ss_sec=${node_security:-none}
  case $_ss_sec in
    '') _ss_sec=none ;;
  esac
  case $_ss_net in
    tcp|ws|grpc|httpupgrade|xhttp|kcp) ;;
    h2|http)
      _node_log "错误：Xray 26 已移除 h2/http 传输，请改用 xhttp 传输"
      return 1
      ;;
    *)
      _node_log "错误：不支持的传输类型（$_ss_net）"
      return 1
      ;;
  esac
  case $_ss_sec in
    none|tls|reality) ;;
    *)
      _node_log "错误：不支持的传输安全类型（$_ss_sec）"
      return 1
      ;;
  esac
  if [ "$_ss_sec" = reality ]; then
    case $_ss_net in
      tcp|grpc|xhttp) ;;
      *)
        _node_log "错误：REALITY 不支持 $_ss_net 传输（仅 tcp/grpc/xhttp）"
        return 1
        ;;
    esac
  fi
  _ss_body="\"network\":\"$_ss_net\",\"security\":\"$_ss_sec\""
  case $_ss_sec in
    tls)
      _ss_add=$(_node_json_tls_settings) || return 1
      _ss_body="$_ss_body,\"tlsSettings\":$_ss_add"
      ;;
    reality)
      _ss_add=$(_node_json_reality_settings) || return 1
      _ss_body="$_ss_body,\"realitySettings\":$_ss_add"
      ;;
  esac
  case $_ss_net in
    tcp)
      _ss_add=$(_node_json_tcp_settings) || return 1
      [ -z "$_ss_add" ] || _ss_body="$_ss_body,\"tcpSettings\":$_ss_add"
      ;;
    ws)
      _ss_add=$(_node_json_ws_settings) || return 1
      _ss_body="$_ss_body,\"wsSettings\":$_ss_add"
      ;;
    grpc)
      _ss_add=$(_node_json_grpc_settings) || return 1
      _ss_body="$_ss_body,\"grpcSettings\":$_ss_add"
      ;;
    httpupgrade)
      _ss_add=$(_node_json_httpupgrade_settings) || return 1
      _ss_body="$_ss_body,\"httpupgradeSettings\":$_ss_add"
      ;;
    xhttp)
      _ss_add=$(_node_json_xhttp_settings) || return 1
      _ss_body="$_ss_body,\"xhttpSettings\":$_ss_add"
      ;;
    kcp)
      _ss_add=$(_node_json_kcp_settings) || return 1
      _ss_body="$_ss_body,\"kcpSettings\":$_ss_add"
      ;;
  esac
  _ss_mark=$(_node_mark_dec) || {
    _node_log "提示：NODE_MARK_DEC 非法（${NODE_MARK_DEC:-}），已忽略 mark"
    _ss_mark=
  }
  if [ -n "$_ss_mark" ]; then
    local _ss_dns=
    if [ "${NODE_DNSPROXY_USE_IP:-}" = 1 ]; then _ss_dns=',"domainStrategy":"UseIP"'; fi
    _ss_body="$_ss_body,\"sockopt\":{\"mark\":$_ss_mark$_ss_dns}"
  fi
  printf '"streamSettings":{%s}' "$_ss_body"
  return 0
}

# 内部：协议 settings 片段
_node_json_proto_settings() {
  case ${node_type:-} in
    vmess)
      [ -n "${node_uuid:-}" ] || {
        _node_log "错误：vmess 节点缺少 UUID"
        return 1
      }
      _ps_sec=${node_vmess_security:-auto}
      case $_ps_sec in
        auto|aes-128-gcm|chacha20-poly1305|none|zero) ;;
        *)
          _node_log "提示：VMess 加密方式 '$_ps_sec' 不被 Xray 26 支持，已改用 auto"
          _ps_sec=auto
          ;;
      esac
      _ps_aid=$(_node_uint "${node_alter_id:-0}") || _ps_aid=0
      printf '"settings":{"vnext":[{"address":"%s","port":%s,"users":[{"id":"%s","alterId":%s,"security":"%s"}]}]}' \
        "$(_node_esc "${node_addr:-}")" "$_pp_port" "$(_node_esc "${node_uuid}")" "$_ps_aid" "$_ps_sec"
      ;;
    vless)
      [ -n "${node_uuid:-}" ] || {
        _node_log "错误：vless 节点缺少 UUID"
        return 1
      }
      _ps_user="\"id\":\"$(_node_esc "${node_uuid}")\",\"encryption\":\"none\""
      case $(_node_lc "${node_flow:-}") in
        '') ;;
        *)
          if [ "${node_network:-tcp}" = tcp ]; then
            case ${node_security:-none} in
              tls|reality) _ps_user="$_ps_user,\"flow\":\"$(_node_esc "${node_flow}")\"" ;;
            esac
          fi
          ;;
      esac
      printf '"settings":{"vnext":[{"address":"%s","port":%s,"users":[{%s}]}]}' \
        "$(_node_esc "${node_addr:-}")" "$_pp_port" "$_ps_user"
      ;;
    trojan)
      [ -n "${node_password:-}" ] || {
        _node_log "错误：trojan 节点缺少密码"
        return 1
      }
      printf '"settings":{"servers":[{"address":"%s","port":%s,"password":"%s"}]}' \
        "$(_node_esc "${node_addr:-}")" "$_pp_port" "$(_node_esc "${node_password}")"
      ;;
    shadowsocks)
      [ -n "${node_method:-}" ] || {
        _node_log "错误：shadowsocks 节点缺少加密方法"
        return 1
      }
      [ -n "${node_password:-}" ] || {
        _node_log "错误：shadowsocks 节点缺少密码"
        return 1
      }
      printf '"settings":{"servers":[{"address":"%s","port":%s,"method":"%s","password":"%s"}]}' \
        "$(_node_esc "${node_addr:-}")" "$_pp_port" "$(_node_esc "${node_method}")" "$(_node_esc "${node_password}")"
      ;;
    socks|http)
      _ps_server="\"address\":\"$(_node_esc "${node_addr:-}")\",\"port\":$_pp_port"
      if [ -n "${node_username:-}" ]; then
        _ps_server="$_ps_server,\"users\":[{\"user\":\"$(_node_esc "${node_username}")\",\"pass\":\"$(_node_esc "${node_password:-}")\"}]"
      fi
      printf '"settings":{"servers":[{%s}]}' "$_ps_server"
      ;;
    *)
      _node_log "错误：不支持的节点类型（${node_type:-}）"
      return 1
      ;;
  esac
  return 0
}

# 内部：在已 source 节点 conf 的子 shell 中生成 outbound JSON
_node_emit_outbound() {
  _eo_id=$1
  [ -n "${node_addr:-}" ] || {
    _node_log "错误：节点地址为空"
    return 1
  }
  _pp_port=$(_node_port_num) || {
    _node_log "错误：节点端口非法（${node_port:-}）"
    return 1
  }
  _eo_proto=$(_node_json_proto_settings) || return 1
  _eo_stream=$(_node_json_stream_settings) || return 1
  printf '{"tag":"node_%s","protocol":"%s",%s,%s}\n' \
    "$_eo_id" "${node_type:-}" "$_eo_proto" "$_eo_stream"
  return 0
}

# 内部：对 Xray JSON 导入节点的原始片段重写 tag 为 node_<id>
_node_emit_raw() {
  _er_id=$1
  _er_file="$_node_dir/$_er_id.json"
  # Xray 26 已移除 h2/http 传输：即使原样导入也在生成时拦截，避免整份配置 -test 失败
  if LC_ALL=C grep -Eq '"network"[[:space:]]*:[[:space:]]*"(h2|http)"' "$_er_file" 2>/dev/null; then
    _node_log "错误：Xray 26 已移除 h2/http 传输，请改用 xhttp（节点 $_er_id）"
    return 1
  fi
  _er_out=$(awk -v ID="$_er_id" '
    BEGIN { S = "" }
    { if (NR > 1) S = S "\n"; S = S $0 }
    function rskipws(   c) {
      while (I <= N) {
        c = substr(S, I, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") I++
        else return
      }
    }
    function rreadstr(   o, ch, nx) {
      I++
      o = ""
      while (I <= N) {
        ch = substr(S, I, 1)
        if (ch == "\\") { nx = substr(S, I + 1, 1); o = o ch nx; I += 2; continue }
        if (ch == "\"") { I++; return o }
        o = o ch
        I++
      }
      return o
    }
    function rreadtoken(   st, ch) {
      st = I
      while (I <= N) {
        ch = substr(S, I, 1)
        if (ch == "," || ch == "}" || ch == "]" || ch == " " || ch == "\t" || ch == "\n" || ch == "\r") break
        I++
      }
      return substr(S, st, I - st)
    }
    function rskipvalue(   c, d, instr) {
      c = substr(S, I, 1)
      if (c == "\"") { rreadstr(); return }
      if (c == "{" || c == "[") {
        d = 0
        instr = 0
        while (I <= N) {
          c = substr(S, I, 1)
          if (instr) {
            if (c == "\\") I += 2
            else { if (c == "\"") instr = 0; I++ }
            continue
          }
          if (c == "\"") { instr = 1; I++; continue }
          if (c == "{" || c == "[") d++
          else if (c == "}" || c == "]") {
            d--
            I++
            if (d == 0) return
            continue
          }
          I++
        }
        return
      }
      rreadtoken()
      return
    }
    END {
      N = length(S)
      I = index(S, "{")
      if (I == 0) exit 2
      I++
      found = 0
      ks = 0
      ve = 0
      while (I <= N) {
        rskipws()
        if (I > N) break
        c = substr(S, I, 1)
        if (c == "}") break
        if (c == ",") { I++; continue }
        if (c != "\"") { I++; continue }
        ks = I
        key = rreadstr()
        rskipws()
        if (substr(S, I, 1) == ":") I++
        rskipws()
        c = substr(S, I, 1)
        if (c == "\"") { rreadstr(); ve = I - 1 }
        else if (c == "{" || c == "[") { rskipvalue(); ve = I - 1 }
        else { rreadtoken(); ve = I - 1 }
        if (key == "tag") { found = 1; break }
      }
      if (found) {
        out = substr(S, 1, ks - 1) "\"tag\": \"node_" ID "\"" substr(S, ve + 1)
      } else {
        root = index(S, "{")
        j = root + 1
        while (j <= N) {
          c = substr(S, j, 1)
          if (c == " " || c == "\t" || c == "\n" || c == "\r") j++
          else break
        }
        if (substr(S, j, 1) == "}") ins = "\"tag\": \"node_" ID "\""
        else ins = "\"tag\": \"node_" ID "\","
        out = substr(S, 1, root) ins substr(S, root + 1)
      }
      printf "%s\n", out
    }' "$_er_file") || {
    _node_log "错误：原始 outbound JSON 读取/改写失败（$_er_id）"
    return 1
  }
  if [ -z "$_er_out" ]; then
    _node_log "错误：原始 outbound JSON 为空（$_er_id）"
    return 1
  fi
  printf '%s\n' "$_er_out"
  return 0
}

# ===========================================================================
# 对外：node_outbound_json ID
# stdout 只输出纯 JSON；错误/提示走 logger。
# ===========================================================================
node_outbound_json() {
  _node_init_paths
  _ob_id=$1
  case $_ob_id in
    ''|*[!A-Za-z0-9_-]*)
      _node_log "错误：非法节点 id（${_ob_id:-}）"
      return 1
      ;;
  esac
  _ob_conf="$_node_dir/$_ob_id.conf"
  if [ ! -f "$_ob_conf" ]; then
    _node_log "错误：节点不存在（$_ob_id）"
    return 1
  fi
  if [ -f "$_node_dir/$_ob_id.json" ]; then
    _node_emit_raw "$_ob_id"
    return $?
  fi
  (
    . "$_ob_conf" >/dev/null 2>&1 || {
      _node_log "错误：节点配置无法解析（$_ob_id）"
      exit 1
    }
    _node_emit_outbound "$_ob_id"
  )
  return $?
}

# ===========================================================================
# 对外：node_delete ID
# ===========================================================================
_node_active_clear() {
  _ac_id=$1
  if [ -n "${CURRENT_NODE:-}" ] && [ "$CURRENT_NODE" = "$_ac_id" ]; then
    CURRENT_NODE=
  fi
  case ${CFG_FILE:-} in
    ''|*[!A-Za-z0-9_./:-]*) return 0 ;;
  esac
  [ -f "${CFG_FILE:-}" ] || return 0
  if command -v conf_get >/dev/null 2>&1 && command -v conf_set >/dev/null 2>&1; then
    _ac_cur=$(conf_get "$CFG_FILE" active_node 2>/dev/null) || _ac_cur=
    _ac_cur=$(_node_sanitize "$_ac_cur")
    if [ "$_ac_cur" = "$_ac_id" ]; then
      conf_set "$CFG_FILE" active_node "" 2>/dev/null || _node_log "警告：清理 active_node 失败"
    fi
    return 0
  fi
  # 兜底：直接改写 conf 文件
  _ac_cur=$(sed -n "s/^active_node=//p" "$CFG_FILE" 2>/dev/null | head -n 1)
  case $_ac_cur in
    \'*\') _ac_cur=${_ac_cur#\'}; _ac_cur=${_ac_cur%\'} ;;
    \"*\") _ac_cur=${_ac_cur#\"}; _ac_cur=${_ac_cur%\"} ;;
  esac
  _ac_cur=$(_node_sanitize "$_ac_cur")
  [ "$_ac_cur" = "$_ac_id" ] || return 0
  _ac_tmp="$CFG_FILE.tmp.$$"
  if sed "s/^active_node=.*/active_node=/" "$CFG_FILE" >"$_ac_tmp" 2>/dev/null; then
    mv -f "$_ac_tmp" "$CFG_FILE" 2>/dev/null || {
      rm -f "$_ac_tmp" 2>/dev/null
      _node_log "警告：清理 active_node 失败"
    }
  else
    rm -f "$_ac_tmp" 2>/dev/null
    _node_log "警告：清理 active_node 失败"
  fi
  return 0
}

node_delete() {
  _node_init_paths
  _dl_id=$1
  case $_dl_id in
    ''|*[!A-Za-z0-9_-]*)
      _node_log "错误：非法节点 id（${_dl_id:-}）"
      return 1
      ;;
  esac
  _dl_conf="$_node_dir/$_dl_id.conf"
  _dl_json="$_node_dir/$_dl_id.json"
  if [ ! -f "$_dl_conf" ] && [ ! -f "$_dl_json" ]; then
    _node_log "错误：节点不存在（$_dl_id）"
    return 1
  fi
  rm -f "$_dl_conf" "$_dl_json" 2>/dev/null || {
    _node_log "错误：删除节点文件失败（$_dl_id）"
    return 1
  }
  _node_active_clear "$_dl_id"
  return 0
}

# ===========================================================================
# 对外：node_validate ID
# 0=有效；失败 return 1 且 stdout 输出中文原因。
# 说明：Xray JSON 导入节点（有 <id>.json）只检查片段非空（完整性由 xray -test 保证）。
# ===========================================================================
_node_validate_loaded() {
  case ${node_type:-} in
    vmess|vless|trojan|shadowsocks|socks|http) ;;
    *)
      printf '节点类型非法或缺失：%s\n' "${node_type:-}"
      return 1
      ;;
  esac
  [ -n "${node_addr:-}" ] || {
    printf '节点地址为空\n'
    return 1
  }
  _vl_port=$(_node_uint "${node_port:-}") || {
    printf '端口非法：%s\n' "${node_port:-}"
    return 1
  }
  if [ "$_vl_port" -lt 1 ] || [ "$_vl_port" -gt 65535 ]; then
    printf '端口超出范围：%s\n' "$_vl_port"
    return 1
  fi
  case ${node_network:-tcp} in
    tcp|ws|grpc|httpupgrade|xhttp|kcp) ;;
    h2|http)
      printf '传输类型 %s 已被 Xray 26 移除，请改用 xhttp\n' "${node_network}"
      return 1
      ;;
    *)
      printf '不支持的传输类型：%s\n' "${node_network:-}"
      return 1
      ;;
  esac
  case ${node_security:-none} in
    none|tls|reality) ;;
    *)
      printf '不支持的传输安全类型：%s\n' "${node_security:-}"
      return 1
      ;;
  esac
  if [ "${node_security:-none}" = reality ]; then
    [ -n "${node_pbk:-}" ] || {
      printf 'REALITY 缺少 pbk（publicKey）\n'
      return 1
    }
    case ${node_network:-tcp} in
      tcp|grpc|xhttp) ;;
      *)
        printf 'REALITY 不支持 %s 传输\n' "${node_network}"
        return 1
        ;;
    esac
  fi
  if [ "${node_network:-}" = xhttp ] && [ -n "${node_mode:-}" ]; then
    case $(_node_lc "$node_mode") in
      auto|packet-up|stream-up|stream-one) ;;
      *)
        printf 'xhttp mode 非法：%s\n' "$node_mode"
        return 1
        ;;
    esac
  fi
  if [ -n "${node_grpc_multi:-}" ]; then
    case $node_grpc_multi in
      0|1) ;;
      *)
        printf 'gRPC multiMode 非法：%s\n' "$node_grpc_multi"
        return 1
        ;;
    esac
  fi
  case ${node_type} in
    vmess)
      [ -n "${node_uuid:-}" ] || {
        printf 'vmess 缺少 UUID\n'
        return 1
      }
      _vl_aid=$(_node_uint "${node_alter_id:-0}") || {
        printf 'vmess alterId 非法：%s\n' "${node_alter_id:-}"
        return 1
      }
      ;;
    vless)
      [ -n "${node_uuid:-}" ] || {
        printf 'vless 缺少 UUID\n'
        return 1
      }
      ;;
    trojan)
      [ -n "${node_password:-}" ] || {
        printf 'trojan 缺少密码\n'
        return 1
      }
      ;;
    shadowsocks)
      [ -n "${node_method:-}" ] || {
        printf 'shadowsocks 缺少加密方法\n'
        return 1
      }
      [ -n "${node_password:-}" ] || {
        printf 'shadowsocks 缺少密码\n'
        return 1
      }
      ;;
  esac
  return 0
}

node_validate() {
  _node_init_paths
  _va_id=$1
  case $_va_id in
    ''|*[!A-Za-z0-9_-]*)
      printf '节点 id 非法：%s\n' "${_va_id:-}"
      return 1
      ;;
  esac
  _va_conf="$_node_dir/$_va_id.conf"
  if [ ! -f "$_va_conf" ]; then
    printf '节点不存在：%s\n' "$_va_id"
    return 1
  fi
  if [ -f "$_node_dir/$_va_id.json" ]; then
    if [ ! -s "$_node_dir/$_va_id.json" ]; then
      printf '节点 JSON 片段为空\n'
      return 1
    fi
    if LC_ALL=C grep -Eq '"network"[[:space:]]*:[[:space:]]*"(h2|http)"' "$_node_dir/$_va_id.json" 2>/dev/null; then
      printf '传输类型 h2/http 已被 Xray 26 移除，请改用 xhttp\n'
      return 1
    fi
    return 0
  fi
  (
    . "$_va_conf" >/dev/null 2>&1 || {
      printf '节点配置无法解析\n'
      exit 1
    }
    _node_validate_loaded
  )
  return $?
}
