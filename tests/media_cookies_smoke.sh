#!/usr/bin/env bash
#
# Smoke-тест кук YouTube медиа-проверок (z2r_media_cookies_parse/z2r_media_api).
#
# Регрессии из ревью PR #92:
#   • парсер звался через $(…): строка статуса сохранялась, но глобали
#     _Z2R_MEDIA_COOKIE_LINE/_Z2R_MEDIA_COOKIE_SID умирали в subshell —
#     HTTP-клиент так и не получал заголовок Cookie (режим строки Cookie
#     распознавался, но не отправлялся), SAPISIDHASH считался от пустого SID;
#   • запрос с куками (учётными данными) уходил с -k — проверка сертификата
#     отключалась; теперь credentialed-запрос идёт без -k, с явно найденным
#     CA-бандлом (Entware-путь CA у curl бывает несуществующим).
#
# Покрывает:
#   1. парсер функционально (в той же оболочке): Netscape-фикстура — режим,
#      SAPISID, stdout-строка; строка Cookie — режим/строка/SAPISID; пустой
#      файл — none; мусорная строка без «=» — линия пустая;
#   2. демонстрация сабшелл-потери: вызов через $(…) глобалей не оставляет —
#      потому z2r_media_api обязан звать парсер БЕЗ command substitution;
#   3. статика z2r_media_api: голый вызов парсера с гашеным stdout, -k только
#      анонимным запросам ($kflag), --cacert в credentialed-ветке.
#
# Изоляция: всё во временной папке, без сети; lib/youtube_media.sh source-ится
# целиком (зависимости нужны только на вызовах медиа, парсер их не трогает).
# Запуск:  bash tests/media_cookies_smoke.sh

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/z2r_cookies_smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }

# shellcheck disable=SC1091
source "$ROOT/lib/youtube_media.sh" >/dev/null 2>&1

# --- 1. Netscape-фикстура -----------------------------------------------------
netscape="$TMP/cookies.txt"
printf '# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tsecret_sid_42\n.youtube.com\tTRUE\t/\tTRUE\t0\tSID\tsid_value\n' > "$netscape"
z2r_media_cookies_parse "$netscape" >/dev/null
[ "${_Z2R_MEDIA_COOKIE_MODE:-}" = netscape ] && ok "Netscape: режим через глобаль" || bad "Netscape: режим ${_Z2R_MEDIA_COOKIE_MODE:-}"
[ "$_Z2R_MEDIA_COOKIE_SID" = secret_sid_42 ] && ok "Netscape: SAPISID найден" || bad "Netscape: SAPISID '$_Z2R_MEDIA_COOKIE_SID'"
st="$(z2r_media_cookies_parse "$netscape")"
[ "$st" = "netscape 1" ] && ok "Netscape: stdout-строка 'netscape 1'" || bad "Netscape: stdout '$st'"

# --- 2. Строка Cookie ---------------------------------------------------------
hdr="$TMP/header.txt"
printf 'SID=abc; SAPISID=hdr_sid_9; HSID=def; __Secure-3PSID=xyz\n' > "$hdr"
z2r_media_cookies_parse "$hdr" >/dev/null
[ "${_Z2R_MEDIA_COOKIE_MODE:-}" = header ] && ok "Строка Cookie: режим header" || bad "Строка Cookie: режим ${_Z2R_MEDIA_COOKIE_MODE:-}"
[ "$_Z2R_MEDIA_COOKIE_SID" = hdr_sid_9 ] && ok "Строка Cookie: SAPISID найден" || bad "Строка Cookie: SAPISID '$_Z2R_MEDIA_COOKIE_SID'"
[ "$_Z2R_MEDIA_COOKIE_LINE" = "SID=abc; SAPISID=hdr_sid_9; HSID=def; __Secure-3PSID=xyz" ] \
  && ok "Строка Cookie: линия для -H Cookie сохранена" \
  || bad "Строка Cookie: линия '$_Z2R_MEDIA_COOKIE_LINE'"

# префикс «Cookie: » срезается
printf 'Cookie: SID=abc; SAPISID=hdr_sid_9\n' > "$hdr"
z2r_media_cookies_parse "$hdr" >/dev/null
[ "$_Z2R_MEDIA_COOKIE_LINE" = "SID=abc; SAPISID=hdr_sid_9" ] \
  && ok "Строка Cookie: префикс Cookie: срезан" || bad "Префикс не срезан: '$_Z2R_MEDIA_COOKIE_LINE'"

# мусор без пары имя=значение — линия пустая, режим header
printf 'just_some_garbage_text\n' > "$hdr"
z2r_media_cookies_parse "$hdr" >/dev/null
{ [ "${_Z2R_MEDIA_COOKIE_MODE:-}" = header ] && [ -z "$_Z2R_MEDIA_COOKIE_LINE" ]; } \
  && ok "Мусор: линия пустая (заголовок не уйдёт)" || bad "Мусор: линия '$_Z2R_MEDIA_COOKIE_LINE'"

# --- 3. Пустой файл -----------------------------------------------------------
: > "$TMP/empty.txt"
z2r_media_cookies_parse "$TMP/empty.txt" >/dev/null
[ "${_Z2R_MEDIA_COOKIE_MODE:-}" = none ] && ok "Пустой файл: режим none" || bad "Пустой файл: ${_Z2R_MEDIA_COOKIE_MODE:-}"

# --- 4. Сабшелл-потеря (почему $(…) нельзя) -----------------------------------
# Внутри command substitution глобали живут, наружу не выходят — потому
# z2r_media_api обязан звать парсер без $(…).
child="$(z2r_media_cookies_parse "$netscape" >/dev/null; printf 'mode=%s sid=%s' "${_Z2R_MEDIA_COOKIE_MODE:-}" "${_Z2R_MEDIA_COOKIE_SID:-}")"
case "$child" in
  "mode=netscape sid=secret_sid_42") ok 'сабшелл: внутри $(…) глобали живут (снаружи — нет)' ;;
  *) bad "сабшелл: неожиданно [$child]" ;;
esac

# --- 5. Статика z2r_media_api --------------------------------------------------
sed -n '/^z2r_media_api()/,/^}/p' "$ROOT/lib/youtube_media.sh" > "$TMP/api.sh"
[ -s "$TMP/api.sh" ] || { echo "FAIL: z2r_media_api не извлечена"; exit 1; }
grep -q 'z2r_media_cookies_parse "$cf" >/dev/null' "$TMP/api.sh" \
  && ok "api: парсер в той же оболочке (stdout гасится)" \
  || bad "api: парсер всё ещё через command substitution"
grep -q 'st=$(z2r_media_cookies_parse' "$TMP/api.sh" \
  && bad "api: остался вызов st=\$(parse)" || ok "api: нет \$(parse)-вызова"
grep -q -- '-s $kflag' "$TMP/api.sh" \
  && ok "api: -k вынесен в \$kflag" || bad "api: -k всё ещё безусловен"
grep -q 'kflag=""' "$TMP/api.sh" \
  && ok "api: credentialed-ветка гасит -k" || bad "api: kflag не гасится при куках"
grep -q -- '--cacert "$ca"' "$TMP/api.sh" \
  && ok "api: CA-бандл подсунут явно" || bad "api: нет --cacert для credentialed-запроса"

echo "----"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
