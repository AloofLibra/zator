-- This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
-- Reduce the advertised receive window until the client ACKs server data,
-- then compensate for the reduced Window Scale on every later outbound packet.
local function wssize_ramp_zero_probe(ctx, desync, tcp, track)
	local flags = tcp.th_flags or 0
	local syn = bitand(flags, TH_SYN) ~= 0
	local state = track.lua_state and track.lua_state.wssize_ramp_zero_probe
	if desync.outgoing and syn and bitand(flags, TH_ACK) == 0 then
		if state then
			if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
			return
		end
		local probe = desync.arg.probe or "data"
		if probe ~= "data" and probe ~= "any" then error("wssize_ramp: probe must be data or any") end
		local i = find_tcp_option(tcp.options or {}, TCP_KIND_SCALE)
		state = { client_seq = tcp.th_seq, client_scale = i and u8(tcp.options[i].data) or nil,
			mode = probe, client_high = 0, server_high = 0, phase = "holding" }
		track.lua_state.wssize_ramp_zero_probe = state
		DLOG("wssize_ramp: zero-probe start scale=" .. tostring(state.client_scale) .. " probe=" .. probe)
		if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
		return
	end
	if not state then
		if desync.outgoing then instance_cutoff_shim(ctx, desync) end
		return
	end
	if bitand(flags, TH_FIN + TH_RST) ~= 0 then
		state.phase = "closed"
		return
	end
	if not desync.outgoing then
		if syn and bitand(flags, TH_ACK) ~= 0 then
			local i = find_tcp_option(tcp.options or {}, TCP_KIND_SCALE)
			state.server_seq = tcp.th_seq
			state.scale_negotiated = state.client_scale ~= nil and i ~= nil
			DLOG("wssize_ramp: zero-probe synack scale-negotiated=" .. tostring(state.scale_negotiated))
			return
		end
		if state.phase ~= "holding" or not state.server_seq or state.client_high == 0 then return end
		local payload = desync.dis.payload or ""
		local delta = (tcp.th_seq - state.server_seq - 1) % 4294967296
		local ack_delta = (tcp.th_ack - state.client_seq - 1) % 4294967296
		local acked_client_data = bitand(flags, TH_ACK) ~= 0 and ack_delta > 0 and ack_delta < 2147483648 and ack_delta <= state.client_high
		local fresh = acked_client_data and delta < 2147483648 and delta + #payload > state.server_high
		local probe = (#payload > 0 and #payload <= 7 and fresh) or
			(state.mode == "any" and #payload == 0 and delta >= 2147483648 and acked_client_data)
		if fresh then state.server_high = math.max(state.server_high, delta + #payload) end
		if probe then
			state.phase = "restore"
			DLOG("wssize_ramp: zero-probe candidate bytes=" .. #payload .. " seq=" .. tostring(tcp.th_seq) .. " ack=" .. tostring(tcp.th_ack))
		end
		return
	end
	if state.phase == "holding" then
		local payload = desync.dis.payload or ""
		if #payload > 0 then
			local delta = (tcp.th_seq - state.client_seq - 1) % 4294967296
			if delta < 2147483648 then state.client_high = math.max(state.client_high, delta + #payload) end
		end
		if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
		return
	end
	if state.phase == "restore" then
		if bitand(flags, TH_ACK) == 0 or tcp.th_win == 0 then
			if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
			return
		end
		state.phase = "opened"
		DLOG("wssize_ramp: zero-probe window restored")
		instance_cutoff_shim(ctx, desync, true)
	end
end

function wssize_ramp(ctx, desync)
	local dis = desync.dis
	if not dis.tcp then
		if not dis.icmp then instance_cutoff_shim(ctx, desync) end
		return
	end
	local track = desync.track
	if not track then
		if desync.outgoing then instance_cutoff_shim(ctx, desync) end
		return
	end
	if not track.lua_state then track.lua_state = {} end
	if desync.arg.mode == "wssize_not" then
		return wssize_ramp_zero_probe(ctx, desync, dis.tcp, track)
	end
	-- Only outgoing packets carry the client receive window we adjust.
	if not desync.outgoing then return end
	if not direction_check(desync) then return end
	-- nfqws2 does not pre-create this per-flow Lua table on the first SYN.
	-- The track object itself is per connection and exposes writable fields.
	if not track.lua_state then track.lua_state = {} end
	local tcp, state = dis.tcp, track.lua_state
	local flags = tcp.th_flags
	if bitand(flags, TH_FIN + TH_RST) ~= 0 then return end

	if bitand(tcp.th_flags, TH_SYN) ~= 0 then
		local i = find_tcp_option(tcp.options, TCP_KIND_SCALE)
		if not i then
			instance_cutoff_shim(ctx, desync)
			return
		end
		local original = u8(tcp.options[i].data)
		if state.wssize_ramp_shift == nil then
			local wsize = tonumber(desync.arg.wsize) or 1
			local scale = tonumber(desync.arg.scale) or 1
			local open = tonumber(desync.arg.open) or 1
			local mode = desync.arg.mode or "full"
			if mode ~= "full" and mode ~= "lite" then error("wssize_ramp: mode must be full, lite or wssize_not") end
			if wsize < 0 or wsize > 65535 or wsize % 1 ~= 0 then error("wssize_ramp: wsize must be 0..65535") end
			if scale < 0 or scale > 14 or scale % 1 ~= 0 then error("wssize_ramp: scale must be 0..14") end
			if open < 1 or open % 1 ~= 0 then error("wssize_ramp: open must be a positive integer") end
			scale = math.min(original, scale)
			state.wssize_ramp_wsize = wsize
			state.wssize_ramp_open = open
			state.wssize_ramp_mode = mode
			state.wssize_ramp_shift = original - scale
			state.wssize_ramp_multiplier = 2 ^ state.wssize_ramp_shift
			state.wssize_ramp_opened = false
		end
		local scale = original - state.wssize_ramp_shift
		local changed = false
		if original > scale then tcp.options[i].data = bu8(scale); changed = true end
		if tcp.th_win ~= state.wssize_ramp_wsize then tcp.th_win = state.wssize_ramp_wsize; changed = true end
		if changed then return VERDICT_MODIFY end
		return
	end
	local shift = state.wssize_ramp_shift
	if shift == nil then
		instance_cutoff_shim(ctx, desync)
		return
	end

	if not state.wssize_ramp_opened and bitand(flags, TH_ACK) ~= 0 then
		local server = track.pos and track.pos.server and track.pos.server.tcp
		if not server or not server.seq0 then
			-- Missing sequence tracking must fail open instead of pinning a flow at wsize.
			state.wssize_ramp_opened = true
		else
			local acked = (tcp.th_ack - server.seq0 - 1) % 4294967296
			if acked < 2147483648 and acked >= state.wssize_ramp_open then state.wssize_ramp_opened = true end
		end
		-- The window is open (or seq tracking is gone): stop scheduling this
		-- instance for incoming packets for the rest of the connection.
		-- Outgoing keeps running for window compensation in full mode.
		if state.wssize_ramp_opened then instance_cutoff_shim(ctx, desync, false) end
	end
	if not state.wssize_ramp_opened then
		if tcp.th_win ~= state.wssize_ramp_wsize then tcp.th_win = state.wssize_ramp_wsize; return VERDICT_MODIFY end
		return
	end
	if state.wssize_ramp_mode == "lite" then
		-- Lite is pass-through after opening; stop scheduling this Lua callback
		-- for the rest of the outgoing flow as well.
		instance_cutoff_shim(ctx, desync, true)
		return
	end
	if shift == 0 then return end
	-- The multiplier is always an integral power of two, so no rounding is needed.
	local win = tcp.th_win * state.wssize_ramp_multiplier
	win = win > 65535 and 65535 or win
	if tcp.th_win ~= win then tcp.th_win = win; return VERDICT_MODIFY end
end
