#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
. "$ROOT/scripts/libs/profile-lock.sh"
CRASHDIR=$ROOT;export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
. "$ROOT/scripts/libs/store.sh"
load_config
BASE="$ROOT/configs/mihomo"
[ -s "$BASE/source-links.txt" ] || { echo '尚未保存转换来源，请先填写链接并转换';exit 1; }
profile_lock_take "$TMPDIR/profile-write.lock" || { echo '另一个配置保存或刷新任务正在进行';exit 1; }
trap 'profile_lock_release "$TMPDIR/profile-write.lock" 2>/dev/null' EXIT
umask 077
lua "$ROOT/scripts/libs/mihomo-profiles.lua" "$ROOT" list >/dev/null || exit 1
id="p$(date +%s)-$$";dest="$BASE/profiles/$id"
template=$(cfg_get converter_template);template=${template:-ACL4SSR_WithGFW.ini}
links=$(cat "$BASE/source-links.txt")
sh "$ROOT/scripts/libs/local-converter.sh" "$template" "$links" "$(cat "$BASE/direct-domains.txt" 2>/dev/null)" "$(cat "$BASE/direct-ips.txt" 2>/dev/null)" "$dest" >/dev/null || exit 1
name="$(lua "$ROOT/scripts/libs/mihomo-profiles.lua" "$ROOT" current) 更新候选 $(date +%m%d-%H%M)"
lua "$ROOT/scripts/libs/mihomo-profiles.lua" "$ROOT" commit "$id" "$name" "$template" >/dev/null || exit 1
"$ROOT/bin/yq" eval -o=json . "$BASE/converted.yaml" >"$BASE/preview-old.json" || exit 1
"$ROOT/bin/yq" eval -o=json . "$dest/converted.yaml" >"$BASE/preview-new.json" || exit 1
lua "$ROOT/scripts/libs/conversion-preview.lua" "$ROOT" summary "$BASE/preview-old.json" "$BASE/preview-new.json" "$id" || exit 1
if [ "${1:-}" = auto ] && lua "$ROOT/scripts/libs/conversion-preview.lua" "$ROOT" auto;then
 sh "$ROOT/scripts/libs/profile-apply.sh" "$id" || exit 1
fi
