#!/usr/bin/env ucode

// DNS Path Doctor: isolates WAN vs Bootstrap DNS vs Local DNS vs FakeIP collision
// vs VPN/proxy transport faults without mutating router configuration.

let fs = require("fs");
let common = require("core.common");
let core_ip = require("core.ip");
let core_url = require("core.url");
let uci_core = require("core.uci");
let constants = require("core.constants");

const CONFIG_NAME = getenv("LOGHORIZON_CONFIG_NAME") || constants.LOGHORIZON_CONFIG_NAME || "loghorizon";
const SB_DNS_INBOUND_ADDRESS = getenv("SB_DNS_INBOUND_ADDRESS") || constants.SB_DNS_INBOUND_ADDRESS || "127.0.0.42";
const SB_DNS_INBOUND_PORT = getenv("SB_DNS_INBOUND_PORT") || constants.SB_DNS_INBOUND_PORT || "53";
const SB_FAKEIP_INET4_RANGE = getenv("SB_FAKEIP_INET4_RANGE") || constants.SB_FAKEIP_INET4_RANGE || "198.18.0.0/15";
const SB_SERVICE_MIXED_INBOUND_ADDRESS = getenv("SB_SERVICE_MIXED_INBOUND_ADDRESS") || constants.SB_SERVICE_MIXED_INBOUND_ADDRESS || "127.0.0.1";
const SB_SERVICE_MIXED_INBOUND_PORT = getenv("SB_SERVICE_MIXED_INBOUND_PORT") || constants.SB_SERVICE_MIXED_INBOUND_PORT || "4534";
const DEFAULT_PROBE_DOMAIN = getenv("LOGHORIZON_DNS_DOCTOR_DOMAIN") || "connectivitycheck.gstatic.com";
const MAX_BOOTSTRAP_PROBES = 3;

let bool_option = common.bool_option;
let list_option = common.list_option;

function as_string(value) {
    return value == null ? "" : "" + value;
}

function object_or_empty(value) {
    return type(value) == "object" ? value : {};
}

function option(section, key, fallback) {
    if (fallback == null)
        fallback = "";
    let value = object_or_empty(section)[key];
    if (value == null)
        return fallback;
    if (type(value) == "array")
        return join(" ", value);
    return as_string(value);
}

function shell_quote(value) {
    return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
    let parts = [];
    for (let arg in args)
        push(parts, shell_quote(arg));
    return join(" ", parts);
}

function capture_args(args) {
    let pipe = fs.popen(command_from_args(args) + " 2>&1", "r");
    if (!pipe)
        return { code: 127, output: "" };
    let out = pipe.read("all");
    let raw = pipe.close();
    let code = int(raw);
    if (code > 255)
        code = int(code / 256);
    return { code, output: as_string(out) };
}

function parse_ipv4_u32(ip) {
    let m = match(trim(as_string(ip)), /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
    if (!m)
        return null;
    let a = int(m[1], 10);
    let b = int(m[2], 10);
    let c = int(m[3], 10);
    let d = int(m[4], 10);
    if (a > 255 || b > 255 || c > 255 || d > 255)
        return null;
    return (((a * 256 + b) * 256 + c) * 256) + d;
}

function ipv4_prefix_mask(prefix) {
    prefix = int(prefix);
    if (prefix <= 0)
        return 0;
    if (prefix >= 32)
        return 4294967295;
    let host_bits = 32 - prefix;
    let span = 1;
    for (let i = 0; i < host_bits; i++)
        span = span * 2;
    return 4294967296 - span;
}

function ipv4_network_start(u32, prefix) {
    prefix = int(prefix);
    if (prefix <= 0)
        return 0;
    if (prefix >= 32)
        return u32;
    let span = 1;
    for (let i = 0; i < (32 - prefix); i++)
        span = span * 2;
    return int(u32 / span) * span;
}

function parse_ipv4_cidr(cidr) {
    cidr = trim(as_string(cidr));
    if (cidr == "")
        return null;
    let slash = index(cidr, "/");
    let ip_part = slash >= 0 ? substr(cidr, 0, slash) : cidr;
    let prefix = 32;
    if (slash >= 0) {
        let p_str = substr(cidr, slash + 1);
        if (match(p_str, /^[0-9]+$/) == null)
            return null;
        prefix = int(p_str, 10);
        if (prefix < 0 || prefix > 32)
            return null;
    }
    let ip_num = parse_ipv4_u32(ip_part);
    if (ip_num == null)
        return null;
    let start = ipv4_network_start(ip_num, prefix);
    let span = 1;
    for (let i = 0; i < (32 - prefix); i++)
        span = span * 2;
    return {
        cidr: ip_part + "/" + prefix,
        start,
        end: start + span - 1,
        prefix,
        mask: ipv4_prefix_mask(prefix)
    };
}

function cidrs_overlap_v4(cidr_a, cidr_b) {
    let a = parse_ipv4_cidr(cidr_a);
    let b = parse_ipv4_cidr(cidr_b);
    if (!a || !b)
        return false;
    return a.start <= b.end && b.start <= a.end;
}

function ipv4_in_cidr(ip, cidr) {
    let num = parse_ipv4_u32(ip);
    let net = parse_ipv4_cidr(cidr);
    if (num == null || !net)
        return false;
    return num >= net.start && num <= net.end;
}

function check_fakeip_collision(fakeip_cidr, ip_addr_output) {
    let fake = parse_ipv4_cidr(fakeip_cidr);
    if (!fake)
        return null;

    if (ip_addr_output == null)
        ip_addr_output = capture_args([ "ip", "-4", "-o", "addr", "show" ]).output;

    for (let line in split(as_string(ip_addr_output), "\n")) {
        let m = match(line, /^[0-9]+:\s+([^\s]+)\s+inet\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+)/);
        if (!m)
            continue;
        let iface = m[1];
        let cidr = m[2];
        if (iface == "lo" || substr(cidr, 0, 4) == "127.")
            continue;
        if (cidrs_overlap_v4(cidr, fakeip_cidr))
            return iface + " (" + cidr + ") overlaps FakeIP range " + fakeip_cidr;
    }
    return null;
}

function classify_dns_output(output, exit_code, fakeip_cidr) {
    output = as_string(output);
    let lower = lc(output);
    let truncated = match(lower, /flags:[^\n]*[^a-z]tc([^a-z]|$)/) != null;
    let rcode = "";
    let status_m = match(output, /status:\s*([A-Z]+)/);
    if (status_m)
        rcode = status_m[1];

    let answers_v4 = [];
    let in_answer = false;
    for (let line in split(output, "\n")) {
        let t = trim(line);
        if (index(t, ";; ANSWER SECTION:") == 0) {
            in_answer = true;
            continue;
        }
        if (in_answer && (t == "" || substr(t, 0, 2) == ";;")) {
            in_answer = false;
            continue;
        }
        if (in_answer) {
            let am = match(t, /\sIN\s+A\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)$/);
            if (am && parse_ipv4_u32(am[1]) != null)
                push(answers_v4, am[1]);
        }
    }

    if (index(lower, "timed out") >= 0 || index(lower, "no servers could be reached") >= 0 ||
        index(lower, "connection refused") >= 0 || (int(exit_code) == 9 && rcode == "")) {
        return {
            classification: index(lower, "connection refused") >= 0 ? "refused" : "timeout",
            rcode: rcode != "" ? rcode : null,
            truncated,
            answers_v4
        };
    }

    if (rcode == "SERVFAIL")
        return { classification: "servfail", rcode, truncated, answers_v4 };
    if (rcode == "NXDOMAIN")
        return { classification: "nxdomain", rcode, truncated, answers_v4 };
    if (rcode == "REFUSED")
        return { classification: "refused", rcode, truncated, answers_v4 };
    if (truncated && length(answers_v4) == 0)
        return { classification: "truncated", rcode: rcode != "" ? rcode : "NOERROR", truncated: true, answers_v4 };

    if (rcode == "NOERROR" && length(answers_v4) > 0) {
        let mapped = false;
        if (as_string(fakeip_cidr) != "") {
            for (let ip in answers_v4)
                if (ipv4_in_cidr(ip, fakeip_cidr))
                    mapped = true;
        }
        return {
            classification: mapped ? "fakeip_mapped" : "ok",
            rcode,
            truncated,
            answers_v4
        };
    }

    return {
        classification: int(exit_code) == 0 ? "malformed" : "timeout",
        rcode: rcode != "" ? rcode : null,
        truncated,
        answers_v4
    };
}

function probe_dns_server(host, port, domain, fakeip_cidr) {
    let args = [ "dig", "@" + as_string(host), "-p", as_string(port || "53"),
        as_string(domain || DEFAULT_PROBE_DOMAIN), "A", "+tries=1", "+time=2", "+noall", "+comments", "+answer" ];
    let res = capture_args(args);
    let parsed = classify_dns_output(res.output, res.code, fakeip_cidr);
    let tcp_fallback_ok = null;

    if (parsed.classification == "truncated") {
        let tcp_args = [ "dig", "+tcp", "@" + as_string(host), "-p", as_string(port || "53"),
            as_string(domain || DEFAULT_PROBE_DOMAIN), "A", "+tries=1", "+time=2", "+noall", "+comments", "+answer" ];
        let tcp_res = capture_args(tcp_args);
        let tcp_parsed = classify_dns_output(tcp_res.output, tcp_res.code, fakeip_cidr);
        tcp_fallback_ok = (tcp_parsed.classification == "ok" || tcp_parsed.classification == "fakeip_mapped");
        if (tcp_fallback_ok) {
            parsed = tcp_parsed;
            parsed.truncated = true;
        }
    }

    return {
        target: as_string(host) + ":" + as_string(port || "53"),
        domain: as_string(domain || DEFAULT_PROBE_DOMAIN),
        classification: parsed.classification,
        rcode: parsed.rcode,
        truncated: parsed.truncated,
        tcp_fallback_ok,
        answers_v4: parsed.answers_v4
    };
}

function query_param(url, key) {
    let q = index(url, "?");
    if (q < 0)
        return "";
    let query = substr(url, q + 1);
    let hash = index(query, "#");
    if (hash >= 0)
        query = substr(query, 0, hash);
    for (let pair in split(query, "&")) {
        let eq = index(pair, "=");
        if (eq > 0 && substr(pair, 0, eq) == key)
            return substr(pair, eq + 1);
    }
    return "";
}

function parse_bootstrap_target(raw) {
    let trimmed = trim(as_string(raw));
    if (trimmed == "")
        return { kind: "invalid", server: trimmed, host: "", port: "", detail: "empty bootstrap server" };

    if (core_ip.valid_ipv4(trimmed) || core_ip.valid_ipv6(trimmed))
        return { kind: "udp", server: trimmed, host: trimmed, port: "53", detail: "UDP DNS" };

    let host_port = match(trimmed, /^([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]{1,5})$/);
    if (host_port && core_ip.valid_ipv4(host_port[1]))
        return { kind: "udp", server: trimmed, host: host_port[1], port: host_port[2], detail: "UDP DNS" };

    let scheme = lc(core_url.scheme(trimmed));
    let host = core_url.host(trimmed);
    let port = core_url.port(trimmed);
    let pinned = query_param(trimmed, "address");

    let target_ip = "";
    if (pinned != "" && (core_ip.valid_ipv4(pinned) || core_ip.valid_ipv6(pinned)))
        target_ip = pinned;
    else if (host != "" && (core_ip.valid_ipv4(host) || core_ip.valid_ipv6(host)))
        target_ip = host;

    if (target_ip == "") {
        return {
            kind: "invalid",
            server: trimmed,
            host,
            port: port || "",
            detail: "requires static IP (hostname bootstrap depends on DNS)"
        };
    }

    if (scheme == "https" || scheme == "doh" || scheme == "h3") {
        return {
            kind: "tcp",
            server: trimmed,
            host: target_ip,
            port: port != "" ? port : "443",
            detail: "DoH pinned IP"
        };
    }
    if (scheme == "tls" || scheme == "dot" || scheme == "quic" || scheme == "doq") {
        return {
            kind: "tcp",
            server: trimmed,
            host: target_ip,
            port: port != "" ? port : "853",
            detail: "DoT/DoQ pinned IP"
        };
    }
    if (scheme == "tcp") {
        return {
            kind: "tcp",
            server: trimmed,
            host: target_ip,
            port: port != "" ? port : "53",
            detail: "TCP DNS"
        };
    }

    return {
        kind: "udp",
        server: trimmed,
        host: target_ip,
        port: port != "" ? port : "53",
        detail: "UDP DNS"
    };
}

function tcp_port_reachable(host, port) {
    let addr = core_ip.valid_ipv6(host) ? "[" + host + "]" : as_string(host);
    let scheme = (as_string(port) == "80" || as_string(port) == "53") ? "http" : "https";
    let c = capture_args([ "curl", "--noproxy", "*", "-s", "-o", "/dev/null", "-w", "%{num_connects}",
        "--connect-timeout", "2", "--max-time", "2", scheme + "://" + addr + ":" + as_string(port) + "/" ]);
    let connects = int(trim(c.output), 10);
    return connects > 0 || c.code == 0 || c.code == 35 || c.code == 51 || c.code == 52 || c.code == 56 || c.code == 60;
}

function probe_bootstrap_servers(servers, fakeip_cidr) {
    let results = [];
    let count = 0;
    for (let raw in servers) {
        if (count >= MAX_BOOTSTRAP_PROBES)
            break;
        count++;
        let target = parse_bootstrap_target(raw);
        if (target.kind == "udp") {
            let obs = probe_dns_server(target.host, target.port, DEFAULT_PROBE_DOMAIN, fakeip_cidr);
            let fakeip_loop = obs.classification == "fakeip_mapped";
            let ok = obs.classification == "ok";
            push(results, {
                server: target.server,
                kind: "udp",
                reachable: ok || fakeip_loop,
                fakeip_loop,
                classification: obs.classification,
                detail: fakeip_loop
                    ? "returned FakeIP address (" + join(", ", obs.answers_v4) + ")"
                    : (ok ? "UDP A reply OK" : obs.classification)
            });
        }
        else if (target.kind == "tcp") {
            let ok = tcp_port_reachable(target.host, target.port);
            push(results, {
                server: target.server,
                kind: "tcp",
                reachable: ok,
                fakeip_loop: false,
                classification: ok ? "ok" : "timeout",
                detail: ok
                    ? "TCP " + target.host + ":" + target.port + " reachable"
                    : "TCP " + target.host + ":" + target.port + " unreachable"
            });
        }
        else {
            push(results, {
                server: target.server,
                kind: "invalid",
                reachable: false,
                fakeip_loop: false,
                classification: "requires_static_ip",
                detail: target.detail
            });
        }
    }
    return results;
}

function probe_wan_direct() {
    let route = capture_args([ "ip", "-4", "route", "show", "default" ]);
    if (route.code == 0 && trim(route.output) == "")
        return false;

    for (let target in [
        [ "1.1.1.1", "443" ],
        [ "8.8.8.8", "443" ],
        [ "77.88.8.8", "53" ]
    ]) {
        if (tcp_port_reachable(target[0], target[1]))
            return true;
    }

    let c = capture_args([ "curl", "--noproxy", "*", "-sS", "-o", "/dev/null",
        "--connect-timeout", "2", "--max-time", "3", "http://connectivitycheck.gstatic.com/generate_204" ]);
    return c.code == 0;
}

function has_enabled_tunnel_sections(sections) {
    for (let sec in sections) {
        sec = object_or_empty(sec);
        if (!bool_option(sec, "enabled", true))
            continue;
        let act = option(sec, "action", "");
        if (act == "connection" || act == "proxy" || act == "outbound" || act == "vpn")
            return true;
    }
    return false;
}

function probe_proxy_fault(sections) {
    if (!has_enabled_tunnel_sections(sections))
        return { checked: false, fault: false, detail: "no_tunnel_sections" };

    let proxy_url = "socks5h://" + SB_SERVICE_MIXED_INBOUND_ADDRESS + ":" + SB_SERVICE_MIXED_INBOUND_PORT;
    let c = capture_args([ "curl", "-sS", "-o", "/dev/null", "-w", "%{http_code}",
        "--proxy", proxy_url, "--connect-timeout", "3", "--max-time", "5",
        "https://connectivitycheck.gstatic.com/generate_204" ]);
    let ok = c.code == 0 && (trim(c.output) == "204" || trim(c.output) == "200");
    return {
        checked: true,
        fault: !ok,
        detail: ok ? "ok" : ("proxy_probe_failed_rc_" + c.code)
    };
}

function is_healthy_dns_obs(obs) {
    if (type(obs) != "object")
        return false;
    return obs.classification == "ok" || obs.classification == "fakeip_mapped";
}

function classify_verdict(input) {
    input = object_or_empty(input);
    let wan_ok = input.wan_ok === true;
    let core_running = input.core_running === true;
    let local_dns = type(input.local_dns) == "object" ? input.local_dns : null;
    let dnsmasq_dns = type(input.dnsmasq_dns) == "object" ? input.dnsmasq_dns : null;
    let bootstrap_probes = type(input.bootstrap_probes) == "array" ? input.bootstrap_probes : [];
    let fakeip_collision = as_string(input.fakeip_collision);
    let proxy_fault = input.proxy_fault === true;

    let bootstrap_fakeip_loop = false;
    let testable_bootstrap = 0;
    let reachable_bootstrap = 0;
    for (let b in bootstrap_probes) {
        b = object_or_empty(b);
        if (b.fakeip_loop === true)
            bootstrap_fakeip_loop = true;
        if (b.kind != "invalid") {
            testable_bootstrap++;
            if (b.reachable === true)
                reachable_bootstrap++;
        }
    }

    let all_bootstrap_failed = testable_bootstrap > 0 && reachable_bootstrap == 0;
    let local_failed = local_dns != null && !is_healthy_dns_obs(local_dns);
    let dnsmasq_failed = dnsmasq_dns != null && !is_healthy_dns_obs(dnsmasq_dns);

    let verdict = "healthy";
    let summary_ru = "Локальный DNS, Bootstrap DNS, FakeIP и туннель работают штатно.";
    let summary_en = "Local DNS, Bootstrap DNS, FakeIP and tunnel checks passed.";
    let hint_ru = "Нарушений на DNS-пути и в прокси не обнаружено.";
    let hint_en = "No DNS path or proxy transport faults detected.";

    if (!wan_ok) {
        verdict = "wan_down";
        summary_ru = "Нет выхода в интернет (WAN недоступен); сбои DNS и VPN вторичны.";
        summary_en = "WAN is offline; DNS and VPN failures are suppressed.";
        hint_ru = "Проверь кабель, PPPoE/DHCP на WAN и связь у провайдера.";
        hint_en = "Check WAN cable, PPPoE/DHCP lease, and ISP connectivity.";
    }
    else if (bootstrap_fakeip_loop || fakeip_collision != "") {
        verdict = "fakeip_loop_or_collision";
        summary_ru = "Обнаружена петля FakeIP в Bootstrap DNS или коллизия подсети 198.18.0.0/15.";
        summary_en = "FakeIP loop on Bootstrap DNS or 198.18.0.0/15 subnet collision detected.";
        hint_ru = "Укажи Bootstrap DNS по прямому IP (например 77.88.8.8 или DoH с ?address=) и убери пересечение подсети с 198.18.0.0/15.";
        hint_en = "Configure Bootstrap DNS using a direct IP and resolve any 198.18.0.0/15 interface subnet overlap.";
    }
    else if (all_bootstrap_failed) {
        verdict = "bootstrap_unreachable";
        summary_ru = "Все Bootstrap DNS серверы недоступны — невозможно разрешать адреса DNS и VPN-серверов.";
        summary_en = "All configured Bootstrap DNS servers are unreachable.";
        hint_ru = "Смени Bootstrap DNS в настройках (например на 77.88.8.8 или защищённый DoH с pinned IP).";
        hint_en = "Switch Bootstrap DNS in settings (e.g. 77.88.8.8 or protected DoH with a pinned IP).";
    }
    else if (!core_running || local_failed || dnsmasq_failed) {
        verdict = "local_dns_fault";
        summary_ru = !core_running
            ? "Служба sing-box остановлена, локальный DNS недоступен."
            : (local_failed
                ? "Сломан локальный DNS sing-box (127.0.0.42) — проблема именно в DNS, не в VPN."
                : "sing-box DNS отвечает, но dnsmasq (127.0.0.1:53) не отдаёт ответы клиентам LAN.");
        summary_en = !core_running
            ? "sing-box is not running; local DNS path is unavailable."
            : (local_failed
                ? "Local sing-box DNS (127.0.0.42) is failing independently of VPN tunnels."
                : "sing-box DNS works, but dnsmasq (127.0.0.1:53) is failing for LAN clients.");
        hint_ru = "Проверь DNS-сервер в настройках logIn (или отключи DNS через умерший VPN-выход). При полной потере сети нажми «Вернуть прямой интернет».";
        hint_en = "Check upstream DNS (or disable DNS detour through a dead VPN). Use 'Restore native internet' if LAN lost connectivity.";
    }
    else if (proxy_fault) {
        verdict = "proxy_only_fault";
        summary_ru = "DNS и прямой WAN работают исправно — проблема изолирована в VPN/прокси-туннеле.";
        summary_en = "Local DNS and direct WAN are healthy; fault is isolated to the VPN/proxy tunnel.";
        hint_ru = "Проверь доступность VPS/подписки или переключи сервер на Дашборде; DNS чинить не нужно.";
        hint_en = "Check your VPS/subscription server or switch nodes on the Dashboard; DNS is healthy.";
    }

    return {
        ok: true,
        verdict,
        summary_ru,
        summary_en,
        hint_ru,
        hint_en,
        wan_ok,
        core_running,
        local_dns,
        dnsmasq_dns,
        bootstrap_probes,
        fakeip_cidr_collision: fakeip_collision != "",
        fakeip_collision: fakeip_collision != "" ? fakeip_collision : null,
        bootstrap_fakeip_loop,
        proxy_fault
    };
}

function sing_box_running() {
    let pid = trim(capture_args([ "pidof", "sing-box" ]).output);
    return pid != "";
}

function run_audit() {
    let settings = object_or_empty(uci_core.get_all(CONFIG_NAME, "settings"));
    let sections = uci_core.section_objects(CONFIG_NAME, "section");
    let bootstrap_servers = list_option(settings, "bootstrap_dns_server");
    if (length(bootstrap_servers) == 0)
        bootstrap_servers = [ "77.88.8.8" ];

    let wan_ok = probe_wan_direct();
    let core_running = sing_box_running();
    let local_dns = core_running ? probe_dns_server(SB_DNS_INBOUND_ADDRESS, SB_DNS_INBOUND_PORT, DEFAULT_PROBE_DOMAIN, SB_FAKEIP_INET4_RANGE) : null;
    let dnsmasq_dns = probe_dns_server("127.0.0.1", "53", DEFAULT_PROBE_DOMAIN, SB_FAKEIP_INET4_RANGE);
    let bootstrap_probes = wan_ok ? probe_bootstrap_servers(bootstrap_servers, SB_FAKEIP_INET4_RANGE) : [];
    let fakeip_collision = check_fakeip_collision(SB_FAKEIP_INET4_RANGE, null);
    let proxy_check = (wan_ok && core_running) ? probe_proxy_fault(sections) : { checked: false, fault: false, detail: "skipped" };

    let report = classify_verdict({
        wan_ok,
        core_running,
        local_dns,
        dnsmasq_dns,
        bootstrap_probes,
        fakeip_collision,
        proxy_fault: proxy_check.fault
    });
    report.proxy_detail = proxy_check.detail;
    report.ts = time();
    return report;
}

if (sourcepath(1) != null && sourcepath(1) != "")
    return {
        parse_ipv4_cidr,
        cidrs_overlap_v4,
        ipv4_in_cidr,
        check_fakeip_collision,
        classify_dns_output,
        parse_bootstrap_target,
        classify_verdict,
        run_audit
    };

let mode = ARGV[0] || "run";

if (mode == "run") {
    common.write_json(run_audit());
    exit(0);
}
else if (mode == "classify-fixture") {
    let data = common.read_json_file(ARGV[1]);
    common.write_json(classify_verdict(data));
    exit(0);
}
else if (mode == "check-collision-fixture") {
    let text = fs.readfile(ARGV[2]) || "";
    let collision = check_fakeip_collision(ARGV[1] || SB_FAKEIP_INET4_RANGE, text);
    common.write_json({ collision });
    exit(0);
}
else if (mode == "classify-dns-fixture") {
    let text = fs.readfile(ARGV[3]) || "";
    common.write_json(classify_dns_output(text, int(ARGV[1] || "0"), ARGV[2] || SB_FAKEIP_INET4_RANGE));
    exit(0);
}
else if (mode == "parse-bootstrap") {
    common.write_json(parse_bootstrap_target(ARGV[1] || ""));
    exit(0);
}
else {
    warn("Usage: diagnostics/dns_doctor.uc <run|classify-fixture|check-collision-fixture|classify-dns-fixture|parse-bootstrap> ...\n");
    exit(1);
}
