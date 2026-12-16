# Experimental `wssize_zero_probe` PoC

This stand-alone Lua module is for a controlled experiment. It does not alter
`wssize_ramp`, Zator config, firewall rules, or WebUI. It does not establish
that a DPI bypass works.

## What it does

Load the file as a zapret2 Lua init module and add one instance to an existing
known-good TCP strategy, scoped by the firewall/profile to one GGC IPv4 and
TCP/443. Example instance arguments:

```text
--lua-init=@/tmp/wssize-zero-probe.lua
--lua-desync=wssize_zero_probe:mode=observe:syn=zero
```

Use `mode=observe`, `mode=data`, or `mode=any`. `syn=zero` advertises zero in
the initial client SYN; `syn=open` leaves that SYN untouched and starts closing
the window on the first outgoing packet after the SYN+ACK. The latter is the
control needed to check whether a zero-window SYN changes server behavior.
Preserve the same firewall filtering, bidirectional NFQUEUE coverage, and
baseline TLS desync instance for all runs. Keep QUIC disabled and force HTTP/1.1
in the client. Do not run `wssize_ramp` at the same time.

The function leaves Window Scale options, payload, sequence/acknowledgment
numbers, and flags untouched. It stores both scale offers and reports whether
both were present. It logs incoming server payload size, sequence and ACK, and
coarse classes (`new-1`, `new-2-7`, `new-large`, retransmission, empty old-seq,
or ordinary empty ACK). `data` reopens on the first outgoing packet after a
new 1–7-byte server payload; `any` also accepts an empty segment with an old
sequence number. The first outgoing packet is passed with the TCP stack's
current window; the callback is cut off in both directions afterward.

## Reproduction

1. Choose a known problematic GGC IPv4 where the baseline fails and `wssize_ramp`
   succeeds. Restrict interception to that address and TCP/443, both directions,
   including empty ACKs. Verify the effective rules before testing.
2. Keep the normal TLS strategy fixed. Save a packet capture and debug log for
   every run. Use fresh TCP connections and a 15-second client timeout.
3. Run T01–T07 from the request at least five times each. For T05, repeat with
   `syn=open`. Do not proceed to other GGCs unless T06 or T07 succeeds.
4. Compare the capture at the client and, if possible, server side. Confirm the
   restored-window ACK arrived, note whether the first byte reappears in a full
   segment, and separate TLS-handshake failures from HTTP-response failures.
   Use a 20–50 MiB response for throughput comparisons where available.

Example Linux capture (replace interface and address):

```sh
tcpdump -i eth0 -s 0 -nn -tttt -w zero-probe.pcap 'host 203.0.113.10 and tcp port 443'
```

Open the capture in Wireshark and inspect TCP stream sequence/acknowledgment
numbers, advertised window, retransmissions, FIN/RST, TLS handshake, and HTTP
status/TTFB. For each trial record: scenario, SYN/SYN+ACK scales and windows,
RTT, ClientHello time, first server data and probe time/size/SEQ/ACK, restored
window ACK, retransmissions, handshake/HTTP result, TTFB, transfer rate, and
timeout. A client-side capture alone cannot prove what the remote server
received; capture after NAT or at the server when feasible.

## Live router validation (2026-11-29)

Tests ran on OpenWrt 25.12.4 at 192.168.1.37. The usable endpoint was
www.google.com / 142.251.152.119, HTTP/1.1 /generate_204, direct WAN,
TCP/443. This is ordinary reachable Google TCP traffic, not a problematic
Googlevideo GGC and not a DPI test. Each mode used a temporary one-IP --ipset
profile, five new curl processes, and a 15-second timeout. The original router
config and service were restored after every mode and verified equal to the
saved config.

| Scenario | Result |
|---|---|
| T01 no window change | 5/5 HTTP 204; TLS 0.146–0.151 s |
| T02 ramp scale=1 | 5/5 HTTP 204; TLS 0.416–0.433 s |
| T03 ramp scale=2 | 5/5 HTTP 204; TLS 0.416–0.450 s |
| T04 ramp scale=3 | 5/5 HTTP 204; TLS 0.417–0.445 s |
| T05 observe, zero window in SYN | 0/5; all timed out at 15 s |
| T05 observe, syn=open | 0/5; all timed out at 15 s |
| T06 data | 0/5; all timed out at 15 s |
| T07 any | 5/5 HTTP 204; TLS 0.395–0.411 s |
| T07 any, ACK-classification guard rerun | 5/5 HTTP 204; TLS 0.398–0.408 s |

T05, T05-open, T06 and T07 captures show a server segment with no payload,
relative SEQ=0, and an ACK covering the ClientHello (ACK=277 in the first
sample). T07 then sends the next client ACK with the stack's restored win=1004;
the original client scale 6 is still present from SYN. The server subsequently
sends a 2778-byte TLS segment and the HTTP request completes. T06 does not
reopen because no new 1–7-byte server payload appeared. This confirms that the
any state path can restore the original stack window on ordinary TCP, but the
empty old-SEQ packet is only a candidate probe: the PCAP cannot prove it was a
Zero Window Probe rather than another duplicate/keepalive ACK. The observation
needs expert PCAP review.

The requested GGC 188.244.8.77 remains the target. The first attempted matrix
used `https://<googlevideo-host>/`, which is not a valid media request; its
results are diagnostic only. A fresh signed `/videoplayback` URL was then
resolved on the router and its hostname mapped to 188.244.8.77. Five ramp
scale=1 trials and five Zero Probe `any` trials still timed out before TLS
ServerHello. The ramp control therefore did not pass, so these captures do not
confirm or refute the Zero Probe hypothesis. They show that the current classic
TLS strategy/profile is not a working control on this target in this run; a
known-good classic strategy must first be selected and held constant before
repeating the comparison. The router's usual original config was restored and
hash-verified afterward.

Raw PCAPs and tcpdump-decoded packet logs are in
[the router run results](../artifacts/wssize-zero-probe-2026-11-29/RESULTS.md).
Lua DLOG lines were not available through the router's logread; the
*-debug.log files are empty. The decoded packet logs are derived from PCAP.
No 20–50 MiB transfer was available, so throughput was not measured.

## Limits

The first implementation uses packet payload and sequence arithmetic to
identify candidate probes. It cannot prove that a packet is a TCP zero-window
probe; validate every classification against PCAP. In particular, empty old
sequence ACKs may also be duplicate ACKs. A zero advertised window can stall
traffic if the client emits no ACK after a candidate probe. Abort each client
attempt externally; Lua intentionally has no timer or synthetic ACK. RFC 9293
describes probing as new data or retransmission when a peer's send window is
zero, generally after the retransmission timeout, so probe timing and shape are
stack-dependent.
