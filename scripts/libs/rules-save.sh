#!/bin/sh
# Transactional custom rule validation; stdin is data, never evaluated as shell.
CRASHDIR=$(cd "$(dirname "$0")/../.." && pwd)
export CRASHDIR
for lib in common detect store json uri node config service core; do
    . "$CRASHDIR/scripts/libs/$lib.sh"
done
load_config
mkdir -p "$TMPDIR" "$RULE_DIR"
mkdir "$TMPDIR/rules-write.lock" 2>/dev/null || { echo '另一次规则保存正在进行'; exit 1; }
candidate="$RULE_DIR/.candidate.$$"
checked="$TMPDIR/.rules-check.$$.json"
trap 'rm -f "$candidate" "$checked"; rmdir "$TMPDIR/rules-write.lock" 2>/dev/null' EXIT
umask 077
cat > "$candidate"
[ "$(wc -c < "$candidate")" -le 131072 ] || { echo '规则不能超过128KB'; exit 1; }
awk '
function ipv4(s, a,n,i) {
 n=split(s,a,".");if(n!=4)return 0;
 for(i=1;i<=4;i++)if(a[i]!~/^[0-9]+$/||length(a[i])>3||a[i]>255)return 0;
 return 1
}
function bad(s){print "第" NR "行：" s;exit 1}
{sub(/\r$/,"");if($0~/^[ \t]*($|#)/)next;
 if(NF!=2)bad("格式为 匹配条件 动作");
 if($2!~/^(direct|proxy|block)$/)bad("动作必须为 direct/proxy/block");
 p=index($1,":");if(p<2)bad("缺少匹配类型前缀");
 t=substr($1,1,p-1);v=substr($1,p+1);
 if(v==""||v~/[^a-zA-Z0-9_.:\/,@!-]/)bad("匹配值含非法字符");
 if(t~/^(domain|full)$/){if(v~/[^a-zA-Z0-9.-]/||v~/^[.-]|[.-]$/||v~/\.\./)bad("域名无效；请勿填写网址路径");}
 else if(t=="ip"){
  n=split(v,a,"/");if(n>2)bad("IP或网段无效");
  if(index(a[1],":")==0){if(!ipv4(a[1]))bad("IPv4地址无效");max=32;}
  else {if(a[1]~/[^a-fA-F0-9:]/)bad("IPv6地址无效");max=128;}
  if(n==2&&(a[2]!~/^[0-9]+$/||a[2]>max))bad("网段长度无效");
 }
 else if(t=="port") {if(v!~/^[0-9,-]+$/)bad("端口无效");}
 else if(t!~/^(keyword|geosite|geoip)$/)bad("不支持的匹配类型");
}' "$candidate" || exit 1
# Test against the selected node and installed Geo data before committing.
RULE_FILE="$candidate"
config_generate "$checked" > "$TMPDIR/rules-validation.log" 2>&1 || { echo '候选配置生成失败，原规则未修改'; exit 1; }
XRAY_LOCATION_ASSET="$GEO_DIR" "$CORE" run -test -c "$checked" >> "$TMPDIR/rules-validation.log" 2>&1 || { echo 'Xray拒绝规则，原规则未修改；请查看校验日志'; exit 1; }
RULE_FILE="$RULE_DIR/custom.list"
[ ! -f "$RULE_FILE" ] || cp -p "$RULE_FILE" "$RULE_DIR/custom.previous"
mv "$candidate" "$RULE_FILE" || exit 1
echo '规则已通过Xray校验并保存'
