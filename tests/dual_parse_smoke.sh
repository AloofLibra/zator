#!/usr/bin/env bash
#
# Smoke-тест разбора dual-вывода TLS-движка (v4 строки 1-3, v6 строки 4-6)
# в автопрогоне и воркерах суперсвипа.
#
# Регрессия из ревью PR: второй read-блок с СОБСТВЕННЫМ here-string
# `<<< "$out"` читает вывод с первой строки — в переменные v12_6/v13_6/dl_6
# попадали v4-строки, автопрогон показывал и учитывал IPv4 под видом IPv6
# (зелёная только по v6 стратегия при этом терялась целиком).
#
# Покрывает:
#   0. антипаттерн: нигде в lib/ и CGI нет read-блока, начинающегося с
#      `IFS= read -r v12_6` — отдельный here-string = повторное чтение с начала;
#   1. функционально: блок из orch_auto_sweep кладёт строки 4-6 в v6-переменные
#      и оставляет их пустыми на 3-строчном (v4-only) выводе;
#   2. то же для воркера суперсвипа (_supersweep_worker_profile);
#   3. гейт v6_on (`z2r_ipv6_available && … != "N"`) остаётся в обоих файлах;
#   4. вердикт TLS-ветки — из общего z2r_tls_short_result_dual (токен ok и
#      суффикс « (IPv6)» при победе только v6), блок учёта вердикт не затирает;
#      движок dual прогнан на фикстурах: v4 fail + v6 ok / обе зелёные / noaddr.
#
# Изоляция: только извлечённые блоки и временная папка, без сети и /opt.
# Запуск:  bash tests/dual_parse_smoke.sh

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/z2r_dual_smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }

# --- 0. антипаттерн: отдельный v6-блок с собственным here-string ------------
antibad=0
for f in "$ROOT"/lib/*.sh "$ROOT"/webui/cgi-bin/*.sh; do
  if grep -q '{ IFS= read -r v12_6' "$f"; then
    bad "антипаттерн: отдельный v6-read-блок в $f"
    antibad=1
  fi
done
[ "$antibad" = 0 ] && ok "антипаттерн отсутствует (lib/ и CGI)"

# --- извлечение combined-блока: строка с dl;\ + строка, кончающаяся
# dl_6; } <<< "$out" (index(), не regex — без экранирования фигурных скобок)
extract_block() {
  local f="$1" out="$2"
  awk '
    index($0, "{ IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; \\") > 0 {
      hold = $0
      if ((getline nxt) > 0 && index(nxt, "IFS= read -r v12_6; IFS= read -r v13_6; IFS= read -r dl_6; } <<< ") > 0) {
        print hold; print nxt; found = 1
      }
      next
    }
    END { exit(found ? 0 : 1) }
  ' "$f" > "$out"
}

# --- функциональная проверка одного файла ------------------------------------
# $1 = файл, $2 = метка для сообщений
check_file() {
  local f="$1" label="$2"
  extract_block "$f" "$TMP/block.sh" \
    || { bad "$label: combined-блок не найден"; return 1; }

  # dual-вывод: v4 строки 1-3, v6 строки 4-6 (формат z2r_tls_check_target_dual)
  local out v12 v13 dl v12_6 v13_6 dl_6
  out='v12_v4|200|1.2|3.4|-
v13_v4|200|1.2|3.4|-
dl_v4|0|200|1024|1.5|-
v12_v6|200|1.2|3.4|-
v13_v6|200|1.2|3.4|-
dl_v6|0|200|2048|0.9|-'
  v12=""; v13=""; dl=""; v12_6=""; v13_6=""; dl_6=""
  eval "$(cat "$TMP/block.sh")"
  [ "$v12" = "v12_v4|200|1.2|3.4|-" ] || bad "$label: v12 не строка 1"
  [ "$v13_6" = "v13_v6|200|1.2|3.4|-" ] || bad "$label: v13_6 не строка 5"
  [ "$dl_6" = "dl_v6|0|200|2048|0.9|-" ] || bad "$label: dl_6 не строка 6"
  if [ "$v12_6" = "v12_v6|200|1.2|3.4|-" ]; then
    ok "$label: v6-переменные читают строки 4-6"
  else
    bad "$label: v12_6='$v12_6' (ожидалась строка 4)"
  fi

  # 3-строчный вывод (v4-only, z2r_tls_check_target): v6-переменные пусты,
  # гейт v6_on остаётся выключенным
  out='v12_v4|200|1.2|3.4|-
v13_v4|200|1.2|3.4|-
dl_v4|0|200|1024|1.5|-'
  v12=""; v13=""; dl=""; v12_6=""; v13_6=""; dl_6=""
  eval "$(cat "$TMP/block.sh")"
  if [ -z "$v12_6" ] && [ -z "$v13_6" ] && [ -z "$dl_6" ]; then
    ok "$label: v4-only вывод оставляет v6-переменные пустыми"
  else
    bad "$label: v4-only вывод попал в v6-переменные (v12_6='$v12_6')"
  fi

  # гейт v6_on прилагается к блоку в том же файле
  grep -q 'z2r_ipv6_available && \[ -n "$v12_6" \]' "$f" \
    && ok "$label: гейт v6_on на месте" \
    || bad "$label: потерян гейт v6_on (z2r_ipv6_available && v12_6)"
}

check_file "$ROOT/lib/strategies.sh" "автопрогон (orch_auto_sweep)"
check_file "$ROOT/lib/supersweep.sh" "воркер суперсвипа"

# --- orch_extra_verdict: единый блок из 6 read (контракт не сломан) ----------
sed -n '/^orch_extra_verdict()/,/^}/p' "$ROOT/lib/strategies.sh" > "$TMP/extra.sh"
[ -s "$TMP/extra.sh" ] && ok "orch_extra_verdict извлечена" || bad "orch_extra_verdict не извлечена"
grep -q 'IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; IFS= read -r v12_6' "$TMP/extra.sh" \
  && ok "orch_extra_verdict: один here-string на 6 строк" \
  || bad "orch_extra_verdict: v6-чтение разбито на блоки"

# --- Вердикт TLS-ветки: общий z2r_tls_short_result_dual, а не v4-вердикт ----
# Ревью PR #92: даже при правильном чтении строк short оставался вердиктом v4
# (токен fail при победе v6). Веткa обязана звать общий движок, блок учёта
# не должен затирать вердикт (суффикс « (IPv6)» — только медиа-строке).
for f in "$ROOT/lib/strategies.sh" "$ROOT/lib/supersweep.sh"; do
  label="$(basename "$f")"
  grep -q 'short="$(z2r_tls_short_result_dual "$v12" "$v13" "$dl" "$v12_6" "$v13_6" "$dl_6" "$tls_pref")"' "$f" \
    && ok "$label: TLS-вердикт через z2r_tls_short_result_dual" \
    || bad "$label: TLS-ветка не зовёт z2r_tls_short_result_dual"
  grep -q 'if \[ -n "$media_text" \]; then' "$f" \
    && ok "$label: суффикс (IPv6) только медиа-строке (вердикт не затирается)" \
    || bad "$label: блок учёта всё ещё затирает вердикт без guard'а media_text"
done

# --- Функционально: движок dual на фикстурах (кейс ревью: v4 таймаут, v6 ок) --
ui_bytes_human()  { printf '%s Б' "$1"; }
ui_seconds_human() { printf '%s с' "$1"; }
# shellcheck disable=SC1091
source "$ROOT/lib/netcheck.sh" >/dev/null 2>&1
res="$(z2r_tls_short_result_dual "N|000|-|-|-" "N|000|-|-|-" "56|000|0|0.0" \
    "ok|200|1.2|3.4|-" "ok|200|1.2|3.4|-" "0|200|65536|0.9" any 2>/dev/null)"
case "$res" in
  ok\|*" (IPv6)") ok "движок: v4 fail + v6 ok => ok|… (IPv6) [$res]" ;;
  *) bad "движок: v4 fail + v6 ok => [$res] (ожидался токен ok с (IPv6))" ;;
esac
res="$(z2r_tls_short_result_dual "ok|200|1.2|3.4|-" "ok|200|1.2|3.4|-" "0|200|65536|0.9" \
    "ok|200|1.2|3.4|-" "ok|200|1.2|3.4|-" "0|200|65536|0.9" any 2>/dev/null)"
case "$res" in
  ok\|*" (IPv6)") bad "движок: v4 ok + v6 ok не должен нести (IPv6) [$res]" ;;
  ok\|*) ok "движок: обе семьи зелёные => вердикт v4 без суффикса" ;;
  *) bad "движок: v4 ok + v6 ok => [$res]" ;;
esac
res="$(z2r_tls_short_result_dual "ok|200|1.2|3.4|-" "ok|200|1.2|3.4|-" "0|200|65536|0.9" \
    "N|000|-|-|-" "N|000|-|-|-" "skip" any 2>/dev/null)"
case "$res" in
  ok\|*" (IPv6)") bad "движок: v6 noaddr не должен давать (IPv6) [$res]" ;;
  ok\|*) ok "движок: домен без AAAA => вердикт v4" ;;
  *) bad "движок: v6 noaddr => [$res]" ;;
esac

echo "----"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
