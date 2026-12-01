#!/bin/sh
# 管理员密码：SHA-512 crypt；密码从 stdin 传给 openssl，不写入命令行。
WEB_DEFAULT_HASH='$6$ShellXrayAdmin$qIu2oxTYRjYfvwn7Ei80zUAmL6ni0Op6s0U2dW86lwEPeEv2Z83gD8dmYJ9ydesjyyGpXcl38nCrV6Pl4P.9q.'
web_password_hash() {
    printf '%s\n' "$1" | openssl passwd -6 -salt "$2" -stdin 2>/dev/null
}
web_password_expected() { printf '%s' "$(cfg_get webui_password_hash)" | grep . || printf '%s' "$WEB_DEFAULT_HASH"; }
web_password_check() {
    _wa_hash=$(web_password_expected)
    _wa_salt=$(printf '%s' "$_wa_hash" | cut -d '$' -f3)
    [ "$(web_password_hash "$1" "$_wa_salt")" = "$_wa_hash" ]
}
web_password_set() {
    [ -n "$1" ] && [ "${#1}" -le 128 ] || return 1
    [ "$(printf '%s' "$1" | tr -d '\r\n')" = "$1" ] || return 1
    _wa_salt=$(rand_str 16)
    [ "${#_wa_salt}" = 16 ] || return 1
    _wa_new=$(web_password_hash "$1" "$_wa_salt") || return 1
    case "$_wa_new" in '$6$'*) ;; *) return 1 ;; esac
    cfg_set webui_password_hash "$_wa_new"
}
web_session_check() {
    _wa_sid=$(printf '%s' "${HTTP_COOKIE:-}" | tr ';' '\n' | sed -n 's/^[[:space:]]*sx_session=//p' | head -n 1)
    case "$_wa_sid" in ''|*[!a-f0-9]*) return 1 ;; esac
    [ "${#_wa_sid}" = 48 ] || return 1
    _wa_session="$TMPDIR/web-sessions/$_wa_sid"
    [ -f "$_wa_session" ] || return 1
    _wa_exp=$(head -n 1 "$_wa_session")
    case "$_wa_exp" in ''|*[!0-9]*) return 1 ;; esac
    if [ "$_wa_exp" -le "$(date +%s)" ] || [ "$(sed -n '2p' "$_wa_session")" != "$(web_password_expected)" ]; then
        rm -f "$_wa_session"
        return 1
    fi
}
web_session_create() {
    mkdir -p "$TMPDIR/web-sessions" || return 1
    chmod 700 "$TMPDIR/web-sessions"
    # 清理过期记录，避免长期使用累积。
    find "$TMPDIR/web-sessions" -type f -mmin +720 -delete 2>/dev/null
    _wa_sid=$(rand_str 48)
    [ "${#_wa_sid}" = 48 ] || return 1
    (umask 077; printf '%s\n%s\n' "$(( $(date +%s) + 43200 ))" "$(web_password_expected)" >"$TMPDIR/web-sessions/$_wa_sid") || return 1
    _wa_secure=''
    [ "${HTTPS:-}" = on ] && _wa_secure='; Secure'
    printf 'Set-Cookie: sx_session=%s; Path=/; HttpOnly; SameSite=Strict; Max-Age=43200%s\n' "$_wa_sid" "$_wa_secure"
}
