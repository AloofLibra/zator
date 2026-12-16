local calls, lite_cutoffs = 0, 0
TH_SYN, TH_ACK, TH_FIN, TH_RST = 0x02, 0x10, 0x01, 0x04
TCP_KIND_SCALE, VERDICT_MODIFY = 3, 2
function bitand(a, b)
  local out, bit = 0, 1
  while a > 0 and b > 0 do
    if a % 2 == 1 and b % 2 == 1 then out = out + bit end
    a, b, bit = math.floor(a / 2), math.floor(b / 2), bit * 2
  end
  return out
end
function direction_cutoff_opposite() end
function direction_check() return true end
function instance_cutoff_shim(_, desync, dir)
  if dir == true then
    lite_cutoffs = lite_cutoffs + 1
    desync.track.lua_state.wssize_ramp_lite_cutoff = true
  else
    calls = calls + 1
  end
end
function find_tcp_option(opts, kind)
  for i, opt in ipairs(opts) do if opt.kind == kind then return i end end
end
function u8(s) return string.byte(s, 1) end
function bu8(n) return string.char(n) end
function DLOG() end
dofile(os.getenv("WSSIZE_RAMP_LUA") or "lua/wssize-ramp.lua")

local state = {}
local d = { dis={tcp={th_flags=TH_SYN, th_win=64240, options={{kind=TCP_KIND_SCALE,data="\8"}}}},
  track={lua_state=state}, outgoing=true, arg={ip="188.244.8.77",mode="full"} }
d.dis.ip = {ip_dst=string.char(188,244,8,77)}
assert(wssize_ramp({}, d) == VERDICT_MODIFY)
assert(d.dis.tcp.th_win == 1 and u8(d.dis.tcp.options[1].data) == 1)
assert(state.wssize_ramp_shift == 7)

local function packet(ack, win)
  return {dis={ip={ip_dst=string.char(188,244,8,77)},tcp={th_flags=TH_ACK, th_ack=ack, th_win=win or 1, options={}}},
    track={lua_state=state,pos={server={tcp={seq0=1000}}}},outgoing=true,arg={ip="188.244.8.77",mode="full"}}
end
local before = packet(1001)
assert(wssize_ramp({}, before) == nil and before.dis.tcp.th_win == 1)
local open = packet(1002, 65535)
assert(wssize_ramp({}, open) == nil and open.dis.tcp.th_win == 65535)
local after = packet(1001, 100)
assert(wssize_ramp({}, after) == VERDICT_MODIFY and after.dis.tcp.th_win == 12800)

local lite_state = {}
lite_state.wssize_ramp_shift, lite_state.wssize_ramp_opened = 7, false
lite_state.wssize_ramp_open, lite_state.wssize_ramp_wsize = 1, 1
lite_state.wssize_ramp_multiplier, lite_state.wssize_ramp_mode = 128, "lite"
local lite = packet(1002, 100)
lite.track.lua_state = lite_state
lite.arg.mode = "lite"
assert(wssize_ramp({}, lite) == nil and lite.dis.tcp.th_win == 100)
assert(lite_cutoffs == 1 and lite_state.wssize_ramp_lite_cutoff)
local lite_after = packet(1001, 200)
lite_after.track.lua_state = lite_state
lite_after.arg.mode = "lite"
assert(lite_after.dis.tcp.th_win == 200 and lite_state.wssize_ramp_lite_cutoff)

local missing_seq_state = {
  wssize_ramp_shift=7, wssize_ramp_multiplier=128, wssize_ramp_mode="full",
  wssize_ramp_wsize=1, wssize_ramp_open=1, wssize_ramp_opened=false
}
local missing_seq = {dis={ip={ip_dst=string.char(188,244,8,77)},tcp={th_flags=TH_ACK,th_ack=1002,th_win=100}},
  track={lua_state=missing_seq_state},outgoing=true,arg={ip="188.244.8.77"}}
assert(wssize_ramp({}, missing_seq) == VERDICT_MODIFY and missing_seq.dis.tcp.th_win == 12800)
assert(missing_seq_state.wssize_ramp_opened)

local narrow_scale = packet(1002, 100)
narrow_scale.dis.tcp.th_flags = TH_SYN
narrow_scale.dis.tcp.options = {{kind=TCP_KIND_SCALE,data="\1"}}
narrow_scale.arg.scale = 5
narrow_scale.arg.mode = "full"
narrow_scale.track.lua_state = {}
assert(wssize_ramp({}, narrow_scale) == VERDICT_MODIFY)
assert(narrow_scale.dis.tcp.options[1].data == "\1" and narrow_scale.track.lua_state.wssize_ramp_shift == 0)
local narrow_ack = packet(1002, 100)
narrow_ack.track.lua_state = narrow_scale.track.lua_state
assert(wssize_ramp({}, narrow_ack) == nil and narrow_ack.dis.tcp.th_win == 100)

-- Destination selection is done by the NFQWS2 packet-mark profile filter.
local missing = {dis={tcp={th_flags=TH_SYN,th_win=100,options={}}},track={lua_state={}},outgoing=true,arg={}}
wssize_ramp({}, missing)
assert(calls == 1 and missing.dis.tcp.th_win == 100)

local no_track = {dis={tcp={th_flags=TH_ACK,th_ack=1002,th_win=100,options={}}},outgoing=true,arg={}}
wssize_ramp({}, no_track)
assert(calls == 2 and no_track.dis.tcp.th_win == 100)
print("wssize_ramp smoke ok")

local function flow(probe)
  local state = {}
  local function pkt(outgoing, flags, seq, ack, win, payload, options)
    return {outgoing=outgoing, arg={mode="wssize_not",probe=probe}, track={lua_state=state},
      dis={tcp={th_flags=flags,th_seq=seq,th_ack=ack,th_win=win,options=options or {}},payload=payload or ""}}
  end
  return state, pkt
end

local not_state, not_pkt = flow("data")
local lazy_state = {track={},outgoing=true,arg={mode="wssize_not",probe="data"},
  dis={tcp={th_flags=TH_SYN,th_seq=77,th_win=40000,options={}}}}
assert(wssize_ramp({}, lazy_state) == VERDICT_MODIFY and lazy_state.dis.tcp.th_win == 0)
assert(lazy_state.track.lua_state.wssize_ramp_zero_probe.client_seq == 77)
local not_syn = not_pkt(true, TH_SYN, 1000, 0, 64000, "", {{kind=TCP_KIND_SCALE,data="\7"}})
assert(wssize_ramp({}, not_syn) == VERDICT_MODIFY and not_syn.dis.tcp.th_win == 0)
assert(not_syn.dis.tcp.options[1].data == "\7" and not_state.wssize_ramp_zero_probe.client_scale == 7)
local not_retrans = not_pkt(true, TH_SYN, 1000, 0, 64000, "", {{kind=TCP_KIND_SCALE,data="\7"}})
assert(wssize_ramp({}, not_retrans) == VERDICT_MODIFY and not_retrans.dis.tcp.th_win == 0)
local not_synack = not_pkt(false, TH_SYN + TH_ACK, 5000, 1001, 32000, "", {{kind=TCP_KIND_SCALE,data="\6"}})
wssize_ramp({}, not_synack)
assert(not_state.wssize_ramp_zero_probe.scale_negotiated)
local not_hello = not_pkt(true, TH_ACK, 1001, 5001, 64000, string.rep("x",20))
assert(wssize_ramp({}, not_hello) == VERDICT_MODIFY and not_hello.dis.tcp.th_win == 0)
local normal_ack = not_pkt(false, TH_ACK, 5001, 1021, 32000)
wssize_ramp({}, normal_ack)
assert(not_state.wssize_ramp_zero_probe.phase == "holding", "ordinary empty ACK must not open data mode")
local new_probe = not_pkt(false, TH_ACK, 5001, 1021, 32000, "x")
wssize_ramp({}, new_probe)
assert(not_state.wssize_ramp_zero_probe.phase == "restore")
local restored = not_pkt(true, TH_ACK, 1021, 5002, 60000)
assert(wssize_ramp({}, restored) == nil and restored.dis.tcp.th_win == 60000)
assert(not_state.wssize_ramp_zero_probe.phase == "opened" and lite_cutoffs == 2)

local any_state, any_pkt = flow("any")
wssize_ramp({}, any_pkt(true, TH_SYN, 2000, 0, 50000, "", {{kind=TCP_KIND_SCALE,data="\5"}}))
wssize_ramp({}, any_pkt(false, TH_SYN + TH_ACK, 9000, 2001, 30000, "", {{kind=TCP_KIND_SCALE,data="\5"}}))
wssize_ramp({}, any_pkt(true, TH_ACK, 2001, 9001, 50000, "hello"))
local any_normal = any_pkt(false, TH_ACK, 9001, 2006, 30000)
wssize_ramp({}, any_normal)
assert(any_state.wssize_ramp_zero_probe.phase == "holding", "current-sequence empty ACK is not a probe")
local any_probe = any_pkt(false, TH_ACK, 9000, 2006, 30000)
wssize_ramp({}, any_probe)
assert(any_state.wssize_ramp_zero_probe.phase == "restore", "old-sequence empty ACK should be candidate for any")
local any_restored = any_pkt(true, TH_ACK, 2006, 9001, 51234)
assert(wssize_ramp({}, any_restored) == nil and any_restored.dis.tcp.th_win == 51234)
local established = {track={lua_state={}},outgoing=true,arg={mode="wssize_not",probe="any"},
  dis={tcp={th_flags=TH_ACK,th_seq=9000,th_ack=100,th_win=32000,options={}}}}
local calls_before_established = calls
wssize_ramp({}, established)
assert(established.dis.tcp.th_win == 32000 and not established.track.lua_state.wssize_ramp_zero_probe)
assert(calls == calls_before_established + 1, "established flow without captured SYN should be cut off")
print("wssize_ramp zero-probe smoke ok")
