# Experimental `wssize_ramp`

`wssize_ramp` is disabled by default. Its native IP filter reads
`/tmp/z2r-googlevideo/active-ipv4.txt`, built from the managed central file
`/opt/zator/lists/googlevideo-ipv4.txt` and local DNS observations. No dedicated
Ramp mark is used. The profile is placed before the hostlist profiles and imports
Zator's existing TLS strategy template, so ClientHello desynchronization stays
active.

Set `Z2R_WSSIZE_RAMP_ENABLE=1`, `Z2R_WSSIZE_RAMP_MODE=full` and
`Z2R_WSSIZE_RAMP_SCALE=1` in `/opt/zapret2/config`, or use CLI menu 19 → 7 / the
WebUI Settings panel. The list can be refreshed from CLI menu 19 → 8. On
OpenWrt, menu 19 → 9 enables local dnsmasq collection and menu 19 → 10 merges
that set with the central list. New addresses are validated and synchronized to
the nonexpiring kernel set `z2r_wssize4` before atomic native-file publication;
list updates do not need a zapret2 restart. The TTL-based DNS source remains
separate. Active members are bounded at 8192 and retained until reboot to keep
existing full-mode connections covered. See
[collector lifecycle](googlevideo-passive-collector.md#wssize_ramp-ip-filtering).

The custom hook adds only Googlevideo IPv4 TCP/443 packets after the existing
`NFQWS2_TCP_PKT_OUT` / `NFQWS2_TCP_PKT_IN` limits to the existing NFQUEUE. It
handles both directions; the nftables path accounts for OpenWrt's NAT hooks,
and the iptables path uses owned chains appended after the normal limiter.
Disable the feature with `Z2R_WSSIZE_RAMP_ENABLE=0` and restart zapret2.

`full` rescales the advertised window on later ACKs after `open` bytes of server
data have been acknowledged. `lite` stops changing the window after those
first confirmed bytes and cuts off its Lua callback for the rest of the flow.
The default scale target is 1; it is clamped to the value negotiated by the
client. Both modes preserve the reduced SYN window and Window Scale during the
opening phase.
