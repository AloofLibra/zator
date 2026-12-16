TH_SYN, TH_ACK, TH_FIN, TH_RST = 0x02, 0x10, 0x01, 0x04
TCP_KIND_SCALE, VERDICT_MODIFY = 3, 2
function bitand(a,b) local r,p=0,1 while a>0 and b>0 do if a%2==1 and b%2==1 then r=r+p end a,b,p=math.floor(a/2),math.floor(b/2),p*2 end return r end
function find_tcp_option(o,k) for i,v in ipairs(o or {}) do if v.kind==k then return i end end end
function u8(s) return string.byte(s,1) end
function DLOG() end
local cutoffs=0
function instance_cutoff_shim() cutoffs=cutoffs+1 end
dofile("lua/wssize-zero-probe.lua")
local state={}
local function pkt(out, flags, seq, ack, win, payload, synopt, mode, synmode)
 return {outgoing=out,dis={tcp={th_flags=flags,th_seq=seq,th_ack=ack,th_win=win,options=synopt or {}},payload=payload},track={lua_state=state},arg={mode=mode or "data",syn=synmode or "zero"}}
end
local syn=pkt(true,TH_SYN,100,0,64000,nil,{{kind=TCP_KIND_SCALE,data="\8"}},"data")
assert(wssize_zero_probe({},syn)==VERDICT_MODIFY and syn.dis.tcp.th_win==0)
local retrans=pkt(true,TH_SYN,100,0,64000,nil,{{kind=TCP_KIND_SCALE,data="\8"}},"any")
wssize_zero_probe({},retrans); assert(retrans.dis.tcp.th_win==64000 and state.wssize_zero_probe.mode=="data")
local sa=pkt(false,TH_SYN+TH_ACK,900,101,64000,nil,{{kind=TCP_KIND_SCALE,data="\7"}})
wssize_zero_probe({},sa); assert(state.wssize_zero_probe.server_seq==900 and state.wssize_zero_probe.scale_negotiated)
local ch=pkt(true,TH_ACK,101,901,0,"\22\3\3\0\1\1")
wssize_zero_probe({},ch); assert(ch.dis.tcp.th_win==0)
local one=pkt(false,TH_ACK,901,101,0,"x")
wssize_zero_probe({},one); assert(state.wssize_zero_probe.probe_seen=="data")
local restore=pkt(true,TH_ACK,101,902,0,nil)
assert(wssize_zero_probe({},restore)==nil and restore.dis.tcp.th_win==0 and state.wssize_zero_probe.restored and cutoffs==1)
state={}
local any_syn=pkt(true,TH_SYN,200,0,64000,nil,{{kind=TCP_KIND_SCALE,data="\6"}},"any")
wssize_zero_probe({},any_syn)
local any_sa=pkt(false,TH_SYN+TH_ACK,900,201,64000,nil,{{kind=TCP_KIND_SCALE,data="\7"}},"any")
wssize_zero_probe({},any_sa)
local any_ch=pkt(true,TH_ACK,201,901,0,"\22\3\3\0\1\1",nil,"any")
wssize_zero_probe({},any_ch)
local plain_ack=pkt(false,TH_ACK,901,201,0,nil,nil,"any")
wssize_zero_probe({},plain_ack)
assert(state.wssize_zero_probe.probe_seen==nil,"current-sequence empty ACK must not count as a probe")
local old_empty=pkt(false,TH_ACK,900,202,0,nil,nil,"any")
wssize_zero_probe({},old_empty)
assert(state.wssize_zero_probe.probe_seen=="empty","old-sequence ACK of client data should be a candidate probe")
local any_restore=pkt(true,TH_ACK,201,901,51234,nil,nil,"any")
assert(wssize_zero_probe({},any_restore)==nil and any_restore.dis.tcp.th_win==51234 and state.wssize_zero_probe.restored,"any should leave the restoring ACK untouched")
local open=pkt(true,TH_SYN,200,0,60000,nil,{{kind=TCP_KIND_SCALE,data="\6"}},"observe","open")
local open_state={}; open.track.lua_state=open_state
wssize_zero_probe({},open); assert(open.dis.tcp.th_win==60000)
print("wssize_zero_probe smoke ok")
