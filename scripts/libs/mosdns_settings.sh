#!/bin/sh
# 供 CLI、菜单及 CGI 共用；先校验全部参数，再原子保存整组设置。
mosdns_setting_valid() {
    _mv_key=$1 _mv_val=$2
    case "$_mv_key" in
        mosdns_port|mosdns_api_port) _mv_min=1024 _mv_max=65535 ;;
        mosdns_cache_size) _mv_min=0 _mv_max=262144 ;;
        mosdns_lazy_ttl) _mv_min=0 _mv_max=604800 ;;
        mosdns_concurrent) _mv_min=1 _mv_max=3 ;;
        mosdns_fallback_threshold) _mv_min=0 _mv_max=5000 ;;
        mosdns_auto_update) case "$_mv_val" in ON|OFF) return 0 ;; *) return 1 ;; esac ;;
        mosdns_domestic_upstreams|mosdns_remote_upstreams)
            [ "${#_mv_val}" -le 512 ] || return 1
            [ -n "$_mv_val" ] || return 0
            # 每项 HTTPS URL|IPv4[:port]，确保无需依赖系统 DNS 来解析 DoH 主机名。
            printf '%s' "$_mv_val" | awk -F',' '
            function validip(s, p,a,n,i) {
                n=split(s,p,":"); if(n>2 || (n==2 && (p[2]!~/^[0-9]+$/ || p[2]<1 || p[2]>65535))) return 0
                n=split(p[1],a,"."); if(n!=4)return 0
                for(i=1;i<=4;i++)if(a[i]!~/^[0-9]+$/ || a[i]>255)return 0
                return 1
            }
            { for(i=1;i<=NF;i++) {
                n=split($i,x,"|")
                if(n!=2 || x[1]!~/^https:\/\/[a-zA-Z0-9._~:-]+\/[a-zA-Z0-9._~:\/?=&%+-]*$/ || !validip(x[2])) exit 1
            }}' ; return $? ;;
        *) return 1 ;;
    esac
    case "$_mv_val" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#_mv_val}" -le 6 ] && [ "$_mv_val" -ge "$_mv_min" ] && [ "$_mv_val" -le "$_mv_max" ]
}
mosdns_settings_save() (
    [ "$#" -gt 0 ] && [ "$(($# % 2))" = 0 ] || exit 1
    while [ "$#" -gt 0 ]; do
        mosdns_setting_valid "$1" "$2" || exit 1
        shift 2
    done
)
mosdns_settings_write() (
    mosdns_settings_save "$@" || exit 1
    _mset_tmp="$CFG_FILE.mosdns.$$"
    trap 'rm -f "$_mset_tmp" "$_mset_tmp.tmp.$$"' 0
    (umask 077; cp "$CFG_FILE" "$_mset_tmp") || exit 1
    while [ "$#" -gt 0 ]; do
        conf_set "$_mset_tmp" "$1" "$2" || exit 1
        shift 2
    done
    mv -f "$_mset_tmp" "$CFG_FILE"
)
mosdns_upstream_yaml() {
    # LIST SIDE MARK；空列表由模板内置默认上游处理。
    printf '%s' "$1" | awk -F',' -v side="$2" -v mark="$3" -v socks="${socks_port:-7891}" '
    {for(i=1;i<=NF;i++) {split($i,x,"|")
      printf "        - tag: custom_%s_%d\n          addr: \"%s\"\n          dial_addr: \"%s\"\n",side,i,x[1],x[2]
      if(side=="domestic") printf "          so_mark: %s\n",mark
      else printf "          socks5: \"127.0.0.1:%s\"\n",socks
    }}'
}
