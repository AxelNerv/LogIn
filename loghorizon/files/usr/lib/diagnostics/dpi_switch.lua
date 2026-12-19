-- Runtime-only Discord switching. No writes to UCI or to logIn's table.
-- The listener keeps servicing its own conntrack marks after admission closes.
local nixio, fs = require("nixio"), require("nixio.fs")
local M = {}
local cfg = "/etc/sing-box/config.json"
local ttl = 2400

local default_mark = "0x01000002"

function M.resolve_binding(config, chain)
    if type(config) ~= "table" or type(config.outbounds) ~= "table" or type(chain) ~= "string" then
        return nil
    end
    local found
    for _, outbound in ipairs(config.outbounds) do
        if type(outbound) == "table" and outbound.tag == "discord-out" then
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
-- across ports, nodes, baseline edits, or a gap longer than the lease.
function M.choose(last, s, job, now)
    local row = s.history[#s.history]
    if not s.section_enabled or s.target=="youtube" or not row or
       row.decision~="candidate" or not row.winner or s.decision~="candidate" or
       s.winner~=row.winner or row.winner==row.rows[1].id then return nil,{} end
    local perfect=false
    for _,r in ipairs(row.rows) do
        if r.id==row.winner and r.n==5 and r.ok==5 then perfect=true end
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

function M.preflight(e,port,base)
    local function safe(x) return e.check(x,"switch_guard") end
    safe(tonumber(fs.readfile("/proc/sys/net/netfilter/nf_conntrack_acct"))==1)
    local config=safe(e.decode(fs.readfile(cfg) or ""))
    local rules=e.run({e.nft,"-t","list","ruleset"},"switch_guard",2097152)
    local chain=e.run({e.nft,"list","chain","inet","LogHorizonTable","mangle_output"},"switch_guard")
    safe(chain:find("type route hook output priority mangle;",1,true))
    safe(chain:find("meta mark & 0x20000000 == 0x20000000 return",1,true))
    local binding=safe(M.resolve_binding(config,chain))
    local pid=safe(queue_owner(binding.baseq))
    local args=(fs.readfile("/proc/"..pid.."/cmdline") or ""):gsub("%z"," ")
    safe(args:sub(1,#e.nf+1)==e.nf.." " and args:find(" --qnum="..binding.baseq.." ",1,true))
    safe(args:find(" "..base.." ",1,true) and base:find("--filter-tcp="..port.." ",1,true))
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
        s.switched=nil
        collect()
    end
    local function tick(s)
        collect()
        if active and (not guards[active.pid] or not fs.stat(active.ready) or
           e.uptime()>=active.until_time) then
            retire(s)
            last=nil
            return true
        end
    end
    local function compare(s,job)
        tick(s)
        local ips
        last,ips=M.choose(last,s,job,e.uptime())
        s.confirming=last~=nil and #ips==0
        if #ips==0 then retire(s);return end
        for _,ip in ipairs(ips) do e.check(e.public(ip),"switch_guard") end
        local id=s.winner
        local saved=e.catalog(s.port)[s.rows[1].id]
        if active and (active.port~=s.port or active.id~=id or not valid(e,active)) then retire(s) end
        if active then
            local t="inet "..active.tab.." tested"
            apply(e,active,"flush set "..t.."\nadd element "..t.." { "..table.concat(ips,", ").." }\n",false)
        else
            local a=M.preflight(e,s.port,saved)
            local rules=M.rules(a,ips)
            apply(e,a,rules,true)
            local cmd={e.nf,"--qnum="..a.q,"--dpi-desync-fwmark=0x40000000"}
            for _,arg in ipairs(e.split(e.catalog(s.port)[id])) do cmd[#cmd+1]=arg end
            local dry={unpack(cmd)}
            table.insert(dry,2,"--dry-run")
            e.run(dry,"unsupported")
            a.id=id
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
        active.until_time=e.uptime()+ttl
        s.switched={id=id,port=s.port,expires=os.time()+ttl,addresses=#ips}
    end
    return {compare=compare,retire=retire,tick=tick}
end
return M
