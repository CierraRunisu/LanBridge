#!/bin/sh
# Paths and LAN binding are installation-local; no router-specific absolute paths.
lb_cfg(){ sed -n "s/^$1='\(.*\)'$/\1/p" "${ROOT:-${CRASHDIR:-}}/configs/lanbridge.conf" 2>/dev/null | head -n 1; }
lb_converter_dir(){
 _lb_p=$(lb_cfg converter_dir)
 if [ -n "$_lb_p" ] && [ "$_lb_p" != auto ];then printf '%s' "$_lb_p"
 elif [ -d "${ROOT:-$CRASHDIR}/subconverter" ];then printf '%s/subconverter' "${ROOT:-$CRASHDIR}"
 else printf '%s/subconverter' "$(dirname "${ROOT:-$CRASHDIR}")";fi
}
lb_rules_dir(){
 _lb_p=$(lb_cfg converter_rules_dir)
 if [ -n "$_lb_p" ] && [ "$_lb_p" != auto ];then printf '%s' "$_lb_p"
 elif [ -d "${ROOT:-$CRASHDIR}/subconverter-local" ];then printf '%s/subconverter-local' "${ROOT:-$CRASHDIR}"
 else printf '%s/subconverter-local' "$(dirname "${ROOT:-$CRASHDIR}")";fi
}
lb_lan_ip(){
 _lb_ip=$(lb_cfg web_bind_ip)
 if [ -z "$_lb_ip" ] || [ "$_lb_ip" = auto ];then
  _lb_ip=$(uci -q get network.lan.ipaddr 2>/dev/null | cut -d/ -f1)
  [ -n "$_lb_ip" ] || _lb_ip=$(ip -4 addr show br-lan 2>/dev/null | awk '/inet /{split($2,a,"/");print a[1];exit}')
 fi
 printf '%s' "$_lb_ip" | awk -F. 'NF==4{for(i=1;i<=4;i++)if($i!~/^[0-9]+$/||$i>255)exit 1;print;ok=1}END{if(!ok)print "127.0.0.1"}'
}
lb_controller_url(){ _lb_cp=$(lb_cfg controller_port);printf 'http://%s:%s' "$(lb_lan_ip)" "${_lb_cp:-19090}"; }
