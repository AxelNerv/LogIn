-- One standalone, recommendation-only comparison. Never borrow a Discord session.
-- An unauthenticated RTC WebSocket can expire about a minute after HELLO.
-- Test that handshake separately. Exercise long TCP/TLS reuse with low-rate
-- HEAD requests, without credentials, redirects, response bodies or headers.
local M={}
local period=15

function M.command(host,ip,sport,duration)
    local cmd={"/usr/bin/curl","-q","-4","--noproxy","*","--http1.1","-s","-N","-I",
        "--fail-early","--rate","4/m","--connect-timeout","3","--max-time","8",
        "--local-port",tostring(sport),"--resolve",host..":2053:"..ip,
        -- curl buffers subsequent --write-out records on stdout even with -N.
        "--write-out","%{stderr}%{exitcode},%{response_code},%{num_connects},%{conn_id},%{local_port},%{time_total}\\n"}
    for i=0,duration/period do
        cmd[#cmd+1]="-o"
        cmd[#cmd+1]="/dev/null"
        cmd[#cmd+1]="https://"..host..":2053/"
    end
    return cmd
end

-- Returns a reason to stop the socket. HTTP status is not a Discord verdict.
function M.receive(t,line)
    local code,status,new,id,port,seconds=line:match("^(%d+),(%d+),(%d+),([%-0-9]+),(%d+),([%d%.]+)$")
    if not code or not tonumber(seconds) then return "curl_format" end
    code,status,new,port=tonumber(code),tonumber(status),tonumber(new),tonumber(port)
    if code~=0 then
        return ({[28]="timeout",[35]="tls",[60]="tls",[45]="bind",[7]="connect",
                 [52]="closed",[56]="closed"})[code] or "transfer"
    end
    if port~=t.sport or not tonumber(id) or tonumber(id)<0 then return "identity" end
    if status==429 then return "rate_limited" end
    if status<200 or status>=500 then return "endpoint" end
    if new~=(t.replies==0 and 1 or 0) or (t.conn and t.conn~=id) then return "reconnect" end
    if t.status and status~=t.status then return "status_changed" end
    t.conn=id
    t.status=status
    t.replies=t.replies+1
    t.max_ms=math.max(t.max_ms or 0,math.ceil(tonumber(seconds)*1000))
end

function M.verdict(t,seconds,elapsed)
    if t.replies~=seconds/period+1 or elapsed<seconds-2 then return "incomplete" end
    if not t.seen then return "unobserved" end
    if t.rto>0 then return "retransmit" end
    return "held"
end

function M.rank(rows,n)
    -- Same endpoints, same duration. A tie always favours the saved profile.
    -- Never rank failed/untestable controls as evidence against the baseline.
    if n<2 or #rows<2 then return nil,"inconclusive" end
    local winner
    for _,row in ipairs(rows) do
        if row.n~=n then return nil,"inconclusive" end
        for reason in pairs(row.failures) do
            if reason=="curl_format" or reason=="identity" or reason=="bind" or
               reason=="unobserved" or reason=="rate_limited" or reason=="endpoint" or
               reason=="status_changed" or reason=="incomplete" then
                return nil,"inconclusive"
            end
        end
        if not winner and row.ok==n then winner=row.id end
    end
    if not winner then return nil,"inconclusive" end
    return winner,winner==rows[1].id and "keep" or "candidate"
end

local function observe(tests,check)
    local tcp=check(io.open("/proc/net/tcp","r"),"isolation")
    for line in tcp:lines() do
        local port,peer,state,retry,uid=line:match(
            "^%s*%d+:%s+%x+:(%x+) %x+:(%x+) (%x+) %S+ %S+ (%x+) +(%d+)")
        local t=port and tests[tonumber(port,16)]
        if t and t.pid and state=="01" and peer=="0805" and tonumber(uid)==t.uid then
            t.seen=true
            t.rto=math.max(t.rto,tonumber(retry,16))
        end
    end
    tcp:close()
end

local function finish(t,e)
    if t.pid then e.reap(t.pid);t.pid=nil end
    if t.rd then t.rd:close();t.rd=nil end
end
local function collect(t,s,e)
    while true do
        local part,err=t.rd:read(4096)
        if part==false and err==11 then return end
        if not part then return "transfer" end
        if #part==0 then
            local pid,reason,code=e.n.waitpid(t.pid,"nohang")
            if pid==false then return end
            e.check(pid==t.pid,"isolation")
            t.pid=nil
            if code~=0 or t.buf~="" then return "incomplete" end
            return M.verdict(t,s.duration,e.uptime()-t.began)
        end
        t.buf=t.buf..part
        e.check(#t.buf<=8192,"curl_format")
        while true do
            local n=t.buf:find("\n",1,true)
            if not n then break end
            local why=M.receive(t,t.buf:sub(1,n-1))
            t.buf=t.buf:sub(n+1)
            if why then return why end
        end
    end
end

local function record(t,why,s,e)
    finish(t,e)
    local row=t.row
    row.n=row.n+1
    if why=="held" then row.ok=row.ok+1
    else row.failures[why]=(row.failures[why] or 0)+1 end
    t.result.reason=why
    t.result.seconds=math.max(0,e.uptime()-t.began)
    s.done=s.done+1
end

local function compare(s,job,e,tests)
    local check=e.check
    s.phase="preparing"
    e.publish(s)
    local host,port=e.host(s.target,2053)
    check(port==2053,"invalid")
    local ids,all,enabled=e.profiles(s.target,port)
    check(enabled,"unsupported")
    local ips=e.addresses(host)
    while #ips>2 do table.remove(ips) end
    check(#ips>=2,"dns")
    s.rows={}
    s.total=#ips*#ids
    s.done=0
    s.addresses=#ips
    for i,id in ipairs(ids) do
        s.rows[i]={id=id,n=0,ok=0,hello=0,failures={},samples={}}
    end
    check(not e.cancelled(s),"cancelled")
    e.setup(job,ids,all,ips,port)
    local limit=e.uptime()+job.runtime-10
    local function guard()
        check(not e.cancelled(s),"cancelled")
        check(e.uptime()<limit,"deadline")
    end
    -- First prove HELLO and queue ownership in isolation, before parallel traffic.
    local totals=e.counts(job)
    for k,ip in ipairs(ips) do
        for i,c in ipairs(job.children) do
            guard()
            local row=s.rows[i]
            local result={replies=0,rto=0}
            row.samples[k]=result
            local t={row=row,result=result,began=e.uptime(),uid=c.uid,sport=c.first+1+k,
                     replies=0,rto=0,buf="",ip=ip}
            local why=e.probe(s.target,host,port,ip,c.first+k-1,c.uid)
            e.sleep(80)
            local after=e.counts(job)
            for _,other in ipairs(job.children) do
                local delta=after[other.q]-totals[other.q]
                check((other==c and delta>0) or (other~=c and delta==0),"isolation")
            end
            totals=after
            if why=="ok" then
                row.hello=row.hello+1
                tests[t.sport]=t
            else record(t,"hello_"..why,s,e) end
            e.publish(s)
        end
    end
    guard()
    s.phase="testing"
    local start=e.uptime()
    s.elapsed=0
    for _,t in pairs(tests) do
        local rd,wr=e.n.pipe()
        check(rd and wr,"pipe")
        t.rd=rd
        check(rd:setblocking(false),"pipe")
        t.began=e.uptime()
        t.pid=e.launch(M.command(host,t.ip,t.sport,s.duration),nil,t.uid,wr)
        wr:close()
    end
    e.publish(s)
    local update=start+2
    while s.done<s.total do
        guard()
        observe(tests,check)
        for _,t in pairs(tests) do
            if t.pid then
                local why=collect(t,s,e)
                t.result.replies,t.result.rto,t.result.http,t.result.max_ms=t.replies,t.rto,t.status,t.max_ms
                if why then
                    check(why~="rate_limited","rate_limited")
                    record(t,why,s,e)
                end
            end
        end
        s.elapsed=e.uptime()-start
        if e.uptime()>=update then
            e.counts(job)
            e.publish(s)
            update=e.uptime()+5
        end
        if s.done<s.total then e.sleep(300) end
    end
    guard()
    local final=e.counts(job)
    for i,c in ipairs(job.children) do
        if s.rows[i].hello>0 then check(final[c.q]>totals[c.q],"isolation") end
    end
    local current,_,still=e.profiles(s.target,port)
    check(current[1]==ids[1] and still and e.host(s.target,port)==host,"changed")
    s.winner,s.decision=M.rank(s.rows,#ips)
end

function M.run(s,job,e)
    local tests={}
    local ok,err=pcall(compare,s,job,e,tests)
    for _,t in pairs(tests) do finish(t,e) end
    if not ok then error(err,0) end
end
return M
