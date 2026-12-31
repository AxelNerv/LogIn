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
local vt_src=assert(source:match("(local function valid_target%(target%).-\nend)\n"))
local test=assert(loadstring(prefix.."\n"..vt_src.."\nreturn {public=public,parse=parse_response,rank=rank,summarize=summarize,rtc=select_rtc,classify_fail=classify_probe_failure,scan_discord=scan_discord_connections,scan_youtube=scan_youtube_connections,scan_telegram=scan_telegram_connections,block_matches_port=block_matches_port,merge_nfqws_block=merge_nfqws_block,valid_target=valid_target}"))()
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
assert(not test.parse("youtube","HTTP/1.1 200 OK\r\n\r\n<html>YouTube"..string.rep("x",16000)))
assert(test.parse("youtube","HTTP/1.1 200 OK\r\n\r\n<html>YouTube"..string.rep("x",20480))=="ok")
assert(not test.parse("youtube_cdn_bulk","HTTP/1.1 200 OK\r\n\r\n"..string.rep("J",16000)))
assert(test.parse("youtube_cdn_bulk","HTTP/1.1 200 OK\r\n\r\n"..string.rep("J",20480))=="ok")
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

-- Discord FullAuto scanner: Chat/Gateway, CDN/Decorations, multiple RTC ports, Voice UDP
-- Note: discord.com must NEVER be picked as a WebSocket gateway host; cdn.discordapp.com comes first.
local full_conns = { connections = {
    connection("discord.com", "443", "tcp", "discord-out"),
    connection("media.discordapp.net", "443", "tcp", "discord-out"),
    connection("gateway.discord.gg", "443", "tcp", "discord-out"),
    connection("cdn.discordapp.com", "443", "tcp", "discord-out"),
    connection("c-arn02-12345.discord.media", "2096", "tcp", "discord-out"),
    connection("c-fra01-99999.discord.media", "2053", "tcp", "discord-out"),
    connection("latency.discord.media", "443", "tcp", "discord-out"),
    { metadata = { host = "", destinationPort = "50042", network = "udp" }, chains = { "discord_voice-out" } },
    { metadata = { host = "", destinationPort = "19305", network = "udp" }, chains = { "discord-out" } },
}}
local dscan = test.scan_discord(full_conns, "discord")
assert(dscan.gateway_hosts[1] == "gateway.discord.gg" and #dscan.gateway_hosts == 1)
assert(dscan.media_hosts[1] == "cdn.discordapp.com" and dscan.media_hosts[2] == "media.discordapp.net")
assert(#dscan.rtc_endpoints == 2 and dscan.rtc_endpoints[1].port == 2096 and dscan.rtc_endpoints[2].port == 2053)
assert(dscan.voice_udp_flows == 2 and dscan.total_flows == 9)

-- YouTube scanner: detects live googlevideo.com CDN nodes + falls back cleanly to i.ytimg.com
local yt_conns = { connections = {
    connection("rr2---sn-4g5ednsd.googlevideo.com", "443", "tcp", "youtube-out"),
}}
local yscan = test.scan_youtube(yt_conns, "youtube")
assert(yscan.web_host == "www.youtube.com" and yscan.cdn_hosts[1] == "rr2---sn-4g5ednsd.googlevideo.com")
local yscan_empty = test.scan_youtube({ connections = {} }, "youtube")
assert(yscan_empty.cdn_hosts[1] == "i.ytimg.com")

-- HTTPS / CDN response parsing (decorations + YouTube CDN)
assert(test.parse("cdn", "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\r\n" .. string.rep("A", 600)) == "ok")
assert(test.parse("youtube_cdn", "HTTP/1.1 403 Forbidden\r\n\r\n") == "ok")
assert(test.parse("https", "HTTP/1.1 502 Bad Gateway\r\n\r\n") == "http")

-- Multi-port block matching & safe nfqws_opt merging (preserves HTTP 80, QUIC UDP 443, Voice UDP!)
assert(test.block_matches_port("--filter-tcp=80,443 --dpi-desync=fake", 443) == true)
assert(test.block_matches_port("--filter-tcp 443 --dpi-desync=fake", 443) == true)
assert(test.block_matches_port("--filter-tcp=2053,2083,2087,2096,8443 --dpi-desync=multisplit", 2096) == true)
assert(test.block_matches_port("--filter-tcp=2050-2099 --dpi-desync=multisplit", 2083) == true)
assert(test.block_matches_port("--filter-udp=443 --dpi-desync=fake", 443) == false)

local orig_opt = "--filter-tcp=80,443 --dpi-desync=fake --new --filter-tcp=80,443,5222 --filter-l7=unknown --dpi-desync=multisplit --new --filter-udp=19294-19344,50000-65535 --dpi-desync=fake --dpi-desync-any-protocol=1"
local merged = test.merge_nfqws_block(orig_opt, 443, "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1")
assert(merged:find("--filter-tcp=80 --dpi-desync=fake", 1, true))
assert(merged:find("--filter-tcp=80,443,5222 --filter-l7=unknown", 1, true))
assert(merged:find("--filter-udp=19294-19344,50000-65535", 1, true))
assert(merged:find("--filter-tcp=443 --filter-l7=tls --dpi-desync=multisplit --dpi-desync-split-pos=1", 1, true))
assert(not merged:find("--filter-tcp=80,443 ", 1, true))

-- Telegram FullAuto scanner, HTTP parsing, --filter-l7=tls merge protection, and stall: target validation
local tg_conns = { connections = {
    connection("zws5.web.telegram.org", "443", "tcp", "telegram-out"),
    connection("web.telegram.org", "443", "tcp", "telegram-out"),
    { metadata = { host = "", destinationPort = "5222", network = "tcp" }, chains = { "telegram-out" } },
    { metadata = { host = "", destinationPort = "1400", network = "udp" }, chains = { "telegram-out" } },
}}
local tscan = test.scan_telegram(tg_conns, "telegram")
assert(tscan.web_host == "web.telegram.org" and tscan.web_hosts[2] == "zws5.web.telegram.org")
assert(tscan.mtproto_flows == 1 and tscan.voice_udp_flows == 1 and tscan.total_flows == 4)
assert(test.parse("telegram", "HTTP/1.1 200 OK\r\n\r\n" .. string.rep("T", 600)) == "ok")
assert(test.parse("telegram", "HTTP/1.1 302 Found\r\n\r\n") == "ok")
assert(test.parse("telegram", "HTTP/1.1 502 Bad Gateway\r\n\r\n") == "http")
local tg_preset = "--filter-tcp=80 --filter-l7=http --dpi-desync=fake --new --filter-tcp=443 --filter-l7=tls --dpi-desync=fake,multisplit --new --filter-tcp=80,443,5222 --filter-l7=unknown --dpi-desync=multisplit --dpi-desync-any-protocol=1"
local tg_merged = test.merge_nfqws_block(tg_preset, 443, "--filter-tcp=443 --dpi-desync=fake,hostfakesplit")
assert(tg_merged:find("--filter-tcp=443 --filter-l7=tls --dpi-desync=fake,hostfakesplit", 1, true))
assert(tg_merged:find("--filter-tcp=80,443,5222 --filter-l7=unknown", 1, true))
assert(test.valid_target("telegram") == true)
assert(test.valid_target("stall:telegram:web.telegram.org:443") == true)
assert(test.valid_target("stall:telegram:bad..host:443") == false)
assert(test.valid_target("stall:telegram:web.telegram.org:99999") == false)

-- Mixed TCP+UDP block must keep its UDP filter when TCP 443 is replaced
local mixed = test.merge_nfqws_block("--filter-tcp=443 --filter-udp=443 --dpi-desync=fake", 443, "--filter-tcp=443 --dpi-desync=multisplit")
assert(mixed:find("--filter-udp=443 --dpi-desync=fake", 1, true))
assert(mixed:find("--filter-tcp=443 --dpi-desync=multisplit", 1, true))

-- Multi-port Discord endurance checks (dynamic port command, observe hex, RTO-aware rank)
local endurance_path = (arg[1] or "loghorizon/files/usr/lib/diagnostics/dpi_autotune.lua"):gsub("dpi_autotune%.lua$", "dpi_endurance.lua")
local endurance = dofile(endurance_path)
local cmd2096 = table.concat(endurance.command("c-arn02.discord.media", 2096, "162.159.1.1", 65100, 30), " ")
assert(cmd2096:find("c-arn02.discord.media:2096:162.159.1.1", 1, true))
assert(cmd2096:find("https://c-arn02.discord.media:2096/", 1, true))
-- Backwards-compatible 4-arg form defaults to 2053
local cmd2053 = table.concat(endurance.command("c-fra01.discord.media", "162.159.1.2", 65101, 30), " ")
assert(cmd2053:find("c-fra01.discord.media:2053:162.159.1.2", 1, true))
assert(endurance.observe_hex(2053) == "0805")
assert(endurance.observe_hex(2096) == "0830")
assert(endurance.observe_hex(443) == "01BB")
-- RTO-aware stability ranking: fewer RTO wins; tie favors baseline
local ew1, ed1 = endurance.rank({
    { id = "saved", n = 2, ok = 2, failures = {}, samples = { { rto = 2, max_ms = 120 }, { rto = 0, max_ms = 130 } } },
    { id = "clean", n = 2, ok = 2, failures = {}, samples = { { rto = 0, max_ms = 140 }, { rto = 0, max_ms = 150 } } },
}, 2)
assert(ew1 == "clean" and ed1 == "candidate")
local ew2, ed2 = endurance.rank({
    { id = "saved", n = 2, ok = 2, failures = {}, samples = { { rto = 0, max_ms = 150 }, { rto = 0, max_ms = 160 } } },
    { id = "cand", n = 2, ok = 2, failures = {}, samples = { { rto = 0, max_ms = 120 }, { rto = 0, max_ms = 130 } } },
}, 2)
assert(ew2 == "saved" and ed2 == "keep")

print("DPI autotune response, address, FullAuto scan, merge, endurance, stall and scoring checks passed")
