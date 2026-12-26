-- Probes use self-generated connections. Only "auto" may steer new Discord TCP flows.
local ok, n = pcall(require, "nixio")
local have_json, json = pcall(require, "luci.jsonc")
if not ok or not have_json then
    print('{"error":"missing_runtime","running":false}')
    return
end
local fs = require("nixio.fs")
-- Stability checks have separate state, locks, UIDs, ports and queues. They
-- can coexist with a running watch/auto job and never call its controller.
local endurance = ({long_start=true,long_status=true,long_stop=true})[arg[1]]
local dir = endurance and "/tmp/loghorizon-dpi-long" or "/tmp/loghorizon-dpi-auto"
local nf = os.getenv("LOGHORIZON_NFQWS_BIN") or "/opt/zapret/nfq/nfqws"
local nft = "/usr/sbin/nft"
local cli = "/usr/bin/loghorizon"
local targets = { rtc=0, gateway=443, rtc2053=2053, rtc2083=2083, rtc2087=2087,
                  rtc2096=2096, rtc8443=8443, youtube=443 }
local rounds, max_runtime = 5, 120
local function check(test, why)
    if not test then error(why, 0) end
    return test
end
local function emit(data) print(json.stringify(data)) end
local function sleep(ms) n.nanosleep(math.floor(ms/1000), (ms%1000)*1000000) end
local function uptime() return n.sysinfo().uptime end
local function now()
    local s, us = n.gettimeofday()
    return s * 1000 + math.floor(us / 1000)
end
local function read(path) return fs.readfile(path) or "" end
local function decode(blob)
    local good, obj = pcall(json.parse, blob)
    if good and type(obj) == "table" then return obj end
end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function save(path, data)
    check(fs.writefile(path..".tmp", data), "storage")
    check(fs.rename(path..".tmp", path), "storage")
end
local function token() return n.bin.hexlify(fs.readfile("/dev/urandom",6)) end
local function sink(out, err)
    local null = n.open("/dev/null", "r+")
    n.dup(null, n.stdin)
    n.dup(out or null, n.stdout)
    n.dup(err or null, n.stderr)
    null:close()
    if out then out:close() end
    if err and err ~= out then err:close() end
end
local function launch(cmd, out, uid, err)
    local pid = check(n.fork(), "fork")
    if pid == 0 then
        sink(out,err)
        if uid then
            if not n.setgid(uid) or not n.setuid(uid) or n.getuid() ~= uid then os.exit(126) end
        end
        n.exec(unpack(cmd))
        os.exit(127)
    end
    return pid
end
local function reap(pid)
    if n.waitpid(pid, "nohang") == false then
        n.kill(pid, 15)
        for _=1,10 do
            if n.waitpid(pid, "nohang") ~= false then return end
            sleep(20)
        end
        n.kill(pid, 9)
        n.waitpid(pid)
    end
end
-- No shell, no interpolation of settings. Read at most 'cap' bytes from our own child.
local function capture(cmd, seconds, cap, uid, accept)
    local rd, wr = n.pipe()
    check(rd and wr, "pipe")
    local pid = launch(cmd, wr, uid)
    wr:close()
    local chunks, total, start = {}, 0, now()
    local deadline = uptime() + seconds + 1
    local fds = {{fd=rd,events=n.poll_flags("in")}}
    local result, code, ms
    while uptime() < deadline do
        local polled = n.poll(fds, 100)
        if polled and polled > 0 then
            local part = rd:read(4096)
            if not part or #part == 0 then
                local _, _, status = n.waitpid(pid)
                code = status
                pid = nil
                break
            end
            total = total + #part
            if total > cap then break end
            chunks[#chunks+1] = part
            if accept then
                local parsed, value = pcall(accept, table.concat(chunks))
                if parsed and value then result=value; ms=now()-start; break end
            end
        end
    end
    rd:close()
    if pid then reap(pid) end
    return table.concat(chunks), code, result, ms
end
local function run(cmd, failure, limit)
    local output, status = capture(cmd, 5, limit or 65536)
    check(status == 0, failure)
    return trim(output)
end
local function split(text)
    local words = {}
    for word in text:gmatch("%S+") do words[#words+1] = word end
    return words
end
local function public(ip)
    local a,b,c,d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return false end
    a,b,c,d = tonumber(a),tonumber(b),tonumber(c),tonumber(d)
    if a==0 or a==10 or a==127 or a>=224 or b>255 or c>255 or d>255 then return false end
    if a==100 and b>=64 and b<=127 or a==169 and b==254 or a==172 and b>=16 and b<=31 then return false end
    if a==192 and (b==0 or b==168 or b==88 and c==99) then return false end
    if a==198 and (b==18 or b==19 or b==51 and c==100) or a==203 and b==0 and c==113 then return false end
    return true
end
local function select_rtc(data, port)
    local available={}
    for _,conn in ipairs(data and data.connections or {}) do
        local m=conn.metadata or {}
        local p=tonumber(m.destinationPort)
        if m.network=="tcp" and p and (p==port or port==0) and type(m.host)=="string"
            -- latency.discord.media also uses TCP 443 while the client is idle.
            -- Only target numbered RTC nodes observed in the Discord section.
            and #m.host<=80 and m.host:match("^[a-z0-9][a-z0-9%-]*%.discord%.media$")
            and m.host:find("%d") and not m.host:match("^latency") then
            for _,tag in ipairs(conn.chains or {}) do
                if tag=="discord-out" then available[p]=m.host end
            end
        end
    end
    for _,p in ipairs({2096,2053,2083,2087,8443,443}) do
        if available[p] then return available[p],p end
    end
    error("no_rtc",0)
end
local function target_host(target, port)
    if target=="gateway" then return "gateway.discord.gg",port end
    if target=="youtube" then return "www.youtube.com",port end
    local data = decode(run({cli,"clash_api","get_connections"}, "no_rtc", 2097152))
    return select_rtc(data,port)
end
local function addresses(host)
    local data=run({"/usr/bin/dig","-p","12053","@127.0.0.42",host,"A","+short","+timeout=2","+tries=1"},"dns")
    local ips, seen = {}, {}
    for ip in data:gmatch("%S+") do
        if public(ip) and not seen[ip] then
            seen[ip]=true
            ips[#ips+1]=ip
            if #ips==3 then break end
        end
    end
    check(#ips>0,"dns")
    return ips
end

-- Fixed catalog. A saved option only selects an exact known profile, never executable text.
local function catalog(port)
    local prefix="--filter-tcp="..port.." "
    local function overlap(length, pos)
        return prefix.."--dpi-desync=multisplit --dpi-desync-split-pos="..pos..
            " --dpi-desync-split-seqovl="..length..
            " --dpi-desync-split-seqovl-pattern=/opt/zapret/files/fake/tls_clienthello_www_google_com.bin"
    end
    return {
        overlap681=overlap(681,"1"), overlap768=overlap(768,"1"),
        two_splits=overlap(681,"1,midsld"),
        short=prefix.."--dpi-desync=multisplit --dpi-desync-split-pos=midsld --dpi-desync-split-seqovl=3 --dpi-desync-cutoff=n4",
        video=prefix.."--dpi-desync=fake,multisplit --dpi-desync-split-pos=1,midsld --dpi-desync-split-seqovl=681 --dpi-desync-fooling=badseq --dpi-desync-repeats=6"
    }
end
local function profiles(target, port)
    local section = target=="youtube" and "youtube" or "discord"
    local function option(key)
        return run({"/sbin/uci","-q","get","loghorizon."..section.."."..key},"unsupported")
    end
    check(option("action")=="zapret","unsupported")
    local enabled = option("enabled")=="1"
    local all = catalog(port)
    local saved
    for part in (option("nfqws_opt").." --new "):gmatch("(.-) %-%-new ") do
        local normalized = trim(part:gsub("%s+", " "))
        if normalized:find("--filter-tcp="..port.." ",1,true) then
            check(not saved,"unsupported")
            for id, text in pairs(all) do
                if trim(text:gsub("%s+", " "))==normalized then saved=id end
            end
            check(saved,"unsupported")
        end
    end
    check(saved,"unsupported")
    local choice = {saved}
    for _,id in ipairs({"overlap681","overlap768","two_splits","short"}) do
        if id~=saved and #choice<3 then choice[#choice+1]=id end
    end
    return choice, all, enabled
end
local function parse_response(target, data)
    local boundary=data:find("\r\n\r\n",1,true)
    if not boundary then return end
    local status=data:match("^HTTP/1%.[01] (%d%d%d)")
    local body=data:sub(boundary+4)
    if target=="youtube" then
        if status~="200" then return "http" end
        if #body>=8192 and body:lower():find("<html",1,true)
            and body:lower():find("youtube",1,true) then return "ok" end
        return
    end
    if status~="101" then return "upgrade" end
    if #body<2 then return end
    local first,len=body:byte(1,2)
    if first~=129 or len>=127 then return "frame" end
    local offset=2
    if len==126 then
        if #body<4 then return end
        len=body:byte(3)*256+body:byte(4)
        offset=4
    end
    if len>8192 then return "frame" end
    if #body<offset+len then return end
    local hello=decode(body:sub(offset+1,offset+len))
    local op=target=="gateway" and 10 or 8
    if hello and hello.op==op and type(hello.d)=="table" and tonumber(hello.d.heartbeat_interval) then return "ok" end
    return "frame"
end
local STALL_16K_MIN_BYTES = 10240
local STALL_16K_MAX_BYTES = 36864
local SPEED_DROP_MEDIAN_MS = 2500

local function classify_probe_failure(code, received_bytes)
    received_bytes = tonumber(received_bytes) or 0
    if (code == 28 or code == 18 or code == 56) and
       received_bytes >= STALL_16K_MIN_BYTES and received_bytes <= STALL_16K_MAX_BYTES then
        return "stall_16k"
    end
    return ({[28]="timeout",[35]="tls",[60]="tls",[7]="connect"})[code] or "no_reply"
end

local function probe(target, host, port, ip, sport, uid)
    local cmd={"/usr/bin/curl","-q","-4","--noproxy","*","--http1.1","-s","-i","-N",
        "--connect-timeout","3","--max-time","5","--local-port",tostring(sport),
        "--resolve",host..":"..port..":"..ip}
    if target~="youtube" then
        for _,header in ipairs({"Upgrade: websocket","Connection: Upgrade","Sec-WebSocket-Version: 13",
                "Sec-WebSocket-Key: "..n.bin.b64encode(fs.readfile("/dev/urandom",16))}) do
            cmd[#cmd+1]="-H";cmd[#cmd+1]=header
        end
    end
    local path=target=="youtube" and "/" or target=="gateway" and "/?v=10&encoding=json" or "/?v=8"
    cmd[#cmd+1]="https://"..host..":"..port..path
    local raw,code,result,ms=capture(cmd,6,131072,uid,function(buf) return parse_response(target,buf) end)
    if result then return result,ms end
    if code==45 or code==126 or code==127 then error("isolation",0) end
    return classify_probe_failure(code, raw and #raw or 0)
end

local function rank(rows, attempts)
    attempts=attempts or rounds
    for _,row in ipairs(rows) do
        table.sort(row.times)
        if #row.times>0 then row.median=row.times[math.ceil(#row.times/2)] end
        row.slow=false
    end
    local best=rows[1]
    for _,r in ipairs(rows) do
        if r.ok>best.ok or (r.ok==best.ok and r.ok>0 and r.median<best.median) then best=r end
    end
    if best.ok<attempts then return nil,"inconclusive" end
    -- Flag severe speed degradation when a profile is dramatically slower than a healthy alternative.
    for _,r in ipairs(rows) do
        if r.ok==attempts and r.median and best.median and r.median>=SPEED_DROP_MEDIAN_MS and
           best.median<=800 and r.median>=best.median*2.5 then
            r.slow=true
        end
    end
    local base=rows[1]
    if base.ok==attempts and not base.slow and (base.median-best.median<80 or best.median>base.median*0.8) then
        return base.id,"keep"
    end
    return best.id,best==base and "keep" or "candidate"
end
-- Do not let a single good last round hide earlier failures in a background run.
local function summarize(s)
    local totals={}
    for i,row in ipairs(s.rows) do
        totals[i]={id=row.id,ok=0,n=0,times={},failures={}}
    end
    for _,cycle in ipairs(s.history) do
        for i,row in ipairs(cycle.rows) do
            local sum=totals[i]
            check(sum.id==row.id,"changed")
            sum.ok=sum.ok+row.ok
            sum.n=sum.n+row.n
            for _,ms in ipairs(row.times) do sum.times[#sum.times+1]=ms end
            for key,count in pairs(row.failures) do sum.failures[key]=(sum.failures[key] or 0)+count end
        end
    end
    s.rows=totals
    s.winner,s.decision=rank(totals,rounds*#s.history)
    s.profile=s.winner and catalog(s.port)[s.winner] or nil
end
local function queue_ok(q,pid)
    for id,owner in read("/proc/net/netfilter/nfnetlink_queue"):gmatch("(%d+)%s+(%d+)[^\n]*") do
        if tonumber(id)==q then return tonumber(owner)==pid end
    end
    return pid==nil
end
local function birth(pid)
    return split(read("/proc/"..pid.."/stat"))[22]
end
local function count_packets(job)
    local result={}
    local listing=run({nft,"list","chain","inet",job.tab,"probes"},"isolation")
    for line in listing:gmatch("[^\n]+") do
        local pk,q=line:match("counter packets (%d+).-queue.-(%d+)")
        if q then result[tonumber(q)]=tonumber(pk) end
    end
    for _,child in ipairs(job.children) do
        check(result[child.q] and queue_ok(child.q,child.pid) and birth(child.pid)==child.start,"isolation")
    end
    return result
end
local function remove_table(job)
    if not job.owned then return true end
    local _,status=capture({nft,"delete","table","inet",job.tab},3,4096)
    if status~=0 then
        local tables,code=capture({nft,"list","tables"},3,65536)
        if code~=0 or tables:find(job.tab,1,true) then return false end
    end
    job.owned=false
    return true
end
local function watchdog(job)
    local owner=n.getpid()
    local id=check(n.fork(),"fork")
    if id~=0 then return id end
    local endtime=uptime()+(job.runtime or max_runtime)+8
    while n.getppid()==owner and uptime()<endtime do sleep(500) end
    remove_table(job)
    for _,c in ipairs(job.children) do
        if c.start and birth(c.pid)==c.start and queue_ok(c.q,c.pid) then n.kill(c.pid,15) end
    end
    os.exit(0)
end
local function cleanup(job)
    local removed=remove_table(job)
    for _,c in ipairs(job.children) do if c.pid then reap(c.pid) end end
    if job.guard then reap(job.guard) end
    fs.unlink(job.rules)
    check(removed,"cleanup")
end
local function setup(job, ids, catalogued, ips, port)
    local high=tonumber(read("/proc/sys/net/ipv4/ip_local_port_range"):match("%d+%s+(%d+)"))
    check(high and high<62000,"isolation")
    for _,path in ipairs({"/proc/net/tcp","/proc/net/tcp6"}) do
        local sockets=read(path)
        if path=="/proc/net/tcp" then check(sockets:find("local_address",1,true),"isolation") end
        for line in sockets:gmatch("[^\n]+") do
            local hex=line:match("^%s*%d+:%s+%x+:(%x+)")
            local value=hex and tonumber(hex,16)
            if value and value>=job.first and value<job.first+#ids*rounds then error("ports_busy",0) end
        end
    end
    check(read("/proc/net/netfilter/nfnetlink_queue"):match("%d"),"isolation")
    local chains=run({nft,"-t","list","ruleset"},"isolation",2097152)
    check(chains:find("meta mark & 0x20000000 == 0x20000000 return",1,true),"isolation")
    check(not chains:find(job.tab,1,true),"isolation")
    local lines={
        "create table inet "..job.tab,
        "add chain inet "..job.tab.." probes { type route hook output priority -155; policy accept; }"
    }
    -- Each probe process loses root before opening any sockets. Its unassigned UID,
    -- source port outside the ephemeral range and public destination must ALL match.
    for i,id in ipairs(ids) do
        local uid,q=job.uid+i,(job.qbase or 4200)+i
        check(not n.getpw(uid) and queue_ok(q) and not chains:match("queue[^\n]*%f[%d]"..q.."%f[%D]"),"isolation")
        local cmd={nf,"--qnum="..q,"--dpi-desync-fwmark=0x40000000"}
        for _,arg in ipairs(split(catalogued[id])) do cmd[#cmd+1]=arg end
        local dry={unpack(cmd)}
        table.insert(dry,2,"--dry-run")
        run(dry,"unsupported")
        job.children[i]={q=q,uid=uid,cmd=cmd,first=job.first+(i-1)*rounds}
        local first=job.children[i].first
        lines[#lines+1]=string.format("add rule inet %s probes meta mark 0 meta skuid %d ip daddr { %s } tcp sport %d-%d tcp dport %d meta mark set 0x20000000 counter queue num %d bypass",
            job.tab,uid,table.concat(ips,", "),first,first+rounds-1,port,q)
    end
    save(job.rules,table.concat(lines,"\n").."\n")
    run({nft,"-c","-f",job.rules},"isolation")
    for _,c in ipairs(job.children) do
        c.pid=launch(c.cmd)
        c.start=check(birth(c.pid),"queue")
    end
    for _=1,20 do
        local ready=true
        for _,c in ipairs(job.children) do if not queue_ok(c.q,c.pid) then ready=false end end
        if ready then break end
        sleep(100)
    end
    for _,c in ipairs(job.children) do check(queue_ok(c.q,c.pid),"queue") end
    job.owned=true
    job.guard=watchdog(job)
    run({nft,"-f",job.rules},"isolation")
    count_packets(job)
end

local statefile=dir.."/status.json"
local function publish(s)
    s.updated=os.time()
    save(statefile,json.stringify(s))
end
local function cancelled(s)
    return read(dir.."/stop")==s.job
end
local function benchmark(s,job)
    local target=s.target
    local host,port=target_host(target,targets[target])
    if s.port~=port then s.history={};s.port=port end
    local ids,available,enabled=profiles(target,port)
    local ips=addresses(host)
    job.host,job.ips=host,ips
    s.section_enabled=enabled
    s.addresses=#ips
    s.rows={}
    s.total=rounds*#ids
    s.done=0
    s.decision=nil
    s.winner=nil
    s.profile=nil
    for i,id in ipairs(ids) do s.rows[i]={id=id,ok=0,n=0,times={},failures={}} end
    check(not cancelled(s),"cancelled")
    setup(job,ids,available,ips,port)
    s.phase="testing"
    publish(s)
    local deadline=uptime()+max_runtime
    for round=1,rounds do
        local ip=ips[1+(round-1)%#ips]
        for offset=1,#ids do
            check(not cancelled(s),"cancelled")
            check(uptime()<deadline,"deadline")
            local i=1+(offset+round-2)%#ids
            local c,row=job.children[i],s.rows[i]
            local before=count_packets(job)
            local reason,ms=probe(target,host,port,ip,c.first+round-1,c.uid)
            sleep(80)
            local after=count_packets(job)
            for _,other in ipairs(job.children) do
                local delta=after[other.q]-before[other.q]
                check((other==c and delta>0) or (other~=c and delta==0),"isolation")
            end
            row.n=row.n+1
            if reason=="ok" then
                row.ok=row.ok+1
                row.times[#row.times+1]=math.max(ms,1)
            else
                row.failures[reason]=(row.failures[reason] or 0)+1
            end
            s.done=s.done+1
            publish(s)
            sleep(300)
        end
    end
    check(not cancelled(s),"cancelled")
    local current,_,still_enabled=profiles(target,port)
    check(ids[1]==current[1] and enabled==still_enabled,"changed")
    s.winner,s.decision=rank(s.rows)
    if s.winner then s.profile=available[s.winner] end
end
local function new_controller()
    local path=check(arg[0]:match("^(.*[/])"),"switch_guard").."dpi_switch.lua"
    local module=check(loadfile(path),"switch_guard")()
    return module.controller({
        run=run,check=check,decode=decode,nft=nft,nf=nf,token=token,birth=birth,dir=dir,
        save=save,launch=launch,sleep=sleep,reap=reap,remove_table=remove_table,
        public=public,uptime=uptime,catalog=catalog,split=split,
        connections=function()
            return decode(run({cli,"clash_api","get_connections"}, "no_rtc", 2097152))
        end
    })
end
local function session(s,controller)
    if s.duration then
        local path=check(arg[0]:match("^(.*[/])"),"missing_runtime").."dpi_endurance.lua"
        local module=check(loadfile(path),"missing_runtime")()
        local rnd=tonumber(token():sub(1,6),16)
        local job={children={},tab="lgh_long_"..token(),rules=dir.."/"..s.job..".nft",
                   uid=60000+rnd%900,first=65100+rnd%350,qbase=4230,runtime=s.duration+75}
        local good,why=pcall(module.run,s,job,{
            check=check,n=n,uptime=uptime,now=now,sleep=sleep,launch=launch,reap=reap,
            host=target_host,addresses=addresses,profiles=profiles,setup=setup,
            counts=count_packets,probe=probe,
            publish=publish,cancelled=cancelled
        })
        cleanup(job)
        if not good then error(why,0) end
        return
    end
    local cycle=0
    while s.cycles==0 or cycle<s.cycles do
        cycle=cycle+1
        local started=uptime()
        s.cycle=cycle
        s.phase="preparing"
        s.next_run=nil
        s.winner=nil
        s.profile=nil
        s.decision=nil
        s.rows={}
        s.done=0
        publish(s)
        local rnd=tonumber(token():sub(1,6),16)
        local job={children={},tab="lgh_auto_"..token(),rules=dir.."/"..s.job..".nft",
                   uid=50000+rnd%9000,first=62000+rnd%3000}
        local success,why=pcall(benchmark,s,job)
        cleanup(job)
        if not success and why=="ports_busy" then
            job.first=62000+((job.first-62000+1517)%3000)
            success,why=pcall(benchmark,s,job)
            cleanup(job)
        end
        if success then
            s.history[#s.history+1]={at=os.time(),decision=s.decision,winner=s.winner,rows=s.rows}
            if #s.history>4 then table.remove(s.history,1) end
            summarize(s)
            if controller then
                check(not cancelled(s),"cancelled")
                controller.compare(s,job)
            end
        elseif why~="no_rtc" or s.cycles~=0 then
            error(why,0)
        else
            -- A passive poll without a voice server is not a test round.
            cycle=cycle-1
            s.cycle=cycle
            s.confirming=nil
        end
        if s.cycles==0 or cycle<s.cycles then
            local interval=(not success or s.confirming) and 60 or s.cycles==0 and 1800 or 900
            local remaining=math.max(1,started+interval-uptime())
            s.phase=success and "waiting" or "waiting_rtc"
            s.next_run=os.time()+remaining
            publish(s)
            for _=1,remaining do
                check(not cancelled(s),"cancelled")
                if controller and controller.tick(s) then publish(s) end
                sleep(1000)
            end
        end
    end
end
local function running()
    local s=decode(read(statefile)) or {running=false,phase="idle"}
    if s.running and (type(s.pid)~="number" or not s.born or birth(s.pid)~=s.born) then
        s.running=false
        s.phase="error"
        s.error="interrupted"
    end
    return s
end
local function start(target, mode)
    local automatic=mode=="auto" and target~="youtube"
    if endurance then
        check(target=="rtc2053" and (mode=="300" or mode=="600"),"invalid")
    else
        check(targets[target] and (mode=="once" or mode=="hour" or mode=="watch" or automatic),"invalid")
    end
    local lock=check(n.open(dir.."/lock","w","600"),"storage")
    check(lock:lock("tlock"),"busy")
    check(not running().running,"busy")
    local controller=automatic and new_controller() or nil
    local s={target=target,port=targets[target],phase="starting",running=true,started=os.time(),
        automatic=automatic,job=token(),history={},cycles=(mode=="watch" or automatic) and 0 or mode=="hour" and 4 or 1,cycle=1}
    if endurance then s.duration=tonumber(mode) end
    local pid=check(n.fork(),"fork")
    if pid==0 then
        lock:close()
        n.setsid()
        sink()
        local self=n.getpid()
        for _=1,60 do
            local initial=decode(read(statefile))
            if initial and initial.job==s.job then
                s.pid=self
                s.born=initial.born
                local success,why=pcall(session,s,controller)
                if controller then
                    if not pcall(controller.retire,s) then success,why=false,"cleanup" end
                    s.confirming=nil
                end
                s.running=false
                s.next_run=nil
                if success then s.phase="complete"
                elseif why=="cancelled" then s.phase="cancelled"
                else
                    s.phase="error"
                    s.error=type(why)=="string" and why:match("^[a-z_]+$") or "internal"
                end
                if not success then s.winner=nil;s.decision=nil;s.profile=nil end
                publish(s)
                os.exit(0)
            end
            sleep(50)
        end
        os.exit(1)
    end
    s.pid=pid
    s.born=check(birth(pid),"fork")
    publish(s)
    lock:close()
    return s
end
local function main()
    n.umask("077")
    if endurance then arg[1]=arg[1]:sub(6) end
    local st=fs.lstat(dir)
    if not st then
        if arg[1]=="status" or arg[1]=="stop" then return {running=false,phase="idle"} end
        fs.mkdir(dir,"700")
        st=fs.lstat(dir)
    end
    check(st and st.type=="dir" and st.uid==0 and st.modestr=="rwx------","storage")
    if arg[1]=="status" then return running() end
    if arg[1]=="stop" then
        local s=running()
        if s.running then save(dir.."/stop",s.job) end
        return s
    end
    check(arg[1]=="start","invalid")
    return start(arg[2],arg[3])
end
local success,result=pcall(main)
if success then emit(result)
else emit({error=type(result)=="string" and result:match("^[a-z_]+$") or "internal"}) end
