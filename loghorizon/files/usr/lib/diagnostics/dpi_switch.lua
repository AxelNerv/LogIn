-- Runtime-only Discord switching. No writes to UCI or to logIn's table.
-- The listener keeps servicing its own conntrack marks after admission closes.
local nixio, fs = require("nixio"), require("nixio.fs")
local M = {}
local cfg = "/etc/sing-box/config.json"
local ttl = 2400
local idle_grace_default = 90
local restore_hard_cap_default = 3600

M.QUARANTINE_STEPS = { 120, 900, 2700, 7200 }

function M.quarantine_duration(strikes)
    local n = tonumber(strikes) or 1
    if n < 1 then n = 1 end
    if n > #M.QUARANTINE_STEPS then n = #M.QUARANTINE_STEPS end
    return M.QUARANTINE_STEPS[n]
end

function M.record_failure(quarantine, id, now)
    if type(quarantine) ~= "table" or type(id) ~= "string" or id == "" then return nil end
    now = tonumber(now) or 0
    local prev = quarantine[id]
    local strikes = 1
    if prev and type(prev.until_time) == "number" and (now - prev.until_time) <= M.QUARANTINE_STEPS[#M.QUARANTINE_STEPS] then
        strikes = (tonumber(prev.strikes) or 0) + 1
    end
    local duration = M.quarantine_duration(strikes)
    local entry = { strikes = strikes, until_time = now + duration, duration = duration }
    quarantine[id] = entry
    return entry
end

function M.record_success(quarantine, id)
    if type(quarantine) ~= "table" or type(id) ~= "string" then return end
    quarantine[id] = nil
end

function M.is_quarantined(quarantine, id, now)
    if type(quarantine) ~= "table" or type(id) ~= "string" then return false, 0 end
    local entry = quarantine[id]
    if not entry or type(entry.until_time) ~= "number" then return false, 0 end
    now = tonumber(now) or 0
    local rem = entry.until_time - now
    if rem > 0 then return true, rem end
    return false, 0
end

function M.quarantine_snapshot(quarantine, now_uptime, wall_time)
    local items = {}
    if type(quarantine) ~= "table" then return items end
    now_uptime = tonumber(now_uptime) or 0
    wall_time = tonumber(wall_time) or os.time()
    local ids = {}
    for id in pairs(quarantine) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local active, rem = M.is_quarantined(quarantine, id, now_uptime)
        if active then
            local entry = quarantine[id]
            items[#items + 1] = {
                id = id,
                strikes = entry.strikes,
                remaining = math.ceil(rem),
                until_at = math.floor(wall_time + rem),
            }
        end
    end
    return items
end

-- Check Clash API /connections for active Discord flows so primary recovery
-- waits until the channel is idle instead of disrupting live voice/stream calls.
function M.has_active_discord_flows(data, port)
    if type(data) ~= "table" or type(data.connections) ~= "table" then return false end
    port = tonumber(port) or 0
    for _, conn in ipairs(data.connections) do
        local m = type(conn) == "table" and conn.metadata or nil
        if type(m) == "table" then
            local in_discord = false
            for _, tag in ipairs(conn.chains or {}) do
                if tag == "discord-out" or tag == "discord_voice-out" then
                    in_discord = true
                    break
                end
            end
            if in_discord then
                local host = type(m.host) == "string" and m.host:lower() or ""
                local dport = tonumber(m.destinationPort) or 0
                if host:match("%.discord%.media$") and not host:match("^latency") then
                    return true
                end
                if m.network == "udp" and dport >= 50000 and dport <= 65535 then
                    return true
                end
                if port > 0 and dport == port then
                    return true
                end
            end
        end
    end
    return false
end

function M.can_restore_primary(active, now, idle_since, idle_grace, flows_active, hard_cap)
    if not active then return true, false end
    now = tonumber(now) or 0
    idle_grace = tonumber(idle_grace) or idle_grace_default
    hard_cap = tonumber(hard_cap) or restore_hard_cap_default
    local expired_at = tonumber(active.restore_requested_at or active.until_time) or now
    if flows_active then
        if now >= expired_at + hard_cap then
            return true, false
        end
        return false, true
    end
    if not idle_since then
        return false, true
    end
    if (now - idle_since) >= idle_grace then
        return true, false
    end
    return false, true
end

local default_mark = "0x01000002"

function M.resolve_binding(config, chain, section_name)
    if type(config) ~= "table" or type(config.outbounds) ~= "table" or type(chain) ~= "string" then
        return nil
    end
    local want_tag = (type(section_name) == "string" and section_name ~= "" and section_name or "discord") .. "-out"
    local found
    for _, outbound in ipairs(config.outbounds) do
        if type(outbound) == "table" and outbound.tag == want_tag then
            if found then return nil end
            found = outbound
        end
    end
    if not found or found.type ~= "direct" or type(found.routing_mark) ~= "number" then
        return nil
    end
    local mark_num = found.routing_mark
    if mark_num <= 0 or mark_num >= 0x100000000 or mark_num ~= math.floor(mark_num) then
        return nil
    end
    if math.floor(mark_num / 0x20000000) % 2 ~= 0 then
        return nil
    end
    local same_mark = 0
    for _, outbound in ipairs(config.outbounds) do
        if type(outbound) == "table" and outbound.routing_mark == mark_num then
            same_mark = same_mark + 1
        end
    end
    if same_mark ~= 1 then return nil end
    local baseq
    for line in chain:gmatch("[^\n]+") do
        local m_hex, q_part = line:match("meta mark (0x%x+) meta l4proto tcp [^\n]-queue ([^\n]+)")
        if m_hex and tonumber(m_hex) == mark_num then
            if q_part:match("%d+%-%d+") then return nil end
            local q_str = q_part:match("%f[%d](%d+)%f[%D]")
            local q_num = q_str and tonumber(q_str)
            if not q_num or baseq then return nil end
            baseq = q_num
        end
    end
    if not baseq then return nil end
    return {
        mark = string.format("0x%08x", mark_num),
        bypass_mark = string.format("0x%08x", mark_num + 0x20000000),
        baseq = baseq,
    }
end

function M.rules(a, ips)
    local m = a.mark or default_mark
    local bm = a.bypass_mark or string.format("0x%08x", tonumber(m) + 0x20000000)
    local t = "inet "..a.tab
    local flow = "meta mark "..m.." tcp dport "..a.port.." ct direction original "
    local pin = "ct mark "..a.pin
    return table.concat({
        "create table "..t,
        "add set "..t.." tested { type ipv4_addr; flags timeout; timeout "..ttl.."s; }",
        "add element "..t.." tested { "..table.concat(ips,", ").." }",
        "add chain "..t.." select_new { type route hook output priority -155; policy accept; }",
        "add chain "..t.." restore { type route hook output priority -149; policy accept; }",
        "add rule "..t.." select_new "..flow.."ip daddr @tested ct mark 0 ct state new "..
            "ct original packets 1 tcp flags & (fin|syn|rst|ack) == syn counter ct mark set "..a.pin,
        "add rule "..t.." select_new "..flow..pin..
            " counter meta mark set "..bm.." queue num "..a.q.." bypass",
        "add rule "..t.." restore meta mark "..bm.." tcp dport "..a.port.." "..pin..
            " meta mark set "..m, ""
    },"\n")
end

-- Two clean individual wins and a clean combined result. Never carry a win
-- across ports, nodes, baseline edits, quarantined strategies, or a gap longer than the lease.
function M.choose(last, s, job, now, quarantine)
    local row = s.history[#s.history]
    if not s.section_enabled or not row or
       row.decision~="candidate" or not row.winner or s.decision~="candidate" or
       s.winner~=row.winner or row.winner==row.rows[1].id then return nil,{} end
    if quarantine and M.is_quarantined(quarantine, row.winner, now) then
        return nil,{}
    end
    local perfect=false
    for _,r in ipairs(row.rows) do
        if r.id==row.winner and r.n>=3 and r.ok==r.n and not r.slow then perfect=true end
    end
    if not perfect then return nil,{} end
    local nextwin = {host=job.host, port=s.port, winner=row.winner, saved=row.rows[1].id,
                     at=now, ips=job.ips}
    local common={}
    if last and last.host==job.host and last.port==s.port and last.saved==nextwin.saved and
       last.winner==row.winner and now-last.at<=ttl then
        local before={}
        for _,ip in ipairs(last.ips) do before[ip]=true end
        for _,ip in ipairs(job.ips) do if before[ip] then common[#common+1]=ip end end
    end
    return nextwin,common
end

local function has_pin(pin)
    local file=io.open("/proc/net/nf_conntrack","r")
    if not file then return nil end
    local found=false
    for line in file:lines() do
        if tonumber(line:match("%smark=(%d+)"))==pin then found=true; break end
    end
    file:close()
    return found
end

local function queue_owner(q)
    for line in (fs.readfile("/proc/net/netfilter/nfnetlink_queue") or ""):gmatch("[^\n]+") do
        local id,pid=line:match("^%s*(%d+)%s+(%d+)")
        if tonumber(id)==q then return tonumber(pid) end
    end
end

local function fingerprint(e)
    local value=e.run({"/usr/bin/sha256sum",cfg,"/etc/config/loghorizon"},"switch_guard")
    return value
end

function M.preflight(e,port,base,section_name)
    local function safe(x) return e.check(x,"switch_guard") end
    safe(tonumber(fs.readfile("/proc/sys/net/netfilter/nf_conntrack_acct"))==1)
    local config=safe(e.decode(fs.readfile(cfg) or ""))
    local rules=e.run({e.nft,"-t","list","ruleset"},"switch_guard",2097152)
    local chain=e.run({e.nft,"list","chain","inet","LogHorizonTable","mangle_output"},"switch_guard")
    safe(chain:find("type route hook output priority mangle;",1,true))
    safe(chain:find("meta mark & 0x20000000 == 0x20000000 return",1,true))
    local binding=safe(M.resolve_binding(config,chain,section_name))
    local pid=safe(queue_owner(binding.baseq))
    local args=(fs.readfile("/proc/"..pid.."/cmdline") or ""):gsub("%z"," ")
    safe(args:sub(1,#e.nf+1)==e.nf.." " and args:find(" --qnum="..binding.baseq.." ",1,true))
    if type(base)=="string" and base~="" then
        safe(base:find("--filter-tcp=",1,true))
    end
    -- Refuse unknown writers/readers of the connection label.
    local ours=false
    for line in rules:gmatch("[^\n]+") do
        if line:match("^table ") then ours=line:match("^table inet lgh_pick_%x+ ") end
        safe(ours or not line:find("ct mark",1,true))
    end
    local q
    for i=4211,4213 do
        if not queue_owner(i) and not rules:match("queue[^\n]*%f[%d]"..i.."%f[%D]") then q=i;break end
    end
    safe(q)
    local pin=tonumber("1"..e.token():sub(1,7),16)
    safe(has_pin(pin)==false and not rules:find(string.format("0x%08x",pin),1,true))
    return {q=q,tab="lgh_pick_"..e.token(),pin=pin,port=port,mark=binding.mark,
            bypass_mark=binding.bypass_mark,baseq=binding.baseq,base=pid,born=safe(e.birth(pid)),
            hash=fingerprint(e),owner=nixio.getpid()}
end

local function valid(e,a)
    local ok,hash=pcall(fingerprint,e)
    return ok and hash==a.hash and e.birth(a.base)==a.born and queue_owner(a.baseq)==a.base
        and tonumber(fs.readfile("/proc/sys/net/netfilter/nf_conntrack_acct"))==1
end

local function apply(e,a,text,dry)
    local file=e.dir.."/"..a.tab..".nft"
    e.save(file,text)
    local cmd={e.nft,"-f",file}
    if dry then table.insert(cmd,2,"-c") end
    local ok=pcall(e.run,cmd,"switch_guard")
    fs.unlink(file)
    e.check(ok,"switch_guard")
end

local function withdraw(e,a)
    return pcall(e.run,{e.nft,"flush","set","inet",a.tab,"tested"},"switch_guard")
end

local function alive(e,a)
    return a.worker and e.birth(a.worker)==a.worker_start and queue_owner(a.q)==a.worker
end

local function no_drops(a)
    for line in (fs.readfile("/proc/net/netfilter/nfnetlink_queue") or ""):gmatch("[^\n]+") do
        local id,lost,userlost=line:match("^%s*(%d+)%s+%d+%s+%d+%s+%d+%s+%d+%s+(%d+)%s+(%d+)")
        if tonumber(id)==a.q then return tonumber(lost)==0 and tonumber(userlost)==0 end
    end
    return false
end

-- Each supervisor owns just one queue. Loss of the controller, expiry of the
-- kernel set, or changes in logIn end admission, never an established flow.
local function serve(e,a,rules,cmd)
    a.worker=e.launch(cmd)
    a.worker_start=e.check(e.birth(a.worker),"queue")
    for _=1,30 do if alive(e,a) then break end; e.sleep(100) end
    e.check(alive(e,a) and valid(e,a) and nixio.getppid()==a.owner and
        not fs.stat(a.stop),"switch_guard")
    a.owned=true
    apply(e,a,rules,false)
    e.save(a.ready,"ready")
    while nixio.getppid()==a.owner and not fs.stat(a.stop) and alive(e,a) do
        local set=e.run({e.nft,"list","set","inet",a.tab,"tested"},"switch_guard")
        if not set:find("elements =",1,true) or not valid(e,a) or not no_drops(a) then break end
        for _=1,10 do
            if nixio.getppid()~=a.owner or fs.stat(a.stop) or not alive(e,a) then break end
            e.sleep(1000)
        end
    end
end

local function supervise(e,a,rules,cmd)
    pcall(serve,e,a,rules,cmd)
    if a.owned then
        withdraw(e,a)
        fs.unlink(a.ready)
        -- Allow SYNs in flight to be confirmed before checking conntrack.
        e.sleep(1500)
        local deadline=e.uptime()+ttl
        local missing_ct=0
        while alive(e,a) and e.uptime()<deadline do
            local ok,entries=pcall(has_pin,a.pin)
            if ok and entries==false then break end
            if not ok or entries==nil then
                missing_ct=missing_ct+1
                if missing_ct>=6 then break end
            else
                missing_ct=0
            end
            e.sleep(10000)
        end
        for _=1,12 do
            if e.remove_table(a) then break end
            e.sleep(5000)
        end
    end
    if a.worker then e.reap(a.worker) end
    fs.unlink(a.ready)
    fs.unlink(a.stop)
    os.exit(0)
end

function M.controller(e)
    local active,last
    local guards={}
    local quarantine={}
    local idle_since=nil
    local last_flow_check=0
    local cached_flows_active=false

    local function sync_quarantine_state(s)
        local snap = M.quarantine_snapshot(quarantine, e.uptime(), os.time())
        s.quarantine = #snap > 0 and snap or nil
    end

    local function check_flows_active(port, section_name)
        if section_name and section_name ~= "discord" and section_name ~= "discord_voice" then
            return false
        end
        local now = e.uptime()
        if (now - last_flow_check) < 10 then
            return cached_flows_active
        end
        last_flow_check = now
        if type(e.connections) == "function" then
            local ok, data = pcall(e.connections)
            if ok and type(data) == "table" then
                cached_flows_active = M.has_active_discord_flows(data, port)
                return cached_flows_active
            end
            -- Fail closed when Clash API is temporarily unreachable so an active call is never dropped.
            cached_flows_active = true
            return true
        end
        cached_flows_active = false
        return false
    end

    local function collect()
        for pid in pairs(guards) do
            if nixio.waitpid(pid,"nohang")~=false then guards[pid]=nil end
        end
    end
    local function retire(s)
        if active then
            if guards[active.pid] then e.save(active.stop,"stop") end
            withdraw(e,active)
            active=nil
        end
        idle_since=nil
        s.switched=nil
        collect()
        sync_quarantine_state(s)
    end
    local function request_idle_restore(s, now)
        if not active then return false end
        if not active.restore_requested_at then
            active.restore_requested_at = now
        end
        local flows_active = check_flows_active(active.port, active.section)
        if flows_active then
            idle_since = nil
        elseif not idle_since then
            idle_since = now
        end
        local can_restore, pending = M.can_restore_primary(
            active, now, idle_since, idle_grace_default, flows_active, restore_hard_cap_default
        )
        if can_restore then
            retire(s)
            last = nil
            return true
        end
        if s.switched and s.switched.restore_pending ~= pending then
            s.switched.restore_pending = pending
            return true
        end
        return false
    end
    local function tick(s)
        collect()
        local now = e.uptime()
        if active and (not guards[active.pid] or not fs.stat(active.ready)) then
            -- Active worker died unexpectedly: quarantine that strategy and fall back immediately.
            M.record_failure(quarantine, active.id, now)
            retire(s)
            last=nil
            return true
        end
        if active and (active.restore_requested_at or now >= active.until_time) then
            return request_idle_restore(s, now)
        end
        return false
    end
    local function compare(s,job)
        tick(s)
        local now = e.uptime()
        local latest = s.history[#s.history]
        if latest and type(latest.rows) == "table" then
            for _, r in ipairs(latest.rows) do
                if r.n and r.n > 0 then
                    local failed_ratio = (r.n - (r.ok or 0)) / r.n
                    local has_stall = type(r.failures) == "table" and (r.failures.stall_16k or 0) > 0
                    if failed_ratio >= 0.4 or has_stall or r.slow then
                        M.record_failure(quarantine, r.id, now)
                    elseif r.ok == r.n and not r.slow then
                        M.record_success(quarantine, r.id)
                    end
                end
            end
        end
        sync_quarantine_state(s)

        local ips
        last,ips=M.choose(last,s,job,now,quarantine)
        s.confirming=last~=nil and #ips==0
        if #ips==0 then
            if active then
                local primary_healthy = latest and latest.rows and latest.rows[1]
                    and latest.rows[1].n == 5 and latest.rows[1].ok == 5 and not latest.rows[1].slow
                local active_broken = active.id and M.is_quarantined(quarantine, active.id, now)
                if active_broken then
                    retire(s)
                elseif primary_healthy then
                    request_idle_restore(s, now)
                end
            end
            return
        end
        for _,ip in ipairs(ips) do e.check(e.public(ip),"switch_guard") end
        local id=s.winner
        local saved=(e.catalog(s.port)[s.rows[1].id]) or (s.saved_block or "")
        local sec_name=s.section or (s.target=="youtube" and "youtube" or "discord")
        if active and (active.port~=s.port or active.id~=id or active.section~=sec_name or not valid(e,active)) then retire(s) end
        if active then
            local t="inet "..active.tab.." tested"
            apply(e,active,"flush set "..t.."\nadd element "..t.." { "..table.concat(ips,", ").." }\n",false)
            active.restore_requested_at=nil
            idle_since=nil
        else
            local a=M.preflight(e,s.port,saved,sec_name)
            local rules=M.rules(a,ips)
            apply(e,a,rules,true)
            local cmd={e.nf,"--qnum="..a.q,"--dpi-desync-fwmark=0x40000000"}
            for _,arg in ipairs(e.split(e.catalog(s.port)[id])) do cmd[#cmd+1]=arg end
            local dry={unpack(cmd)}
            table.insert(dry,2,"--dry-run")
            e.run(dry,"unsupported")
            a.id=id
            a.section=sec_name
            a.ready=e.dir.."/"..a.tab..".ready"
            a.stop=e.dir.."/"..a.tab..".stop"
            a.pid=e.check(nixio.fork(),"fork")
            if a.pid==0 then supervise(e,a,rules,cmd);os.exit(1) end
            guards[a.pid]=true
            active=a
            for _=1,100 do
                collect()
                if not guards[a.pid] or fs.stat(a.ready) then break end
                e.sleep(100)
            end
            e.check(guards[a.pid] and fs.stat(a.ready),"switch_guard")
        end
        active.until_time=now+ttl
        s.switched={id=id,port=s.port,section=sec_name,expires=os.time()+ttl,addresses=#ips,restore_pending=false}
        sync_quarantine_state(s)
    end
    return {compare=compare,retire=retire,tick=tick}
end
return M
