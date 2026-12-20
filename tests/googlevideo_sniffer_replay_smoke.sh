#!/usr/bin/env bash
set -euo pipefail
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
command -v cc >/dev/null 2>&1 || { echo 'googlevideo sniffer replay smoke skipped: cc unavailable'; exit 0; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/z2r-googlevideo-sniffer.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
cc -std=c99 -O2 -Wall -Wextra -Werror "$ROOT/tools/googlevideo-dns-sniffer.c" -o "$TMP/sniffer"
[ "$("$TMP/sniffer" --version)" = 'googlevideo-dns-sniffer wssize-runtime-v1' ]
python3 - "$TMP/dns.bin" <<'PY'
import struct, sys
name = b'rr2---sn-h5gtov-n8vl.googlevideo.com'
qname = b''.join(bytes([len(part)]) + part.encode() for part in name.decode().split('.')) + b'\0'
packet = struct.pack('!HHHHHH', 0x1234, 0x8180, 1, 1, 0, 0)
packet += qname + struct.pack('!HH', 1, 1)
packet += b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 60, 4) + bytes([8, 8, 8, 8])
open(sys.argv[1], 'wb').write(packet)
PY
output=$("$TMP/sniffer" --replay < "$TMP/dns.bin")
[ "$output" = $'rr2---sn-h5gtov-n8vl.googlevideo.com\t8.8.8.8\t60' ]

# Exercise the real collector observation callback without opening AF_PACKET.
# Only external kernel commands are mocked; the C -> shell publisher path is real.
mkdir -p "$TMP/root/z2r_lib" "$TMP/root/lists" "$TMP/root/tools" "$TMP/ram" "$TMP/zapret" "$TMP/bin"
cp "$ROOT/lib/config.sh" "$ROOT/lib/googlevideo_ips.sh" "$TMP/root/z2r_lib/"
cp "$ROOT/tools/googlevideo-dns-listener.sh" "$TMP/root/tools/"
chmod +x "$TMP/root/tools/googlevideo-dns-listener.sh"
printf '# googlevideo IPv4; generated=test\n9.9.9.9\n' > "$TMP/root/lists/googlevideo-ipv4.txt"
printf 'FWTYPE=iptables\nZ2R_WSSIZE_RAMP_RUNTIME_IPSET=%s\n' "$TMP/ram/active-ipv4.txt" > "$TMP/zapret/config"
: > "$TMP/ram/active-ipv4.txt.ready"
cat > "$TMP/bin/ipset" <<'SH'
#!/bin/sh
echo "$*" >> "$Z2R_TEST_CALLS"
case "$1" in
  create|save) exit 0 ;;
  add) [ "${Z2R_TEST_RAWFAIL:-0}" != 1 ] ;;
  restore)
    # Native admission must not have happened before this active-set insertion.
    ! grep -Fxq "${Z2R_TEST_IP:-8.8.8.8}" "$Z2R_TEST_RUNTIME" 2>/dev/null || exit 1
    cat >> "$Z2R_TEST_CALLS"
    ;;
  *) exit 1 ;;
esac
SH
chmod +x "$TMP/bin/ipset"
cat > "$TMP/observe.c" <<EOF
#define main sniffer_main
#include "$ROOT/tools/googlevideo-dns-sniffer.c"
#undef main
int main(int argc, char **argv) {
    collector_paths(); load_fw_config();
    observe_dns("rr2---sn-h5gtov-n8vl.googlevideo.com", argc>1?argv[1]:"8.8.8.8", 60);
    observe_dns("not-google.example.com", "1.1.1.1", 60);
    return 0;
}
EOF
cc -std=c99 -O2 -Wall -Wextra -Werror "$TMP/observe.c" -o "$TMP/observe"
export PATH="$TMP/bin:$PATH" Z2R_GV_ROOT="$TMP/root" ZAPRET2_ROOT="$TMP/zapret"
export Z2R_GV_TMPDIR="$TMP/ram" Z2R_GV_CONFIG="$TMP/zapret/config"
export Z2R_TEST_CALLS="$TMP/calls" Z2R_TEST_RUNTIME="$TMP/ram/active-ipv4.txt"
"$TMP/observe"
grep -Fxq 8.8.8.8 "$Z2R_TEST_RUNTIME"
grep -Fq 'add z2r_wssize4 8.8.8.8 -exist' "$TMP/calls"
! grep -Fxq 8.8.8.8 "$TMP/root/lists/googlevideo-ipv4.txt"
! grep -Fxq 1.1.1.1 "$Z2R_TEST_RUNTIME"
before=$(cksum < "$Z2R_TEST_RUNTIME")
Z2R_TEST_RAWFAIL=1 Z2R_TEST_IP=8.8.4.4 "$TMP/observe" 8.8.4.4
[ "$(cksum < "$Z2R_TEST_RUNTIME")" = "$before" ]
echo 'googlevideo sniffer replay smoke ok'
