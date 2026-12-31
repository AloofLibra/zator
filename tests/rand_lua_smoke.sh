#!/usr/bin/env bash

# Тест rand-модулей ветки exp/rand-tls-quic (lua/rand-desync.lua,
# lua/rand-quic.lua) — статические инварианты, которые не ловит ни один
# другой смоук (там экспериментальные строки наоборот вырезаются):
#  - каждая соль в QUIC_SALTS — ровно 20 байт (40 hex): живой прецедент —
#    усечённая соль T051 тихо отключала quicrand для GQUIC (guard #salt~=20);
#  - СИНХРОН ИНСТАЛЛЯТОРА: каждый lua-файл из --lua-init в config.default
#    известен z2r.sh (скачивание/проверка наличия) — raw-путь лаунчера
#    докачивает модули именно им; без синхрона конфиг ссылается на
#    несуществующие файлы и демон не стартует;
#  - стратегии 33-38 (P5 quicrand) и 45-53 (tpl) присутствуют в config
#    (регрессия cad9169: регион стратегий молча заменялся комментарием);
#  - синтаксис Lua (luac -p либо lua loadfile; нет интерпретатора — блок
#    пропускается: quick-режим tests/run.sh гоняет luac отдельно).

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*" >&2; }

RQ="$(tr -d '\r' < "$REPO_DIR/lua/rand-quic.lua")"
CFG="$(tr -d '\r' < "$REPO_DIR/config.default")"
Z2R="$(tr -d '\r' < "$REPO_DIR/z2r.sh")"

# --- 1. QUIC-соли: каждая — ровно 20 байт ------------------------------------

salts_block="$(sed -n '/^local QUIC_SALTS = {/,/^}/p' <<<"$RQ")"
[ -n "$salts_block" ] || fail "таблица QUIC_SALTS не найдена в rand-quic.lua"
n_salts=0
while IFS= read -r hex; do
  [ -n "$hex" ] || continue
  n_salts=$((n_salts + 1))
  printf '%s' "$hex" | grep -Eq '^[0-9A-Fa-f]+$' \
    || fail "QUIC_SALTS: '${hex}' не hex-строка"
  [ "${#hex}" -eq 40 ] \
    || fail "QUIC_SALTS: соль #${n_salts} (${hex}) — ${#hex} hex-символов вместо 40 (усечение как у T051 тихо отключает эту версию)"
done < <(grep -o 'parse_hex("[0-9A-Fa-f]*")' <<<"$salts_block" \
  | grep -o '"[0-9A-Fa-f]*"' | tr -d '"')
[ "$n_salts" -ge 8 ] || fail "в QUIC_SALTS распарсено ${n_salts} солей (<8) — таблица изменилась?"
ok "QUIC-соли: ${n_salts} шт., все по 20 байт"

# --- 2. Синхрон config.default <-> z2r.sh (raw-инсталляция) -------------------

miss=0
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -q "lua/${name}" <<<"$Z2R" || {
    echo "z2r.sh не знает lua/${name}: нет скачивания/проверки — raw-путь оставит роутер без модуля" >&2
    miss=1
  }
done < <(grep -oE -e '--lua-init=@/opt/zator/lua/[A-Za-z0-9_.-]+' <<<"$CFG" | sed 's#.*/##' | sort -u)
[ "$miss" = 0 ] || fail "нарушен синхрон инсталлятора с --lua-init из config.default"
ok "все --lua-init из config.default известны z2r.sh"

# --- 3. Стратегии ветки в config.default --------------------------------------

p5_block="$(sed -n '/circular_locked:key=5/,/#Z2R_CUSTOM_P5_BEGIN/p' <<<"$CFG")"
[ -n "$p5_block" ] || fail "P5-блок не найден в config.default"
for n in 33 34 35 36 37 38; do
  grep -q "quicrand:.*strategy=${n}" <<<"$p5_block" \
    || fail "в P5-блоке нет quicrand strategy=${n}"
done
tpl_block="$(sed -n '1,/#Z2R_CUSTOM_TPL_BEGIN/p' <<<"$CFG")"
for n in 45 46 47 48 49 50 51 52 53; do
  grep -q "strategy=${n}" <<<"$tpl_block" \
    || fail "в tpl-блоке нет strategy=${n} (потеря при правке конфига)"
done
grep -q 'hostshuffler:sni_pool:chunk_min=1:chunk_max=4:strategy=52' <<<"$tpl_block" \
  || fail "комбо 52 (fake + hostshuffler:sni_pool) изменилось — проверить связку с locked.lua"

# --- 4. Офлайн-харнесс quicrand на месте ---------------------------------------

[ -f "$REPO_DIR/tools/z2r-quictest.lua" ] \
  || fail "нет tools/z2r-quictest.lua (зеркальная GCM-проверка quicrand)"
grep -q "quicrand_test" "$REPO_DIR/tools/z2r-quictest.lua" \
  || fail "tools/z2r-quictest.lua не вызывает quicrand_test"

# --- 5. Синтаксис Lua (если интерпретатор есть) --------------------------------

LUA_BIN=""
LUA_MODE=""
if command -v luac >/dev/null 2>&1; then
  LUA_BIN="luac"; LUA_MODE="luac"
else
  for c in lua5.1 lua5.2 lua5.3 lua5.4 lua luajit; do
    if command -v "$c" >/dev/null 2>&1; then LUA_BIN="$c"; LUA_MODE="loadfile"; break; fi
  done
fi
if [ -n "$LUA_BIN" ]; then
  for f in lua/rand-desync.lua lua/rand-quic.lua orchestra/locked.lua tools/z2r-quictest.lua; do
    if [ "$LUA_MODE" = "luac" ]; then
      luac -p "$REPO_DIR/$f" || fail "синтаксис $f"
    else
      "$LUA_BIN" -e 'assert(loadfile(arg[1]))' "$REPO_DIR/$f" || fail "синтаксис $f"
    fi
  done
  ok "синтаксис lua-модулей (${LUA_BIN})"
else
  echo "skip: lua/luac не найдены — синтаксис проверен не был" >&2
fi

echo "rand lua smoke ok"
