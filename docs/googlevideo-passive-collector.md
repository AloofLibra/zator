# Googlevideo passive DNS collector

The collector has one shared observation path (`googlevideo_observe_local`) and
two event sources:

- OpenWrt subscribes to `dnsmasq.dns` over UBus; it does not require
  `dnsmasq-full`.
- Entware/Keenetic uses the small `AF_PACKET` sniffer when a matching binary is
  available. Release assets cover the Linux targets in zapret2's build matrix;
  installation downloads only the router's matching binary. Other operating
  systems continue using the central feed.

Both paths validate the hostname and public IPv4 address, cap TTL at seven days,
deduplicate observations in RAM, update `z2r_googlevideo4` immediately, and put
local observations in a separate tmpfs upload queue. The queue does not expire
with the DNS/kernel TTL; with telemetry consent, the listener checks it once a
minute and uploads new addresses in batches no more often than every three
hours. Entries are removed only after a successful server response; failures
stay queued for retry. IPs already in the central feed are excluded. Central feed rows
are not sent back as local observations. The sniffer itself prints TSV only;
the shell listener performs the existing validation, storage and set update.

## Build and size check

Build with a static-musl compiler for the target architecture:

```sh
CC=aarch64-openwrt-linux-musl-gcc \
STRIP=aarch64-openwrt-linux-musl-strip \
tools/build-googlevideo-dns-sniffer.sh tools/bin/googlevideo-dns-sniffer
```

The build script rejects binaries above 131072 bytes (128 KiB). The OpenWrt
25.12.4 `mediatek/filogic` build is about 67 KiB. Each Linux architecture is
built independently in the release workflow and must remain below 128 KiB.
The deployment tar contains no sniffer binaries; installation fetches only the
matching compressed release asset, keeping router storage independent of the
number of supported targets. Targets mirror zapret2's Linux package matrix:
ARM64, ARM, MIPS64, MIPSEL soft-float, MIPS soft-float, PowerPC, x86, x86_64,
RISC-V 64 and Lexra. Android, Windows and FreeBSD packages are outside this
Linux `AF_PACKET` collector's scope.

## Tests

```sh
python3 tests/googlevideo_dns_sniffer_smoke.py
bash tests/googlevideo_packet_listener_smoke.sh
bash tests/googlevideo_ubus_smoke.sh
bash tests/googlevideo_sniffer_arch_smoke.sh
```

`--check-filter` asks Linux to validate and attach the production classic BPF
filter without entering capture mode. Run it as root on the router. To inspect
real answers briefly, run the sniffer as root while making a DNS lookup:

```sh
/opt/zator/tools/bin/googlevideo-dns-sniffer > /tmp/googlevideo.tsv &
sniffer_pid=$!
nslookup rr2---sn-h5gtov-n8vl.googlevideo.com
sleep 1
kill "$sniffer_pid"
cat /tmp/googlevideo.tsv
```

The packet source observes unencrypted DNS replies visible on the router's
interfaces. It handles IPv4/IPv6 UDP and single-segment TCP DNS, and A/CNAME
answers (including CNAME chains in the answer section). IPv6 extension headers,
IP fragments and TCP DNS messages split across segments are currently skipped.
Encrypted DNS is not observable. Passive capture is asynchronous, so it does
not guarantee that a newly seen address is in the set before the first SYN.

## wssize_ramp IP filtering

When `Z2R_WSSIZE_RAMP_ENABLE=1`, nfqws2 uses its native `--ipset` filter on
the RAM-backed runtime file `/tmp/z2r-googlevideo/active-ipv4.txt` (or the
configured `Z2R_WSSIZE_RAMP_RUNTIME_IPSET` path). The central source remains
`/opt/zator/lists/googlevideo-ipv4.txt` (or `Z2R_WSSIZE_RAMP_IPSET`). The fixed
`--ipset-ip=0.0.0.0` and matching
`--ipset-exclude-ip=0.0.0.0` keep an empty include collection fail-closed;
the file itself is still created before nfqws2 starts because nfqws2 requires
the path to exist.

`z2r_wssize4` is the selective late-queue set for both directions. Its members
have no timeout. The existing `z2r_googlevideo4` stays a separate TTL-based DNS
source, so dnsmasq and DNS expiry cannot retire an active Ramp address. No
dedicated packet mark is used. Native zapret loop-prevention/post-NAT marks
are unchanged.

A single bounded lock serializes central refreshes and native publication.
Candidates combine the central feed, the current generation, unexpired local
observations and the DNS source set. Validation and the 8192-address limit are
checked before kernel changes. Active-set synchronization precedes the atomic
native file replacement. A kernel/publication failure never broadens the native
profile. DNS observations do not rewrite the persistent central feed.

The config creates only a header-only runtime file before nfqws2 startup. The
firewall hook restores active members, installs queue/offload rules and sets
`active-ipv4.txt.ready` before initial publication. A disabled feature does not
reference a missing runtime file. Normal central-feed refresh remains available
while Ramp is disabled without admitting any runtime addresses.

Runtime members are additive until reboot; neither DNS TTL nor an ordinary
service restart evicts them. This avoids dropping later ACK compensation from
an established full-mode connection, at the cost of retaining stale IPs until
reboot. At the limit, an oversized candidate is rejected, not truncated. The
first 20/10 packets remain covered by the normal rules; `full` and `wssize_not`
keep late rules, while `lite` does not. Isolated supersweep probes stay Ramp-free.

The C collector publishes observed IPs through the shared helper and reconciles
dnsmasq source-set additions once a minute without a new daemon or service restart.
Passive collection still cannot guarantee admission before the first SYN; Lua
does not start changing windows on a connection whose SYN it did not handle.
Ship rebuilt collector assets together with Core: the installer checks the
`wssize-runtime-v1` capability marker and will not silently reuse an old collector.

Regression checks: `tests/googlevideo_wssize_runtime_smoke.sh`,
`tests/googlevideo_sniffer_replay_smoke.sh` (requires a C compiler and Python 3),
and `tests/wssize_ramp_{config,firewall,iptables}_smoke.sh`. The C test exercises
the real observation callback and shell publisher with mocked kernel commands;
it is not an AF_PACKET or live NFQUEUE integration test.
