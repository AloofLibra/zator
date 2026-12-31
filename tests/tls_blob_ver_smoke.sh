#!/usr/bin/env bash
#
# Smoke-тест POST tls_blob_ver (WebUI, settings.cgi -> api_tls_blob_ver_set):
# TLS-сигнатура фейков по профилям (blob_vers.tsv).
#
# Регрессии из ревью PR:
#   • смена сигнатуры ОДНОГО профиля перезаписывала строки всех профилей —
#     цикл по blob_vers_supported_profiles игнорировал запрошенный $profile;
#   • тело 200-ответа теряло открывающую "{" — невалидный JSON, fetch().json()
#     на панели падал уже после применённой настройки.
#
# Покрывает:
#   1. profile=1 value=02 — в tsv ТОЛЬКО строка профиля 1; ответ — валидный JSON;
#   2. profile=2 value=03 — строка профиля 1 сохраняется (per-profile);
#   3. profile=8 value=global — очистка только профиля 8;
#   4. profile=99 — 400, tsv не меняется;
#   5. value=04 — 400 (валидатор принимает 01|02|03|alt|orig), value=alt — ок;
#   6. profile=all value=03 — перезапись всех (зеркало CLI tls_blob_vers_all_pick);
#   7. profile=all value="" — очистка всех.
#
# Изоляция: ORCH_DIR во временной папке — реальные blob_vers_* из
# lib/orchestra_state.sh пишут только туда; blob_vers_apply_file, рестарт
# сервиса и телеметрия застаблены — живой /opt/zapret2/config не трогается
# даже на роутере.
#
# Запуск:  bash tests/tls_blob_ver_smoke.sh

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/webui/cgi-bin/_lib.sh"
TMP="$(mktemp -d /tmp/z2r_blobver_smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }

export ORCH_DIR="$TMP/orch"
mkdir -p "$ORCH_DIR"
# shellcheck disable=SC1091
source "$ROOT/lib/orchestra_state.sh"

# api_tls_blob_ver_set объявлена в _lib.sh от колонки 0; остальное из _lib.sh
# не извлекаем (тянет CGI-окружение и тяжёлые lib-зависимости).
sed -n '/^api_tls_blob_ver_set()/,/^}/p' "$LIB" > "$TMP/handler.sh"
[ -s "$TMP/handler.sh" ] || { echo "FAIL: api_tls_blob_ver_set не извлечена"; exit 1; }
# shellcheck disable=SC1090
source "$TMP/handler.sh"

# --- стабы CGI-окружения ------------------------------------------------------
# send_error в _lib.sh делает exit 0 — каждый POST гоняется в subshell,
# и стабы пишут результат сами (printf после выхода обработчика не случится).
# Формат res: строка 1 статус, 2 тело JSON (или пусто), 3 текст ошибки.
send_json()  { printf '%s\n%s\n\n' "$1" "$2" >"$TMP/res"; }
send_error() { printf '%s\n\n%s\n' "$1" "$2" >"$TMP/res"; exit 0; }
_service_apply_restart() { _SERVICE_RESTARTED=false; return 0; }
telemetry_notify() { :; }
blob_vers_apply_file() { return 0; }   # живой конфиг не трогаем

run_post() (
  : >"$TMP/res"
  PARAM_PROFILE="$1" PARAM_VALUE="$2"
  api_tls_blob_ver_set
)

post() { run_post "$@"; }
res_status() { sed -n 1p "$TMP/res"; }
res_body()   { sed -n 2p "$TMP/res"; }
res_error()  { sed -n 3p "$TMP/res"; }
vers_row() { awk -F'\t' -v p="$1" '$1==p {print $2; exit}' "$ORCH_BLOB_VERS_TSV" 2>/dev/null; }
check_200() {
  [ "$(res_status)" = "200 OK" ] || { bad "$1: статус $(res_status)"; return 1; }
  case "$(res_body)" in
    "{"*'}') ;;
    *) bad "$1: тело не JSON-объект: '$(res_body)'" ; return 1 ;;
  esac
  case "$(res_body)" in *'"ok":true'*) ;; *) bad "$1: нет ok:true в '$(res_body)'" ; return 1 ;; esac
  ok "$1: 200 + валидный JSON"
}

# --- 1. один профиль: пишется только его строка -------------------------------
post 1 02
check_200 "profile=1 value=02"
[ "$(vers_row 1)" = "02" ] && ok "profile=1: строка 1=02" || bad "profile=1: строка 1='$(vers_row 1)'"
[ -z "$(vers_row 2)" ] && [ -z "$(vers_row 8)" ] \
  && ok "profile=1: чужие строки не тронуты" \
  || bad "profile=1: задеты чужие строки (2='$(vers_row 2)' 8='$(vers_row 8)')"

# --- 2. второй профиль: первый остаётся (регрессия «меняет все») --------------
post 2 03
check_200 "profile=2 value=03"
[ "$(vers_row 1)" = "02" ] && ok "profile=2: строка 1 сохранена (02)" \
  || bad "profile=2: строка 1 перезаписана ('$(vers_row 1)')"
[ "$(vers_row 2)" = "03" ] && ok "profile=2: строка 2=03" || bad "profile=2: строка 2='$(vers_row 2)'"

# --- 3. сброс одного профиля ---------------------------------------------------
post 8 03
post 8 global
check_200 "profile=8 value=global (сброс)"
[ -z "$(vers_row 8)" ] && ok "profile=8: строка очищена" || bad "profile=8: строка осталась ('$(vers_row 8)')"
[ "$(vers_row 1)" = "02" ] && [ "$(vers_row 2)" = "03" ] \
  && ok "profile=8: строки 1/2 сохранены" || bad "profile=8: сброс задел 1/2"

# --- 4. неизвестный профиль: 400, tsv не меняется ------------------------------
post 99 02
[ "$(res_status)" = "400 Bad Request" ] && ok "profile=99: 400" || bad "profile=99: статус $(res_status)"
[ "$(vers_row 1)" = "02" ] && [ "$(vers_row 2)" = "03" ] \
  && ok "profile=99: tsv не менялся" || bad "profile=99: tsv изменён"

# --- 5. значения: 04 отвергнут, alt принят -------------------------------------
post 1 04
[ "$(res_status)" = "400 Bad Request" ] && ok "value=04: 400" || bad "value=04: статус $(res_status)"
case "$(res_error)" in *alt*) ok "value=04: подсказка перечисляет alt" ;; *) bad "value=04: подсказка без alt: '$(res_error)'" ;; esac
post 1 alt
check_200 "value=alt"
[ "$(vers_row 1)" = "alt" ] && ok "value=alt: строка 1=alt" || bad "value=alt: строка 1='$(vers_row 1)'"

# --- 6. profile=all: перезапись всех (зеркало CLI tls_blob_vers_all_pick) -----
post all 03
check_200 "profile=all value=03"
for p in 1 2 3 4 8; do
  [ "$(vers_row "$p")" = "03" ] || bad "profile=all: строка $p='$(vers_row "$p")'"
done
ok "profile=all: все профили = 03"

# --- 7. profile=all value="": очистка всех -------------------------------------
post all ""
check_200 "profile=all value=\"\" (очистка)"
for p in 1 2 3 4 8; do
  [ -z "$(vers_row "$p")" ] || bad "profile=all: строка $p осталась ('$(vers_row "$p")')"
done
ok "profile=all: tsv пуст"

echo "----"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
