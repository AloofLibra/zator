#!/usr/bin/env bash
#
# Smoke-тест сборки изолированного плана nfqws2 (supersweep_probe_config).
#
# Регрессия из ревью PR #92: план пробы копирует шаблон z2r_tcp_tls_common
# со всеми нумерованными стратегиями — включая randfake/hostshuffler/
# randstream, чьи функции живут в lua/rand-desync.lua, — но фиксированный
# lua-init список пробы модуль не грузил: фоновый прогон либо сыплет
# Lua-ошибками (health-check останавливает его), либо проверяет эти слоты
# пустыми, не как основной демон.
#
# Покрывает (синтетическое дерево, без бинарника и сети):
#   1. план собирается: qnum/uid, приватные locked.lua/sni-pool.lua
#      (пути переписаны на $dir), шаблон со стратегиями, РОВНО один --new,
#      заголовок профиля с circular_locked:key=N, --import;
#   2. регрессия: rand-стратегии шаблона сопровождаются приватной копией
#      --lua-init=@$dir/rand-desync.lua;
#   3. старой установке без lua/rand-desync.lua — тихий пропуск (без инита);
#   4. wssize_ramp в изолированном плане выключен (ramp_enable=0 форсом).
#
# Изоляция: ZATOR_ROOT/ORCH_DIR/Z2R_SUPERSWEEP_DIR во временной папке,
# реальные orchestra/locked.lua и lua/sni-pool.lua из репозитория.
# Запуск:  bash tests/supersweep_probe_smoke.sh

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/z2r_probe_smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }

export ZATOR_ROOT="$TMP/zator" ORCH_DIR="$TMP/orch" Z2R_SUPERSWEEP_DIR="$TMP/ss"
export Z2R_SUPERSWEEP_AUTOEXCLUDE=1 DESYNC_MARK=0x40000000
mkdir -p "$ZATOR_ROOT/lua" "$ORCH_DIR" "$Z2R_SUPERSWEEP_DIR"

# реальные lua-файлы: sed-анкоры (local LOCKED_PATH/POOL_TSV) обязаны сработать
cp "$ROOT/orchestra/locked.lua" "$ZATOR_ROOT/lua/locked.lua"
cp "$ROOT/lua/sni-pool.lua" "$ZATOR_ROOT/lua/sni-pool.lua"
cp "$ROOT/lua/rand-desync.lua" "$ZATOR_ROOT/lua/rand-desync.lua"

# config-фикстура: шаблон с rand-стратегиями + блок стандартного профиля 1.
# Маркеры блока — ВНУТРИ кавычек NFQWS2_OPT (как в живом config.default):
# план-awk читает только этот блок.
cfg="$TMP/config"
cat > "$cfg" <<'EOF'
FWTYPE=iptables
NFQWS2_OPT="
--blob=maxru:@/opt/zator/files/fake/tls_clienthello_max_ru.bin
--blob=z2r_prof_1:@/opt/zator/files/fake/tls_clienthello_max_ru.bin
--template=z2r_tcp_tls_common
--lua-desync=fake:blob=maxru:repeats=1:strategy=5
--lua-desync=randfake:blob=maxru:pad_min=64:pad_max=560:strategy=46
--lua-desync=hostshuffler:host=www.google.com:chunk_min=1:chunk_max=4:strategy=51
--lua-desync=randstream:split_min=2:split_max=4:seqovl_min=100:seqovl_max=700:strategy=53
--new
#Z2R_AUTO_STANDARD_1_BEGIN
--filter-tcp=443 --filter-l7=tls
--hostlist=/opt/zator/extra_strats/TCP_YT_list.txt
--import=z2r_tcp_tls_common
#Z2R_AUTO_STANDARD_1_END
"
EOF

# lib/config.sh даёт config_get_var; функция пробы извлекается без тяжёлых зависимостей
# shellcheck disable=SC1091
source "$ROOT/lib/config.sh" >/dev/null 2>&1
sed -n '/^supersweep_probe_config()/,/^}/p' "$ROOT/lib/supersweep_probe.sh" > "$TMP/func.sh"
[ -s "$TMP/func.sh" ] || { echo "FAIL: supersweep_probe_config не извлечена"; exit 1; }
# shellcheck disable=SC1090
source "$TMP/func.sh"

args="$Z2R_SUPERSWEEP_DIR/probe/nfqws2.args"

# --- 1. План собирается ---------------------------------------------------------
supersweep_probe_config 1 "$cfg" || { echo "FAIL: supersweep_probe_config rc=$?"; exit 1; }
[ -s "$args" ] && ok "план собран (nfqws2.args не пуст)" || bad "nfqws2.args пуст/нет"
grep -q -- '--uid=65533:65533' "$args" && ok "uid 65533:65533" || bad "нет uid"
grep -q -- '--autoexclude=0' "$args" && ok "autoexclude=0 (env-режим без пробы --help)" || bad "нет autoexclude=0"
grep -q -- "--lua-init=@$Z2R_SUPERSWEEP_DIR/probe/locked.lua" "$args" && ok "приватный locked.lua в инитах" || bad "нет locked.lua инита"
grep -q -- "--lua-init=@$Z2R_SUPERSWEEP_DIR/probe/sni-pool.lua" "$args" && ok "приватный sni-pool.lua в инитах" || bad "нет sni-pool.lua инита"
grep -q "LOCKED_PATH = \"$Z2R_SUPERSWEEP_DIR/probe/locked.tsv\"" "$Z2R_SUPERSWEEP_DIR/probe/locked.lua" \
  && ok "LOCKED_PATH переписан на приватный tsv" || bad "LOCKED_PATH не переписан"
grep -q -- '--template=z2r_tcp_tls_common' "$args" && ok "шаблон в плане" || bad "нет шаблона"
[ "$(grep -c '^--new$' "$args")" = 1 ] && ok "ровно один --new (разделитель шаблона)" || bad "--new: $(grep -c '^--new$' "$args") шт."
grep -q -- '--lua-desync=circular_locked:key=1' "$args" && ok "заголовок профиля 1 (circular_locked:key=1)" || bad "нет circular_locked:key=1"
grep -q -- '--import=z2r_tcp_tls_common' "$args" && ok "import шаблона в плане" || bad "нет --import"
grep -q -- '--lua-desync=randfake:.*strategy=46' "$args" && ok "rand-стратегия 46 доезжает до плана" || bad "нет strategy=46"

# --- 2. Регрессия: rand-desync.lua в Lua-окружении пробы ------------------------
grep -q -- "--lua-init=@$Z2R_SUPERSWEEP_DIR/probe/rand-desync.lua" "$args" \
  && ok "РЕГРЕССИЯ закрыта: rand-desync.lua грузится пробой" \
  || bad "rand-desync.lua не в lua-init (rand-стратегии без модуля!)"
[ -f "$Z2R_SUPERSWEEP_DIR/probe/rand-desync.lua" ] \
  && ok "приватная копия rand-desync.lua создана" || bad "копии rand-desync.lua нет"

# --- 3. Старой установке без модуля — тихий пропуск ------------------------------
rm -f "$ZATOR_ROOT/lua/rand-desync.lua" "$Z2R_SUPERSWEEP_DIR/probe/nfqws2.args"
supersweep_probe_config 1 "$cfg" || { echo "FAIL: rc!=0 без rand-desync.lua"; exit 1; }
if grep -q 'rand-desync' "$args"; then
  bad "без модуля инит всё равно есть"
else
  ok "без rand-desync.lua — тихий пропуск (старая установка)"
fi

# --- 4. wssize_ramp в изолированном плане выключен -------------------------------
grep -q -- '--lua-desync=wssize_ramp' "$args" \
  && bad "wssize_ramp попал в план (должен быть выключен)" \
  || ok "wssize_ramp в изолированном плане отсутствует"

echo "----"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
