#!/bin/sh
# A subscription token grants access only to the selected client's or group's links.
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/libs/runtime.sh"
token=${QUERY_STRING#token=}
not_found() {
    printf 'Status: 404 Not Found\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\n\r\n'
    exit 0
}
[ "${REQUEST_METHOD:-GET}" = GET ] || not_found
[ "${QUERY_STRING:-}" = "token=$token" ] && [ "${#token}" = 48 ] || not_found
case "$token" in *[!a-f0-9]*) not_found;; esac
body=$(printf '%s' "$token" | lua "$ROOT/scripts/libs/remote-access.lua" "$ROOT" subscription 2>/dev/null) || not_found
printf 'Content-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n\r\n%s\n' "$body"
