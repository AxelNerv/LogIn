-- Pure checks on OpenWrt and CI. Never call main(), create sockets, or start a job.
for _, mod in ipairs({"nixio", "nixio.fs"}) do
    if not pcall(require, mod) then
        package.preload[mod] = function() return {} end
    end
end
if not pcall(require, "luci.jsonc") then
    local ok_cjson, cjson = pcall(require, "cjson")
    package.preload["luci.jsonc"] = function()
        return {
            parse = function(s)
                if ok_cjson then return cjson.decode(s) end
                local op, hb = s:match('"op"%s*:%s*(%d+).-"heartbeat_interval"%s*:%s*(%d+)')
                if op and hb then return {op = tonumber(op), d = {heartbeat_interval = tonumber(hb)}} end
            end,
        }
    end
end
local file=assert(io.open(arg[1] or "loghorizon/files/usr/lib/diagnostics/dpi_autotune.lua"))
local source=file:read("*a")
file:close()
local prefix=assert(source:match("^(.-)local function queue_ok"))
local test=assert(loadstring(prefix.."\nreturn {public=public,parse=parse_response,rank=rank,summarize=summarize,rtc=select_rtc,classify_fail=classify_probe_failure}"))()
local function connection(name,port,network,chain)
    return {metadata={host=name,destinationPort=port,network=network or "tcp"},chains={chain or "discord-out"}}
end
local idle={connections={
    connection("latency.discord.media","443"),
    connection("latency1.discord.media",443),
    connection("finland14046.discord.media.invalid",443),
    connection("finland14046.discord.media",443,"udp"),
    connection("finland14046.discord.media",443,"tcp","main-out")
}}
local success,why=pcall(test.rtc,idle,0)
assert(not success and why=="no_rtc")
table.insert(idle.connections,connection("finland14046.discord.media","443"))
assert(test.rtc(idle,0)=="finland14046.discord.media")
table.insert(idle.connections,connection("c-arn02-51323ae9.discord.media","2096"))
local host,port=test.rtc(idle,0)
assert(host=="c-arn02-51323ae9.discord.media" and port==2096)
assert(test.rtc(idle,443)=="finland14046.discord.media")
assert(not pcall(test.rtc,idle,2053))
assert(test.public("162.159.1.1"))
for _,ip in ipairs({"10.0.0.1","127.0.0.1","192.168.9.1","198.18.1.1","172.16.0.2",
        "100.64.1.1","0.0.0.0","999.1.1.1","169.254.169.254","1.1.1.1x","::1"}) do
    assert(not test.public(ip))
end
local head="HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n"
local msg='{"op":8,"d":{"heartbeat_interval":13750}}'
local response=head..string.char(129,#msg)..msg
assert(test.parse("rtc",response)=="ok")
assert(test.parse("gateway",response)=="frame")
assert(not test.parse("rtc",response:sub(1,-2)))
assert(test.parse("rtc","HTTP/1.1 200 OK\r\n\r\n"..msg)=="upgrade")
assert(test.parse("rtc",head..string.char(129,126,0,#msg)..msg)=="ok")
assert(test.parse("youtube","HTTP/1.1 200 OK\r\n\r\n<html>YouTube"..string.rep("x",8192))=="ok")
local function row(id,success,ms)
    local times={}
    for i=1,success do times[i]=ms end
    return {id=id,n=5,ok=success,times=times,failures={}}
end
local function rows(a,b,x,y) return {row("overlap681",a,x),row("overlap768",b,y)} end
local function expect(data,id,action)
    local winner,decision=test.rank(data)
    assert(winner==id and decision==action)
end
expect(rows(5,5,220,215),"overlap681","keep")
expect(rows(5,5,1200,1140),"overlap681","keep")
expect(rows(5,5,450,200),"overlap768","candidate")
expect(rows(4,5,200,230),"overlap768","candidate")
expect(rows(3,4,210,220),nil,"inconclusive")
expect(rows(0,0,0,0),nil,"inconclusive")
local summary={port=2096,rows=rows(5,5,500,150),history={{rows=rows(5,4,500,150)},{rows=rows(5,5,500,150)}}}
test.summarize(summary)
assert(summary.winner=="overlap681" and summary.rows[2].ok==9 and summary.rows[2].n==10)

-- 16 KB TSPU stall detection and severe speed-drop flagging
assert(test.classify_fail(28, 16384) == "stall_16k")
assert(test.classify_fail(18, 24000) == "stall_16k")
assert(test.classify_fail(56, 12000) == "stall_16k")
assert(test.classify_fail(28, 0) == "timeout")
assert(test.classify_fail(28, 65536) == "timeout")
local slow_rows = rows(5, 5, 3200, 250)
local w_slow, d_slow = test.rank(slow_rows)
assert(w_slow == "overlap768" and d_slow == "candidate" and slow_rows[1].slow == true and slow_rows[2].slow == false)

print("DPI autotune response, address, stall and scoring checks passed")
