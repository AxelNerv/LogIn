-- Pure decision and rule tests. No processes, traffic, or configuration changes.
for _, mod in ipairs({"nixio", "nixio.fs"}) do
    if not pcall(require, mod) then
        package.preload[mod] = function() return {} end
    end
end
local m=dofile(arg[1] or "loghorizon/files/usr/lib/diagnostics/dpi_switch.lua")
local function sample()
    local rows={{id="overlap681",ok=4,n=5},{id="two_splits",ok=5,n=5}}
    return {section_enabled=true,port=2096,target="rtc",
        history={{decision="candidate",winner="two_splits",rows=rows}},
        decision="candidate",winner="two_splits",rows=rows}
end
local s=sample()
local job={host="rtc1",ips={"192.0.2.1","192.0.2.2"}}
local last,ips=m.choose(nil,s,job,0)
assert(last and #ips==0)
local function admitted(state,probe,at)
    local _,values=m.choose(last,state,probe,at or 60)
    return values
end
assert(#admitted(s,job)==2)
local common=admitted(s,{host="rtc1",ips={"192.0.2.2","192.0.2.3"}})
assert(#common==1 and common[1]=="192.0.2.2")
assert(#admitted(s,{host="rtc2",ips=job.ips})==0)
assert(#admitted(s,job,2401)==0)
for _,change in ipairs({
    function(x) x.section_enabled=false end,
    function(x) x.port=443 end,
    function(x) x.history[1].decision="keep" end,
    function(x) x.rows[2].ok=4 end,
    function(x) x.rows[2].n=2 end,
    function(x) x.rows[1].id="short" end,
    function(x) x.decision="inconclusive" end,
    function(x) x.winner="overlap768" end,
}) do
    local modified=sample()
    change(modified)
    assert(#admitted(modified,job)==0)
end

-- YouTube Auto is now supported alongside Discord
local yt_sample = sample()
yt_sample.target = "youtube"
assert(#admitted(yt_sample, job) == 2)
local rules=m.rules({tab="lgh_pick_test",pin=987,port=2096,q=4211},common)
local function contains(text) return rules:find(text,1,true) end
assert(contains("meta mark 0x01000002 tcp dport 2096 ct direction original ip daddr @tested ct mark 0 ct state new ct original packets 1"))
assert(contains("tcp flags & (fin|syn|rst|ack) == syn counter ct mark set 987"))
assert(contains("ct direction original ct mark 987 counter meta mark set 0x21000002 queue num 4211 bypass"))
assert(contains("timeout 2400s") and contains("192.0.2.2") and not contains("192.0.2.3"))
assert(not contains("udp") and not contains("LogHorizonTable") and not contains("flush"))

-- Dynamic binding resolution (e.g. remapped discord-out on mark 0x01000003 -> queue 4002)
local cfg_ok = {
    outbounds = {
        { tag = "youtube-out", type = "direct", routing_mark = 0x01000001 },
        { tag = "discord_voice-out", type = "direct", routing_mark = 0x01000002 },
        { tag = "discord-out", type = "direct", routing_mark = 0x01000003 },
    },
}
local chain_ok = table.concat({
    "table inet LogHorizonTable {",
    "    chain mangle_output {",
    "        type route hook output priority mangle; policy accept;",
    "        meta mark & 0x20000000 == 0x20000000 return",
    "        meta mark 0x01000001 meta l4proto tcp counter packets 0 bytes 0 queue flags bypass to 4000",
    "        meta mark 0x01000002 meta l4proto tcp counter packets 0 bytes 0 queue flags bypass to 4001",
    "        meta mark 0x01000003 meta l4proto tcp counter packets 10 bytes 600 queue flags bypass to 4002",
    "        meta mark 0x01000003 meta l4proto udp counter packets 0 bytes 0 queue flags bypass to 4002",
    "    }",
    "}",
}, "\n")
local binding = m.resolve_binding(cfg_ok, chain_ok)
assert(binding and binding.mark == "0x01000003" and binding.bypass_mark == "0x21000003" and binding.baseq == 4002)

-- Dynamic binding also resolves YouTube (or any custom zapret section)
local yt_binding = m.resolve_binding(cfg_ok, chain_ok, "youtube")
assert(yt_binding and yt_binding.mark == "0x01000001" and yt_binding.bypass_mark == "0x21000001" and yt_binding.baseq == 4000)

-- Also supports "queue num N bypass" formatting
local chain_num = "meta mark 0x01000003 meta l4proto tcp counter queue num 4002 bypass\n"
local binding_num = m.resolve_binding(cfg_ok, chain_num)
assert(binding_num and binding_num.baseq == 4002)

-- Custom mark propagates into generated nft rules
local dyn_rules = m.rules({tab="lgh_pick_dyn",pin=987,port=2096,q=4211,mark=binding.mark,bypass_mark=binding.bypass_mark},common)
assert(dyn_rules:find("meta mark 0x01000003 tcp dport 2096", 1, true))
assert(dyn_rules:find("meta mark set 0x21000003 queue num 4211 bypass", 1, true))
assert(dyn_rules:find("restore meta mark 0x21000003 tcp dport 2096 ct mark 987 meta mark set 0x01000003", 1, true))

-- Rejects duplicate mark, non-direct outbound, bypass bit collision, and queue ranges
assert(m.resolve_binding({ outbounds = {
    { tag = "discord-out", type = "direct", routing_mark = 0x01000003 },
    { tag = "other-out", type = "direct", routing_mark = 0x01000003 },
}}, chain_ok) == nil)
assert(m.resolve_binding({ outbounds = {
    { tag = "discord-out", type = "vless", routing_mark = 0x01000003 },
}}, chain_ok) == nil)
assert(m.resolve_binding({ outbounds = {
    { tag = "discord-out", type = "direct", routing_mark = 0x21000003 },
}}, chain_ok) == nil)
assert(m.resolve_binding(cfg_ok, "meta mark 0x01000003 meta l4proto tcp counter queue to 4002-4003\n") == nil)

-- Stepped quarantine (2m -> 15m -> 45m -> 2h)
assert(m.quarantine_duration(1) == 120)
assert(m.quarantine_duration(2) == 900)
assert(m.quarantine_duration(3) == 2700)
assert(m.quarantine_duration(4) == 7200)
assert(m.quarantine_duration(9) == 7200)

local q = {}
local e1 = m.record_failure(q, "two_splits", 1000)
assert(e1.strikes == 1 and e1.duration == 120 and e1.until_time == 1120)
local q_active, q_rem = m.is_quarantined(q, "two_splits", 1050)
assert(q_active and q_rem == 70)
-- Quarantined candidate must not be promoted
local q_last, q_ips = m.choose(last, sample(), job, 1050, q)
assert(q_last == nil and #q_ips == 0)
local snap = m.quarantine_snapshot(q, 1050, 1700000000)
assert(#snap == 1 and snap[1].id == "two_splits" and snap[1].strikes == 1 and snap[1].remaining == 70)
local e2 = m.record_failure(q, "two_splits", 1125)
assert(e2.strikes == 2 and e2.duration == 900)
local e3 = m.record_failure(q, "two_splits", 2100)
assert(e3.strikes == 3 and e3.duration == 2700)
local e4 = m.record_failure(q, "two_splits", 4900)
assert(e4.strikes == 4 and e4.duration == 7200)
m.record_success(q, "two_splits")
assert(not m.is_quarantined(q, "two_splits", 5000))

-- Idle-only primary recovery: defer restore while Discord voice/media flows are active
assert(m.has_active_discord_flows({ connections = {
    { chains = {"discord-out"}, metadata = { host = "finland123.discord.media", destinationPort = "2096", network = "tcp" } },
}}, 2096) == true)
assert(m.has_active_discord_flows({ connections = {
    { chains = {"discord_voice-out"}, metadata = { host = "", destinationPort = "50042", network = "udp" } },
}}, 2096) == true)
assert(m.has_active_discord_flows({ connections = {
    { chains = {"discord-out"}, metadata = { host = "latency.discord.media", destinationPort = "443", network = "tcp" } },
}}, 2096) == false)

local act = { until_time = 2400, restore_requested_at = 2400 }
local ok_r, pend_r = m.can_restore_primary(act, 2500, nil, 90, true, 3600)
assert(ok_r == false and pend_r == true)
-- Even when flows stop, require idle_grace (90s)
ok_r, pend_r = m.can_restore_primary(act, 2550, 2500, 90, false, 3600)
assert(ok_r == false and pend_r == true)
ok_r, pend_r = m.can_restore_primary(act, 2590, 2500, 90, false, 3600)
assert(ok_r == true and pend_r == false)
-- Hard safety cap forces restore even if flows never stop
ok_r, pend_r = m.can_restore_primary(act, 6100, nil, 90, true, 3600)
assert(ok_r == true and pend_r == false)

print("Discord promotion, quarantine, idle recovery, pinning and dynamic binding tests passed")
