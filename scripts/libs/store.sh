#!/bin/sh
# LanBridge - 配置数据读写（节点/订阅/规则/访问控制）
# 依赖 common.sh 的 conf_get/conf_set/gen_id/list_ids

# ---------- 节点 ----------
# 节点列表：每行 id|名称|类型|地址:端口
node_list() {
    [ -d "$NODE_DIR" ] || return 0
    for _id in $(list_ids "$NODE_DIR" n); do
        _f="$NODE_DIR/$_id.conf"
        [ -f "$_f" ] || continue
        _n=$(conf_get "$_f" node_name)
        _t=$(conf_get "$_f" node_type)
        _a=$(conf_get "$_f" node_addr)
        _p=$(conf_get "$_f" node_port)
        printf '%s|%s|%s|%s:%s\n' "$_id" "${_n:-未命名}" "${_t:-?}" "$_a" "$_p"
    done
}

# 节点数量
node_count() {
    [ -d "$NODE_DIR" ] || { echo 0; return; }
    _c=0
    for _f in "$NODE_DIR"/n*.conf; do
        [ -e "$_f" ] && _c=$((_c + 1))
    done
    echo "$_c"
}

# 载入节点到 node_* 变量；$1=id
node_load() {
    [ -f "$NODE_DIR/$1.conf" ] || return 1
    node_id=''; node_name=''; node_type=''; node_addr=''; node_port=''
    node_uuid=''; node_alter_id=''; node_vmess_security=''; node_password=''
    node_username=''; node_method=''; node_flow=''; node_network=''; node_path=''
    node_host=''; node_service_name=''; node_header_type=''; node_early_data=''
    node_security=''; node_sni=''; node_alpn=''; node_fp=''; node_pbk=''
    node_sid=''; node_spx=''; node_skip_cert=''; node_source=''; node_remark=''
    node_group=''; node_extra=''
    . "$NODE_DIR/$1.conf"
    NODE_ID=$1
    return 0
}

# 读取节点字段（不污染变量）：node_field ID KEY
node_field() {
    conf_get "$NODE_DIR/$1.conf" "node_$2"
}

# 修改节点字段
node_set_field() {
    conf_set "$NODE_DIR/$1.conf" "node_$2" "$3"
}


# 节点名（找不到时回退 id）
node_name() {
    _n=$(node_field "$1" name)
    echo "${_n:-$1}"
}

# 当前节点 id（不存在则返回空）
active_node_get() {
    _a=$(cfg_get active_node)
    if [ -n "$_a" ] && [ -f "$NODE_DIR/$_a.conf" ]; then
        echo "$_a"
    fi
}

active_node_set() {
    case "${1:-}" in n*) _an_num=${1#n} ;; *) return 1 ;; esac
    case "$_an_num" in ''|*[!0-9]*) return 1 ;; esac
    [ -f "$NODE_DIR/$1.conf" ] || return 1
    cfg_set active_node "$1" || return 1
    CURRENT_NODE=$1
}

# all / manual / sub:sN；手动分组包含其他本地导入来源。
node_ids_by_source() {
    _ng_source=${1:-all}
    for _ng_id in $(list_ids "$NODE_DIR" n); do
        _ng_s=$(node_field "$_ng_id" source)
        case "$_ng_source" in
            all) printf '%s\n' "$_ng_id" ;;
            manual) case "$_ng_s" in sub:*) ;; *) printf '%s\n' "$_ng_id" ;; esac ;;
            *) [ "$_ng_s" != "$_ng_source" ] || printf '%s\n' "$_ng_id" ;;
        esac
    done
}

# 参与生成的节点 id 列表（一行一个；负载均衡模式下自动跳过无效节点）
config_node_ids() {
    if is_on "$(cfg_get balancer)"; then
        for _i in $(list_ids "$NODE_DIR" n); do
            if command -v node_validate >/dev/null 2>&1; then
                node_validate "$_i" >/dev/null 2>&1 && echo "$_i"
            else
                echo "$_i"
            fi
        done
    else
        _a=$(active_node_get)
        [ -n "$_a" ] && echo "$_a"
    fi
}


# ---------- 订阅 ----------
# 订阅列表：每行 id|名称|节点数|上次更新|状态
sub_list() {
    [ -d "$SUB_DIR" ] || return 0
    for _id in $(list_ids "$SUB_DIR" s); do
        _f="$SUB_DIR/$_id.conf"
        [ -f "$_f" ] || continue
        _n=$(conf_get "$_f" sub_name)
        _c=$(conf_get "$_f" sub_node_count)
        _t=$(conf_get "$_f" sub_last_update)
        _e=$(conf_get "$_f" sub_enabled)
        [ "$_e" = "OFF" ] && _s="停用" || _s="启用"
        printf '%s|%s|%s|%s|%s\n' "$_id" "${_n:-未命名}" "${_c:-0}" "${_t:-从未}" "$_s"
    done
}

sub_count() {
    [ -d "$SUB_DIR" ] || { echo 0; return; }
    _c=0
    for _f in "$SUB_DIR"/s*.conf; do
        [ -e "$_f" ] && _c=$((_c + 1))
    done
    echo "$_c"
}

sub_load() {
    [ -f "$SUB_DIR/$1.conf" ] || return 1
    sub_id=''; sub_name=''; sub_url=''; sub_type=''; sub_ua=''
    sub_interval=''; sub_last_update=''; sub_node_count=''; sub_enabled=''
    sub_filter=''; sub_converter=''
    . "$SUB_DIR/$1.conf"
    SUB_ID=$1
    return 0
}

sub_new() {
    _id=$(gen_id "$SUB_DIR" s)
    _f="$SUB_DIR/$_id.conf"
    : >"$_f"
    conf_set "$_f" sub_name "$1"
    conf_set "$_f" sub_url "$2"
    conf_set "$_f" sub_type "${3:-auto}"
    conf_set "$_f" sub_ua "LanBridge/1.0 (Xray)"
    conf_set "$_f" sub_interval "${sub_update_interval:-12}"
    conf_set "$_f" sub_last_update ""
    conf_set "$_f" sub_node_count "0"
    conf_set "$_f" sub_enabled "ON"
    conf_set "$_f" sub_filter ""
    conf_set "$_f" sub_converter ""
    conf_set "$_f" sub_import_rules "OFF"
    echo "$_id"
}

sub_set_field() { conf_set "$SUB_DIR/$1.conf" "sub_$2" "$3"; }
sub_field() { conf_get "$SUB_DIR/$1.conf" "sub_$2"; }

sub_delete() {
    _id=$1
    [ -n "$_id" ] || return 1
    rm -f "$SUB_DIR/$_id.conf" "$SUB_DIR/$_id.nodes"
    # 删除该订阅导入的节点
    for _f in "$NODE_DIR"/n*.conf; do
        [ -e "$_f" ] || continue
        if [ "$(conf_get "$_f" node_source)" = "sub:$_id" ]; then
            _nid=${_f##*/}
            node_delete "${_nid%.conf}"
        fi
    done
    logger "已删除订阅 $_id"
}

# ---------- 分流规则 ----------
RULE_FILE="$RULE_DIR/custom.list"
CLASH_RULE_DIR="$RULE_DIR/clash"
# 规则列表：自定义规则在前，随后是各订阅/手动导入的 Clash 规则文件（clash/*.list）
rule_list() {
    [ -f "$RULE_FILE" ] && grep -v '^[[:space:]]*$' "$RULE_FILE" | grep -v '^[[:space:]]*#'
    [ -d "$CLASH_RULE_DIR" ] || return 0
    for _rf in "$CLASH_RULE_DIR"/*.list; do
        [ -f "$_rf" ] || continue
        grep -v '^[[:space:]]*$' "$_rf" 2>/dev/null | grep -v '^[[:space:]]*#'
    done
}

rule_count() {
    rule_list 2>/dev/null | wc -l | tr -d ' '
}

rule_add() {
    _line=$(printf '%s' "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [ -z "$_line" ] && return 1
    echo "$_line" >>"$RULE_FILE"
}

rule_del() {
    _num=$1
    [ -f "$RULE_FILE" ] || return 1
    _tmp="$RULE_FILE.tmp.$$"
    awk -v n="$_num" 'BEGIN{c=0} /^[[:space:]]*$/ || /^[[:space:]]*#/{next} {c++; if(c==n) next} {print}' "$RULE_FILE" >"$_tmp"
    mv -f "$_tmp" "$RULE_FILE"
}

# ---------- 访问控制 ----------
MAC_FILE="$CRASHDIR/configs/mac"
IP_FILE="$CRASHDIR/configs/ip_filter"

mac_list() {
    [ -f "$MAC_FILE" ] || return 0
    grep -v '^[[:space:]]*$' "$MAC_FILE" 2>/dev/null
}
mac_add() {
    _m=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    grep -qx "$_m" "$MAC_FILE" 2>/dev/null && return 0
    echo "$_m" >>"$MAC_FILE"
}
mac_del() {
    [ -f "$MAC_FILE" ] || return 1
    grep -vx "$1" "$MAC_FILE" >"$MAC_FILE.tmp.$$" 2>/dev/null
    mv -f "$MAC_FILE.tmp.$$" "$MAC_FILE"
}
ip_filter_list() {
    [ -f "$IP_FILE" ] || return 0
    grep -v '^[[:space:]]*$' "$IP_FILE" 2>/dev/null
}
ip_filter_add() {
    grep -qx "$1" "$IP_FILE" 2>/dev/null && return 0
    echo "$1" >>"$IP_FILE"
}
ip_filter_del() {
    [ -f "$IP_FILE" ] || return 1
    grep -vx "$1" "$IP_FILE" >"$IP_FILE.tmp.$$" 2>/dev/null
    mv -f "$IP_FILE.tmp.$$" "$IP_FILE"
}

# ---------- DNS hosts ----------
DNS_HOSTS_FILE="$CRASHDIR/configs/dns_hosts.list"
dns_hosts_list() {
    [ -f "$DNS_HOSTS_FILE" ] || return 0
    grep -v '^[[:space:]]*$' "$DNS_HOSTS_FILE" | grep -v '^[[:space:]]*#'
}
dns_hosts_add() {
    echo "$1" >>"$DNS_HOSTS_FILE"
}
dns_hosts_del() {
    _num=$1
    [ -f "$DNS_HOSTS_FILE" ] || return 1
    awk -v n="$_num" 'BEGIN{c=0} /^[[:space:]]*$/ || /^[[:space:]]*#/{next} {c++; if(c==n) next} {print}' "$DNS_HOSTS_FILE" >"$DNS_HOSTS_FILE.tmp.$$"
    mv -f "$DNS_HOSTS_FILE.tmp.$$" "$DNS_HOSTS_FILE"
}
