-- Experimental TCP zero-window probe observer/reopener. Keep separate from wssize_ramp.
function wssize_zero_probe(ctx, desync)
	local tcp = desync.dis and desync.dis.tcp
	if not tcp then return end
	local track = desync.track
	if not track then return end
	track.lua_state = track.lua_state or {}
	local s = track.lua_state.wssize_zero_probe
	local flags = tcp.th_flags or 0
	local syn = bitand(flags, TH_SYN) ~= 0
	if desync.outgoing and syn and bitand(flags, TH_ACK) == 0 then
		if s then -- keep retransmitted SYN closed without resetting recorded state
			if s.syn_mode == "zero" and tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
			return
		end
		s = { client_seq = tcp.th_seq, original_scale = nil, client_hello = false,
			mode = desync.arg.mode or "observe", syn_mode = desync.arg.syn or "zero",
			restored = false, seen_server = {} }
		if s.mode ~= "observe" and s.mode ~= "data" and s.mode ~= "any" then error("wssize_zero_probe: mode must be observe, data or any") end
		if s.syn_mode ~= "zero" and s.syn_mode ~= "open" then error("wssize_zero_probe: syn must be zero or open") end
		local i = find_tcp_option(tcp.options, TCP_KIND_SCALE)
		if i then s.original_scale = u8(tcp.options[i].data) end
		track.lua_state.wssize_zero_probe = s
		if s.syn_mode == "zero" then tcp.th_win = 0; return VERDICT_MODIFY end
		return
	end
	if not s or s.restored then return end
	if not desync.outgoing and bitand(flags, TH_FIN + TH_RST) ~= 0 then
		DLOG("wssize_zero_probe: inbound " .. (bitand(flags, TH_RST) ~= 0 and "RST" or "FIN"))
		return
	end

	if not desync.outgoing then
		if syn and bitand(flags, TH_ACK) ~= 0 then
			local i = find_tcp_option(tcp.options, TCP_KIND_SCALE)
			local server_scale = i and u8(tcp.options[i].data) or nil
			s.server_seq = tcp.th_seq
			s.scale_negotiated = s.original_scale ~= nil and server_scale ~= nil
			DLOG("wssize_zero_probe: synack server_seq=" .. tostring(s.server_seq) .. " client_scale=" .. tostring(s.original_scale) .. " server_scale=" .. tostring(server_scale) .. " negotiated=" .. tostring(s.scale_negotiated))
			if s.syn_mode == "open" then s.armed = true end
		end
		if not s.client_hello then return end
		local payload = desync.dis.payload or ""
		if s.server_seq then
			local seq = tcp.th_seq
			local first = s.server_seq + 1
			local delta = (seq - first) % 4294967296
			local ack = bitand(flags, TH_ACK) ~= 0
			local fresh = ack and delta < 2147483648 and (delta + #payload > (s.server_high or 0))
			local duplicate = #payload > 0 and (delta >= 2147483648 or (s.server_high and delta + #payload <= s.server_high))
			local kind = not ack and "payload-without-ACK" or (fresh and (#payload == 1 and "new-1" or (#payload <= 7 and "new-2-7" or "new-large")) or "retransmit/old")
			if fresh then s.server_high = math.max(s.server_high or 0, delta + #payload) end
			if #payload == 0 then
				local old = delta >= 2147483648
				local ack_delta = (tcp.th_ack - ((s.client_seq + 1) % 4294967296)) % 4294967296
				local acked_client_data = ack and ack_delta > 0 and ack_delta < 2147483648
				kind = old and (acked_client_data and "candidate-empty-old-seq" or "empty-old-seq") or "empty-ack"
				if old and acked_client_data then s.probe_seen = s.probe_seen or "empty" end
			elseif fresh and #payload <= 7 then s.probe_seen = s.probe_seen or "data"
			elseif ack and duplicate then
				kind = #payload <= 7 and "retransmission-small" or "retransmission-large"
				if #payload <= 7 then s.probe_seen = s.probe_seen or "retransmit" end
			elseif not fresh then
				kind = "old-or-overlapping"
			end
			DLOG("wssize_zero_probe: inbound=" .. kind .. " payload=" .. #payload .. " seq=" .. tostring(seq) .. " ack=" .. tostring(tcp.th_ack))
		end
		return
	end

	local payload = desync.dis.payload or ""
	if #payload >= 6 and string.byte(payload, 1) == 0x16 and string.byte(payload, 2) == 3 and string.byte(payload, 6) == 1 then
		s.client_hello = true
		DLOG("wssize_zero_probe: ClientHello observed")
	end
	if s.syn_mode == "open" and not s.armed then return end
	if s.mode == "observe" or not s.probe_seen then
		if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
		return
	end
	if s.mode == "data" and s.probe_seen ~= "data" then
		if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
		return
	end
	if bitand(flags, TH_ACK) == 0 then
		if tcp.th_win ~= 0 then tcp.th_win = 0; return VERDICT_MODIFY end
		return
	end
	-- Leave this ACK untouched so the kernel's original advertised window is sent.
	s.restored = true
	DLOG("wssize_zero_probe: restoring on next outgoing packet")
	instance_cutoff_shim(ctx, desync)
end
