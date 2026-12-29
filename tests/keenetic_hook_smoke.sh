#!/usr/bin/env bash
# Смок ndm-хука Keenetic (Entware/000-zapret2.sh).
#
# Песочница во временной папке: фейковые iptables, ip6tables, pidof, sleep и
# init в PATH пишут вызовы в журнал и отвечают заготовленными снимками таблиц
# (формат iptables -S); table и type приходят хуку как от ndm. Ничего не
# пишет в /opt и не трогает реальные iptables. Сценарии — по разделу 2.10
# плана docs/KEENETIC_HOOK_PLAN.md.
#
# ndm запускает хук своим sh, поэтому полный набор сценариев идёт под dash
# (строгий POSIX, если он есть), минимальный — под sh, bash и busybox sh.
# Формат снимков — как печатает iptables 1.4.21 (Entware/Keenetic): CONNMARK
# --set-xmark, тип ICMP числом, протокол ICMPv6 — ipv6-icmp; вариант 1.8.x
# (--or-mark, time-exceeded, icmpv6) проверяется отдельным сценарием.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
HOOK="$ROOT/Entware/000-zapret2.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"
ST="$TMP/st"
Z2="$TMP/zapret2"
ZATOR="$TMP/zator"
LOG="$TMP/hook.log"
SS="$TMP/supersweep"
mkdir -p "$BIN" "$ST" "$Z2/init.d/sysv" "$ZATOR/z2r_lib" "$ZATOR/firewall" \
  "$ZATOR/extra_strats/cache" "$SS/probe"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
count() { grep -c -- "$1" "$ST/calls.log" 2>/dev/null || true; }
last() { tail -n 1 "$LOG"; }
need() { [ "$(count "$1")" = "$2" ] || fail "$3: ожидалось $2 вызовов «$1», получилось $(count "$1"); журнал: $(tr '\n' ';' < "$LOG" | cut -c1-300)"; }
want() { grep -q -- "$1" "$LOG" || fail "$2: в журнале нет «$1»: $(tr '\n' ';' < "$LOG" | cut -c1-300)"; }
wipe() { grep -Ev -e "$2" "$ST/$1" > "$ST/$1.tmp" && mv -f "$ST/$1.tmp" "$ST/$1"; }
noout() { [ -z "$1" ] || fail "$2: хук что-то напечатал: $1"; }
mtime() { stat -c %Y "$1" 2>/dev/null; }
# «Не перезаписан» проверяем по равенству mtime, а перезапись должна попасть в
# более позднюю секунду: ждём момент, гарантированно новее mtime файла (запас
# под грубую гранулярность времени на файловой системе).
newer_than() { local m=$1; while [ "$(date +%s)" -lt $((m + 3)) ]; do sleep 1; done; }

# ---- фейки (POSIX sh: годятся и на роутере) ----
# iptables/ip6tables: состояние — файл <семейство>.<таблица> в формате -S.
cat > "$BIN/iptables" <<'EOF'
#!/bin/sh
ST=${Z2R_HOOK_STATE:?}
me=${0##*/}
echo "$me: $*" >> "$ST/calls.log"
[ -f "$ST/lock" ] && exit 4
table=filter
while [ $# -gt 0 ]; do
	case "$1" in
		-w) shift ;;
		-t) table=$2; shift 2 ;;
		*) break ;;
	esac
done
f="$ST/$me.$table"
case "$1" in
	-S)
		[ -f "$f" ] || exit 1
		if [ -n "${2:-}" ]; then grep -Fx -- "-N $2" "$f"; grep -- "^-A $2 " "$f"; else cat "$f"; fi ;;
	-N) [ -f "$f" ] || : > "$f"; echo "-N $2" >> "$f" ;;
	-A) chain=$2; shift 2; printf -- '-A %s %s\n' "$chain" "$*" >> "$f" ;;
	-I) chain=$2; shift 2; [ "${1:-}" = 1 ] && shift
		awk -v c="$chain" -v r="$*" '!done && index($0, "-A " c " ") == 1 { print "-A " c " " r; done=1 } { print } END { if (!done) print "-A " c " " r }' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" ;;
	-C) chain=$2; shift 2; grep -Fxq -e "-A $chain $*" "$f" ;;
	-D) chain=$2; shift 2
		awk -v x="-A $chain $*" 'found != 1 && $0 == x { found = 1; next } { print }' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f" ;;
	*) exit 0 ;;
esac
EOF
cp "$BIN/iptables" "$BIN/ip6tables"
cat > "$BIN/pidof" <<'EOF'
#!/bin/sh
ST=${Z2R_HOOK_STATE:?}
echo "pidof: $*" >> "$ST/calls.log"
for n; do
	if [ "$n" = tpws2 ] && [ -f "$ST/tpws" ]; then exit 0; fi
	if [ "$n" = nfqws2 ] && [ -f "$ST/daemon" ]; then exit 0; fi
done
exit 1
EOF
cat > "$BIN/sleep" <<'EOF'
#!/bin/sh
echo "sleep: $*" >> "${Z2R_HOOK_STATE:?}/calls.log"
EOF
printf '#!/bin/sh\nexit 0\n' > "$BIN/ndm"
# init: start-fw применяет список «таблица|цепочка|правило» как настоящий
# init (-C || -I); start-fw4 / start-fw6 — одно семейство; при restore_noop
# ничего не делает (restore не помогает).
cat > "$Z2/init.d/sysv/zapret2" <<'EOF'
#!/bin/sh
ST=${Z2R_HOOK_STATE:?}
echo "init: $*" >> "$ST/calls.log"
case "$1" in start-fw) set -- iptables ip6tables ;; start-fw4) set -- iptables ;; start-fw6) set -- ip6tables ;; *) exit 0 ;; esac
[ -f "$ST/restore_noop" ] && exit 0
for fam; do
	f="$ST/apply.$fam"
	[ -f "$f" ] || continue
	while IFS='|' read -r table chain rule; do
		[ -n "$table" ] || continue
		"$fam" -t "$table" -C "$chain" $rule >/dev/null 2>&1 || "$fam" -t "$table" -I "$chain" $rule
	done < "$f"
done
exit 0
EOF
chmod +x "$BIN"/* "$Z2/init.d/sysv/zapret2"
cp "$Z2/init.d/sysv/zapret2" "$TMP/init.orig"

# Хук зовёт reconcile через реальные lib/config.sh и сценарий client scope;
# первая строка lib фиксирует сам факт подключения. Если на машине есть
# настоящий iptables в системных каталогах, вместо bash-сценария ставится
# заглушка с явным путём к фейку: client_scope_firewall_action ставит системные
# каталоги впереди PATH.
{ echo 'echo "config.sh: sourced" >> "${Z2R_HOOK_STATE:-/dev/null}/calls.log" 2>/dev/null'; cat "$ROOT/lib/config.sh"; } > "$ZATOR/z2r_lib/config.sh"
REAL_IPTABLES=0
for d in /opt/bin /opt/sbin /usr/bin /usr/sbin /bin /sbin; do
	[ -e "$d/iptables" ] && REAL_IPTABLES=1
done
if [ "$REAL_IPTABLES" = 0 ]; then
	cp "$ROOT/firewall/client-scope-iptables.sh" "$ZATOR/firewall/"
else
	cat > "$ZATOR/firewall/client-scope-iptables.sh" <<'EOF'
#!/bin/sh
[ "${CLIENT_SCOPE_ENABLE:-0}" = 1 ] || exit 0
I="$Z2R_HOOK_PATH/iptables"
"$I" -t mangle -N ZATOR_CLIENT_SCOPE
"$I" -t mangle -I PREROUTING 1 -m comment --comment zator-client-scope -j ZATOR_CLIENT_SCOPE
EOF
fi
printf 'mark:1\t192.0.2.10\n' > "$ZATOR/extra_strats/cache/client_scope.tsv"
cat > "$ZATOR/z2r_lib/supersweep_transport.sh" <<'EOF'
supersweep_transport_reconcile() { echo "ss: reconcile FWTYPE=${FWTYPE:-}" >> "${Z2R_HOOK_STATE:?}/calls.log"; }
EOF

# ---- правила init (текст — как в common/ipt.sh форка) ----
M='0x40000000/0x40000000'
NO='! -m mark --mark 0x40000000/0x40000000'
CB='--connbytes-dir original --connbytes-mode packets'
CR='--connbytes-dir reply --connbytes-mode packets'
Q='--queue-num 300 --queue-bypass'
V4=(
  "mangle|POSTROUTING|-o eth3 -p tcp $NO -m set --match-set nozapret dst -m set --match-set zport_tcp dst -m connbytes $CB --connbytes 1:20 -j NFQUEUE $Q"
  "mangle|POSTROUTING|-o eth3 -p udp $NO -m set --match-set nozapret dst -m set --match-set zport_udp dst -m connbytes $CB --connbytes 1:5 -j NFQUEUE $Q"
  "mangle|INPUT|-i eth3 -p tcp -m set --match-set nozapret src -m set --match-set zport_tcp src -m connbytes $CR --connbytes 1:10 -j NFQUEUE $Q"
  "mangle|INPUT|-i eth3 -p udp -m set --match-set nozapret src -m set --match-set zport_udp src -m connbytes $CR --connbytes 1:3 -j NFQUEUE $Q"
  "mangle|FORWARD|-i eth3 -p tcp -m set --match-set nozapret src -m set --match-set zport_tcp src -m connbytes $CR --connbytes 1:10 -j NFQUEUE $Q"
  "mangle|FORWARD|-i eth3 -p udp -m set --match-set nozapret src -m set --match-set zport_udp src -m connbytes $CR --connbytes 1:3 -j NFQUEUE $Q"
  "mangle|POSTROUTING|-m mark --mark $M -j CONNMARK --set-xmark 0x40000000/0x40000000"
  "filter|INPUT|-p icmp -m icmp --icmp-type 11 -m connmark --mark $M -j DROP"
  "filter|FORWARD|-p icmp -m icmp --icmp-type 11 -m connmark --mark $M -j DROP"
  "nat|POSTROUTING|-o eth3 -p udp -m mark --mark $M -j MASQUERADE"
)
NO6='-m mark ! --mark 0x40000000/0x40000000'  # 1.8.x печатает отрицание после -m
V6=(
  "mangle|POSTROUTING|-o eth3 -p tcp $NO6 -m set --match-set nozapret6 dst -m set --match-set zport_tcp dst -m connbytes $CB --connbytes 1:20 -j NFQUEUE $Q"
  "mangle|POSTROUTING|-o eth3 -p udp $NO6 -m set --match-set nozapret6 dst -m set --match-set zport_udp dst -m connbytes $CB --connbytes 1:5 -j NFQUEUE $Q"
  "mangle|INPUT|-i eth3 -p tcp -m set --match-set nozapret6 src -m set --match-set zport_tcp src -m connbytes $CR --connbytes 1:10 -j NFQUEUE $Q"
  "mangle|INPUT|-i eth3 -p udp -m set --match-set nozapret6 src -m set --match-set zport_udp src -m connbytes $CR --connbytes 1:3 -j NFQUEUE $Q"
  "mangle|FORWARD|-i eth3 -p tcp -m set --match-set nozapret6 src -m set --match-set zport_tcp src -m connbytes $CR --connbytes 1:10 -j NFQUEUE $Q"
  "mangle|FORWARD|-i eth3 -p udp -m set --match-set nozapret6 src -m set --match-set zport_udp src -m connbytes $CR --connbytes 1:3 -j NFQUEUE $Q"
  "mangle|POSTROUTING|-m mark --mark $M -j CONNMARK --set-xmark 0x40000000/0x40000000"
  "filter|INPUT|-p ipv6-icmp -m icmp6 --icmpv6-type 3 -m connmark --mark $M -j DROP"
  "filter|FORWARD|-p ipv6-icmp -m icmp6 --icmpv6-type 3 -m connmark --mark $M -j DROP"
)
# слои z2r: client scope, keenetic-policy, wssize ramp
SCOPE_RULES=(
  "mangle|PREROUTING|-m comment --comment zator-client-scope -j ZATOR_CLIENT_SCOPE"
  "mangle|ZATOR_CLIENT_SCOPE|-s 192.0.2.10/32 -m comment --comment zator-client-scope -j MARK --set-xmark 0x100/0xff00"
)
POLICY_RULES4=(
  "mangle|POSTROUTING|-o eth3 -p tcp -m set --match-set zport_tcp dst -m mark ! --mark 0xffffaa1/0xffffaa1 -m comment --comment z2r-keenetic-policy -j ACCEPT"
  "mangle|POSTROUTING|-o eth3 -p udp -m set --match-set zport_udp dst -m mark ! --mark 0xffffaa1/0xffffaa1 -m comment --comment z2r-keenetic-policy -j ACCEPT"
)
POLICY_RULES6=("${POLICY_RULES4[@]}")
RAMP_RULES=(
  "mangle|POSTROUTING|-j Z2R_WS_OUT"
  "mangle|INPUT|-j Z2R_WS_IN"
  "mangle|FORWARD|-j Z2R_WS_IN"
  "mangle|Z2R_WS_OUT|-m set --match-set z2r_googlevideo4 dst -p tcp -m tcp --dport 443 -m connbytes $CB --connbytes 21: -m mark ! --mark $M -j NFQUEUE $Q"
  "mangle|Z2R_WS_IN|-m set --match-set z2r_googlevideo4 src -p tcp -m tcp --sport 443 -m connbytes $CR --connbytes 11: -m mark ! --mark $M -j NFQUEUE $Q"
)
KA_RULE="mangle|POSTROUTING|-o eth3 -p tcp $NO -m set --match-set nozapret dst -m set --match-set zport_tcp_k dst -j NFQUEUE $Q"
# чужие правила (MagiTrickle, своя NFQUEUE на другой очереди, свой SNAT)
FOREIGN=(
  "mangle|-A PREROUTING -j MT_WAN_FILTER"
  "mangle|-A INPUT -j MT_INPUT"
  "mangle|-A INPUT -p tcp -m multiport --dports 80,443 -j NFQUEUE --queue-num 5875 --queue-bypass"
  "mangle|-A FORWARD -j MT_FORWARD"
  "mangle|-A POSTROUTING -j MT_POST"
  "mangle|-A POSTROUTING -o eth3 -m mark --mark 0xffffaa1/0xffffaa1 -j ACCEPT"
  "mangle|-A POSTROUTING -m mark --mark 0x100/0xff00 -j CONNMARK --or-mark 0x100"
  "filter|-A INPUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  "filter|-A FORWARD -j MT_FORWARD"
  "nat|-A POSTROUTING -s 192.168.0.0/24 -o eth3 -j MASQUERADE"
)
POLICIES=(
  "mangle|-P PREROUTING ACCEPT
-P INPUT ACCEPT
-P FORWARD ACCEPT
-P OUTPUT ACCEPT
-P POSTROUTING ACCEPT"
  "filter|-P INPUT ACCEPT
-P FORWARD ACCEPT
-P OUTPUT ACCEPT"
  "nat|-P PREROUTING ACCEPT
-P INPUT ACCEPT
-P OUTPUT ACCEPT
-P POSTROUTING ACCEPT"
)
ZAPRET_RE='queue-num 300 |Z2R_WS|-j CONNMARK --set-xmark|zator-client-scope|z2r-keenetic-policy|0x40000000/0x40000000 -j MASQUERADE|--icmp-type 11|--icmpv6-type 3'

# Снимок таблицы: политики, чужие правила, правила переданных массивов
# «таблица|цепочка|правило»; слои z2r попадают в снимок по своим флагам.
# client scope восстанавливает не init, поэтому в список apply он не едет.
mk_table() {
  local fam=$1 table=$2 arr line t f polys= chain ref
  for f in "${POLICIES[@]}"; do t=${f%%|*}; [ "$t" = "$table" ] && polys=${f#*|}; done
  {
    printf '%s\n' "$polys"
    for f in "${FOREIGN[@]}"; do t=${f%%|*}; [ "$t" = "$table" ] && printf '%s\n' "${f#*|}"; done
    shift 2
    for arr; do
      case "$arr" in
        SCOPE_RULES) [ "$SCOPE" = 1 ] || continue ;;
        POLICY_RULES*) [ -n "$POLICY_NAME" ] || continue ;;
        RAMP_RULES) [ "$RAMP" = 1 ] || continue ;;
      esac
      ref="$arr[@]"
      for line in "${!ref}"; do
        t=${line%%|*}; [ "$t" = "$table" ] || continue
        line=${line#*|}; chain=${line%%|*}
        printf -- '-A %s %s\n' "$chain" "${line#*|}"
      done
    done
  } > "$ST/$fam.$table"
}

write_config() {
  cat > "$Z2/config" <<EOF
FWTYPE=iptables
DESYNC_MARK=0x40000000
QNUM=300
NFQWS2_ENABLE=1
NFQWS2_PORTS_TCP=80,443
NFQWS2_PORTS_UDP=443
NFQWS2_TCP_PKT_OUT=20
NFQWS2_TCP_PKT_IN=10
NFQWS2_UDP_PKT_OUT=5
NFQWS2_UDP_PKT_IN=3
FILTER_TTL_EXPIRED_ICMP=1
IFACE_WAN="eth3"
CLIENT_SCOPE_ENABLE=$SCOPE
POLICY_NAME=$POLICY_NAME
POLICY_MARK=$POLICY_MARK
INIT_FW_POST_UP_HOOK="/opt/zapret2/init.d/sysv/keenetic-policy.sh up"
Z2R_WSSIZE_RAMP_ENABLE=$RAMP
Z2R_WSSIZE_RAMP_IPSET=$ZATOR/ramp.txt
EOF
  rm -f "$ZATOR/ramp.txt"
  [ "$RAMP" = 0 ] || printf '178.17.48.0/24\n' > "$ZATOR/ramp.txt"
}

# Исходное состояние: демон жив, все правила на месте, слои — по флагам.
reset() {
  rm -rf "$ST" "$ZATOR/lua"
  mkdir -p "$ST"
  touch "$ST/daemon"
  rm -f "$SS/probe/transport.env"
  : > "$ST/calls.log"
  rm -f "$LOG" "$LOG.n" "$LOG.1" "$LOG.restore"
  write_config
  printf '%s\n' "${V4[@]}" > "$ST/apply.iptables"
  printf '%s\n' "${V6[@]}" > "$ST/apply.ip6tables"
  if [ -n "$POLICY_NAME" ]; then
    printf '%s\n' "${POLICY_RULES4[@]}" >> "$ST/apply.iptables"
    printf '%s\n' "${POLICY_RULES6[@]}" >> "$ST/apply.ip6tables"
  fi
  [ "$RAMP" = 0 ] || printf '%s\n' "${RAMP_RULES[@]}" >> "$ST/apply.iptables"
  mk_table iptables mangle V4 SCOPE_RULES POLICY_RULES4 RAMP_RULES
  mk_table iptables filter V4
  mk_table iptables nat V4
  mk_table ip6tables mangle V6 POLICY_RULES6
  mk_table ip6tables filter V6
}

defaults() { SCOPE=1; POLICY_NAME=Guest; POLICY_MARK=0xffffaa1; RAMP=0; }

# run <table> <type>: хук под текущим шеллом обязан молча закончить с exit 0.
run() {
  local out rc
  out=$(table="$1" type="$2" Z2R_HOOK_PATH="$BIN" ZAPRET2_ROOT="$Z2" ZATOR_ROOT="$ZATOR" \
    Z2R_HOOK_LOG="$LOG" Z2R_HOOK_NDM="$BIN/ndm" Z2R_HOOK_STATE="$ST" Z2R_SUPERSWEEP_DIR="$SS" \
    Z2R_HOOK_LOG_MAX="${Z2R_HOOK_LOG_MAX:-300}" \
    "${SHELL_CMD[@]}" "$HOOK" 2>&1)
  rc=$?
  [ "$rc" = 0 ] || fail "$SHELL_NAME $2/$1: хук закончился с кодом $rc: $out"
  noout "$out" "$SHELL_NAME $2/$1"
}
SNAP4='^iptables: -t mangle -S$'
SNAP6='^ip6tables: -t mangle -S$'
FW='^init: start-fw$'
LIB='config.sh: sourced'

# ---- минимальный набор (все шеллы) ----
mini() {
  # 1. Демона нет: exit 0, ни одного вызова init и снимка.
  defaults; reset; rm -f "$ST/daemon"
  run mangle iptables
  need "$FW" 0 1; need "$SNAP4" 0 1; need "$SNAP6" 0 1; want 'iptables/mangle skip tries=0 reason=nodamon' 1

  # 2. mangle цел: по одному снимку mangle на семейство, restore не вызван, ни sleep, ни lib.
  reset
  run mangle iptables
  need "$SNAP4" 1 2; need "$SNAP6" 1 2; need "$FW" 0 2; need '^sleep: ' 0 2; need "$LIB" 0 2
  want 'iptables/mangle intact tries=0' 2; want 'ip6tables/mangle intact tries=0' 2
  [ "$(wc -l < "$LOG" | tr -d ' ')" = 2 ] || fail "2: ожидались 2 строки журнала"

  # 3. mangle снесён: один restore, затем цело.
  reset; wipe iptables.mangle "$ZAPRET_RE"
  run mangle iptables
  need "$FW" 1 3; need "$SNAP4" 2 3; want 'iptables/mangle restore tries=1' 3; want 'mangle: post=0/2' 3

  # 5. restore не помогает: три попытки, exit 0.
  reset; wipe iptables.mangle "$ZAPRET_RE"; : > "$ST/restore_noop"
  run mangle iptables
  need "$FW" 3 5; need '^sleep: 2$' 2 5; need "$SNAP4" 4 5; want 'fail tries=3' 5

  # 7b. nat: MASQUERADE нет (mangle цел): restore.
  reset; wipe iptables.nat "$ZAPRET_RE"
  run nat iptables
  need "$FW" 1 7; want 'iptables/nat restore tries=1' 7; want 'nat: masq=0/1' 7

  # 10. Снимок не читается: restore нет, одна пауза на семейство, exit 0.
  reset; : > "$ST/lock"
  run mangle iptables
  need "$FW" 0 10; need '^sleep: 1$' 2 10; need "$SNAP4" 2 10; want 'iptables/mangle skip tries=0 reason=noread' 10
}

# ---- полный набор ----
full() {
  mini

  # 4. Частичная пропажа (нет INPUT tcp при целых INPUT udp и FORWARD).
  defaults; reset; wipe iptables.mangle "^-A INPUT -i eth3 -p tcp "
  run mangle iptables
  need "$FW" 1 4; need "$SNAP4" 2 4; want 'restore tries=1 mangle: in=1/2' 4

  # 6. filter: флаг 1 и правил нет: restore; флаг 0: проверять нечего, restore нет.
  reset; wipe iptables.filter -- "--icmp-type 11"
  run filter iptables
  need "$FW" 1 6; want 'iptables/filter restore tries=1' 6; want 'filter: icmp-in=0/1' 6
  reset; wipe iptables.filter -- "--icmp-type 11"
  sed -i 's/^FILTER_TTL_EXPIRED_ICMP=1/FILTER_TTL_EXPIRED_ICMP=0/' "$Z2/config"
  run filter iptables
  need "$FW" 0 6; want 'iptables/filter intact tries=0' 6; want 'ip6tables/filter intact tries=0' 6

  # 7. nat: MASQUERADE есть: intact; событие ip6tables/nat всё равно проверяет mangle обоих
  #    (в логе роутера при таких событиях IPv4 mangle стояла пустая).
  reset
  run nat iptables
  need "$FW" 0 7; want 'iptables/nat intact tries=0' 7
  run nat ip6tables
  need "$FW" 0 7; want 'iptables/nat intact tries=0' 7; want 'ip6tables/nat intact tries=0' 7
  need "$SNAP6" 2 7; need '^iptables: -t nat -S$' 1 7

  # 8. DISABLE_IPV6=1 и type=ip6tables: семейство IPv6 пропущено без снимка, IPv4 проверен.
  reset; sed -i 's/^FILTER_TTL_EXPIRED_ICMP=1/DISABLE_IPV6=1\nFILTER_TTL_EXPIRED_ICMP=1/' "$Z2/config"
  run mangle ip6tables
  need "$SNAP6" 0 8; need "$SNAP4" 1 8; need "$FW" 0 8; want 'ip6tables/mangle skip tries=0 reason=family-off' 8

  # Буря из лога роутера: IPv4 mangle пустая, события приходят по ip6tables (filter, nat):
  # IPv4 восстанавливается сразу, не дожидаясь события iptables/mangle.
  defaults; reset; wipe iptables.mangle "$ZAPRET_RE"
  run filter ip6tables
  need "$FW" 1 storm; want 'iptables/filter restore tries=1 mangle: post=0/2' storm
  reset; wipe iptables.mangle "$ZAPRET_RE"
  run nat ip6tables
  need "$FW" 1 storm; want 'iptables/nat restore tries=1' storm

  # 9. Client scope выключен: lib не подключается, файл на флеше не пишется;
  #    включён и прыжка нет: reconcile один раз, без init.
  SCOPE=0 POLICY_NAME= POLICY_MARK= RAMP=0; reset
  run mangle iptables
  need "$LIB" 0 9; need '^iptables: -t mangle -N ' 0 9; need "$FW" 0 9
  [ ! -e "$ZATOR/lua/client-scope-config.lua" ] || fail '9: client-scope-config.lua записан при выключенном режиме'
  SCOPE=1; reset
  grep -v -- '-j ZATOR_CLIENT_SCOPE' "$ST/iptables.mangle" > "$ST/m.tmp" && mv -f "$ST/m.tmp" "$ST/iptables.mangle"
  run mangle iptables
  need "$FW" 0 9; need "$LIB" 1 9; need '^iptables: -t mangle -N ZATOR_CLIENT_SCOPE$' 1 9
  want 'restore tries=1 scope=0/1' 9
  [ -f "$ZATOR/lua/client-scope-config.lua" ] || fail '9: client-scope-config.lua не создан'
  m=$(mtime "$ZATOR/lua/client-scope-config.lua")
  newer_than "$m"
  run mangle iptables
  need "$LIB" 1 9; want 'iptables/mangle intact tries=0' 9
  [ "$(mtime "$ZATOR/lua/client-scope-config.lua")" = "$m" ] || fail '9: client-scope-config.lua перезаписан без изменения'

  # client_scope_lua_config_sync: то же содержимое - записи на флеш нет,
  # изменился конфиг - файл перезаписан.
  defaults; reset
  printf '#!/bin/sh\n. "$1/z2r_lib/config.sh"\nZATOR_ROOT=$1\nexport ZATOR_ROOT\nclient_scope_lua_config_sync "$2/config" || exit 1\n' > "$TMP/sync.sh"
  sync_run() { Z2R_HOOK_STATE=$ST "${SHELL_CMD[@]}" "$TMP/sync.sh" "$ZATOR" "$Z2" || fail "sync: client_scope_lua_config_sync вернул $?"; }
  cat > "$ST/expected" <<'EOF'
-- Generated by z2r; do not edit.
CLIENT_SCOPE_ENABLE=1
CLIENT_SCOPE_MARK_MASK=0
CLIENT_SCOPE_MARK_SHIFT=0
CLIENT_SCOPE_MARK_MAX=255
DESYNC_MARK=1073741824
DESYNC_MARK_POSTNAT=536870912
EOF
  sync_run
  cmp -s "$ST/expected" "$ZATOR/lua/client-scope-config.lua" || fail "sync: неожиданное содержимое: $(tr '\n' ' ' < "$ZATOR/lua/client-scope-config.lua")"
  m=$(mtime "$ZATOR/lua/client-scope-config.lua")
  newer_than "$m"
  sync_run
  [ "$(mtime "$ZATOR/lua/client-scope-config.lua")" = "$m" ] || fail 'sync: файл перезаписан при том же содержимом'
  sed -i 's/^CLIENT_SCOPE_ENABLE=1/CLIENT_SCOPE_ENABLE=0\nCLIENT_SCOPE_MARK_SHIFT=8/' "$Z2/config"
  sync_run
  [ "$(mtime "$ZATOR/lua/client-scope-config.lua")" -gt "$m" ] || fail 'sync: файл не перезаписан после изменения конфига'
  grep -qx 'CLIENT_SCOPE_ENABLE=0' "$ZATOR/lua/client-scope-config.lua" || fail 'sync: в файле не новое содержимое'

  # Прочее поведение контракта.
  # Неизвестный type: событие проверяется у обоих семейств, две строки журнала.
  defaults; reset
  run mangle ''
  need "$SNAP4" 1 x; need "$SNAP6" 1 x; need "$FW" 0 x
  [ "$(wc -l < "$LOG" | tr -d ' ')" = 2 ] || fail "x: ожидались 2 строки журнала"
  run filter ''
  need "^iptables: -t filter -S$" 1 x; need "^ip6tables: -t filter -S$" 1 x
  # Чужая таблица: только строка журнала.
  run raw iptables
  need "$SNAP4" 2 x; want 'iptables/raw skip tries=0 reason=table' x
  # Два WAN: правил вдвое больше (у обоих семейств: v6 берёт тот же IFACE_WAN),
  # потеря одного замечается.
  reset
  sed 's/eth3/ppp0/g' "$ST/iptables.mangle" >> "$ST/iptables.mangle"
  sed 's/eth3/ppp0/g' "$ST/ip6tables.mangle" >> "$ST/ip6tables.mangle"
  sed 's/eth3/ppp0/g' "$ST/apply.iptables" >> "$ST/apply.iptables"
  sed -i 's/^IFACE_WAN=.*/IFACE_WAN="ppp0 eth3"/' "$Z2/config"
  run mangle iptables
  need "$FW" 0 x; want 'iptables/mangle intact tries=0' x
  wipe iptables.mangle "^-A POSTROUTING -o ppp0 -p udp ! -m mark"
  run mangle iptables
  need "$FW" 1 x; want ' mangle: post=3/4' x
  # Метка в конфиге десятичная, iptables печатает hex; и наоборот.
  reset; sed -i 's/^DESYNC_MARK=.*/DESYNC_MARK=1073741824/' "$Z2/config"
  run mangle iptables; need "$FW" 0 x; want 'iptables/mangle intact tries=0' x
  run filter iptables; need "$FW" 0 x; want 'iptables/filter intact tries=0' x
  run nat iptables; need "$FW" 0 x; want 'iptables/nat intact tries=0' x
  reset
  for t in mangle filter nat; do
    sed -i 's#0x40000000/0x40000000#1073741824/1073741824#g' "$ST/iptables.$t"
  done
  run mangle iptables; need "$FW" 0 x; want 'iptables/mangle intact tries=0' x
  run filter iptables; need "$FW" 0 x; want 'iptables/filter intact tries=0' x
  run nat iptables; need "$FW" 0 x; want 'iptables/nat intact tries=0' x
  # Формат iptables 1.8.x вместо 1.4.21: отрицание после -m, CONNMARK --or-mark,
  # имена типов ICMP (time-exceeded, icmpv6), кавычки у comment.
  reset
  sed -i 's/! -m mark --mark/-m mark ! --mark/; s/--set-xmark /--or-mark /; s/--comment zator-client-scope/--comment "zator-client-scope"/' "$ST/iptables.mangle"
  sed -i 's/--set-xmark /--or-mark /' "$ST/ip6tables.mangle"
  sed -i 's/-p icmp -m icmp --icmp-type 11/-p icmp -m icmp --icmp-type time-exceeded/' "$ST/iptables.filter"
  sed -i 's/-p ipv6-icmp -m icmp6 --icmpv6-type 3/-p icmpv6 -m icmp6 --icmpv6-type time-exceeded/' "$ST/ip6tables.filter"
  run mangle iptables; need "$FW" 0 x; want 'iptables/mangle intact tries=0' x
  run filter iptables; need "$FW" 0 x; want 'iptables/filter intact tries=0' x
  run filter ip6tables; need "$FW" 0 x; want 'ip6tables/filter intact tries=0' x
  # Слои z2r: keenetic-policy и wssize ramp.
  reset; wipe iptables.mangle 'z2r-keenetic-policy'
  run mangle iptables; need "$FW" 1 x; want ' mangle: policy=0/2' x
  SCOPE=0 POLICY_NAME= POLICY_MARK= RAMP=1; reset
  run mangle iptables; need "$FW" 0 x; want 'iptables/mangle intact tries=0' x
  wipe iptables.mangle "^-A POSTROUTING -j Z2R_WS_OUT"
  run mangle iptables; need "$FW" 1 x; want ' mangle: ramp=0/1' x
  # keepalive-порт: третье правило POSTROUTING (и третье правило policy),
  # у обоих семейств: конфиг общий.
  defaults; reset
  kapolicy=${POLICY_RULES4[0]/zport_tcp /zport_tcp_k }
  printf '%s\n' "$KA_RULE" "$kapolicy" >> "$ST/apply.iptables"
  ka=${KA_RULE#*|}; printf -- '-A %s %s\n' "${ka%%|*}" "${ka#*|}" >> "$ST/iptables.mangle"
  ka=${kapolicy#*|}; printf -- '-A %s %s\n' "${ka%%|*}" "${ka#*|}" >> "$ST/iptables.mangle"
  ka=${KA_RULE#*|}; printf -- '-A %s %s\n' "${ka%%|*}" "${ka#*|}" >> "$ST/ip6tables.mangle"
  ka=${kapolicy#*|}; printf -- '-A %s %s\n' "${ka%%|*}" "${ka#*|}" >> "$ST/ip6tables.mangle"
  sed -i 's/^NFQWS2_UDP_PKT_IN=3/NFQWS2_UDP_PKT_IN=3\nNFQWS2_PORTS_TCP_KEEPALIVE=80/' "$Z2/config"
  run mangle iptables; need "$FW" 0 x; want 'iptables/mangle intact tries=0' x
  wipe iptables.mangle "zport_tcp_k "
  run mangle iptables; need "$FW" 1 x; want ' mangle: post=2/3' x
  # Режим tpws: критерий неприменим, restore на каждом событии mangle/nat,
  # filter не трогается, снимка нет.
  reset
  sed -i 's/^NFQWS2_ENABLE=1/NFQWS2_ENABLE=0/' "$Z2/config"; rm -f "$ST/daemon"; : > "$ST/tpws"
  run mangle iptables; need "$FW" 1 x; need "$SNAP4" 0 x; want 'iptables/mangle restore tries=1 reason=fallback' x
  run nat iptables; need "$FW" 2 x; want 'iptables/nat restore tries=1 reason=fallback' x
  run filter iptables; need "$FW" 2 x; want 'iptables/filter skip tries=0 reason=none' x
  # Неизвестный type: один start-fw на оба семейства, второй — fallback-done.
  run mangle ''; need "$FW" 3 x; want 'fallback-done' x

  # start-fw4/6 : init с признаком ZAPRET2_FW_FAMILY_API восстанавливает одно
  # семейство ; без признака хук остаётся на start-fw.
  defaults; reset
  wipe iptables.mangle "$ZAPRET_RE"; wipe ip6tables.mangle "$ZAPRET_RE"
  run mangle ''
  need "$FW" 1 fw; need '^init: start-fw4$' 0 fw; need '^init: start-fw6$' 0 fw
  # один start-fw восстанавливает оба семейства : второе уже цело
  want 'ip6tables/mangle intact tries=0' fw
  # Признак читается из init, а не из functions : смешанное состояние (родной
  # functions с признаком, init — старый оверлей без него) не даёт хуку звать
  # подкоманду, которую init не знает.
  mkdir -p "$Z2/init.d/sysv"
  printf '#!/bin/sh\nZAPRET2_FW_FAMILY_API=1\n' > "$Z2/init.d/sysv/functions"
  reset
  wipe iptables.mangle "$ZAPRET_RE"; wipe ip6tables.mangle "$ZAPRET_RE"
  run mangle ''
  need '^init: start-fw4$' 0 fw; need '^init: start-fw6$' 0 fw; need "$FW" 1 fw
  # признак в самом init : каждому сломанному семейству — своя команда
  sed '2i ZAPRET2_FW_FAMILY_API=1' "$TMP/init.orig" > "$Z2/init.d/sysv/zapret2"; chmod +x "$Z2/init.d/sysv/zapret2"
  reset
  wipe iptables.mangle "$ZAPRET_RE"; wipe ip6tables.mangle "$ZAPRET_RE"
  run mangle ''
  need '^init: start-fw4$' 1 fw; need '^init: start-fw6$' 1 fw; need "$FW" 0 fw
  grep -c 'restore tries=1' "$LOG" | grep -qx 2 || fail "fw: с признаком ожидались две строки restore: $(tr '\n' ';' < "$LOG")"
  # целое семейство не трогается : сломан только IPv6 — одна start-fw6
  reset; wipe ip6tables.mangle "$ZAPRET_RE"
  run mangle ''
  need '^init: start-fw4$' 0 fw; need '^init: start-fw6$' 1 fw; want 'ip6tables/mangle restore tries=1' fw
  # буря по ip6tables при сломанном IPv4 — start-fw4, не полный start-fw
  reset; wipe iptables.mangle "$ZAPRET_RE"
  run nat ip6tables
  need '^init: start-fw4$' 1 fw; need '^init: start-fw6$' 0 fw; need "$FW" 0 fw
  # признак в init, functions без признака (оверлей zator на сборке official)
  rm -f "$Z2/init.d/sysv/functions"
  reset; wipe iptables.mangle "$ZAPRET_RE"
  run mangle iptables
  need '^init: start-fw4$' 1 fw; need "$FW" 0 fw; want 'iptables/mangle restore tries=1' fw
  # признак 0 = поддержки нет
  sed '2i ZAPRET2_FW_FAMILY_API=0' "$TMP/init.orig" > "$Z2/init.d/sysv/zapret2"; chmod +x "$Z2/init.d/sysv/zapret2"
  reset; wipe iptables.mangle "$ZAPRET_RE"
  run mangle iptables
  need '^init: start-fw4$' 0 fw; need "$FW" 1 fw
  cp "$TMP/init.orig" "$Z2/init.d/sysv/zapret2"; chmod +x "$Z2/init.d/sysv/zapret2"

  # Изолированный суперсвип: восстановление проб не зависит от демона и идёт
  # после рабочих правил.
  defaults; reset; rm -f "$ST/daemon"; printf 'FWTYPE=iptables\n' > "$SS/probe/transport.env"
  run mangle iptables
  need 'ss: reconcile FWTYPE=iptables' 1 x; want 'supersweep-ok' x
  reset; wipe iptables.mangle "$ZAPRET_RE"; printf 'FWTYPE=iptables\n' > "$SS/probe/transport.env"
  run mangle iptables
  [ "$(grep -n '^init: start-fw$' "$ST/calls.log" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'ss: reconcile' "$ST/calls.log" | head -n 1 | cut -d: -f1)" ] || fail 'x: supersweep reconcile прошёл до restore'
  # Журнал ограничен: после порога (на роутере 300) строк ротация одним mv.
  defaults; reset
  Z2R_HOOK_LOG_MAX=5
  for i in 1 2 3 4 5 6; do run raw iptables; done
  unset Z2R_HOOK_LOG_MAX
  [ -f "$LOG.1" ] && [ "$(wc -l < "$LOG.1" | tr -d ' ')" = 5 ] && [ "$(wc -l < "$LOG" | tr -d ' ')" = 1 ] || fail "x: ротация журнала: $(wc -l < "$LOG.1" 2>/dev/null) / $(wc -l < "$LOG")"
}

bash -n "$HOOK" || fail 'bash -n'
sh -n "$HOOK" || fail 'sh -n'
command -v dash >/dev/null 2>&1 && { dash -n "$HOOK" || fail 'dash -n'; }

# Полный набор — под dash (строгий POSIX, ближе всех к ash), если он есть,
# иначе под sh; минимальный — под sh, bash и busybox sh. Каждое событие хук
# проверяет у обоих семейств, поэтому полный набор небыстрый (~100 с).
# Z2R_HOOK_SMOKE=mini : только минимальный набор под sh (и busybox sh, если sh
# не он сам) — для запуска на самом роутере, где полный набор долог.
if [ "${Z2R_HOOK_SMOKE:-}" = mini ]; then
  SHELL_NAME=sh; SHELL_CMD=(sh); mini
  if command -v busybox >/dev/null 2>&1 && ! sh -c '[ -n "$BB_ASH_VERSION" ]'; then
    SHELL_NAME='busybox sh'; SHELL_CMD=(busybox sh); mini
  fi
else
  SHELL_NAME=sh; SHELL_CMD=(sh); mini
  if command -v dash >/dev/null 2>&1; then SHELL_NAME=dash; SHELL_CMD=(dash); full; else full; fi
  SHELL_NAME=bash; SHELL_CMD=(bash); mini
  if command -v busybox >/dev/null 2>&1; then SHELL_NAME='busybox sh'; SHELL_CMD=(busybox sh); mini; fi
fi
echo 'keenetic hook smoke ok'
