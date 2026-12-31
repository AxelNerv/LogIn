#!/usr/bin/env ucode
// Smart Detect (16 KB stall / TSPU block detector).
// Watches Clash API direct-out connections for 12-36 KB stalls, verifies
// direct vs target proxy with a WAN canary guard, and hot-reloads a local
// sing-box rule-set without restarting the service.

let fs = require("fs");
let common = require("core.common");
let constants = require("core.constants");
let uci_core = require("core.uci");
let domain_mod = require("config.domain");
let connections = require("config.connections");
let runtime_constants = require("singbox.constants");

let as_string = common.as_string;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;
let option = common.option;
let bool_option = common.bool_option;
let int_option = common.int_option;
let list_option = common.list_option;

const CONFIG_NAME = constants.LOGHORIZON_CONFIG_NAME;
const RUNTIME_STATE_DIR = getenv("LOGHORIZON_RUNTIME_STATE_DIR") || "/var/run/loghorizon";
const PERSISTENT_FILE = getenv("LOGHORIZON_SMART_DETECT_FILE") || "/etc/loghorizon/smart-detect.json";
const STATE_FILE = getenv("LOGHORIZON_SMART_DETECT_STATE_FILE") || (RUNTIME_STATE_DIR + "/smart-detect-state.json");
const LOCK_DIR = getenv("LOGHORIZON_SMART_DETECT_LOCK_DIR") || (RUNTIME_STATE_DIR + "/smart-detect.lock");
const CANARY_URL = getenv("LOGHORIZON_SMART_DETECT_CANARY_URL") || "https://connectivitycheck.gstatic.com/generate_204";

const RULESET_TAG = "smart-detect-ruleset";
const PROBE_INBOUND_TAG = "smart-detect-probe-in";
const PROBE_LISTEN_ADDRESS = "127.0.0.1";
const PROBE_LISTEN_PORT = int(getenv("LOGHORIZON_SMART_DETECT_PROBE_PORT") || "4540");

const STALL_MIN_BYTES = 10240;
const STALL_MAX_BYTES = 36864;
const PROBE_PASS_BYTES = 40960;
const STALL_MIN_AGE_SECS = 5;
const ZERO_BYTE_MIN_AGE_SECS = 8;
const COOLDOWN_SECS = 300;
const MAX_PROBES_PER_TICK = 3;
const MAX_TRACKED_CONNS = 256;
const MAX_EVENTS = 30;
const MAX_SUGGESTIONS = 32;

const TWO_LEVEL_TLDS = {
    "co.uk": true, "org.uk": true, "ac.uk": true, "gov.uk": true,
    "com.ru": true, "net.ru": true, "org.ru": true, "pp.ru": true,
    "spb.ru": true, "msk.ru": true, "com.ua": true, "org.ua": true,
    "net.ua": true, "com.tr": true, "com.br": true, "com.au": true,
    "co.jp": true, "co.kr": true, "co.nz": true, "co.za": true,
    "co.in": true, "com.cn": true, "com.tw": true, "com.hk": true,
    "com.sg": true, "com.mx": true, "com.ar": true, "com.pl": true
};

// Shared multi-tenant hosting, CDN, gaming, and real-time voice/video suffixes:
// keep exact host instead of collapsing to apex so latency-sensitive traffic is never hijacked.
const SHARED_HOST_SUFFIXES = {
    "github.io": true, "githubusercontent.com": true,
    "pages.dev": true, "workers.dev": true, "r2.dev": true,
    "netlify.app": true, "vercel.app": true,
    "amazonaws.com": true, "cloudfront.net": true,
    "googleusercontent.com": true, "appspot.com": true,
    "azurewebsites.net": true, "herokuapp.com": true,
    "firebaseapp.com": true, "web.app": true,
    "fly.dev": true, "onrender.com": true,
    "trycloudflare.com": true, "ngrok-free.app": true,
    "cloudflare.com": true, "cloudflare.net": true,
    "akamaized.net": true, "fastly.net": true,
    "steamserver.net": true, "steamstatic.com": true,
    "discord.gg": true, "discord.media": true, "discordapp.net": true,
    "googlevideo.com": true
};

const LOCAL_TLDS = {
    "lan": true, "local": true, "localhost": true,
    "internal": true, "arpa": true, "invalid": true
};

function shell_quote(value) {
    return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function parent_dir(path) {
    let idx = rindex(as_string(path), "/");
    return idx > 0 ? substr(path, 0, idx) : "";
}

function ensure_dir(path, mode) {
    if (!path || fs.stat(path))
        return true;
    let p = parent_dir(path);
    if (p && !fs.stat(p))
        ensure_dir(p, mode || 0755);
    return fs.mkdir(path, mode || 0755) || fs.stat(path) != null;
}

function write_atomic_if_changed(path, value, mode) {
    let data = sprintf("%J\n", value);
    let existing = fs.readfile(path);
    if (existing === data)
        return true;

    let dir = parent_dir(path);
    if (dir && !ensure_dir(dir, 0755))
        return false;

    let tmp = sprintf("%s.%d.%d.tmp", path, clock()[0], clock()[1]);
    let f = fs.open(tmp, "w", mode || 0600);
    if (!f)
        return false;
    let written = f.write(data);
    let ok = f.close() && written == length(data);
    if (ok && fs.rename(tmp, path))
        return true;
    fs.unlink(tmp);
    return false;
}

function log_msg(message, level) {
    let tag = level || "info";
    system([ "logger", "-t", "loghorizon", "[" + tag + "] SmartDetect: " + as_string(message) ]);
}

function acquire_lock() {
    ensure_dir(parent_dir(LOCK_DIR), 0755);
    if (fs.mkdir(LOCK_DIR, 0700))
        return true;
    let st = fs.stat(LOCK_DIR);
    if (st && time() - st.mtime > 90) {
        fs.rmdir(LOCK_DIR);
        return fs.mkdir(LOCK_DIR, 0700);
    }
    return false;
}

function release_lock() {
    fs.rmdir(LOCK_DIR);
}

function with_lock(fn) {
    let rc = 1;
    let err = null;
    try {
        rc = fn();
    }
    catch (e) {
        err = e;
    }
    release_lock();
    if (err != null)
        die(err);
    return rc;
}

function normalize_host(raw) {
    let s = trim(as_string(raw));
    if (s == "" || length(s) > 253)
        return null;
    if (index(s, "\x00") >= 0 || match(s, /[\r\n\t \/?#:@\\]/))
        return null;
    s = replace(s, /\.+$/, "");
    let ascii = domain_mod.suffix_to_ascii(s);
    if (!ascii || index(ascii, ".") < 0)
        return null;
    if (match(ascii, /^[0-9.]+$/))
        return null;
    let labels = split(ascii, ".");
    let tld = labels[length(labels) - 1];
    if (LOCAL_TLDS[tld])
        return null;
    return ascii;
}

function registrable_domain(host) {
    let labels = split(host, ".");
    let n = length(labels);
    if (n <= 2)
        return { domain: host, exact: false };
    let last2 = labels[n - 2] + "." + labels[n - 1];
    if (SHARED_HOST_SUFFIXES[last2])
        return { domain: host, exact: true };
    if (TWO_LEVEL_TLDS[last2]) {
        if (n == 3)
            return { domain: host, exact: false };
        let last3 = labels[n - 3] + "." + last2;
        return { domain: last3, exact: false };
    }
    return { domain: last2, exact: false };
}

function host_matches_suffix(host, suffix) {
    if (host == suffix)
        return true;
    let tail = "." + suffix;
    return length(host) > length(tail) && substr(host, length(host) - length(tail)) == tail;
}

function load_settings() {
    return object_or_empty(uci_core.get_all(CONFIG_NAME, "settings"));
}

function load_sections() {
    return array_or_empty(uci_core.section_objects(CONFIG_NAME, "section"));
}

function section_enabled(section) {
    return bool_option(section, "enabled", true);
}

function section_is_eligible_target(section) {
    if (!section_enabled(section))
        return false;
    let action = option(section, "action", "");
    if (!connections.is_connections_action(action))
        return false;
    if (length(list_option(section, "source_ip_cidr")) > 0 || option(section, "source_ip_cidr", "") != "")
        return false;
    return true;
}

function resolve_target(settings, sections) {
    let configured = trim(option(settings, "smart_detect_target", ""));
    if (configured != "") {
        for (let s in sections) {
            if (as_string(s[".name"]) == configured && section_is_eligible_target(s))
                return configured;
        }
        return "";
    }
    for (let s in sections) {
        if (section_is_eligible_target(s))
            return as_string(s[".name"]);
    }
    return "";
}

function section_explicit_domains(section) {
    let out = [];
    for (let key in [ "domain", "domain_suffix" ]) {
        let raw = object_or_empty(section)[key];
        let items = type(raw) == "array" ? raw : split(as_string(raw), /[\r\n, \t]+/);
        for (let item in items) {
            item = trim(as_string(item));
            if (item == "")
                continue;
            let exact = false;
            if (substr(item, 0, 5) == "full:") {
                exact = true;
                item = substr(item, 5);
            }
            let h = normalize_host(item);
            if (h)
                push(out, { host: h, exact });
        }
    }
    return out;
}

function collect_exclusion_domains(sections, target_name) {
    let protected_exact = {};
    let protected_suffix = [];
    let already_target = [];

    for (let s in sections) {
        if (!section_enabled(s))
            continue;
        let name = as_string(s[".name"]);
        let action = option(s, "action", "");
        let doms = section_explicit_domains(s);
        let is_non_tunnel = (action == "bypass" || action == "block" ||
            action == "zapret" || action == "zapret2" || action == "byedpi" || action == "dns");

        for (let d in doms) {
            if (is_non_tunnel) {
                if (d.exact)
                    protected_exact[d.host] = true;
                else
                    push(protected_suffix, d.host);
            }
            else if (name == target_name) {
                push(already_target, d);
            }
        }
    }
    return { protected_exact, protected_suffix, already_target };
}

function host_is_excluded(host, excl) {
    if (excl.protected_exact[host])
        return "protected_rule";
    for (let s in excl.protected_suffix)
        if (host_matches_suffix(host, s))
            return "protected_rule";
    for (let t in excl.already_target) {
        if (t.exact ? (host == t.host) : host_matches_suffix(host, t.host))
            return "already_in_target";
    }
    return "";
}

function choose_rule_entry(host, excl) {
    let reg = registrable_domain(host);
    if (reg.exact || reg.domain == host)
        return { domain: host, exact: reg.exact };

    // Avoid expanding to registrable domain if a sibling subdomain is explicitly protected.
    for (let pe in keys(excl.protected_exact))
        if (host_matches_suffix(pe, reg.domain))
            return { domain: host, exact: true };
    for (let ps in excl.protected_suffix)
        if (host_matches_suffix(ps, reg.domain) || host_matches_suffix(reg.domain, ps))
            return { domain: host, exact: true };
    return reg;
}

function load_persistent() {
    let raw = common.read_json_file(PERSISTENT_FILE);
    let entries = [];
    if (type(raw) == "object" && type(raw.entries) == "array") {
        let seen = {};
        for (let e in raw.entries) {
            if (type(e) != "object")
                continue;
            let d = normalize_host(e.domain);
            if (!d || seen[d])
                continue;
            seen[d] = true;
            push(entries, {
                domain: d,
                exact: !!e.exact,
                added_at: int(e.added_at || 0),
                reason: as_string(e.reason || "stall_16k"),
                source_host: normalize_host(e.source_host) || d
            });
        }
    }
    return { version: 1, entries };
}

function load_state() {
    let raw = common.read_json_file(STATE_FILE);
    if (type(raw) != "object")
        raw = {};
    return {
        tracked: type(raw.tracked) == "object" ? raw.tracked : {},
        cooldowns: type(raw.cooldowns) == "object" ? raw.cooldowns : {},
        recent_adds: type(raw.recent_adds) == "array" ? raw.recent_adds : [],
        suggestions: type(raw.suggestions) == "array" ? raw.suggestions : [],
        events: type(raw.events) == "array" ? raw.events : [],
        last_tick: int(raw.last_tick || 0)
    };
}

function save_state(state) {
    return write_atomic_if_changed(STATE_FILE, state, 0600);
}

function ruleset_payload(entries) {
    let exact_list = [];
    let suffix_list = [];
    for (let e in entries) {
        if (e.exact)
            push(exact_list, e.domain);
        else
            push(suffix_list, e.domain);
    }
    if (length(exact_list) == 0 && length(suffix_list) == 0)
        return { version: 3, rules: [] };
    let rule = {};
    if (length(exact_list) > 0)
        rule.domain = exact_list;
    if (length(suffix_list) > 0)
        rule.domain_suffix = suffix_list;
    return { version: 3, rules: [ rule ] };
}

function resolve_ruleset_folder(settings) {
    let env_folder = getenv("TMP_RULESET_FOLDER");
    if (env_folder)
        return env_folder;
    let cfg_path = option(settings, "config_path", "/etc/sing-box/config.json");
    if (fs.stat(cfg_path + ".rulesets"))
        return cfg_path + ".rulesets";
    return constants.TMP_RULESET_FOLDER;
}

function ruleset_path(folder) {
    return as_string(folder) + "/" + RULESET_TAG + ".json";
}

function materialize(folder, entries) {
    return write_atomic_if_changed(ruleset_path(folder), ruleset_payload(entries), 0644);
}

function persist_and_reload(folder, data) {
    if (!write_atomic_if_changed(PERSISTENT_FILE, data, 0600))
        return false;
    return materialize(folder, data.entries);
}

function record_event(state, event) {
    unshift(state.events, event);
    if (length(state.events) > MAX_EVENTS)
        state.events = slice(state.events, 0, MAX_EVENTS);
}

function entry_covers_host(entries, host) {
    for (let e in entries) {
        if (e.exact ? (host == e.domain) : host_matches_suffix(host, e.domain))
            return e;
    }
    return null;
}

function install(config, settings, sections, folder) {
    if (!bool_option(settings, "smart_detect_enabled", false))
        return true;

    let target = resolve_target(settings, sections);
    if (target == "")
        return true;

    let data = load_persistent();
    if (!materialize(folder, data.entries))
        return false;

    let out_tag = runtime_constants.outbound_tag(target);
    let path = ruleset_path(folder);
    push(config.route.rule_set, {
        type: "local",
        tag: RULESET_TAG,
        format: "source",
        path
    });
    push(config.route.rules, {
        action: "route",
        inbound: [ runtime_constants.TPROXY_INBOUND_TAG, runtime_constants.TPROXY_INBOUND6_TAG ],
        rule_set: RULESET_TAG,
        outbound: out_tag
    });
    push(config.dns.rules, {
        action: "route",
        rule_set: RULESET_TAG,
        server: runtime_constants.FAKEIP_DNS_SERVER_TAG,
        rewrite_ttl: int_option(settings, "dns_rewrite_ttl", "60")
    });
    push(config.inbounds, {
        type: "mixed",
        tag: PROBE_INBOUND_TAG,
        listen: PROBE_LISTEN_ADDRESS,
        listen_port: PROBE_LISTEN_PORT
    });
    push(config.route.rules, {
        action: "route",
        inbound: PROBE_INBOUND_TAG,
        outbound: out_tag
    });
    return true;
}

function clash_api_endpoint(settings) {
    let env_url = getenv("LOGHORIZON_CLASH_API_URL");
    if (env_url)
        return { url: env_url, secret: getenv("LOGHORIZON_CLASH_API_SECRET") || "" };

    let cfg_path = option(settings, "config_path", "/etc/sing-box/config.json");
    let cfg = common.read_json_file(cfg_path);
    let api = object_or_empty(object_or_empty(cfg).experimental).clash_api;
    if (type(api) != "object" || !api.external_controller)
        return { url: "http://127.0.0.1:9090", secret: "" };
    let ctrl = as_string(api.external_controller);
    if (substr(ctrl, 0, 8) == "0.0.0.0:")
        ctrl = "127.0.0.1:" + substr(ctrl, 8);
    return { url: "http://" + ctrl, secret: as_string(api.secret || "") };
}

function probe_proxy_endpoint(settings) {
    let env_proxy = getenv("LOGHORIZON_SMART_DETECT_PROXY");
    if (env_proxy)
        return env_proxy;
    let cfg_path = option(settings, "config_path", "/etc/sing-box/config.json");
    let cfg = common.read_json_file(cfg_path);
    for (let inb in array_or_empty(object_or_empty(cfg).inbounds)) {
        if (type(inb) == "object" && inb.tag == PROBE_INBOUND_TAG && inb.listen && inb.listen_port)
            return "http://" + as_string(inb.listen) + ":" + as_string(inb.listen_port);
    }
    return "http://" + PROBE_LISTEN_ADDRESS + ":" + PROBE_LISTEN_PORT;
}

function fetch_clash_connections(settings) {
    let ep = clash_api_endpoint(settings);
    let args = [ "curl", "-q", "-sS", "--noproxy", "*", "--connect-timeout", "2", "-m", "3" ];
    if (ep.secret != "") {
        push(args, "-H");
        push(args, "Authorization: Bearer " + ep.secret);
    }
    push(args, ep.url + "/connections");

    let quoted = [];
    for (let a in args)
        push(quoted, shell_quote(a));
    let pipe = fs.popen(join(" ", quoted) + " 2>/dev/null", "r");
    if (!pipe)
        return null;
    let raw = pipe.read("all");
    if (pipe.close() != 0 || !raw)
        return null;
    try {
        let parsed = json(raw);
        return type(parsed) == "object" && type(parsed.connections) == "array" ? parsed.connections : null;
    }
    catch (e) {
        return null;
    }
}

function parse_iso_epoch(raw) {
    let m = match(as_string(raw), /^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})/);
    if (!m)
        return 0;
    let pipe = fs.popen("date -u -d " + shell_quote(m[1] + "-" + m[2] + "-" + m[3] + " " + m[4] + ":" + m[5] + ":" + m[6]) + " +%s 2>/dev/null", "r");
    if (!pipe)
        return 0;
    let out = trim(pipe.read("all") || "");
    return pipe.close() == 0 && match(out, /^[0-9]+$/) ? int(out) : 0;
}

function collect_stall_suspects(conns, state, now, entries, excl) {
    let active_ids = {};
    let suspects = [];
    let suspect_hosts = {};

    for (let c in conns) {
        if (type(c) != "object" || !c.id)
            continue;
        let id = as_string(c.id);
        let meta = object_or_empty(c.metadata);
        let chains = array_or_empty(c.chains);
        if (index(chains, runtime_constants.DIRECT_OUTBOUND_TAG) < 0)
            continue;
        if (lc(as_string(meta.network)) != "tcp" || as_string(meta.destinationPort) != "443")
            continue;

        let host = normalize_host(meta.host);
        if (!host)
            continue;
        if (entry_covers_host(entries, host) || host_is_excluded(host, excl) != "")
            continue;

        active_ids[id] = true;
        let dl = int(c.download || 0);
        let prev = state.tracked[id];
        let first_seen = prev ? int(prev.first_seen || now) : now;
        if (!prev && c.start) {
            let parsed = parse_iso_epoch(c.start);
            if (parsed > 0 && parsed <= now)
                first_seen = parsed;
        }
        let stagnant = prev && dl == int(prev.download || 0) ? int(prev.stagnant || 0) + 1 : 0;
        state.tracked[id] = { host, download: dl, first_seen, last_seen: now, stagnant };

        let age = now - first_seen;
        let is_16k_stall = (dl >= STALL_MIN_BYTES && dl <= STALL_MAX_BYTES) &&
            (age >= STALL_MIN_AGE_SECS || stagnant >= 1);
        let is_zero_stall = (dl == 0 && age >= ZERO_BYTE_MIN_AGE_SECS);

        if ((is_16k_stall || is_zero_stall) && !suspect_hosts[host]) {
            suspect_hosts[host] = true;
            push(suspects, {
                host,
                reason: is_16k_stall ? "stall_16k" : "direct_stall",
                download: dl,
                age
            });
        }
    }

    // Prune closed connections and enforce bounded map size.
    let kept = {};
    let count = 0;
    for (let id, rec in state.tracked) {
        if (active_ids[id] && count < MAX_TRACKED_CONNS) {
            kept[id] = rec;
            count++;
        }
    }
    state.tracked = kept;
    return suspects;
}

function wan_canary_ok() {
    let cmd = "curl -q -sS --noproxy '*' --connect-timeout 2 -m 3 -o /dev/null -w '%{http_code}' " +
        shell_quote(CANARY_URL) + " 2>/dev/null";
    let pipe = fs.popen(cmd, "r");
    if (!pipe)
        return false;
    let code = trim(pipe.read("all") || "");
    let rc = pipe.close();
    return rc == 0 && (code == "204" || code == "200");
}

function curl_probe_url(url, proxy_addr, body_file) {
    ensure_dir(RUNTIME_STATE_DIR, 0755);
    let tmp_base = sprintf("%s/sd-probe.%d.%d", RUNTIME_STATE_DIR, clock()[0], clock()[1]);
    let out_target = body_file || (tmp_base + ".body");
    let rc_file = tmp_base + ".rc";
    let hdr_file = tmp_base + ".hdr";

    let curl_cmd_parts = [
        "curl", "-q", "-sS",
        "--proto", "=https", "--proto-redir", "=https",
        "--max-redirs", "1",
        "--connect-timeout", "4", "-m", "6",
        "-H", "Accept-Encoding: identity",
        "-D", hdr_file
    ];
    if (proxy_addr && proxy_addr != "") {
        push(curl_cmd_parts, "-x");
        push(curl_cmd_parts, proxy_addr);
    }
    else {
        push(curl_cmd_parts, "--noproxy");
        push(curl_cmd_parts, "*");
    }
    push(curl_cmd_parts, url);

    let cq = [];
    for (let p in curl_cmd_parts)
        push(cq, shell_quote(p));
    // Read at most 48 KB so fast large assets finish immediately via SIGPIPE (curl exit 23).
    let exec_cmd = "( " + join(" ", cq) + " 2>/dev/null; echo $? >" + shell_quote(rc_file) + " ) | " +
        "dd bs=1024 count=48 of=" + shell_quote(out_target) + " 2>/dev/null";
    system([ "sh", "-c", exec_cmd ]);

    let rc = int(trim(fs.readfile(rc_file) || "1"));
    let st = fs.stat(out_target);
    let size = st ? int(st.size || 0) : 0;
    let hdrs = fs.readfile(hdr_file) || "";
    let http_code = 0;
    for (let line in split(hdrs, /\r?\n/)) {
        let hm = match(line, /^HTTP\/[0-9.]+\s+([0-9]{3})/);
        if (hm)
            http_code = int(hm[1]);
    }
    fs.unlink(rc_file);
    fs.unlink(hdr_file);
    if (!body_file)
        fs.unlink(out_target);

    return { rc, http_code, size };
}

function first_same_host_asset(host, html) {
    if (!html || html == "")
        return null;
    let m = match(html, /(src|href)=["'](\/[A-Za-z0-9_.\-\/]+\.(js|css)(\?[A-Za-z0-9_.\-=&]+)?)["']/);
    if (m && m[2])
        return "https://" + host + m[2];
    return null;
}

function probe_direct_is_stalled(res) {
    // 28 = curl operation timed out (16 KB freeze or blackhole)
    if (res.rc == 28 && res.size >= 1024 && res.size <= PROBE_PASS_BYTES)
        return "stall_16k";
    if ((res.rc == 7 || res.rc == 28 || res.rc == 35 || res.rc == 52 || res.rc == 56) && res.size < 1024)
        return "direct_blocked";
    return "";
}

function probe_proxy_succeeded(res) {
    let ok_http = (res.http_code >= 200 && res.http_code < 400);
    let ok_transfer = (res.rc == 0) || (res.rc == 23 && res.size >= PROBE_PASS_BYTES);
    return ok_http && ok_transfer;
}

function probe_host(host, proxy_addr) {
    if (!wan_canary_ok())
        return { state: "wan_down", host };

    let body_file = sprintf("%s/sd-html.%d.%d", RUNTIME_STATE_DIR, clock()[0], clock()[1]);
    let root_url = "https://" + host + "/";
    let direct = curl_probe_url(root_url, "", body_file);
    let html = fs.readfile(body_file) || "";
    fs.unlink(body_file);

    let test_url = root_url;
    let direct_issue = probe_direct_is_stalled(direct);

    // SPA sites (e.g. Cloudflare/CloudFront) often return small HTML (<24 KB)
    // and only stall when fetching their main JS/CSS bundle.
    if (direct_issue == "" && direct.rc == 0 && direct.http_code >= 200 && direct.http_code < 400 && direct.size < 24576) {
        let asset_url = first_same_host_asset(host, html);
        if (asset_url) {
            let asset_direct = curl_probe_url(asset_url, "", null);
            let asset_issue = probe_direct_is_stalled(asset_direct);
            if (asset_issue != "") {
                test_url = asset_url;
                direct = asset_direct;
                direct_issue = asset_issue;
            }
        }
    }

    if (direct_issue == "") {
        return {
            state: "direct_ok",
            host,
            direct_code: direct.http_code,
            direct_size: direct.size,
            direct_rc: direct.rc
        };
    }

    let via_proxy = curl_probe_url(test_url, proxy_addr, null);
    if (!probe_proxy_succeeded(via_proxy)) {
        return {
            state: "proxy_failed",
            host,
            reason: direct_issue,
            direct_size: direct.size,
            direct_rc: direct.rc,
            proxy_code: via_proxy.http_code,
            proxy_size: via_proxy.size,
            proxy_rc: via_proxy.rc
        };
    }

    return {
        state: "confirmed",
        host,
        reason: direct_issue,
        direct_size: direct.size,
        direct_rc: direct.rc,
        proxy_code: via_proxy.http_code,
        proxy_size: via_proxy.size
    };
}

function prune_hour_window(timestamps, now) {
    let out = [];
    for (let ts in timestamps)
        if (now - int(ts) < 3600)
            push(out, int(ts));
    return out;
}

function add_suggestion(state, entry, reason, now) {
    for (let s in state.suggestions) {
        if (s.domain == entry.domain) {
            s.seen_at = now;
            s.reason = reason;
            return;
        }
    }
    unshift(state.suggestions, {
        domain: entry.domain,
        exact: entry.exact,
        reason,
        seen_at: now
    });
    if (length(state.suggestions) > MAX_SUGGESTIONS)
        state.suggestions = slice(state.suggestions, 0, MAX_SUGGESTIONS);
}

function remove_suggestion(state, domain) {
    let out = [];
    for (let s in state.suggestions)
        if (s.domain != domain)
            push(out, s);
    state.suggestions = out;
}

function apply_confirmed(host, reason, settings, sections, data, state, now, force_auto) {
    let target = resolve_target(settings, sections);
    let max_domains = int_option(settings, "smart_detect_max_domains", "128");
    if (max_domains < 1 || max_domains > 256)
        max_domains = 128;
    let max_per_hour = int_option(settings, "smart_detect_max_per_hour", "12");
    if (max_per_hour < 1 || max_per_hour > 30)
        max_per_hour = 12;

    let excl = collect_exclusion_domains(sections, target);
    let entry = choose_rule_entry(host, excl);

    if (entry_covers_host(data.entries, entry.domain))
        return { state: "already_learned", domain: entry.domain, exact: entry.exact };

    let mode = option(settings, "smart_detect_mode", "auto");
    if (!force_auto && mode == "suggest") {
        add_suggestion(state, entry, reason, now);
        record_event(state, { at: now, host, domain: entry.domain, state: "suggested", reason });
        return { state: "suggested", domain: entry.domain, exact: entry.exact, reason };
    }

    if (length(data.entries) >= max_domains) {
        record_event(state, { at: now, host, domain: entry.domain, state: "limit_reached", reason });
        return { state: "limit_reached", domain: entry.domain };
    }

    state.recent_adds = prune_hour_window(state.recent_adds, now);
    if (!force_auto && length(state.recent_adds) >= max_per_hour) {
        add_suggestion(state, entry, reason, now);
        record_event(state, { at: now, host, domain: entry.domain, state: "rate_limited", reason });
        return { state: "rate_limited", domain: entry.domain };
    }

    push(data.entries, {
        domain: entry.domain,
        exact: entry.exact,
        added_at: now,
        reason,
        source_host: host
    });
    let folder = resolve_ruleset_folder(settings);
    if (!persist_and_reload(folder, data)) {
        pop(data.entries);
        return { state: "write_failed", domain: entry.domain };
    }
    push(state.recent_adds, now);
    remove_suggestion(state, entry.domain);
    record_event(state, { at: now, host, domain: entry.domain, state: "learned", reason });
    log_msg("Added " + entry.domain + " (" + reason + ") -> " + target, "info");
    return { state: "learned", domain: entry.domain, exact: entry.exact, reason, target };
}

function cmd_status() {
    let settings = load_settings();
    let sections = load_sections();
    let enabled = bool_option(settings, "smart_detect_enabled", false);
    let target = resolve_target(settings, sections);
    let mode = option(settings, "smart_detect_mode", "auto");
    let data = load_persistent();
    let state = load_state();
    let eligible = [];
    for (let s in sections)
        if (section_is_eligible_target(s))
            push(eligible, { id: as_string(s[".name"]), label: option(s, "label", as_string(s[".name"])) });

    common.write_json({
        ok: true,
        enabled,
        mode: mode == "suggest" ? "suggest" : "auto",
        target,
        eligible_targets: eligible,
        max_domains: int_option(settings, "smart_detect_max_domains", "128"),
        max_per_hour: int_option(settings, "smart_detect_max_per_hour", "12"),
        entries: data.entries,
        suggestions: state.suggestions,
        events: state.events,
        last_tick: state.last_tick
    });
    return 0;
}

function cmd_probe(raw_host) {
    let host = normalize_host(raw_host);
    if (!host) {
        common.write_json({ ok: false, state: "invalid", error: "invalid" });
        return 1;
    }
    if (!acquire_lock()) {
        common.write_json({ ok: false, state: "busy", error: "busy" });
        return 1;
    }
    return with_lock(function() {
        let settings = load_settings();
        let sections = load_sections();
        let target = resolve_target(settings, sections);
        if (target == "") {
            common.write_json({ ok: false, state: "no_target", error: "no_target" });
            return 1;
        }
        let data = load_persistent();
        let state = load_state();
        let excl = collect_exclusion_domains(sections, target);
        let excl_reason = host_is_excluded(host, excl);
        if (excl_reason != "") {
            common.write_json({ ok: true, state: excl_reason, host });
            return 0;
        }
        if (entry_covers_host(data.entries, host)) {
            common.write_json({ ok: true, state: "already_learned", host });
            return 0;
        }

        let now = time();
        let probe = probe_host(host, probe_proxy_endpoint(settings));
        if (probe.state != "confirmed") {
            record_event(state, { at: now, host, state: probe.state, direct_size: probe.direct_size || 0 });
            save_state(state);
            probe.ok = true;
            common.write_json(probe);
            return 0;
        }

        let applied = apply_confirmed(host, probe.reason, settings, sections, data, state, now, false);
        save_state(state);
        applied.ok = applied.state != "write_failed";
        applied.host = host;
        applied.direct_size = probe.direct_size;
        applied.proxy_size = probe.proxy_size;
        common.write_json(applied);
        return applied.ok ? 0 : 1;
    });
}

function cmd_approve(raw_host) {
    let host = normalize_host(raw_host);
    if (!host) {
        common.write_json({ ok: false, state: "invalid", error: "invalid" });
        return 1;
    }
    if (!acquire_lock()) {
        common.write_json({ ok: false, state: "busy", error: "busy" });
        return 1;
    }
    return with_lock(function() {
        let settings = load_settings();
        let sections = load_sections();
        let target = resolve_target(settings, sections);
        if (target == "") {
            common.write_json({ ok: false, state: "no_target", error: "no_target" });
            return 1;
        }
        let data = load_persistent();
        let state = load_state();
        let now = time();
        let res = apply_confirmed(host, "manual_approve", settings, sections, data, state, now, true);
        save_state(state);
        res.ok = res.state != "write_failed" && res.state != "limit_reached";
        common.write_json(res);
        return res.ok ? 0 : 1;
    });
}

function cmd_forget(raw_host) {
    let host = normalize_host(raw_host);
    if (!host) {
        common.write_json({ ok: false, state: "invalid", error: "invalid" });
        return 1;
    }
    if (!acquire_lock()) {
        common.write_json({ ok: false, state: "busy", error: "busy" });
        return 1;
    }
    return with_lock(function() {
        let settings = load_settings();
        let data = load_persistent();
        let state = load_state();
        let next = [];
        let removed = false;
        for (let e in data.entries) {
            if (e.domain == host)
                removed = true;
            else
                push(next, e);
        }
        remove_suggestion(state, host);
        if (removed) {
            data.entries = next;
            if (!persist_and_reload(resolve_ruleset_folder(settings), data)) {
                common.write_json({ ok: false, state: "write_failed", error: "write_failed" });
                return 1;
            }
            record_event(state, { at: time(), host, domain: host, state: "removed" });
            log_msg("Removed " + host, "info");
        }
        save_state(state);
        common.write_json({ ok: true, state: removed ? "removed" : "not_found", domain: host });
        return 0;
    });
}

function cmd_clear() {
    if (!acquire_lock()) {
        common.write_json({ ok: false, state: "busy", error: "busy" });
        return 1;
    }
    return with_lock(function() {
        let settings = load_settings();
        let data = { version: 1, entries: [] };
        let state = load_state();
        state.suggestions = [];
        if (!persist_and_reload(resolve_ruleset_folder(settings), data)) {
            common.write_json({ ok: false, state: "write_failed", error: "write_failed" });
            return 1;
        }
        record_event(state, { at: time(), state: "cleared" });
        save_state(state);
        common.write_json({ ok: true, state: "cleared" });
        return 0;
    });
}

function has_auto_dpi_zapret_section(sections) {
    for (let s in sections) {
        if (bool_option(s, "enabled", true) &&
            option(s, "action", "") == "zapret" &&
            bool_option(s, "dpi_autotune", false))
            return true;
    }
    return false;
}

function dpi_autotune_running() {
    let raw = fs.readfile("/tmp/loghorizon-dpi-auto/status.json");
    if (!raw)
        return false;
    try {
        let st = json(raw);
        return type(st) == "object" && !!st.running;
    }
    catch (e) {
        return false;
    }
}

function check_dpi_section_stalls(conns, state, now, sections) {
    let auto_by_tag = {};
    for (let s in sections) {
        if (bool_option(s, "enabled", true) &&
            option(s, "action", "") == "zapret" &&
            bool_option(s, "dpi_autotune", false)) {
            let sid = as_string(s[".name"]);
            let opt = option(s, "nfqws_opt", "");
            let udp_only = sid == "discord_voice" ||
                (index(opt, "--filter-udp") >= 0 && index(opt, "--filter-tcp") < 0);
            if (!udp_only)
                auto_by_tag[runtime_constants.outbound_tag(sid)] = sid;
        }
    }
    if (length(keys(auto_by_tag)) == 0)
        return [];

    if (type(state.dpi_tracked) != "object")
        state.dpi_tracked = {};
    if (type(state.dpi_cooldowns) != "object")
        state.dpi_cooldowns = {};

    let active_cd = {};
    for (let k, ts in state.dpi_cooldowns)
        if (now - int(ts) < 180)
            active_cd[k] = int(ts);
    state.dpi_cooldowns = active_cd;

    let active_ids = {};
    let stalled = [];
    for (let c in conns) {
        if (type(c) != "object" || !c.id)
            continue;
        let id = as_string(c.id);
        let meta = object_or_empty(c.metadata);
        if (lc(as_string(meta.network)) != "tcp")
            continue;
        let dport = int(meta.destinationPort || 0);
        if (dport != 443 && dport != 2053 && dport != 2083 && dport != 2087 && dport != 2096 && dport != 8443)
            continue;
        let host = normalize_host(meta.host);
        if (!host)
            continue;
        let matched_sec = "";
        for (let tag in array_or_empty(c.chains)) {
            if (auto_by_tag[tag]) {
                matched_sec = auto_by_tag[tag];
                break;
            }
        }
        if (matched_sec == "")
            continue;

        active_ids[id] = true;
        let dl = int(c.download || 0);
        let prev = state.dpi_tracked[id];
        let first_seen = prev ? int(prev.first_seen || now) : now;
        let stagnant = prev && dl == int(prev.download || 0) ? int(prev.stagnant || 0) + 1 : 0;
        state.dpi_tracked[id] = { sec: matched_sec, host, port: dport, download: dl, first_seen, stagnant };

        let age = now - first_seen;
        let is_stall = (dl >= STALL_MIN_BYTES && dl <= STALL_MAX_BYTES && (age >= STALL_MIN_AGE_SECS || stagnant >= 1)) ||
            (dl == 0 && age >= ZERO_BYTE_MIN_AGE_SECS);
        if (is_stall && !state.dpi_cooldowns[matched_sec])
            push(stalled, { section: matched_sec, host, port: dport, download: dl, age });
    }

    let kept = {};
    let cnt = 0;
    for (let id, rec in state.dpi_tracked) {
        if (active_ids[id] && cnt < MAX_TRACKED_CONNS) {
            kept[id] = rec;
            cnt++;
        }
    }
    state.dpi_tracked = kept;
    return stalled;
}

function cmd_tick() {
    let settings = load_settings();
    let sections = load_sections();
    let sd_enabled = bool_option(settings, "smart_detect_enabled", false);
    let dpi_auto_enabled = has_auto_dpi_zapret_section(sections);
    if (!sd_enabled && !dpi_auto_enabled) {
        common.write_json({ ok: true, state: "disabled" });
        return 0;
    }
    let target = sd_enabled ? resolve_target(settings, sections) : "";
    if (!acquire_lock()) {
        common.write_json({ ok: true, state: "busy" });
        return 0;
    }
    return with_lock(function() {
        let now = time();
        let data = load_persistent();
        let state = load_state();
        state.last_tick = now;

        // Prune expired cooldowns.
        let active_cd = {};
        for (let k, ts in state.cooldowns)
            if (now - int(ts) < COOLDOWN_SECS)
                active_cd[k] = int(ts);
        state.cooldowns = active_cd;

        let conns = fetch_clash_connections(settings);
        if (conns == null) {
            save_state(state);
            common.write_json({ ok: true, state: "clash_unavailable" });
            return 0;
        }

        let suspects = [];
        let probed = 0;
        let results = [];
        if (sd_enabled && target != "") {
            let excl = collect_exclusion_domains(sections, target);
            suspects = collect_stall_suspects(conns, state, now, data.entries, excl);
            let proxy_addr = probe_proxy_endpoint(settings);

            for (let s in suspects) {
                if (probed >= MAX_PROBES_PER_TICK)
                    break;
                if (state.cooldowns[s.host])
                    continue;
                probed++;
                let res = probe_host(s.host, proxy_addr);
                if (res.state == "wan_down") {
                    record_event(state, { at: now, state: "wan_down" });
                    break;
                }
                if (res.state == "confirmed") {
                    let applied = apply_confirmed(s.host, res.reason, settings, sections, data, state, now, false);
                    push(results, applied);
                }
                else {
                    state.cooldowns[s.host] = now;
                    record_event(state, { at: now, host: s.host, state: res.state, direct_size: res.direct_size || 0 });
                    push(results, { host: s.host, state: res.state });
                }
            }
        }

        let dpi_triggered = null;
        if (dpi_auto_enabled && !dpi_autotune_running()) {
            let dpi_stalls = check_dpi_section_stalls(conns, state, now, sections);
            if (length(dpi_stalls) > 0 && wan_canary_ok()) {
                let first = dpi_stalls[0];
                state.dpi_cooldowns[first.section] = now;
                let stall_target = "stall:" + first.section + ":" + first.host + ":" + as_string(first.port);
                system([ "sh", "-c", "/usr/bin/loghorizon dpi_auto_start " + shell_quote(stall_target) + " auto >/dev/null 2>&1 &" ]);
                dpi_triggered = stall_target;
                log_msg("Triggered real-time DPI recovery for " + first.section + " (" + first.host + ":" + as_string(first.port) + ")", "info");
            }
        }

        save_state(state);
        common.write_json({
            ok: true,
            state: "tick_done",
            suspects: length(suspects),
            probed,
            results,
            dpi_triggered
        });
        return 0;
    });
}

if (sourcepath(1) != null && sourcepath(1) != "") {
    return {
        RULESET_TAG,
        PROBE_INBOUND_TAG,
        PROBE_LISTEN_PORT,
        normalize_host,
        registrable_domain,
        resolve_target,
        collect_exclusion_domains,
        host_is_excluded,
        choose_rule_entry,
        collect_stall_suspects,
        check_dpi_section_stalls,
        ruleset_payload,
        install
    };
}

let cmd = ARGV[0] || "";
if (cmd == "status")
    exit(cmd_status());
else if (cmd == "tick")
    exit(cmd_tick());
else if (cmd == "probe")
    exit(cmd_probe(ARGV[1] || ""));
else if (cmd == "approve")
    exit(cmd_approve(ARGV[1] || ""));
else if (cmd == "forget")
    exit(cmd_forget(ARGV[1] || ""));
else if (cmd == "clear")
    exit(cmd_clear());
else {
    warn("Usage: routing/smart_detect.uc <status|tick|probe|approve|forget|clear> [DOMAIN]\n");
    exit(1);
}
