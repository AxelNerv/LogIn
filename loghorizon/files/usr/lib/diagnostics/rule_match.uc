#!/usr/bin/env ucode

let flow = require("diagnostics.rule_flow");
let constants = require("singbox.constants");

function values(value) {
    return type(value) == "array" ? value : (value == null ? [] : [ value ]);
}

function contains(items, expected) {
    for (let item in values(items))
        if (("" + item) == ("" + expected)) return true;
    return false;
}

function suffix_match(domain, suffix) {
    suffix = lc(suffix);
    if (!suffix) return false;
    if (substr(suffix, 0, 1) != ".") {
        if (domain == suffix) return true;
        suffix = "." + suffix;
    }
    return length(domain) > length(suffix) && substr(domain, -length(suffix)) == suffix;
}

function domain_match(rule, host) {
    for (let item in values(rule.domain))
        if (host == lc(item)) return "domain";
    for (let item in values(rule.domain_suffix))
        if (suffix_match(host, item)) return "domain_suffix";
    for (let item in values(rule.domain_keyword))
        if (index(host, lc(item)) >= 0) return "domain_keyword";
    let invalid = false;
    for (let pattern in values(rule.domain_regex)) {
        try {
            let ignore_case = index(pattern, "(?i)") == 0;
            if (match(host, regexp(ignore_case ? substr(pattern, 4) : pattern, ignore_case ? "i" : "")))
                return "domain_regex";
        }
        catch (e) { invalid = true; }
    }
    return invalid ? null : "";
}

function port_matches(rule, port) {
    if (rule.port == null && rule.port_range == null) return true;
    if (contains(rule.port, port)) return true;
    for (let value in values(rule.port_range)) {
        let range = match("" + value, /^([0-9]*)([:-]([0-9]*))?$/);
        if (!range) continue;
        let low = range[1] ? int(range[1], 10) : 0;
        let high = !range[2] ? low : (range[3] ? int(range[3], 10) : 65535);
        if (low <= port && port <= high) return true;
    }
    return false;
}

const COMMON_KEYS = [
    "type", "invert", "action", "inbound", "source_ip_cidr", "ip_version", "clash_mode",
    "domain", "domain_suffix", "domain_keyword", "domain_regex", "ip_cidr", "rule_set"
];
const ROUTE_KEYS = [ "outbound", "network", "protocol", "port", "port_range", "method", "no_drop", "ip_is_private" ];
const DNS_KEYS = [ "server", "query_type", "disable_cache", "rewrite_ttl", "client_subnet" ];

function unknown(key, dns) {
    return {
        matched: null, condition: key,
        error: "cannot verify " + (dns ? "DNS" : "route") + " rule with unsupported conditions: " + key
    };
}

// Conditions across groups are AND. Within a destination group a direct
// match is enough even if another alternative (e.g. a local set) is unknown.
function evaluate_default(rule, request, dns, inspect) {
    let ctx = request.context;
    let v6 = ctx.ip_version == 6;
    let inbound = dns
        ? (ctx.source_ip ? constants.SOURCE_DNS_INBOUND_TAG : constants.DNS_INBOUND_TAG)
        : (v6 ? constants.TPROXY_INBOUND6_TAG : constants.TPROXY_INBOUND_TAG);
    let no = { matched: false };
    let pending = null;
    let active_mode = lc("" + (ctx.clash_mode || "rule"));
    if (rule.clash_mode != null && lc("" + rule.clash_mode) != active_mode) return no;
    if (rule.inbound != null && !contains(rule.inbound, inbound)) return no;
    if (rule.ip_version != null && !contains(rule.ip_version, ctx.ip_version)) return no;
    if (dns) {
        if (rule.query_type != null && !contains(rule.query_type, v6 ? "AAAA" : "A") &&
            !contains(rule.query_type, v6 ? 28 : 1)) return no;
    }
    else {
        if (rule.network != null && !contains(rule.network, ctx.network)) return no;
        if (!port_matches(rule, ctx.port)) return no;
        if (rule.protocol != null && !contains(rule.protocol, ctx.protocol)) {
            if (ctx.protocol != "unknown") return no;
            let incompatible = ctx.network == "tcp" ? [ "quic", "dtls" ] : [ "tls", "http" ];
            if (!length(filter(values(rule.protocol), p => index(incompatible, p) < 0))) return no;
            pending = unknown("protocol", dns);
        }
    }
    if (rule.source_ip_cidr != null) {
        let source = flow.matches_cidrs(rule.source_ip_cidr, ctx.source_ip, ctx.ip_version);
        if (source === false) return no;
        if (source == null) pending = unknown("source_ip_cidr", dns);
    }
    for (let key in keys(rule))
        if (index(COMMON_KEYS, key) < 0 && index(dns ? DNS_KEYS : ROUTE_KEYS, key) < 0)
            pending = unknown(key, dns);

    let matcher = ctx.destination_ip == request.domain ? "" : domain_match(rule, request.domain);
    let uncertain = matcher == null ? unknown("domain_regex", dns) : null;
    if (!matcher && rule.ip_cidr != null) {
        let dest = flow.matches_cidrs(rule.ip_cidr, ctx.destination_ip, ctx.ip_version);
        if (dest) matcher = "ip_cidr";
        else if (dest == null) uncertain = unknown("ip_cidr", dns);
    }
    if (!matcher) {
        for (let tag in values(rule.rule_set)) {
            let result = inspect(tag, dns);
            if (result.matched) {
                matcher = "rule_set:" + tag;
                break;
            }
            if (result.error)
                uncertain = { matched: null, condition: "rule_set", error: "cannot inspect " +
                    (dns ? "DNS " : "") + "rule set " + tag + ": " + result.error };
        }
    }
    if (!matcher) {
        if (uncertain) return uncertain;
        for (let key in [ "domain", "domain_suffix", "domain_keyword", "domain_regex", "ip_cidr", "rule_set" ])
            if (length(values(rule[key]))) return no;
        matcher = rule.source_ip_cidr != null ? "source_ip_cidr" : "flow";
    }
    return pending || { matched: true, matcher };
}

function evaluate(rule, request, dns, inspect) {
    let result;
    if (rule.type == "logical") {
        if ((rule.mode != "and" && rule.mode != "or") || !length(rule.rules)) return unknown("logical", dns);
        let decisive = rule.mode == "or";
        result = { matched: !decisive, matcher: "logical" };
        for (let sub in rule.rules) {
            let part = evaluate(sub, request, dns, inspect);
            if (part.matched === decisive) {
                result = part;
                break;
            }
            if (part.matched == null) result = part;
        }
    }
    else result = evaluate_default(rule, request, dns, inspect);
    if (rule.invert === true && result.matched != null)
        return { matched: !result.matched, matcher: "invert" };
    return result;
}

// Never promote a lower match past an undecidable earlier rule. Conversely,
// later errors only make the overlap list incomplete, not the winner unknown.
function find(config, request, inspect, dns, sections) {
    let rules = values(dns ? config.dns?.rules : config.route?.rules);
    let winner = null;
    let overlaps = [];
    let uncertain = [];
    for (let i = 0; i < length(rules); i++) {
        let rule = rules[i];
        if (type(rule) != "object") continue;
        let action = rule.action || "route";
        let fallback = null;
        // A 1.14 per-device bypass is an ordered evaluate/route/respond trio.
        // Match only the query at this stage, never the response IP as client traffic.
        if (dns && action == "evaluate" && type(rule.tag) == "string" &&
            match(rule.tag, /^bypass-dns-[0-9]+$/) && rule.server == constants.DNSMASQ_DNS_SERVER_TAG &&
            rules[i + 1]?.action == "route" && rules[i + 1].match_response == rule.tag &&
            rules[i + 1].server == constants.DNS_SERVER_TAG &&
            rules[i + 2]?.action == "respond" && rules[i + 2].match_response == rule.tag) {
            fallback = rules[i + 1].server;
            let query = {};
            for (let k, v in rule)
                if (k != "tag") query[k] = v;
            rule = query;
        }
        else if (action != "route" && action != "reject" && action != "hijack-dns") continue;
        let result = evaluate(rule, request, dns, inspect);
        if (result.matched === false) {
            if (fallback) i += 2;
            continue;
        }
        let item = { index: i, number: i + 1, action, matcher: result.matcher || "" };
        if (fallback) item.fakeip_fallback = fallback;
        if (result.matched == null) {
            item.indeterminate = true;
            item.condition = result.condition;
            item.error = result.error;
            item.outbound = "";
            if (winner) push(uncertain, item);
        }
        else {
            if (dns) item.server = rule.server || "";
            else {
                item.outbound = rule.outbound || "";
                // The built-in QUIC rejection is not a user block section.
                let block = action == "reject" && !rule.protocol && !rule.method;
                item.section = sections[block ? "reject" : item.outbound] || "";
            }
            if (winner) push(overlaps, item);
        }
        if (!winner) winner = item;
        if (dns) break;
    }
    if (!winner)
        winner = { index: null, number: null, action: "final", outbound: dns ? "" : config.route?.final || "" };
    return { winner, overlaps, uncertain };
}

return { find };
