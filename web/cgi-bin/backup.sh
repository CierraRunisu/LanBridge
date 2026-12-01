#!/bin/sh
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CRASHDIR=$ROOT;export CRASHDIR
. "$ROOT/scripts/libs/common.sh"
. "$ROOT/scripts/libs/web_auth.sh"
fail(){ printf 'Status: %s\nContent-Type: application/json; charset=utf-8\nCache-Control: no-store\n\n{"ok":false,"error":"%s"}\n' "$1" "$2";exit 0; }
web_session_check || fail '401 Unauthorized' '请先登录'
if [ -n "${HTTP_ORIGIN:-}" ] && [ "$HTTP_ORIGIN" != "http://${HTTP_HOST:-}" ] && [ "$HTTP_ORIGIN" != "https://${HTTP_HOST:-}" ];then fail '403 Forbidden' '请求来源无效';fi
case "${REQUEST_METHOD:-GET}" in
 GET)
  id=${QUERY_STRING#download=};case "$id" in *[!0-9-]*|''|-*) fail '400 Bad Request' '备份编号无效';;esac
  file="$ROOT/backups/$id.json.gz";[ -f "$file" ] || fail '404 Not Found' '备份不存在'
  printf 'Content-Type: application/gzip\nContent-Disposition: attachment; filename="LanBridge-%s.json.gz"\nCache-Control: no-store\n\n' "$id"
  cat "$file"
  ;;
 POST)
  case "${CONTENT_LENGTH:-}" in ''|*[!0-9]*) fail '400 Bad Request' '上传大小无效';;esac
  [ "$CONTENT_LENGTH" -le 33554432 ] && [ "$CONTENT_LENGTH" -gt 0 ] || fail '400 Bad Request' '上传文件限32MB'
  mkdir -p "$ROOT/backups";umask 077;id="$(date +%s)-$$";file="$ROOT/backups/upload-$id.gz"
  head -c "$CONTENT_LENGTH" >"$file"
  [ "$(wc -c <"$file")" = "$CONTENT_LENGTH" ] || { rm -f "$file";fail '400 Bad Request' '上传不完整'; }
  printf 'Content-Type: application/json; charset=utf-8\nCache-Control: no-store\n\n'
  lua "$ROOT/scripts/libs/config-backup.lua" "$ROOT" import "$id"
  ;;
 *) fail '405 Method Not Allowed' '请求方法无效';;
esac
