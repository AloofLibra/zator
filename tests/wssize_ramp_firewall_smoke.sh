#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=${TMPDIR:-/tmp}/wssize-ramp-firewall.$$
trap 'rm -f "$TMP.rules" "$TMP.set" "$TMP.ips" "$TMP.ips.ready" "$TMP.source" "$TMP.listener" "$TMP.listener.calls" "$TMP.lifecycle"' EXIT HUP INT TERM
: >"$TMP.rules"; : >"$TMP.set"; NFT_SET_CREATED=0
QNUM=300 FWTYPE=nftables NFQWS2_ENABLE=1 Z2R_WSSIZE_RAMP_ENABLE=1
Z2R_WSSIZE_RAMP_IPSET="$TMP.source" Z2R_WSSIZE_RAMP_RUNTIME_IPSET="$TMP.ips" NFQWS2_TCP_PKT_OUT=20 NFQWS2_TCP_PKT_IN=10
DESYNC_MARK=0x40000000 DESYNC_MARK_POSTNAT=0x20000000 ZAPRET_NFT_TABLE=zapret2 FLOWOFFLOAD=donttouch
Z2R_GV_LISTENER="$TMP.listener"
export Z2R_GV_LISTENER
printf '# googlevideo IPv4; generated=test\n188.244.8.77\n188.244.8.78\n' > "$TMP.source"
cp "$TMP.source" "$TMP.ips"
get_postchain() { echo postnat; }; get_prechain() { echo prenat; }
nft() {
  if [ "$1" = -a ] && [ "$2" = list ] && [ "$3" = chain ]; then
    awk -v chain="$6" '$1 == chain { print $0 " # handle " NR }' "$TMP.rules"
    return 0
  fi
  if [ "$1" = delete ] && [ "$2" = rule ]; then
    awk -v n="$7" 'NR != n' "$TMP.rules" > "$TMP.rules.tmp"
    mv "$TMP.rules.tmp" "$TMP.rules"
    return 0
  fi
  if [ "$1" = list ] && [ "$2" = set ]; then
    [ "$NFT_SET_CREATED" = 1 ] || return 1
    [ ! -s "$TMP.set" ] || { printf 'elements = { '; paste -sd, "$TMP.set"; printf ' }\n'; }
    return 0
  fi
  if [ "$1" = add ] && [ "$2" = set ]; then NFT_SET_CREATED=1; return 0; fi
  if [ "$1" = -f ]; then
    sed -n 's/.*{ \(.*\) }/\1/p' "$2" | tr ',' '\n' | tr -d ' ' >> "$TMP.set"
    sort -u "$TMP.set" -o "$TMP.set"; return 0
  fi
  return 2
}
nft_rule_exists() { grep -Fxq "$1 $2" "$TMP.rules"; }
nft_insert_rule() { chain=$1; shift; printf '%s %s\n' "$chain" "$*" >> "$TMP.rules"; }
nft_add_rule() { chain=$1; shift; printf '%s %s\n' "$chain" "$*" >> "$TMP.rules"; }
nft_add_nfqws_flow_exempt_rule() { :; }
. "$ROOT/tools/wssize-ramp-firewall.sh"

cat > "$Z2R_GV_LISTENER" <<EOF
#!/bin/sh
echo "\$1" >> "$TMP.listener.calls"
echo "listener:\$1" >> "$TMP.lifecycle"
EOF
chmod +x "$Z2R_GV_LISTENER"

zapret_custom_firewall_nft
[ "$(cat "$TMP.listener.calls")" = "$(printf 'sync-kernel\nstart')" ] || { echo "collector started before runtime synchronization" >&2; exit 1; }
[ -s "$TMP.ips" ] || { echo "runtime native ipset was not prepared before daemon hook" >&2; exit 1; }
grep -Fxq 188.244.8.77 "$TMP.ips"
[ "$(wc -l < "$TMP.rules" | tr -d ' ')" = 2 ] || { echo "expected two Full late rules" >&2; exit 1; }
grep -Fq 'daddr @z2r_wssize4 tcp dport 443' "$TMP.rules"
grep -Fq 'saddr @z2r_wssize4 tcp sport 443' "$TMP.rules"
grep -Fq 'ct original packets > 20' "$TMP.rules"
grep -Fq 'ct reply packets > 10' "$TMP.rules"
[ "$(wc -l < "$TMP.set" | tr -d ' ')" = 2 ]

# Reapplying leaves the rule count fixed; new addresses merge into the kernel set.
zapret_custom_firewall_nft
[ "$(wc -l < "$TMP.rules" | tr -d ' ')" = 2 ] || { echo "duplicate rules after reapply" >&2; exit 1; }
printf '# googlevideo IPv4; generated=test\n188.244.8.77\n188.244.8.78\n188.244.8.79\n' > "$TMP.ips"
zapret_custom_firewall_nft
[ "$(wc -l < "$TMP.rules" | tr -d ' ')" = 2 ] || { echo "IP update changed rule count" >&2; exit 1; }
grep -Fxq 188.244.8.79 "$TMP.set"

# Lite relies on the normal 20/10 profile limits and installs no late ACK rules.
: > "$TMP.rules"
Z2R_WSSIZE_RAMP_MODE=lite
zapret_custom_firewall_nft
[ "$(wc -l < "$TMP.rules" | tr -d ' ')" = 0 ] || { echo "Lite installed late packet rules" >&2; exit 1; }
! grep -q 'ct original packets\|ct reply packets' "$TMP.rules"

# Zero Window Probe must continue intercepting both directions until Lua opens the window.
: > "$TMP.rules"
Z2R_WSSIZE_RAMP_MODE=wssize_not
zapret_custom_firewall_nft
[ "$(wc -l < "$TMP.rules" | tr -d ' ')" = 2 ] || { echo "wssize_not missed late ACK rules" >&2; exit 1; }
grep -Fq 'ct original packets > 20' "$TMP.rules"
grep -Fq 'ct reply packets > 10' "$TMP.rules"

# Disabled callback adds no rules and never flushes dnsmasq's live set.
Z2R_WSSIZE_RAMP_ENABLE=0
before=$(wc -l < "$TMP.set")
zapret_custom_firewall_nft
[ "$(wc -l < "$TMP.rules" | tr -d ' ')" = 0 ]
[ "$(tail -n 1 "$TMP.listener.calls")" = stop ] || { echo "collector was not stopped when Ramp was disabled" >&2; exit 1; }

# If a tar update started an unmanaged listener, the next procd startup must
# stop it before registering a supervised instance.
Z2R_WSSIZE_RAMP_ENABLE=1
: > "$TMP.lifecycle"
procd_open_instance() { echo procd-open >> "$TMP.lifecycle"; }
procd_set_param() { echo "procd-set-$1" >> "$TMP.lifecycle"; }
procd_close_instance() { echo procd-close >> "$TMP.lifecycle"; }
zapret_custom_daemons 1
[ "$(sed -n '1p' "$TMP.lifecycle")" = listener:stop ] || { echo "orphan listener was not stopped before procd registration" >&2; exit 1; }
[ "$(sed -n '2p' "$TMP.lifecycle")" = procd-open ] || { echo "procd listener was not registered after cleanup" >&2; exit 1; }
echo 'wssize_ramp nft set smoke ok'
