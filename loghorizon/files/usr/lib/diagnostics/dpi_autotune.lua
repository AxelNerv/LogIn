-- Probes use self-generated connections. Only "auto" may steer new TCP flows or update auto-enabled DPI sections.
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
local sections_state_file = "/var/run/loghorizon/dpi-auto-sections.json"
local nf = os.getenv("LOGHORIZON_NFQWS_BIN") or "/opt/zapret/nfq/nfqws"
local nft = "/usr/sbin/nft"
local cli = "/usr/bin/loghorizon"
local lib_dir = os.getenv("LOGHORIZON_LIB") or "/usr/lib/loghorizon"
local targets = {
    discord_full=0, all_auto=0,
    rtc=0, gateway=443, rtc2053=2053, rtc2083=2083, rtc2087=2087,
    rtc2096=2096, rtc8443=8443, youtube=443
}
local rounds, max_runtime = 5, 180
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
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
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
    for word in tostring(text or ""):gmatch("%S+") do words[#words+1] = word end
    return words
end
local function public(ip)
    local a,b,c,d = tostring(ip or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return false end
    a,b,c,d = tonumber(a),tonumber(b),tonumber(c),tonumber(d)
    if a==0 or a==10 or a==127 or a>=224 or b>255 or c>255 or d>255 then return false end
    if a==100 and b>=64 and b<=127 or a==169 and b==254 or a==172 and b>=16 and b<=31 then return false end
    if a==192 and (b==0 or b==168 or b==88 and c==99) then return false end
    if a==198 and (b==18 or b==19 or b==51 and c==100) or a==203 and b==0 and c==113 then return false end
    return true
end
local function safe_hostname(host)
    if type(host) ~= "string" or #host == 0 or #host > 120 then return false end
    local lowered = host:lower()
    if not lowered:match("^[a-z0-9][a-z0-9%.%-]*[a-z0-9]$") then return false end
    if lowered:find("..", 1, true) then return false end
    return lowered:find("%.") ~= nil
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

-- Scan all active Discord flows across Chat/Gateway, CDN/Decorations/Avatars,
-- Voice/Video/Screen-share RTC TCP endpoints, and Voice UDP streams.
local function scan_discord_connections(data, section_name)
    local out_tag = (type(section_name) == "string" and section_name ~= "" and section_name or "discord") .. "-out"
    local gateway_seen, media_seen, rtc_by_port = {}, {}, {}
    local gateway_hosts, media_hosts = {}, {}
    local voice_udp_flows, total_flows = 0, 0
    for _, conn in ipairs(type(data) == "table" and type(data.connections) == "table" and data.connections or {}) do
        local m = type(conn) == "table" and conn.metadata or nil
        if type(m) == "table" then
            local in_discord = false
            for _, tag in ipairs(conn.chains or {}) do
                if tag == out_tag or tag == "discord-out" or tag == "discord_voice-out" then
                    in_discord = true
                    break
                end
            end
            if in_discord then
                total_flows = total_flows + 1
                local net = tostring(m.network or ""):lower()
                local dport = tonumber(m.destinationPort) or 0
                local host = type(m.host) == "string" and m.host:lower() or ""
                if net == "udp" and ((dport >= 19294 and dport <= 19344) or (dport >= 50000 and dport <= 65535)) then
                    voice_udp_flows = voice_udp_flows + 1
                elseif net == "tcp" and safe_hostname(host) then
                    if host:match("^[a-z0-9][a-z0-9%-]*%.discord%.media$") and host:find("%d") and not host:match("^latency") then
                        if dport == 2096 or dport == 2053 or dport == 2083 or dport == 2087 or dport == 8443 or dport == 443 then
                            if not rtc_by_port[dport] then rtc_by_port[dport] = host end
                        end
                    elseif dport == 443 then
                        if host:match("cdn%.discordapp%.com$") or host:match("media%.discordapp%.net$") or host:match("images%-ext%-%d+%.discordapp%.net$") or host:match("%.discordapp%.net$") then
                            if not media_seen[host] then
                                media_seen[host] = true
                                media_hosts[#media_hosts + 1] = host
                            end
                        elseif host:match("^gateway") or host == "discord.com" or host == "discordapp.com" then
                            if not gateway_seen[host] then
                                gateway_seen[host] = true
                                gateway_hosts[#gateway_hosts + 1] = host
                            end
                        end
                    end
                end
            end
        end
    end
    if #gateway_hosts == 0 then gateway_hosts[1] = "gateway.discord.gg" end
    if #media_hosts == 0 then media_hosts[1] = "cdn.discordapp.com" end
    local rtc_endpoints = {}
    for _, p in ipairs({2096, 2053, 2083, 2087, 8443, 443}) do
        if rtc_by_port[p] then
            rtc_endpoints[#rtc_endpoints + 1] = { host = rtc_by_port[p], port = p }
        end
    end
    return {
        gateway_hosts = gateway_hosts,
        media_hosts = media_hosts,
        rtc_endpoints = rtc_endpoints,
        voice_udp_flows = voice_udp_flows,
        total_flows = total_flows,
    }
end

-- Scan active YouTube flows (web + thumbnail/video CDN nodes like *.googlevideo.com).
local function scan_youtube_connections(data, section_name)
    local out_tag = (type(section_name) == "string" and section_name ~= "" and section_name or "youtube") .. "-out"
    local cdn_seen, cdn_hosts = {}, {}
    local total_flows = 0
    for _, conn in ipairs(type(data) == "table" and type(data.connections) == "table" and data.connections or {}) do
        local m = type(conn) == "table" and conn.metadata or nil
        if type(m) == "table" then
            local in_yt = false
            for _, tag in ipairs(conn.chains or {}) do
                if tag == out_tag or tag == "youtube-out" then
                    in_yt = true
                    break
                end
            end
            if in_yt then
                total_flows = total_flows + 1
                local host = type(m.host) == "string" and m.host:lower() or ""
                local dport = tonumber(m.destinationPort) or 0
                if tostring(m.network or ""):lower() == "tcp" and dport == 443 and safe_hostname(host) then
                    if host:match("%.googlevideo%.com$") or host == "i.ytimg.com" or host == "yt3.ggpht.com" then
                        if not cdn_seen[host] then
                            cdn_seen[host] = true
                            cdn_hosts[#cdn_hosts + 1] = host
                        end
                    end
                end
            end
        end
    end
    if #cdn_hosts == 0 then cdn_hosts[1] = "i.ytimg.com" end
    return {
        web_host = "www.youtube.com",
        cdn_hosts = cdn_hosts,
        total_flows = total_flows,
    }
end

-- Check whether a single nfqws --new block's --filter-tcp=... covers 'port'.
local function block_matches_port(block, port)
    port = tonumber(port)
    if not port or type(block) ~= "string" then return false end
    for list in block:gmatch("%-%-filter%-tcp=([%d,%-]+)") do
        for token_item in list:gmatch("[^,]+") do
            local a, b = token_item:match("^(%d+)%-(%d+)$")
            if a and b then
                if port >= tonumber(a) and port <= tonumber(b) then return true end
            elseif tonumber(token_item) == port then
                return true
            end
        end
    end
    return false
end

local function strip_port_from_tcp_filter(block, port)
    port = tonumber(port)
    if not port then return block, false end
    local changed = false
    local removed_all = false
    local updated = block:gsub("(%-%-filter%-tcp=)([%d,%-]+)", function(prefix, list)
        local kept = {}
        local matched = false
        for item in list:gmatch("[^,]+") do
            local a, b = item:match("^(%d+)%-(%d+)$")
            if a and b then
                a, b = tonumber(a), tonumber(b)
                if port >= a and port <= b then
                    matched = true
                    if a < port then
                        kept[#kept + 1] = (a == port - 1) and tostring(a) or (a .. "-" .. (port - 1))
                    end
                    if b > port then
                        kept[#kept + 1] = (b == port + 1) and tostring(b) or ((port + 1) .. "-" .. b)
                    end
                else
                    kept[#kept + 1] = item
                end
            elseif tonumber(item) == port then
                matched = true
            else
                kept[#kept + 1] = item
            end
        end
        if not matched then return prefix .. list end
        changed = true
        if #kept == 0 then
            removed_all = true
            return ""
        end
        return prefix .. table.concat(kept, ",")
    end)
    return trim(updated:gsub("%s+", " ")), changed, removed_all
end

-- Merge a winning TCP port block into an existing multi-block nfqws_opt string
-- while preserving untouched blocks (HTTP 80, QUIC UDP 443, Discord Voice UDP, etc.).
local function merge_nfqws_block(existing_opt, port, new_block)
    new_block = trim(tostring(new_block or ""):gsub("%s+", " "))
    if new_block == "" then return trim(existing_opt or "") end
    port = tonumber(port)
    local out = {}
    local replaced = false
    local src = trim(existing_opt or "")
    if src ~= "" then
        for part in (src .. " --new "):gmatch("(.-) %-%-new ") do
            local block = trim(part:gsub("%s+", " "))
            if block ~= "" then
                if block_matches_port(block, port) then
                    local remainder, _, removed_all = strip_port_from_tcp_filter(block, port)
                    if removed_all then
                        if not replaced then
                            out[#out + 1] = new_block
                            replaced = true
                        end
                    else
                        out[#out + 1] = remainder
                    end
                else
                    out[#out + 1] = block
                end
            end
        end
    end
    if not replaced then
        out[#out + 1] = new_block
    end
    return table.concat(out, " --new ")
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

-- Fixed catalog of vetted nfqws strategies. Any saved option is validated via --dry-run.
local function catalog(port)
    local prefix="--filter-tcp="..port.." "
    local google_fake="/opt/zapret/files/fake/tls_clienthello_www_google_com.bin"
    local max_fake="/opt/zapret/files/fake/tls_clienthello_max_ru.bin"
    local tls_fake = (fs and fs.stat and fs.stat(max_fake)) and max_fake or google_fake
    local function overlap(length, pos)
        return prefix.."--dpi-desync=multisplit --dpi-desync-split-pos="..pos..
            " --dpi-desync-split-seqovl="..length..
            " --dpi-desync-split-seqovl-pattern="..google_fake
    end
    return {
        overlap681=overlap(681,"1"),
        overlap768=overlap(768,"1"),
        two_splits=overlap(681,"1,midsld"),
        short=prefix.."--dpi-desync=multisplit --dpi-desync-split-pos=midsld --dpi-desync-split-seqovl=3 --dpi-desync-cutoff=n4",
        video=prefix.."--dpi-desync=fake,multisplit --dpi-desync-split-pos=1,midsld --dpi-desync-split-seqovl=681 --dpi-desync-fooling=badseq --dpi-desync-repeats=6",
        hostfakesplit=prefix.."--dpi-desync=fake,hostfakesplit --dpi-desync-fooling=ts --dpi-desync-hostfakesplit-mod=host=mail.ru,altorder=1 --dpi-desync-hostfakesplit-midhost=midsld --dpi-desync-repeats=5 --dpi-desync-fake-tls="..tls_fake,
        disorder=prefix.."--dpi-desync=fake,multidisorder --dpi-desync-split-pos=1,midsld --dpi-desync-fooling=badseq --dpi-desync-repeats=6"
    }
end

local function normalize_block_for_port(block, port)
    local normalized = trim(block:gsub("%s+", " "))
    return normalized:gsub("%-%-filter%-tcp=[%d,%-]+", "--filter-tcp="..port, 1)
end

local function profiles(target, port, section_override)
    local section = section_override or (target=="youtube" and "youtube" or "discord")
    local function option(key)
        return run({"/sbin/uci","-q","get","loghorizon."..section.."."..key},"unsupported")
    end
    check(option("action")=="zapret","unsupported")
    local enabled = option("enabled")=="1"
    local all = catalog(port)
    local saved, saved_block
    local opt_str = option("nfqws_opt")
    for part in (opt_str.." --new "):gmatch("(.-) %-%-new ") do
        local normalized = trim(part:gsub("%s+", " "))
        if block_matches_port(normalized, port) then
            local single_port_block = normalize_block_for_port(normalized, port)
            saved_block = single_port_block
            for id, text in pairs(all) do
                if trim(text:gsub("%s+", " ")) == single_port_block then
                    saved = id
                    break
                end
            end
            if not saved then
                saved = "saved"
                all.saved = single_port_block
            end
            break
        end
    end
    if not saved then
        saved = port == 443 and "video" or "overlap681"
        saved_block = all[saved]
    end
    local order
    if port == 443 and (target == "youtube" or target == "https" or target == "discord_full") then
        order = {"video", "hostfakesplit", "overlap681", "two_splits", "disorder", "overlap768"}
    else
        order = {"overlap681", "overlap768", "two_splits", "short", "video"}
    end
    local choice = {saved}
    for _, id in ipairs(order) do
        if id ~= saved and #choice < 3 then choice[#choice + 1] = id end
    end
    return choice, all, enabled, saved_block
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
    if target=="https" or target=="cdn" or target=="youtube_cdn" then
        local code = tonumber(status)
        if not code then return "http" end
        if code >= 200 and code < 500 then
            -- Any completed HTTP header+response proves TLS handshake + DPI bypass worked.
            -- If a 16 KB TSPU stall occurs on large bodies, capture() times out before completion.
            if #body >= 512 or code == 204 or code == 301 or code == 302 or code == 403 or code == 404 then
                return "ok"
            end
        else
            return "http"
        end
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

local function probe(target, host, port, ip, sport, uid, path_override)
    local cmd={"/usr/bin/curl","-q","-4","--noproxy","*","--http1.1","-s","-i","-N",
        "--connect-timeout","3","--max-time","5","--local-port",tostring(sport),
        "--resolve",host..":"..port..":"..ip}
    if target~="youtube" and target~="https" and target~="cdn" and target~="youtube_cdn" then
        for _,header in ipairs({"Upgrade: websocket","Connection: Upgrade","Sec-WebSocket-Version: 13",
                "Sec-WebSocket-Key: "..n.bin.b64encode(fs.readfile("/dev/urandom",16))}) do
            cmd[#cmd+1]="-H";cmd[#cmd+1]=header
        end
    end
    local path = path_override or (
        target=="youtube" and "/" or
        target=="cdn" and "/embed/avatars/0.png" or
        target=="youtube_cdn" and "/vi/dQw4w9WgXcQ/hqdefault.jpg" or
        target=="https" and "/" or
        target=="gateway" and "/?v=10&encoding=json" or
        "/?v=8"
    )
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
    local per_cycle = (s.rows[1] and s.rows[1].n or rounds)
    if #s.history > 0 and s.history[1].rows and s.history[1].rows[1] then
        per_cycle = s.history[1].rows[1].n
    end
    s.winner,s.decision=rank(totals, per_cycle * #s.history)
    if s.winner then
        s.profile = (s.port and catalog(s.port)[s.winner]) or s.profile
    end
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
    local ports_per_child = job.ports_per_child or rounds
    for _,path in ipairs({"/proc/net/tcp","/proc/net/tcp6"}) do
        local sockets=read(path)
        if path=="/proc/net/tcp" then check(sockets:find("local_address",1,true),"isolation") end
        for line in sockets:gmatch("[^\n]+") do
            local hex=line:match("^%s*%d+:%s+%x+:(%x+)")
            local value=hex and tonumber(hex,16)
            if value and value>=job.first and value<job.first+#ids*ports_per_child then error("ports_busy",0) end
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
        job.children[i]={q=q,uid=uid,cmd=cmd,first=job.first+(i-1)*ports_per_child}
        local first=job.children[i].first
        lines[#lines+1]=string.format("add rule inet %s probes meta mark 0 meta skuid %d ip daddr { %s } tcp sport %d-%d tcp dport %d meta mark set 0x20000000 counter queue num %d bypass",
            job.tab,uid,table.concat(ips,", "),first,first+ports_per_child-1,port,q)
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

local function uci_get(section, key)
    local out, status = capture({"/sbin/uci", "-q", "get", "loghorizon." .. section .. "." .. key}, 3, 16384)
    if status == 0 then return trim(out) end
    return ""
end

local function read_sections_state()
    local data = decode(read(sections_state_file))
    return type(data) == "table" and data or {}
end

local function write_sections_state(tbl)
    fs.mkdir("/var/run/loghorizon", "755")
    save(sections_state_file, json.stringify(tbl))
end

local function list_zapret_sections()
    local raw, status = capture({"/sbin/uci", "-q", "show", "loghorizon"}, 4, 262144)
    if status ~= 0 then return {} end
    local found, order = {}, {}
    for line in raw:gmatch("[^\n]+") do
        local sec = line:match("^loghorizon%.([A-Za-z0-9_%-]+)=section$")
        if sec and not found[sec] then
            found[sec] = { id = sec }
            order[#order + 1] = sec
        end
        local s2, k, v = line:match("^loghorizon%.([A-Za-z0-9_%-]+)%.([A-Za-z0-9_%-]+)=(.*)$")
        if s2 and found[s2] then
            v = v:gsub("^'", ""):gsub("'$", "")
            found[s2][k] = v
        end
    end
    local out = {}
    for _, sec in ipairs(order) do
        local item = found[sec]
        if item.action == "zapret" then
            out[#out + 1] = {
                id = sec,
                label = (item.label and item.label ~= "") and item.label or sec,
                enabled = item.enabled ~= "0",
                dpi_autotune = item.dpi_autotune == "1",
                nfqws_opt = item.nfqws_opt or "",
                community_lists = item.community_lists or "",
                domain = item.domain or "",
                domain_suffix = item.domain_suffix or "",
            }
        end
    end
    return out
end

local function detect_section_probe_host(section_name, conn_data)
    local out_tag = section_name .. "-out"
    for _, conn in ipairs(type(conn_data) == "table" and type(conn_data.connections) == "table" and conn_data.connections or {}) do
        local m = type(conn) == "table" and conn.metadata or nil
        if type(m) == "table" and tostring(m.network or ""):lower() == "tcp" and tonumber(m.destinationPort) == 443 then
            for _, tag in ipairs(conn.chains or {}) do
                if tag == out_tag and safe_hostname(m.host) then
                    return m.host:lower()
                end
            end
        end
    end
    for _, key in ipairs({"domain", "domain_suffix"}) do
        local raw = uci_get(section_name, key)
        for item in raw:gmatch("%S+") do
            local host = item:gsub("^'", ""):gsub("'$", ""):gsub("^full:", ""):gsub("^domain:", "")
            if safe_hostname(host) then return host:lower() end
        end
    end
    local cl = uci_get(section_name, "community_lists"):lower()
    if cl:find("youtube", 1, true) then return "www.youtube.com" end
    if cl:find("discord", 1, true) then return "gateway.discord.gg" end
    if cl:find("telegram", 1, true) then return "web.telegram.org" end
    return nil
end

local function validate_full_nfqws_strategy(strategy)
    strategy = trim(strategy or "")
    if strategy == "" then return false, "empty_strategy" end
    local dry = {nf, "--dry-run", "--qnum=4299", "--dpi-desync-fwmark=0x40000000"}
    for _, a in ipairs(split(strategy)) do dry[#dry + 1] = a end
    local _, dry_rc = capture(dry, 5, 16384)
    if dry_rc ~= 0 then return false, "nfqws_dry_run_failed" end
    local out, v_rc = capture({cli, "validate_nfqws_strategy_json", strategy}, 5, 16384)
    if v_rc ~= 0 then return false, "validator_failed" end
    local parsed = decode(out)
    if not parsed or parsed.valid ~= true then return false, "invalid_strategy" end
    return true
end

local function record_section_auto_state(section_name, entry)
    local all = read_sections_state()
    local prev = type(all[section_name]) == "table" and all[section_name] or {}
    for k, v in pairs(entry) do prev[k] = v end
    prev.updated_at = os.time()
    all[section_name] = prev
    write_sections_state(all)
end

local function apply_section_strategy(section_name, merged_opt, meta)
    if type(section_name) ~= "string" or not section_name:match("^[A-Za-z0-9_%-]+$") then
        return false, "invalid_section"
    end
    if uci_get(section_name, "action") ~= "zapret" then
        return false, "not_zapret"
    end
    local valid_ok, why = validate_full_nfqws_strategy(merged_opt)
    if not valid_ok then
        return false, why or "invalid_strategy"
    end
    local prev_opt = uci_get(section_name, "nfqws_opt")
    if trim(prev_opt:gsub("%s+", " ")) == trim(merged_opt:gsub("%s+", " ")) then
        record_section_auto_state(section_name, {
            winner = meta and meta.winner or nil,
            strategy = merged_opt,
            applied = true,
            applied_at = os.time(),
            target = meta and meta.target or nil,
            scanned = meta and meta.scanned or nil,
            subsystems = meta and meta.subsystems or nil,
        })
        return true, "unchanged"
    end
    fs.mkdir("/var/run/loghorizon", "755")
    if prev_opt ~= "" then
        save("/var/run/loghorizon/dpi-prev-" .. section_name .. ".opt", prev_opt)
    end
    local _, set_rc = capture({"/sbin/uci", "set", "loghorizon." .. section_name .. ".nfqws_opt=" .. merged_opt}, 4, 4096)
    local _, com_rc = capture({"/sbin/uci", "commit", "loghorizon"}, 4, 4096)
    if set_rc ~= 0 or com_rc ~= 0 then
        return false, "uci_commit_failed"
    end
    local enabled = uci_get(section_name, "enabled") ~= "0"
    if enabled then
        local _, rr_rc = capture({"/usr/bin/ucode", "-L", lib_dir, lib_dir .. "/providers/zapret/runtime.uc", "restart-rule", section_name}, 12, 16384)
        if rr_rc ~= 0 then
            -- Immediate rollback if hot-restarting this rule's nfqws failed.
            if prev_opt ~= "" then
                capture({"/sbin/uci", "set", "loghorizon." .. section_name .. ".nfqws_opt=" .. prev_opt}, 4, 4096)
                capture({"/sbin/uci", "commit", "loghorizon"}, 4, 4096)
                capture({"/usr/bin/ucode", "-L", lib_dir, lib_dir .. "/providers/zapret/runtime.uc", "restart-rule", section_name}, 12, 16384)
            end
            return false, "restart_rule_failed"
        end
    end
    record_section_auto_state(section_name, {
        winner = meta and meta.winner or nil,
        strategy = merged_opt,
        previous_strategy = prev_opt ~= "" and prev_opt or nil,
        applied = true,
        applied_at = os.time(),
        target = meta and meta.target or nil,
        scanned = meta and meta.scanned or nil,
        subsystems = meta and meta.subsystems or nil,
    })
    return true, "applied"
end

local function rollback_section_strategy(section_name)
    if type(section_name) ~= "string" or not section_name:match("^[A-Za-z0-9_%-]+$") then
        return { ok = false, error = "invalid_section" }
    end
    local state = read_sections_state()[section_name]
    local prev = trim(read("/var/run/loghorizon/dpi-prev-" .. section_name .. ".opt"))
    if prev == "" and type(state) == "table" and type(state.previous_strategy) == "string" then
        prev = trim(state.previous_strategy)
    end
    if prev == "" then
        return { ok = false, error = "no_backup" }
    end
    local ok_apply, reason = apply_section_strategy(section_name, prev, { winner = "rollback", target = state and state.target or nil })
    if not ok_apply then
        return { ok = false, error = reason }
    end
    return { ok = true, section = section_name, strategy = prev }
end

-- Run a single isolated port/probe-set benchmark.
-- probe_specs: list of { kind="gateway"|"cdn"|"rtc"|"youtube"|"youtube_cdn"|"https", host="...", path=nil }
local function benchmark_multi(s, job, section_name, port, probe_specs, attempts_per_spec)
    attempts_per_spec = attempts_per_spec or 3
    local ids, available, enabled, saved_block = profiles(s.target, port, section_name)
    local all_ips, seen_ip, resolved_specs = {}, {}, {}
    for _, spec in ipairs(probe_specs) do
        local ok_ips, ips = pcall(addresses, spec.host)
        if ok_ips and type(ips) == "table" and #ips > 0 then
            resolved_specs[#resolved_specs + 1] = {
                kind = spec.kind, host = spec.host, path = spec.path, ips = ips
            }
            for _, ip in ipairs(ips) do
                if not seen_ip[ip] then
                    seen_ip[ip] = true
                    all_ips[#all_ips + 1] = ip
                end
            end
        end
    end
    check(#resolved_specs > 0 and #all_ips > 0, "dns")
    local total_per_id = #resolved_specs * attempts_per_spec
    job.host = resolved_specs[1].host
    job.ips = resolved_specs[1].ips
    job.ports_per_child = total_per_id
    s.section = section_name
    s.section_enabled = enabled
    s.saved_block = saved_block
    s.addresses = #all_ips
    local rows = {}
    for i, id in ipairs(ids) do
        rows[i] = { id = id, ok = 0, n = 0, times = {}, failures = {} }
    end
    check(not cancelled(s), "cancelled")
    setup(job, ids, available, all_ips, port)
    s.phase = "testing"
    publish(s)
    local deadline = uptime() + max_runtime
    local attempt_idx = 0
    for _, spec in ipairs(resolved_specs) do
        for r = 1, attempts_per_spec do
            attempt_idx = attempt_idx + 1
            local ip = spec.ips[1 + (r - 1) % #spec.ips]
            for offset = 1, #ids do
                check(not cancelled(s), "cancelled")
                check(uptime() < deadline, "deadline")
                local i = 1 + (offset + attempt_idx - 2) % #ids
                local c, row = job.children[i], rows[i]
                local before = count_packets(job)
                local reason, ms = probe(spec.kind, spec.host, port, ip, c.first + attempt_idx - 1, c.uid, spec.path)
                sleep(80)
                local after = count_packets(job)
                for _, other in ipairs(job.children) do
                    local delta = after[other.q] - before[other.q]
                    check((other == c and delta > 0) or (other ~= c and delta == 0), "isolation")
                end
                row.n = row.n + 1
                if reason == "ok" then
                    row.ok = row.ok + 1
                    row.times[#row.times + 1] = math.max(ms, 1)
                else
                    row.failures[reason] = (row.failures[reason] or 0) + 1
                end
                s.done = (s.done or 0) + 1
                publish(s)
                sleep(250)
            end
        end
    end
    check(not cancelled(s), "cancelled")
    local winner, decision = rank(rows, total_per_id)
    local winning_block = winner and available[winner] or nil
    return {
        port = port,
        rows = rows,
        winner = winner,
        decision = decision,
        profile = winning_block,
        saved_id = ids[1],
        enabled = enabled,
    }
end

local function new_job(s, salt)
    local rnd = tonumber(token():sub(1, 6), 16)
    return {
        children = {},
        tab = "lgh_auto_" .. token(),
        rules = dir .. "/" .. s.job .. "_" .. tostring(salt or "0") .. ".nft",
        uid = 50000 + (rnd % 8000),
        first = 62000 + (rnd % 2800),
    }
end

local function run_multi_job(s, section_name, port, probe_specs, attempts_per_spec, salt)
    local job = new_job(s, salt)
    local ok_run, res = pcall(benchmark_multi, s, job, section_name, port, probe_specs, attempts_per_spec)
    cleanup(job)
    if not ok_run and res == "ports_busy" then
        job = new_job(s, tostring(salt) .. "r")
        job.first = 62000 + ((job.first - 62000 + 1517) % 2800)
        ok_run, res = pcall(benchmark_multi, s, job, section_name, port, probe_specs, attempts_per_spec)
        cleanup(job)
    end
    check(ok_run, res)
    return res, job
end

local function discord_has_voice_udp_opt(section_name)
    local opt = uci_get(section_name, "nfqws_opt")
    if opt:find("--filter-udp=", 1, true) and (opt:find("50000-65535", 1, true) or opt:find("19294-19344", 1, true)) then
        return true
    end
    local vopt = uci_get("discord_voice", "nfqws_opt")
    if uci_get("discord_voice", "action") == "zapret" and uci_get("discord_voice", "enabled") ~= "0" and
       vopt:find("--filter-udp=", 1, true) then
        return true
    end
    return false
end

local function benchmark_discord_full(s, section_name, controller)
    section_name = section_name or "discord"
    local conn_data = nil
    local ok_conn, raw_conn = pcall(run, {cli, "clash_api", "get_connections"}, "no_rtc", 2097152)
    if ok_conn then conn_data = decode(raw_conn) end
    local scan = scan_discord_connections(conn_data, section_name)
    local voice_udp_ok = discord_has_voice_udp_opt(section_name)

    local rtc_ports = {}
    local non443_rtc = 0
    for _, ep in ipairs(scan.rtc_endpoints) do
        if #rtc_ports < 3 then
            rtc_ports[#rtc_ports + 1] = ep.port
            if ep.port ~= 443 then non443_rtc = non443_rtc + 1 end
        end
    end
    s.section = section_name
    s.scanned = {
        gateway = scan.gateway_hosts[1],
        media = scan.media_hosts[1],
        rtc_ports = rtc_ports,
        voice_udp_flows = scan.voice_udp_flows,
        voice_udp_ok = voice_udp_ok,
        total_flows = scan.total_flows,
    }
    s.subsystems = {}
    s.port = 443
    s.total = (2 * 3 * 3) + (non443_rtc * 3 * 3)
    s.done = 0
    publish(s)

    local existing_opt = uci_get(section_name, "nfqws_opt")
    local merged_opt = existing_opt
    local any_candidate = false

    -- Stage 1: TCP 443 — Gateway WS (Chat) + CDN/Media (Decorations, Avatars, Stickers)
    local stage443, job443 = run_multi_job(s, section_name, 443, {
        { kind = "gateway", host = scan.gateway_hosts[1] },
        { kind = "cdn", host = scan.media_hosts[1] },
    }, 3, "d443")
    s.rows = stage443.rows
    s.winner = stage443.winner
    s.decision = stage443.decision
    s.profile = stage443.profile
    s.subsystems[#s.subsystems + 1] = {
        name = "gateway_media",
        port = 443,
        hosts = { scan.gateway_hosts[1], scan.media_hosts[1] },
        winner = stage443.winner,
        decision = stage443.decision,
        rows = stage443.rows,
    }
    if stage443.decision == "candidate" and stage443.profile then
        merged_opt = merge_nfqws_block(merged_opt, 443, stage443.profile)
        any_candidate = true
    end
    publish(s)

    -- Stage 2..N: Active Voice / Video / Screen-share RTC TCP ports discovered live
    local last_rtc_job = nil
    for idx, ep in ipairs(scan.rtc_endpoints) do
        if idx > 3 then break end
        if ep.port ~= 443 then
            local stage_rtc, job_rtc = run_multi_job(s, section_name, ep.port, {
                { kind = "rtc", host = ep.host },
            }, 3, "drtc" .. ep.port)
            last_rtc_job = job_rtc
            s.subsystems[#s.subsystems + 1] = {
                name = "rtc_" .. ep.port,
                port = ep.port,
                hosts = { ep.host },
                winner = stage_rtc.winner,
                decision = stage_rtc.decision,
                rows = stage_rtc.rows,
            }
            if stage_rtc.decision == "candidate" and stage_rtc.profile then
                merged_opt = merge_nfqws_block(merged_opt, ep.port, stage_rtc.profile)
                any_candidate = true
            end
            publish(s)
        end
    end

    -- Ensure Discord voice UDP STUN block is present if neither discord nor discord_voice has it
    if not voice_udp_ok then
        local udp_block = "--filter-udp=19294-19344,50000-65535 --dpi-desync=fake --dpi-desync-any-protocol=1 --dpi-desync-repeats=2 --dpi-desync-cutoff=d6 --dpi-desync-fake-unknown-udp=/opt/zapret/files/fake/stun.bin"
        if merged_opt == "" then merged_opt = udp_block
        else merged_opt = merged_opt .. " --new " .. udp_block end
        any_candidate = true
    end

    s.merged_strategy = merged_opt
    if any_candidate then
        s.decision = "candidate"
        s.profile = merged_opt
    end

    local applied_now = false
    local apply_deferred = false
    if s.automatic and any_candidate and s.section_enabled then
        local flows_busy = scan.voice_udp_flows > 0 or #scan.rtc_endpoints > 0
        if not flows_busy then
            local ok_ap = apply_section_strategy(section_name, merged_opt, {
                winner = s.winner or "fullauto",
                target = "discord_full",
                scanned = s.scanned,
                subsystems = s.subsystems,
            })
            applied_now = ok_ap
        else
            -- Never disrupt an active voice/screen call: defer UCI hot-swap until idle.
            apply_deferred = true
            s.apply_pending = true
        end
    end
    s.applied = applied_now
    if not applied_now then
        record_section_auto_state(section_name, {
            winner = s.winner,
            decision = s.decision,
            recommended_strategy = merged_opt,
            applied = false,
            apply_pending = apply_deferred,
            target = "discord_full",
            scanned = s.scanned,
            subsystems = s.subsystems,
        })
    end
    return last_rtc_job or job443
end

local function benchmark_youtube_full(s, section_name)
    section_name = section_name or "youtube"
    local conn_data = nil
    local ok_conn, raw_conn = pcall(run, {cli, "clash_api", "get_connections"}, "no_rtc", 2097152)
    if ok_conn then conn_data = decode(raw_conn) end
    local scan = scan_youtube_connections(conn_data, section_name)

    s.section = section_name
    s.port = 443
    s.scanned = {
        web = scan.web_host,
        cdn = scan.cdn_hosts[1],
        total_flows = scan.total_flows,
    }
    s.subsystems = {}
    s.total = 2 * 3 * 3
    s.done = 0
    publish(s)

    local res, job = run_multi_job(s, section_name, 443, {
        { kind = "youtube", host = scan.web_host },
        { kind = "youtube_cdn", host = scan.cdn_hosts[1] },
    }, 3, "yt443")

    s.rows = res.rows
    s.winner = res.winner
    s.decision = res.decision
    s.profile = res.profile
    s.subsystems = {{
        name = "youtube_443",
        port = 443,
        hosts = { scan.web_host, scan.cdn_hosts[1] },
        winner = res.winner,
        decision = res.decision,
        rows = res.rows,
    }}

    local existing_opt = uci_get(section_name, "nfqws_opt")
    local merged_opt = existing_opt
    if res.decision == "candidate" and res.profile then
        merged_opt = merge_nfqws_block(existing_opt, 443, res.profile)
    end
    s.merged_strategy = merged_opt

    local applied_now = false
    if s.automatic and res.decision == "candidate" and res.profile and s.section_enabled then
        local ok_ap = apply_section_strategy(section_name, merged_opt, {
            winner = res.winner,
            target = "youtube",
            scanned = s.scanned,
            subsystems = s.subsystems,
        })
        applied_now = ok_ap
    end
    s.applied = applied_now
    if not applied_now then
        record_section_auto_state(section_name, {
            winner = res.winner,
            decision = res.decision,
            recommended_strategy = merged_opt,
            applied = false,
            target = "youtube",
            scanned = s.scanned,
            subsystems = s.subsystems,
        })
    end
    return job
end

local function benchmark_generic_section(s, section_name)
    local conn_data = nil
    local ok_conn, raw_conn = pcall(run, {cli, "clash_api", "get_connections"}, "no_rtc", 2097152)
    if ok_conn then conn_data = decode(raw_conn) end
    local cl = uci_get(section_name, "community_lists"):lower()
    if section_name == "discord" or cl:find("discord", 1, true) then
        return benchmark_discord_full(s, section_name)
    end
    if section_name == "youtube" or cl:find("youtube", 1, true) then
        return benchmark_youtube_full(s, section_name)
    end
    local host = detect_section_probe_host(section_name, conn_data)
    check(host, "no_host")
    s.section = section_name
    s.port = 443
    s.scanned = { host = host }
    s.total = 3 * 3
    s.done = 0
    publish(s)
    local res, job = run_multi_job(s, section_name, 443, {
        { kind = "https", host = host },
    }, 3, "sec_" .. section_name)
    s.rows = res.rows
    s.winner = res.winner
    s.decision = res.decision
    s.profile = res.profile
    s.subsystems = {{
        name = "section_" .. section_name,
        port = 443,
        hosts = { host },
        winner = res.winner,
        decision = res.decision,
        rows = res.rows,
    }}
    local existing_opt = uci_get(section_name, "nfqws_opt")
    local merged_opt = (res.decision == "candidate" and res.profile)
        and merge_nfqws_block(existing_opt, 443, res.profile) or existing_opt
    s.merged_strategy = merged_opt
    local applied_now = false
    if s.automatic and res.decision == "candidate" and res.profile and s.section_enabled then
        applied_now = apply_section_strategy(section_name, merged_opt, {
            winner = res.winner,
            target = "section:" .. section_name,
            scanned = s.scanned,
            subsystems = s.subsystems,
        })
    end
    s.applied = applied_now
    if not applied_now then
        record_section_auto_state(section_name, {
            winner = res.winner,
            decision = res.decision,
            recommended_strategy = merged_opt,
            applied = false,
            target = "section:" .. section_name,
            scanned = s.scanned,
            subsystems = s.subsystems,
        })
    end
    return job
end

local function benchmark(s,job)
    local target=s.target
    local host,port=target_host(target,targets[target])
    if s.port~=port then s.history={};s.port=port end
    local section_name = target=="youtube" and "youtube" or "discord"
    local ids,available,enabled,saved_block=profiles(target,port,section_name)
    local ips=addresses(host)
    job.host,job.ips=host,ips
    s.section=section_name
    s.section_enabled=enabled
    s.saved_block=saved_block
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
    local current,_,still_enabled=profiles(target,port,section_name)
    check(ids[1]==current[1] and enabled==still_enabled,"changed")
    s.winner,s.decision=rank(s.rows)
    if s.winner then s.profile=available[s.winner] end
    if s.profile then
        s.merged_strategy = merge_nfqws_block(uci_get(section_name, "nfqws_opt"), port, s.profile)
    end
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
        s.subsystems=nil
        s.applied=false
        s.apply_pending=false
        s.done=0
        publish(s)

        local success, why, job
        if s.target == "discord_full" then
            success, why = pcall(benchmark_discord_full, s, "discord", controller)
        elseif s.target == "youtube" then
            success, why = pcall(benchmark_youtube_full, s, "youtube")
        elseif s.target == "all_auto" then
            success, why = pcall(function()
                local secs = list_zapret_sections()
                local queue_list = {}
                for _, sec in ipairs(secs) do
                    if sec.enabled and sec.dpi_autotune then
                        queue_list[#queue_list + 1] = sec.id
                    end
                end
                if #queue_list == 0 then
                    for _, sec in ipairs(secs) do
                        if sec.enabled and (sec.id == "discord" or sec.id == "youtube") then
                            queue_list[#queue_list + 1] = sec.id
                        end
                    end
                end
                check(#queue_list > 0, "no_auto_sections")
                local summary_subs = {}
                for _, sec_id in ipairs(queue_list) do
                    check(not cancelled(s), "cancelled")
                    local ok_sec = pcall(benchmark_generic_section, s, sec_id)
                    if ok_sec and type(s.subsystems) == "table" then
                        for _, sub in ipairs(s.subsystems) do
                            sub.section = sec_id
                            summary_subs[#summary_subs + 1] = sub
                        end
                    end
                end
                s.subsystems = summary_subs
            end)
        elseif s.target:sub(1, 8) == "section:" then
            local sec_id = s.target:sub(9)
            success, why = pcall(benchmark_generic_section, s, sec_id)
        else
            job = new_job(s, cycle)
            success, why = pcall(benchmark, s, job)
            cleanup(job)
            if not success and why == "ports_busy" then
                job.first = 62000 + ((job.first - 62000 + 1517) % 2800)
                success, why = pcall(benchmark, s, job)
                cleanup(job)
            end
            if success then
                s.history[#s.history + 1] = { at = os.time(), decision = s.decision, winner = s.winner, rows = s.rows }
                if #s.history > 4 then table.remove(s.history, 1) end
                summarize(s)
                if controller then
                    check(not cancelled(s), "cancelled")
                    controller.compare(s, job)
                end
            end
        end

        if not success then
            if why ~= "no_rtc" or s.cycles ~= 0 then
                error(why, 0)
            else
                -- A passive poll without a voice server is not a test round.
                cycle = cycle - 1
                s.cycle = cycle
                s.confirming = nil
            end
        end

        if s.cycles==0 or cycle<s.cycles then
            local interval=(not success or s.confirming or s.apply_pending) and 60 or s.cycles==0 and 1800 or 900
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
local function valid_target(target)
    if type(target) ~= "string" then return false end
    if targets[target] ~= nil then return true end
    local sec = target:match("^section:([A-Za-z0-9_%-]+)$")
    return sec ~= nil
end
local function start(target, mode)
    local automatic = mode == "auto"
    if endurance then
        check(target=="rtc2053" and (mode=="300" or mode=="600"),"invalid")
    else
        check(valid_target(target) and (mode=="once" or mode=="hour" or mode=="watch" or automatic),"invalid")
    end
    local lock=check(n.open(dir.."/lock","w","600"),"storage")
    check(lock:lock("tlock"),"busy")
    check(not running().running,"busy")
    local use_switch = automatic and target ~= "discord_full" and target ~= "youtube" and target ~= "all_auto" and target:sub(1, 8) ~= "section:"
    local controller = use_switch and new_controller() or nil
    local s={target=target,port=targets[target] or 443,phase="starting",running=true,started=os.time(),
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
local function cmd_apply(section_arg)
    local s = running()
    local sec = (type(section_arg) == "string" and section_arg ~= "") and section_arg or s.section
    if not sec or sec == "" then
        sec = s.target == "youtube" and "youtube" or "discord"
    end
    local sec_state = read_sections_state()[sec]
    local strat = (s.section == sec and type(s.merged_strategy) == "string" and s.merged_strategy ~= "")
        and s.merged_strategy
        or (type(sec_state) == "table" and type(sec_state.recommended_strategy) == "string" and sec_state.recommended_strategy)
        or ""
    if strat == "" and s.profile and s.port then
        strat = merge_nfqws_block(uci_get(sec, "nfqws_opt"), s.port, s.profile)
    end
    if strat == "" then
        return { ok = false, error = "no_strategy" }
    end
    local ok_ap, reason = apply_section_strategy(sec, strat, {
        winner = s.winner or (sec_state and sec_state.winner) or "manual",
        target = s.target or (sec_state and sec_state.target) or nil,
        scanned = s.scanned or (sec_state and sec_state.scanned) or nil,
        subsystems = s.subsystems or (sec_state and sec_state.subsystems) or nil,
    })
    if not ok_ap then
        return { ok = false, error = reason, section = sec }
    end
    return { ok = true, section = sec, status = reason, strategy = strat }
end
local function cmd_sections()
    local secs = list_zapret_sections()
    local states = read_sections_state()
    for _, sec in ipairs(secs) do
        sec.auto = states[sec.id] or nil
    end
    return { ok = true, sections = secs }
end
local function main()
    n.umask("077")
    if endurance then arg[1]=arg[1]:sub(6) end
    if arg[1] == "sections" then return cmd_sections() end
    if arg[1] == "apply" then return cmd_apply(arg[2]) end
    if arg[1] == "rollback" then return rollback_section_strategy(arg[2]) end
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
