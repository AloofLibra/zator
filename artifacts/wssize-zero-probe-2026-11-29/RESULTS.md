# Zero Window Probe — router run

Date: 2026-11-29  
Device: OpenWrt 25.12.4, 192.168.1.37  
Capture location: WAN interface, both directions  
Target for the full matrix: www.google.com (142.251.152.119), TCP/443,
HTTP/1.1 /generate_204. This is ordinary reachable TCP, not a GGC under a
confirmed DPI block.

Every scenario used five fresh curl processes and a 15-second timeout. The
temporary profile was restricted by an IP set containing only the target IP.
The original config was restored and compared byte-for-byte after each mode;
the zapret2 service is running with its original config now.

| ID | Mode | Outcome | TLS time |
|---|---|---:|---:|
| T01 | no window change | 5/5 HTTP 204 | 0.146–0.151 s |
| T02 | wssize_ramp scale=1 | 5/5 HTTP 204 | 0.416–0.433 s |
| T03 | wssize_ramp scale=2 | 5/5 HTTP 204 | 0.416–0.450 s |
| T04 | wssize_ramp scale=3 | 5/5 HTTP 204 | 0.417–0.445 s |
| T05 | observe, zero window in SYN | 0/5; 15 s timeout | — |
| T05-open | observe, original SYN window | 0/5; 15 s timeout | — |
| T06 | data | 0/5; 15 s timeout | — |
| T07 | any | 5/5 HTTP 204 | 0.395–0.411 s |
| T07v2 | any with stricter ACK check | 5/5 HTTP 204 | 0.398–0.408 s |

## Packet evidence

- The client SYN in T05/T06/T07 has TCP window 0 and Window Scale 6. The
  Window Scale option is unchanged.
- T05-open leaves the SYN window at the stack's original value and closes the
  window starting with the outgoing ACK after SYN+ACK.
- In T06, the server sends an empty old-sequence segment (relative SEQ=0,
  ACK=277) but no new 1–7-byte data. Data mode therefore does not restore the
  window and TLS times out.
- T07 and T07v2 classify that packet as a candidate empty old-sequence probe.
  The following client ACK advertises win=1004; scale 6 from the SYN is
  retained. The server then sends TLS payload and the request receives HTTP
  204. The first server TLS payload in the sample capture is 2778 bytes.
- The capture does not prove the old-sequence empty ACK was a TCP Zero Window
  Probe. It could be another duplicate/keepalive ACK; classify it as ambiguous
  until reviewed against a capture from the server side or another TCP stack.

T07/T07v2 show that the state machine can reopen the original stack window on
ordinary TCP after this candidate packet. They do not demonstrate DPI bypass.
The response was only 204 bytes with no download body, so throughput was not
measured.

## GGC follow-up: 188.244.8.77

The first GGC batch used the host root `/`, which is not a valid Googlevideo
media request. Its five-trial runs are retained under `results/GGC-root-invalid`
for diagnostics and must not be used to evaluate the hypothesis.

The router's shipped YouTube resolver then obtained a fresh signed
`/videoplayback` URL for a 71 MiB video. Its hostname resolved to the requested
188.244.8.77 address. The signed URL itself was kept only in router tmpfs and
was not copied into the artifacts. With the same temporary one-IP TCP/443
profile and capture setup:

| Scenario | Result |
|---|---|
| Ramp scale=1, signed media URL | 0/5; 15 s timeout before TLS ServerHello |
| Zero Probe `any`, signed media URL | 0/5; 15 s timeout before TLS ServerHello |

The PCAPs show SYN+ACK and outbound ClientHello/fooling traffic but no inbound
server payload. The ramp control failed, so this batch is **inconclusive** for
Zero Probe. It does show that the currently selected classic TLS profile is
not a working control for this target during this run. A known-good classic
strategy must be added/selected in the temporary nfqws2 profile and validated
with the same signed-media request before repeating the Zero Probe comparison.

Afterward, `/opt/zapret2/config` SHA256 exactly matched the saved original
(`f371501e04f80af389456ba355182dbd367b47c6b9554bf1603a38aee2e3f883`),
zapret2 was running, and no test tcpdump process remained.

## Artifacts

For each scenario, the results directory contains its PCAP, tcpdump-decoded
packet log, per-trial curl timing logs, and tcpdump capture status. The
router's Lua DLOG text was not exposed through logread, so the *-debug.log
files are empty; the decoded packet logs are the detailed event evidence.
