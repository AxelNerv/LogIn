#!/usr/bin/env ucode

let fs = require("fs");
let uci = require("core.uci");
let flow = require("diagnostics.rule_flow");
let rules = require("diagnostics.rule_match");
let runtime_constants = require("singbox.constants");

const CONFIG_NAME = getenv("LOGHORIZON_CONFIG_NAME") || "loghorizon";
const CONFIG_PATH = getenv("LOGHORIZON_RULE_PATH_CONFIG") || "/etc/sing-box/config.json";
const SING_BOX_BIN = getenv("LOGHORIZON_RULE_PATH_SING_BOX") || "/usr/bin/sing-box";
const DIG_BIN = getenv("LOGHORIZON_RULE_PATH_DIG") || "dig";
const LOGHORIZON_BIN = getenv("LOGHORIZON_RULE_PATH_BIN") || "/usr/bin/loghorizon";
const TEST_TIMEOUT = getenv("LOGHORIZON_RULE_PATH_TIMEOUT") || "8000";

function as_string(value) {
    return value == null ? "" : "" + value;
}

function as_array(value) {
    if (type(value) == "array") return value;
    if (value == null) return [];
    return [ value ];
}

function shell_quote(value) {
    return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
    let parts = [];
    for (let arg in args) push(parts, shell_quote(arg));
    return join(" ", parts);
}

function command_capture(args, merge_stderr) {
    let command = command_from_args(args) + (merge_stderr ? " 2>&1" : " 2>/dev/null");
    let pipe = fs.popen(command, "r");
    if (!pipe) return { status: 127, output: "" };
    let output = as_string(pipe.read("all"));
    let status = int(pipe.close());
    if (status > 255) status = int(status / 256);
    return { status, output: trim(output) };
}

function step(name, success, message, details) {
    let value = { name, success: success === true, message: as_string(message) };
    if (details != null) value.details = details;
    return value;
}

function ruleset_map(config) {
    let result = {};
    for (let item in as_array(config.route && config.route.rule_set))
        if (type(item) == "object" && as_string(item.tag) != "") result[item.tag] = item;
    return result;
}

function ruleset_match(item, domain) {
    if (type(item) != "object") return { matched: false, error: "rule set is missing from generated config" };
    if (as_string(item.type) != "local") return { matched: false, error: "remote rule set has no local test path" };
    let path = as_string(item.path);
    let format = as_string(item.format || "source");
    let stat = fs.stat(path);
    if (stat == null || int(stat.size || 0) <= 0)
        return { matched: false, error: "rule set file is missing or empty" };
    let result = command_capture([ SING_BOX_BIN, "rule-set", "match", path, domain, "-f", format ], true);
    if (result.status != 0)
        return { matched: false, error: "sing-box rule-set match failed" };
    return { matched: match(result.output, /(^|\n)match rules?\./) != null };
}

function outbound_exists(config, tag) {
    for (let outbound in as_array(config.outbounds))
        if (type(outbound) == "object" && as_string(outbound.tag) == tag) return true;
    return false;
}

function section_map() {
    let sections = {};
    for (let row in uci.section_objects(CONFIG_NAME, "section")) {
        if (row.enabled == "0") continue;
        let name = row[".name"];
        let key = runtime_constants.outbound_tag(name);
        if (row.action == "bypass") key = runtime_constants.BYPASS_OUTBOUND_TAG;
        if (row.action == "block") key = "reject";
        // Multiple bypass/block sections share a single generated target.
        sections[key] = exists(sections, key) ? "" : name;
    }
    return sections;
}

function check_dns(config, request, inspect) {
    // dig runs on the router. A device-filtered DNS policy is a prediction
    // and cannot be verified by comparing it to the router's own answer.
    let ctx = request.context;
    let v6 = ctx.ip_version == 6;
    let query_type = v6 ? "AAAA" : "A";
    let resolver = rules.find(config, { domain: request.domain, context: { ip_version: ctx.ip_version } },
        inspect, true, {}).winner;
    let result = command_capture([ DIG_BIN, "+short", request.domain, query_type ], false);
    let addresses = [];
    let fakeip = false;
    let range = v6 ? runtime_constants.FAKEIP_INET6_RANGE : runtime_constants.FAKEIP_INET4_RANGE;
    for (let line in split(result.output, "\n")) {
        let address = trim(line);
        if (length(iptoarr(address)) != (v6 ? 16 : 4)) continue;
        push(addresses, address);
        if (flow.matches_cidrs(range, address, ctx.ip_version)) fakeip = true;
    }
    let resolved = result.status == 0 && length(addresses) > 0;
    let expected_fakeip = resolver.action == "route" ? resolver.server == runtime_constants.FAKEIP_DNS_SERVER_TAG : null;
    let error = resolver.error || (resolver.action == "reject" ? "DNS query is rejected by an earlier generated rule" : "");
    let ok = resolved && !error && (expected_fakeip == null || fakeip == expected_fakeip);
    let details = {
        scope: "router", query_type, addresses, fakeip, expected_fakeip,
        server: resolver.server || "", matcher: resolver.matcher || ""
    };
    if (ctx.source_ip) details.source_policy = rules.find(config, request, inspect, true, {}).winner;
    return step("dns", ok, error || (!resolved ? "Domain did not resolve" :
        (ok ? "DNS answer matches the generated DNS rule" :
        (expected_fakeip ? "Generated rule expects FakeIP but DNS returned a real address" :
        "DNS returned a stale or unexpected FakeIP address"))), details);
}

function check_connection(tag, request) {
    let ctx = request.context;
    let http = ctx.protocol == "http";
    let host = ctx.destination_ip == request.domain && ctx.ip_version == 6 ? "[" + request.domain + "]" : request.domain;
    let port = ctx.port == (http ? 80 : 443) ? "" : ":" + ctx.port;
    let url = (http ? "http://" : "https://") + host + port + "/";
    let result = command_capture([ LOGHORIZON_BIN, "clash_api", "get_proxy_latency", tag, TEST_TIMEOUT, url ], false);
    let value = null;
    try { value = json(result.output); } catch (e) { }
    let delay = type(value) == "object" && type(value.delay) == "int" ? value.delay : 0;
    return { attempted: true, confirmed: result.status == 0 && delay > 0, delay,
        scope: "outbound", url, family_forced: ctx.destination_ip == request.domain };
}

function main(section, target, options_json) {
    let request = flow.parse(target, options_json);
    let steps = [];
    let connection = { attempted: false, confirmed: false };
    if (request.error || !section || match(section, /[^A-Za-z0-9_-]/)) {
        print(sprintf("%J\n", { success: false, status: "invalid", error: request.error || "section",
            connection, steps: [ step("input", false, "Invalid section or flow", null) ] }));
        return 1;
    }

    let enabled = as_string(uci.get(CONFIG_NAME + "." + section + ".enabled")) != "0";
    let action = as_string(uci.get(CONFIG_NAME + "." + section + ".action"));
    let active = enabled && action != "";
    push(steps, step("section", active, active ? "Section is enabled" : "Section is disabled or missing", { action }));
    let domain = request.domain;
    let flow_context = request.context;
    let mode = request.mode;
    let config = null;
    try { config = json(as_string(fs.readfile(CONFIG_PATH))); } catch (e) { }
    if (type(config) != "object" || type(config.route) != "object") {
        push(steps, step("config", false, "Generated sing-box config is unavailable", null));
        print(sprintf("%J\n", { success: false, status: "indeterminate", error: "config",
            section, domain, mode, flow_context, connection, steps }));
        return 1;
    }
    push(steps, step("config", true, "Generated sing-box config loaded", null));

    let sets = ruleset_map(config);
    let checked_rule_sets = [];
    let cache = {};
    let inspect = function(tag, dns) {
        let key = (dns && flow_context.destination_ip ? "dns:" : "route:") + tag;
        if (!exists(cache, key)) {
            let item = ruleset_match(sets[tag], domain);
            if (!dns && !item.matched && !item.error && flow_context.destination_ip && domain != flow_context.destination_ip)
                item = ruleset_match(sets[tag], flow_context.destination_ip);
            cache[key] = item;
            push(checked_rule_sets, { tag, matched: item.matched, error: item.error || "" });
        }
        return cache[key];
    };

    let scan = rules.find(config, request, inspect, false, section_map());
    let route = scan.winner;
    let expected = action == "bypass" ? runtime_constants.BYPASS_OUTBOUND_TAG : runtime_constants.outbound_tag(section);
    if (action == "bypass" && route.action == "route" && route.outbound == expected && !route.section) {
        route.indeterminate = true;
        route.condition = "shared_outbound";
        route.error = "The shared bypass outbound does not identify a unique section";
    }
    let matched = !route.indeterminate && route.action == "route" && route.outbound == expected;
    let status = route.indeterminate ? "indeterminate" : (matched ? "matched" : "not_matched");
    let route_message = route.error || (route.action == "reject" ? "Traffic is rejected by an earlier generated route rule" :
        (route.action == "hijack-dns" ? "Traffic is intercepted by the DNS handler" :
        (route.action == "final" ? "No matching route rule was found" :
        (matched ? "Domain selects the requested section" : "Domain is intercepted by another section"))));
    push(steps, step("route", matched, route_message, {
        expected_outbound: expected, actual_outbound: route.outbound || "", matcher: route.matcher || "",
        rule_index: route.index, flow_context, checked_rule_sets: slice(checked_rule_sets, 0)
    }));

    let outbound_ok = outbound_exists(config, expected);
    push(steps, step("outbound", outbound_ok, outbound_ok ? "Requested outbound exists" : "Requested outbound is missing", { tag: expected }));
    let success = active && matched && outbound_ok;
    if (mode == "manual") {
        let supported = flow_context.network == "tcp" && (flow_context.protocol == "tls" || flow_context.protocol == "http");
        if (!supported || (!success && options_json)) {
            connection.reason = supported ? "route" : "unsupported_protocol";
            success = false;
        }
        else {
            // Preserve legacy BlockCheck's independent DNS and outbound checks.
            let dns = null;
            if (domain != flow_context.destination_ip) {
                dns = check_dns(config, request, inspect);
                push(steps, dns);
            }
            if (outbound_ok) connection = check_connection(expected, request);
            push(steps, step("api", connection.confirmed,
                connection.confirmed ? "Outbound answered through Clash API" : "Outbound health request failed", connection));
            success = success && (!dns || dns.success) && connection.confirmed;
            if (success) status = "confirmed";
        }
    }

    print(sprintf("%J\n", {
        success, status, mode, section, domain, action, expected_outbound: expected,
        flow_context, route, overlaps: scan.overlaps, uncertain: scan.uncertain, connection, steps
    }));
    return success ? 0 : 2;
}

exit(main(ARGV[1], ARGV[2], ARGV[3]));
