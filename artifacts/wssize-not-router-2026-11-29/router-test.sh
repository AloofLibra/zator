#!/bin/sh
set -eu
CFG=/opt/zapret2/config
LUA=/opt/zator/lua/wssize-ramp.lua
FW_SOURCE=/opt/zator/tools/wssize-ramp-firewall.sh
FW_HOOK=/opt/zapret2/init.d/openwrt/custom.d/90-z2r-wssize-ramp.sh
TMP=/tmp/wssize-not-router-2026-11-29
IP=142.251.152.119
mkdir -p "$TMP"
cp "$CFG" "$TMP/config.original"
cp "$LUA" "$TMP/lua.original"
cp "$FW_SOURCE" "$TMP/firewall-source.original"
cp "$FW_HOOK" "$TMP/firewall-hook.original"
HAD_IP=0
nft list set inet zapret2 z2r_googlevideo4 2>/dev/null | grep -Fq "$IP" && HAD_IP=1 || :
restore() {
  trap - EXIT HUP INT TERM
  set +e
  [ -n "${CAPTURE_PID:-}" ] && kill "$CAPTURE_PID" 2>/dev/null
  cp "$TMP/config.original" "$CFG"
  cp "$TMP/lua.original" "$LUA"
  cp /tmp/wssize-ramp-firewall.new "$FW_SOURCE"
  cp /tmp/wssize-ramp-firewall.new "$FW_HOOK"
  cp "$TMP/config.original" "$CFG"
  /etc/init.d/zapret2 restart >/dev/null 2>&1
  cp "$TMP/firewall-source.original" "$FW_SOURCE"
  cp "$TMP/firewall-hook.original" "$FW_HOOK"
  /etc/init.d/zapret2 restart >/dev/null 2>&1
  [ "$HAD_IP" = 1 ] || nft delete element inet zapret2 z2r_googlevideo4 "{ $IP }" >/dev/null 2>&1
  sha256sum "$CFG" "$LUA" "$FW_SOURCE" "$FW_HOOK" > "$TMP/restored.sha256"
}
trap restore EXIT HUP INT TERM
: > "$TMP/results.txt"
cp /tmp/wssize-ramp.lua.new "$LUA"
cp /tmp/wssize-ramp-firewall.new "$FW_SOURCE"
cp /tmp/wssize-ramp-firewall.new "$FW_HOOK"
printf '%s\n' "$IP" > "$TMP/googlevideo-ipv4.txt"
setvar() {
  name=$1 value=$2
  if grep -q "^$name=" "$CFG"; then
    sed -i "s|^$name=.*|$name=$value|" "$CFG"
  else
    sed -i "/^Z2R_WSSIZE_RAMP_MODE=/a $name=$value" "$CFG"
  fi
}
setvar Z2R_WSSIZE_RAMP_ENABLE 1
setvar Z2R_WSSIZE_RAMP_IPSET "$TMP/googlevideo-ipv4.txt"
setvar Z2R_WSSIZE_RAMP_MODE wssize_not
setvar Z2R_WSSIZE_RAMP_PROBE data
setvar Z2R_WSSIZE_RAMP_ARGS ':mode=wssize_not:wsize=1:scale=1:open=1:probe=data'
/etc/init.d/zapret2 restart >/dev/null 2>&1
sleep 2
for mode in data any; do
  probe=$mode
  setvar Z2R_WSSIZE_RAMP_PROBE "$probe"
  setvar Z2R_WSSIZE_RAMP_ARGS ":mode=wssize_not:wsize=1:scale=1:open=1:probe=$probe"
  /etc/init.d/zapret2 restart >/dev/null 2>&1
  sleep 2
  nft list table inet zapret2 2>/dev/null | grep -E "meta mark & 0x04000000 == 0x04000000.*ct (original|reply) packets >" > "$TMP/$mode-firewall.txt"
  [ "$(wc -l < "$TMP/$mode-firewall.txt")" = 2 ] || { echo "late firewall rules missing for $mode" >&2; exit 1; }
  CAPTURE="$TMP/$mode.pcap"
  tcpdump -i any -s 0 -U -w "$CAPTURE" "host $IP and tcp port 443" >/dev/null 2>&1 &
  CAPTURE_PID=$!
  sleep 1
  if [ "$mode" = data ]; then tries=1; else tries=5; fi
  i=1
  while [ "$i" -le "$tries" ]; do
    printf '%s trial=%s ' "$mode" "$i" >> "$TMP/results.txt"
    curl -4 --http1.1 --connect-timeout 4 --max-time 15 --resolve "www.google.com:443:$IP" -sS -o /dev/null -w 'http=%{http_code} connect=%{time_connect} tls=%{time_appconnect} total=%{time_total}\n' https://www.google.com/generate_204 >> "$TMP/results.txt" 2>&1 || :
    i=$((i + 1))
  done
  kill "$CAPTURE_PID" 2>/dev/null || :
  wait "$CAPTURE_PID" 2>/dev/null || :
  CAPTURE_PID=
done
cp "$TMP/results.txt" /tmp/wssize-not-router-results.txt
