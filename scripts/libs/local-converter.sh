#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
BASE="$ROOT/configs/mihomo"
mkdir -p "$BASE"
umask 077
/bin/sh "$ROOT/scripts/libs/converter-service.sh" ensure || exit 1
template=$1
raw_inputs=$2
url=$(printf '%s' "$raw_inputs" | lua "$ROOT/scripts/libs/normalize-converter-input.lua") || exit 1
case "$template" in ''|*[!A-Za-z0-9_.-]*) echo '规则模板名称无效';exit 1;;esac
case "$template" in *.ini) ;;*) echo '请选择INI规则模板';exit 1;;esac
mkdir "$BASE/convert.lock" 2>/dev/null || { echo '已有转换任务正在进行';exit 1; }
provider_work=''
effective=''
template_folder=$(readlink -f "$(lb_rules_dir)/current") || exit 1
trap 'if [ -n "$provider_work" ];then rm -rf "$provider_work";fi
 case "$effective" in lanbridge-generated/template-*.ini)
   tag=${effective#lanbridge-generated/template-};tag=${tag%.ini}
   rm -f "$template_folder/$effective" "$template_folder/lanbridge-generated/direct-$tag.list";;
 esac
 rm -f "$BASE/convert.candidate.yaml" "$BASE/convert.candidate.json" "$BASE/convert.runtime.json" "$BASE/convert.map.json" "$BASE/direct-domains.candidate" "$BASE/direct-ips.candidate"
 rmdir "$BASE/convert.lock" 2>/dev/null' EXIT
printf '%s' "${3-}" >"$BASE/direct-domains.candidate"
printf '%s' "${4-}" >"$BASE/direct-ips.candidate"
effective=$(lua "$ROOT/scripts/libs/converter-direct-rules.lua" "$ROOT" "$template" "$BASE/direct-domains.candidate" "$BASE/direct-ips.candidate" "$template_folder") || exit 1
include=$(lua "$ROOT/scripts/libs/conversion-preview.lua" "$ROOT" include) || exit 1
exclude=$(lua "$ROOT/scripts/libs/conversion-preview.lua" "$ROOT" exclude) || exit 1
curl -sf --get --data-urlencode "include=$include" --data-urlencode "exclude=$exclude" --connect-timeout 10 --max-time 120 --data-urlencode target=clash --data-urlencode "url=$url" --data-urlencode "config=http://127.0.0.1:25500/$effective" --data-urlencode udp=true --data-urlencode expand=true --data-urlencode insert=false --data-urlencode new_name=true http://127.0.0.1:25500/sub >"$BASE/convert.candidate.yaml" || { echo '本地订阅转换失败，请检查订阅与25500服务';exit 1; }
"$ROOT/bin/yq" eval -o=json '.' "$BASE/convert.candidate.yaml" >"$BASE/convert.candidate.json" || { echo '转换结果不是有效YAML';exit 1; }
provider_work=$(mktemp -d "$BASE/.provider-expand.XXXXXX") || exit 1
printf '%s' "$url" >"$provider_work/urls"
cp "$BASE/convert.candidate.json" "$provider_work/base.json" || exit 1
lua "$ROOT/scripts/libs/materialize-converter-providers.lua" "$ROOT" "$provider_work" "$include" "$exclude" || exit 1
if [ -s "$provider_work/providers.json" ];then
 LB_INLINE_PROVIDERS="$provider_work/providers.json" "$ROOT/bin/yq" eval -i '."proxy-providers" = load(strenv(LB_INLINE_PROVIDERS))' "$BASE/convert.candidate.yaml" || exit 1
 "$ROOT/bin/yq" eval -o=json '.' "$BASE/convert.candidate.yaml" >"$BASE/convert.candidate.json" || exit 1
fi
lua "$ROOT/scripts/libs/mihomo-native.lua" "$ROOT" "$BASE/convert.candidate.json" "$BASE/convert.map.json" converted >"$BASE/convert.runtime.json" || exit 1
"$ROOT/bin/mihomo" -t -d "$BASE" -f "$BASE/convert.runtime.json" >"$BASE/conversion-validation.log" 2>&1 || { echo '转换结果未通过Mihomo校验，旧配置未修改';exit 1; }
DEST=${5:-$BASE}
if [ "$DEST" != "$BASE" ];then
 id=${DEST##*/};case "$id" in p[0-9]*-[0-9]*) ;;*) echo '配置目录无效';exit 1;;esac
 [ "$DEST" = "$BASE/profiles/$id" ] && ! printf '%s' "$id" | grep -q '[^p0-9-]' || { echo '配置目录无效';exit 1; }
fi
mkdir -p "$DEST"
mv "$BASE/convert.candidate.yaml" "$DEST/converted.yaml" || exit 1
printf '%s\n' "$raw_inputs" >"$DEST/source-links.txt"
mv "$BASE/direct-domains.candidate" "$DEST/direct-domains.txt"
mv "$BASE/direct-ips.candidate" "$DEST/direct-ips.txt"
echo '本地订阅与规则转换完成，配置已通过Mihomo校验'
