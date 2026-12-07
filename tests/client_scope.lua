-- Lua contract tests for scoped and legacy orchestra lock rows.
local G = _G

dofile("orchestra/locked.lua")

assert(type(G.locked_parse_line) == "function", "parser must be exported")
assert(type(G.locked_load_lines_for_tests) == "function", "test loader must be exported")

local scope, profile, proto, strategy = G.locked_parse_line("client-a\t3\ttls\t7")
assert(scope == "client-a" and profile == "3" and proto == "tls" and strategy == 7,
  "new scoped TSV row must parse")

scope, profile, proto, strategy = G.locked_parse_line("3\thttp\t4")
assert(scope == "default" and profile == "3" and proto == "http" and strategy == 4,
  "legacy three-column row must use default scope")

scope, profile, proto, strategy = G.locked_parse_line("3\t5")
assert(scope == "default" and profile == "3" and proto == "tls" and strategy == 5,
  "legacy two-column row must mean default TLS")

assert(G.locked_parse_line("client-a\t3\tbogus\t4") == nil, "invalid scoped proto is malformed")
assert(G.locked_parse_line("client-a\t3\ttls\t") == nil, "missing strategy is malformed")
assert(G.locked_parse_line("\t3\ttls\t4") == nil, "missing scope is malformed")
assert(G.locked_parse_line("client-a\t3\ttls\t-1") == nil, "negative strategy is malformed")

G.locked_load_lines_for_tests({
  "client-a\t3\ttls\t7",
  "default\t3\ttls\t8",
  "3\thttp\t4",
  "3\t8",
  "client-a\t4\ttls\t0",
})
assert(G.locked_strategy_for_profile("3", "tls", "client-a") == 7,
  "exact client scope must win")
assert(G.locked_strategy_for_profile("3", "tls", "other-client") == 8,
  "default scope must be fallback")
assert(G.locked_strategy_for_profile("3", "http", "other-client") == 4,
  "legacy protocol-specific lock must be retained")
assert(G.locked_strategy_for_profile("3", "tls", "missing") == 8,
  "automatic fallback must not be represented as a lock")
assert(G.locked_strategy_for_profile("4", "tls", "client-a") == 0,
  "strategy zero must be preserved")

G.locked_load_lines_for_tests({"client-a\t3\ttls\t7", "client-a\t3\ttls\t8"})
assert(G.locked_strategy_for_profile("3", "tls", "client-a") == nil,
  "conflicting duplicate must be rejected, not last-write-wins")
assert(G.locked_conflict_count() == 1, "conflict must be diagnosable")
assert(type(G.client_scope_diagnostics) == "function", "scope diagnostics must be exported")
G.CLIENT_SCOPE_ENABLE = 1
G.CLIENT_SCOPE_MARK_MASK = 0xff00
G.CLIENT_SCOPE_MARK_SHIFT = 8
G.CLIENT_SCOPE_MARK_MAX = 255
local diagnostics = G.client_scope_diagnostics()
assert(diagnostics.mode == "mark", "enabled scope mode must be visible")
assert(diagnostics.scoped_lock_count == 2, "diagnostics must count scoped locks without payload")
assert(diagnostics.conflicts == 1, "diagnostics must expose scoped conflicts")
assert(diagnostics.last_seen_scope == "default", "diagnostics must start with a safe default scope")
assert(diagnostics.fallback_reason == "no-scoped-lock", "diagnostics must explain default fallback")

-- Exercise the real circular_locked selection path: two clients use the same
-- hostname/profile but must select different scoped locks.  The stubs only
-- replace nfqws2's orchestration and plan executor, not the selection logic.
G.DESYNC_MARK = 0x40000000
G.DESYNC_MARK_POSTNAT = 0x20000000
G.VERDICT_PASS = 0
G.DLOG = function() end
G.orchestrate = function() end
G.automate_host_record = function() return {} end
G.execution_plan_cancel = function() end
G.plan_clear = function(desync) desync.plan = {} end
G.plan_instance_pop = function(desync)
  return table.remove(desync.plan, 1)
end
local selected = {}
G.plan_instance_execute = function(desync, verdict, instance)
  selected[#selected + 1] = tonumber(instance.arg.strategy)
  return verdict
end

G.locked_load_lines_for_tests({
  "mark:1\texample.com\ttls\t2",
  "mark:2\texample.com\ttls\t1",
  "default\texample.com\ttls\t1",
})
local function run_circular(fwmark, hostname, profile)
  local desync = {
    fwmark = fwmark,
    hostname = hostname,
    profile = profile,
    track = { lua_state = {} },
    arg = {key = profile},
    plan = {{arg = {strategy = 1}}, {arg = {strategy = 2}}, {arg = {strategy = 3}}},
  }
  assert(G.circular_locked({}, desync) == 0, "circular selection must preserve pass verdict")
  return table.remove(selected, 1), desync.track.lua_state.client_scope
end
local strategy, scope = run_circular(0x0100, "example.com", "example.com")
assert(strategy == 2 and scope == "mark:1", "first client must use its scoped lock")
strategy, scope = run_circular(0x0200, "example.com", "example.com")
assert(strategy == 1 and scope == "mark:2", "second client must use its scoped lock")

G.locked_load_lines_for_tests({
  "mark:1\texample.com\ttls\t2",
  "default\texample.com\ttls\t1",
  "default\tapi.example.com\ttls\t1",
  "default\toff.example.com\ttls\t0",
  "default\t2\ttls\t1",
  "default\t3\ttls\t3",
  "default\t0.0.1\ttls\t1",
})
assert(run_circular(0x0100, "deep.www.example.com", "3") == 2,
  "RKN subdomains must inherit the scoped parent lock at any depth")
assert(run_circular(0x0200, "www.example.com", "3") == 1,
  "another client must inherit the default parent lock")
assert(run_circular(0x0100, "api.example.com", "3") == 1,
  "an exact lock must win over the parent lock")
assert(run_circular(0x0100, "deep.api.example.com", "3") == 1,
  "the nearest parent lock must win over a broader lock")
assert(run_circular(0x0100, "deep.off.example.com", "3") == nil,
  "an inherited zero lock must disable processing")
assert(run_circular(0x0100, "otherexample.com", "3") == 3,
  "unrelated names must use the profile lock")
assert(run_circular(0x0100, "127.0.0.1", "3") == 3,
  "an IP address must not inherit domain locks")
assert(run_circular(0x0100, "host.2", "3") == 3,
  "a numeric suffix must not inherit another profile's lock")
assert(run_circular(0x0100, "www.example.com", "4") == 1,
  "other profiles must retain exact-only matching")

-- Disabled/missing scope remains legacy-compatible and falls back to default.
G.CLIENT_SCOPE_ENABLE = nil
G.locked_load_lines_for_tests({"example.com\ttls\t2"})
strategy, scope = run_circular(nil, "example.com", "example.com")
assert(strategy == 2 and scope == "default", "legacy lock must remain the default-scope behavior")
diagnostics = G.client_scope_diagnostics()
assert(diagnostics.mode == "disabled" and diagnostics.fallback_reason == "disabled",
  "disabled scopes must report the safe fallback reason")

G.CLIENT_SCOPE_ENABLE = 1
G.CLIENT_SCOPE_MARK_MASK = 0x40000000
diagnostics = G.client_scope_diagnostics()
assert(diagnostics.mode == "disabled" and diagnostics.fallback_reason == "mask-conflict",
  "overlapping service marks must disable scopes with a diagnostic")

-- Production nfqws2 receives explicit client-scope values from the generated
-- lua config init file. Missing globals must remain the safe default.
G.CLIENT_SCOPE_ENABLE = 1
G.CLIENT_SCOPE_MARK_MASK = 0xff00
G.CLIENT_SCOPE_MARK_SHIFT = 8
G.CLIENT_SCOPE_MARK_MAX = 255
G.DESYNC_MARK = 0x40000000
G.DESYNC_MARK_POSTNAT = 0x20000000
G.locked_load_lines_for_tests({"mark:1\texample.com\ttls\t2", "default\texample.com\ttls\t1"})
strategy, scope = run_circular(0x0100, "example.com", "example.com")
assert(strategy == 2 and scope == "mark:1",
  "explicit runtime config must enable scope selection from desync.fwmark")
G.CLIENT_SCOPE_ENABLE = nil
G.CLIENT_SCOPE_MARK_MASK = nil
G.CLIENT_SCOPE_MARK_SHIFT = nil
G.CLIENT_SCOPE_MARK_MAX = nil
G.DESYNC_MARK = nil
G.DESYNC_MARK_POSTNAT = nil
G.locked_load_lines_for_tests({"mark:1\texample.com\ttls\t2", "default\texample.com\ttls\t1"})
strategy, scope = run_circular(0x0100, "example.com", "example.com")
assert(strategy == 1 and scope == "default",
  "missing runtime config must preserve the safe default scope")

print("client scope parser ok")

-- Per-mark файлы: три колонки без scope, скоуп подставляется из имени mark'а.
G.locked_load_lines_for_tests({"3\ttls\t8", "5\tudp\t2"})
local scoped_tmp = os.tmpname()
local scoped_fh = assert(io.open(scoped_tmp, "w"))
scoped_fh:write("3\ttls\t6\n", "5\tudp\t1\n")
scoped_fh:close()
G.locked_load_scoped_file_for_tests(scoped_tmp, "mark:82")
os.remove(scoped_tmp)
assert(G.locked_strategy_for_profile("3", "tls", "mark:82") == 6,
  "per-mark file must load under its own scope")
assert(G.locked_strategy_for_profile("5", "udp", "mark:82") == 1,
  "per-mark udp row must load")
assert(G.locked_strategy_for_profile("3", "tls", "default") == 8,
  "per-mark file must not leak into default scope")
assert(G.locked_strategy_for_profile("3", "tls", "mark:7") == 8,
  "other mark must fall back to default")

print("client scope per-mark files ok")
