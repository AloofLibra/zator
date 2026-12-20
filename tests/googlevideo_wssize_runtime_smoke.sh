#!/usr/bin/env bash
set -euo pipefail
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/z2r-googlevideo-runtime.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
export ZATOR_ROOT="$TMP/root" ZAPRET2_ROOT="$TMP/zapret"
export Z2R_GV_TMPDIR="$TMP/ram"
export GOOGLEVIDEO_IPS_FILE="$TMP/root/lists/googlevideo-ipv4.txt"
export Z2R_WSSIZE_RAMP_RUNTIME_IPSET="$TMP/ram/configured-active.txt"
export GOOGLEVIDEO_LOCAL_FILE="$TMP/ram/local.tsv"
export GOOGLEVIDEO_PENDING_FILE="$TMP/ram/pending.tsv"
mkdir -p "$TMP/root/lists" "$TMP/zapret" "$TMP/ram"
printf 'FWTYPE=iptables\n' > "$TMP/zapret/config"
printf '# googlevideo IPv4; generated=test\n8.8.8.8\n' > "$GOOGLEVIDEO_IPS_FILE"
: > "$GOOGLEVIDEO_LOCAL_FILE"

config_get_var() { sed -n "s/^$2=//p" "$1" | head -n1; }
ipset() {
  case "$1" in
    create) printf '%s\n' "$*" >> "$TMP/ipset.calls"; return 0 ;;
    restore) tee -a "$TMP/ipset.calls" >/dev/null; return 0 ;;
    save) [ ! -s "$TMP/dns-source" ] || cat "$TMP/dns-source"; return 0 ;;
    add) printf '%s\n' "$*" >> "$TMP/ipset.calls"; return 0 ;;
  esac
  return 0
}
. "$ROOT/lib/googlevideo_ips.sh"

# Every entrypoint must establish late interception before native admission.
: > "${Z2R_WSSIZE_RAMP_RUNTIME_IPSET}.ready"
googlevideo_active_set_sync() { return 1; }
if googlevideo_native_file_add 1.0.0.1; then
  echo 'native admission succeeded without its active kernel set' >&2
  exit 1
fi
! grep -Fxq 1.0.0.1 "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET" 2>/dev/null
unset -f googlevideo_active_set_sync
. "$ROOT/lib/googlevideo_ips.sh"

# Runtime publication never changes the central feed and uses the configured path.
googlevideo_native_file_add 1.1.1.1
grep -Fxq 8.8.8.8 "$GOOGLEVIDEO_IPS_FILE"
! grep -Fxq 1.1.1.1 "$GOOGLEVIDEO_IPS_FILE"
grep -Fxq 1.1.1.1 "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET"
grep -Fq 'create z2r_wssize4 hash:ip family inet maxelem 8192' "$TMP/ipset.calls"
! grep -q timeout "$TMP/ipset.calls"

# Header-only runtime files are valid and remain fail-closed with the native sentinel.
printf '# googlevideo IPv4; generated=runtime\n' > "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET"
googlevideo_runtime_validate "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET"

# Concurrent DNS writers serialize and retain both addresses.
(
  . "$ROOT/lib/googlevideo_ips.sh"
  googlevideo_native_file_add 1.1.1.2
) & p1=$!
(
  . "$ROOT/lib/googlevideo_ips.sh"
  googlevideo_native_file_add 1.1.1.3
) & p2=$!
wait "$p1"; wait "$p2"
grep -Fxq 1.1.1.2 "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET"
grep -Fxq 1.1.1.3 "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET"

# Kernel publication failure preserves both the central feed and active runtime.
printf '# googlevideo IPv4; generated=test\n9.9.9.9\n' > "$TMP/feed"
kernel_sync_failed=0
googlevideo_active_set_sync() { return 1; }
curl() {
  local prev=
  while [ "$#" -gt 0 ]; do
    if [ "$prev" = -o ]; then cp "$TMP/feed" "$1"; return 0; fi
    prev="$1"; shift
  done
  return 1
}
old_central=$(cat "$GOOGLEVIDEO_IPS_FILE")
old_runtime=$(cat "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET")
if googlevideo_ips_update force; then exit 1; fi
[ "$(cat "$GOOGLEVIDEO_IPS_FILE")" = "$old_central" ]
[ "$(cat "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET")" = "$old_runtime" ]
printf '# googlevideo IPv4; generated=test\n' > "$TMP/feed"
if googlevideo_ips_update force; then exit 1; fi
[ "$(cat "$GOOGLEVIDEO_IPS_FILE")" = "$old_central" ]

# Central refresh and a DNS writer share the same lock; neither loses the other.
printf '# googlevideo IPv4; generated=test\n9.9.9.9\n' > "$TMP/feed"
googlevideo_active_set_sync() { return 0; }
(
  . "$ROOT/lib/googlevideo_ips.sh"
  googlevideo_ips_update force
) & p1=$!
(
  . "$ROOT/lib/googlevideo_ips.sh"
  googlevideo_native_file_add 2.2.2.2
) & p2=$!
wait "$p1"; wait "$p2"
grep -Fxq 9.9.9.9 "$GOOGLEVIDEO_RUNTIME_IPSET"
grep -Fxq 2.2.2.2 "$GOOGLEVIDEO_RUNTIME_IPSET"
grep -Fxq 9.9.9.9 "$GOOGLEVIDEO_IPS_FILE"

# A timed-out DNS source is not allowed to retire an already admitted address.
unset -f googlevideo_active_set_sync
. "$ROOT/lib/googlevideo_ips.sh"
printf 'add z2r_googlevideo4 4.2.2.1 timeout 30\n' > "$TMP/dns-source"
googlevideo_runtime_sync_kernel
grep -Fxq 4.2.2.1 "$GOOGLEVIDEO_RUNTIME_IPSET"
: > "$TMP/dns-source"
googlevideo_runtime_sync_kernel
grep -Fxq 4.2.2.1 "$GOOGLEVIDEO_RUNTIME_IPSET"
before=$(cksum < "$GOOGLEVIDEO_RUNTIME_IPSET")
googlevideo_runtime_sync_kernel
[ "$(cksum < "$GOOGLEVIDEO_RUNTIME_IPSET")" = "$before" ]

# Reject an oversized generation without evicting any active member.
cp "$GOOGLEVIDEO_RUNTIME_IPSET" "$TMP/before"
awk 'BEGIN {for(i=0;i<8193;i++) printf "rr.googlevideo.com\t11.%d.%d.%d\t9999999999\n",int(i/65536),int(i/256)%256,i%256}' > "$GOOGLEVIDEO_LOCAL_FILE"
if googlevideo_native_file_add 5.5.5.5; then echo 'oversized generation accepted' >&2; exit 1; fi
cmp "$TMP/before" "$GOOGLEVIDEO_RUNTIME_IPSET"
: > "$GOOGLEVIDEO_LOCAL_FILE"
[ ! -e "$GOOGLEVIDEO_SYNC_LOCK" ]

# Bootstrap the real config before any firewall hook, and do not require a
# missing IP file when the feature is disabled.
sed -e 's/^Z2R_WSSIZE_RAMP_ENABLE=0$/Z2R_WSSIZE_RAMP_ENABLE=1/' \
  -e "s|^Z2R_WSSIZE_RAMP_RUNTIME_IPSET=.*|Z2R_WSSIZE_RAMP_RUNTIME_IPSET=$TMP/boot/active.txt|" "$ROOT/config.default" > "$TMP/boot-config"
bash -c '. "$1"; [ -s "$Z2R_WSSIZE_RAMP_RUNTIME_IPSET" ] && [ -z "$Z2R_WSSIZE_RAMP_SKIP" ] && [ "$Z2R_WSSIZE_RAMP_FILE_ARG" = "--ipset=$Z2R_WSSIZE_RAMP_RUNTIME_IPSET" ]' sh "$TMP/boot-config"
[ "$(wc -l < "$TMP/boot/active.txt")" -eq 1 ]
grep -Fq -- '--ipset-ip=0.0.0.0 --ipset-exclude-ip=0.0.0.0' "$TMP/boot-config"
sed 's/^Z2R_WSSIZE_RAMP_ENABLE=1$/Z2R_WSSIZE_RAMP_ENABLE=0/' "$TMP/boot-config" > "$TMP/off-config"
rm -f "$TMP/boot/active.txt"
bash -c '. "$1"; [ -z "$Z2R_WSSIZE_RAMP_FILE_ARG" ] && [ "$Z2R_WSSIZE_RAMP_SKIP" = --skip ]' sh "$TMP/off-config"
[ ! -e "$TMP/boot/active.txt" ]

# The real wrapper resolves configured paths, not the persistent default feed.
mkdir -p "$ZATOR_ROOT/z2r_lib"
cp "$ROOT/lib/config.sh" "$ROOT/lib/googlevideo_ips.sh" "$ZATOR_ROOT/z2r_lib/"
printf 'Z2R_WSSIZE_RAMP_IPSET=%s\nZ2R_WSSIZE_RAMP_RUNTIME_IPSET=%s\nFWTYPE=iptables\n' "$GOOGLEVIDEO_IPS_FILE" "$GOOGLEVIDEO_RUNTIME_IPSET" > "$ZAPRET2_ROOT/config"
export -f ipset
export TMP
Z2R_GV_ROOT="$ZATOR_ROOT" Z2R_GV_CONFIG="$ZAPRET2_ROOT/config" \
  bash "$ROOT/tools/googlevideo-dns-listener.sh" publish-ip 6.6.6.6
grep -Fxq 6.6.6.6 "$GOOGLEVIDEO_RUNTIME_IPSET"
! grep -Fxq 6.6.6.6 "$GOOGLEVIDEO_IPS_FILE"

# Before queue readiness, DNS events cannot admit new connections to Ramp.
rm -f "${GOOGLEVIDEO_RUNTIME_IPSET}.ready"
if googlevideo_native_file_add 7.7.7.7; then exit 1; fi
! grep -Fxq 7.7.7.7 "$GOOGLEVIDEO_RUNTIME_IPSET"

echo 'googlevideo wssize runtime smoke ok'
