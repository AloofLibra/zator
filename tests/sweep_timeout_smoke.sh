#!/usr/bin/env bash
#
# Smoke-тест диалога таймаута проверок (orch_ask_sweep_timeout + применение).
#
# Регрессия из ревью PR #92: сеттер z2r_tls_timeouts_set (экспорт
# Z2R_TLS_MAX_TIME/DL) звался ВНУТРИ $(orch_ask_sweep_timeout) и умирал в
# command substitution — родитель проверял только отмену, и ввод 30 оставлял
# фактические 5/10 с. Вторая половина регрессии: lib/netcheck.sh присваивал
# дефолты БЕЗ env-guard, и фоновый re-exec суперсвипа (заново source-ящий
# библиотеку) затирал экспортированное значение обратно в 5/10.
#
# Покрывает:
#   1. диалог функционально: «30» => stdout «30», значения в вызывающей
#      оболочке НЕ тронуты (чистый контракт orch_ask_*); «0» => «0»;
#      «99»/мусор => повторный ввод; EOF/Enter => пусто;
#   2. вызывающий применяет: t_out + z2r_tls_timeouts_set => экспорт 30/60
#      (printenv видит);
#   3. netcheck.sh env-guard: экспортированные 30/60 переживают source,
#      без окружения — дефолты 5/10;
#   4. статика: оба вызова применяют сеттер после диалога, фоновый re-exec
#      доносит переменные явно.
#
# Изоляция: всё во временной папке, без сети и /opt.
# Запуск:  bash tests/sweep_timeout_smoke.sh

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/z2r_timeout_smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }

plain=""; yellow=""
sed -n '/^orch_ask_sweep_timeout()/,/^}/p' "$ROOT/lib/strategies.sh" > "$TMP/dialog.sh"
[ -s "$TMP/dialog.sh" ] || { echo "FAIL: orch_ask_sweep_timeout не извлечена"; exit 1; }

# --- 1. Диалог: чистый, без побочного эффекта ----------------------------------
export Z2R_TLS_MAX_TIME=custom_sentinel Z2R_TLS_DL_MAX_TIME=custom_sentinel
source "$TMP/dialog.sh"

out="$(printf '30\n' | orch_ask_sweep_timeout 2>/dev/null)"
[ "$out" = "30" ] && ok "диалог: 30 => stdout 30" || bad "диалог: 30 => '$out'"
if [ "$Z2R_TLS_MAX_TIME" = custom_sentinel ]; then
  ok "диалог: чистый — значения вызывающей оболочки не тронуты"
else
  bad "диалог: побочный эффект, Z2R_TLS_MAX_TIME=$Z2R_TLS_MAX_TIME"
fi

out="$(printf '0\n' | orch_ask_sweep_timeout 2>/dev/null)"
[ "$out" = "0" ] && ok "диалог: 0 => отмена" || bad "диалог: 0 => '$out'"

out="$(printf '99\n7\n' | orch_ask_sweep_timeout 2>/dev/null)"
[ "$out" = "7" ] && ok "диалог: 99 => повтор, затем 7 => 7" || bad "диалог: 99/7 => '$out'"

out="$(printf 'abc\n' | orch_ask_sweep_timeout 2>/dev/null || true)"
[ -z "$out" ] && ok "диалог: EOF на мусоре => пусто (отмена по вызывающему)" || bad "диалог: мусор/EOF => '$out'"

# --- 2. Вызывающий применяет значение ------------------------------------------
# shellcheck disable=SC1091
source "$ROOT/lib/netcheck.sh" >/dev/null 2>&1
unset Z2R_TLS_MAX_TIME Z2R_TLS_DL_MAX_TIME
t_out="$(printf '30\n' | orch_ask_sweep_timeout 2>/dev/null)"
# зеркало кода вызывающего (orch_run_auto_sweep / supersweep_menu)
if [ "$t_out" != "0" ] && [ -n "$t_out" ]; then
  z2r_tls_timeouts_set "$t_out"
fi
[ "$(printenv Z2R_TLS_MAX_TIME)" = "30" ] && ok "применение: экспорт Z2R_TLS_MAX_TIME=30" || bad "применение: MAX=$(printenv Z2R_TLS_MAX_TIME 2>&1)"
[ "$(printenv Z2R_TLS_DL_MAX_TIME)" = "60" ] && ok "применение: экспорт Z2R_TLS_DL_MAX_TIME=60" || bad "применение: DL=$(printenv Z2R_TLS_DL_MAX_TIME 2>&1)"

# --- 3. netcheck.sh env-guard: экспорт переживает повторный source -------------
res="$(Z2R_TLS_MAX_TIME=30 Z2R_TLS_DL_MAX_TIME=60 bash -c 'source lib/netcheck.sh >/dev/null 2>&1; printf "%s/%s" "$Z2R_TLS_MAX_TIME" "$Z2R_TLS_DL_MAX_TIME"' 2>/dev/null)"
[ "$res" = "30/60" ] && ok "netcheck: экспорт 30/60 переживает source" || bad "netcheck: source затёр 30/60 => '$res'"
# дефолты — в чистом окружении: свой экспорт из п.2 не должен мешать
res="$(env -u Z2R_TLS_MAX_TIME -u Z2R_TLS_DL_MAX_TIME bash -c 'source lib/netcheck.sh >/dev/null 2>&1; printf "%s/%s" "$Z2R_TLS_MAX_TIME" "$Z2R_TLS_DL_MAX_TIME"' 2>/dev/null)"
[ "$res" = "5/10" ] && ok "netcheck: без окружения — дефолты 5/10" || bad "netcheck: дефолты => '$res'"

# --- 4. Статика: вызовы применяют, фон доносит ---------------------------------
for f in "$ROOT/lib/strategies.sh" "$ROOT/lib/supersweep.sh"; do
  label="$(basename "$f")"
  grep -q 'z2r_tls_timeouts_set "$t_out"' "$f" \
    && ok "$label: вызывающий применяет сеттер после диалога" \
    || bad "$label: применение значения у вызывающего не найдено"
done
grep -q 'z2r_tls_timeouts_set "$ans"' "$TMP/dialog.sh" \
  && bad "диалог: сеттер всё ещё внутри (не чистый)" \
  || ok "диалог: сеттера внутри нет (чистый orch_ask_*)"
grep -q 'export Z2R_TLS_MAX_TIME' "$ROOT/lib/supersweep_probe.sh" \
  && ok "supersweep_probe: фоновый re-exec доносит таймаут явно" \
  || bad "supersweep_probe: нет явного экспорта таймаута в фон"

echo "----"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
