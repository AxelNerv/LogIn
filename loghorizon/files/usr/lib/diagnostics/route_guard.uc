#!/usr/bin/env ucode

// Pre-flight Route Guard: detects rule shadowing, overlapping CIDRs,
// duplicate conflicting community lists, and wide catchall rules before apply.

let common = require("core.common");
let uci_core = require("core.uci");
let rule_config = require("config.rule");
let connections = require("config.connections");
let dns_doctor = require("diagnostics.dns_doctor");

const CONFIG_NAME = getenv("LOGHORIZON_CONFIG_NAME") || "loghorizon";
const MAX_FINDINGS = 32;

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

function section_target_class(section) {
    let act = lc(trim(option(section, "action", "")));
    if (act == "block")
        return "block";
    if (act == "bypass" || act == "direct")
        return "direct";
    if (act == "zapret" || act == "zapret2" || act == "byedpi")
        return act + ":" + as_string(section[".name"]);
    if (act == "connection") {
        let conn = trim(option(section, "connection", ""));
        return "connection:" + (conn != "" ? conn : as_string(section[".name"]));
    }
    return act + ":" + as_string(section[".name"]);
}

function csv_values(csv) {
    let out = [];
    for (let item in split(as_string(csv), ",")) {
        item = trim(as_string(item));
        if (item != "")
            push(out, item);
    }
    return out;
}

function section_domains(section) {
    let fulls = csv_values(rule_config.rule_condition_csv_value(
        "domain", "domains",
        option(section, "domain_text_mode", "0"),
        option(section, "conditions_text_mode", "0"),
        option(section, "domain_text", ""),
        option(section, "domain", ""),
        option(section, "domain_text", "") + " " + option(section, "domain", ""),
        option(section, "domain_suffix", "")
    ));
    let suffixes = csv_values(rule_config.rule_condition_csv_value(
        "domain_suffix", "domains",
        option(section, "domain_suffix_text_mode", "0"),
        option(section, "conditions_text_mode", "0"),
        option(section, "domain_suffix_text", ""),
        option(section, "domain_suffix", ""),
        option(section, "domain_text", "") + " " + option(section, "domain", ""),
        option(section, "domain_suffix", "")
    ));
    let out = [];
    let seen = {};
    for (let d in fulls) {
        let k = "f:" + lc(d);
        if (!seen[k]) { seen[k] = true; push(out, { host: lc(d), full: true }); }
    }
    for (let d in suffixes) {
        let norm = lc(d);
        if (substr(norm, 0, 1) == ".")
            norm = substr(norm, 1);
        let k = "s:" + norm;
        if (norm != "" && !seen[k]) { seen[k] = true; push(out, { host: norm, full: false }); }
    }
    return out;
}

function section_cidrs(section) {
    let csv = rule_config.legacy_condition_csv_value(
        "subnets",
        option(section, "ip_cidr_text_mode", "0"),
        option(section, "conditions_text_mode", "0"),
        option(section, "ip_cidr_text", ""),
        option(section, "ip_cidr", "")
    );
    return csv_values(csv);
}

function section_sources(section) {
    let csv = rule_config.legacy_condition_csv_value(
        "subnets",
        option(section, "source_ip_cidr_text_mode", "0"),
        option(section, "conditions_text_mode", "0"),
        option(section, "source_ip_cidr_text", ""),
        option(section, "source_ip_cidr", "")
    );
    return csv_values(csv);
}

function section_ports(section) {
    return rule_config.rule_ports_csv_value(option(section, "ports", ""), option(section, "ports_text", ""));
}

function sources_overlap(a, b) {
    if (length(a) == 0 || length(b) == 0)
        return true;
    for (let ca in a)
        for (let cb in b)
            if (ca == cb || dns_doctor.cidrs_overlap_v4(ca, cb))
                return true;
    return false;
}

function sources_cover(broader, narrower) {
    if (length(broader) == 0)
        return true;
    if (length(narrower) == 0)
        return false;
    for (let n in narrower) {
        let covered = false;
        let pn = dns_doctor.parse_ipv4_cidr(n);
        for (let b in broader) {
            if (b == n) { covered = true; break; }
            let pb = dns_doctor.parse_ipv4_cidr(b);
            if (pn && pb && pb.start <= pn.start && pb.end >= pn.end) {
                covered = true;
                break;
            }
        }
        if (!covered)
            return false;
    }
    return true;
}

function domain_covers(upper, lower) {
    if (upper.host == lower.host)
        return !upper.full || lower.full;
    if (upper.full)
        return false;
    let tail = "." + upper.host;
    return length(lower.host) > length(tail) && substr(lower.host, -length(tail)) == tail;
}

function cidr_covers(upper_cidr, lower_cidr) {
    if (upper_cidr == lower_cidr)
        return true;
    let u = dns_doctor.parse_ipv4_cidr(upper_cidr);
    let l = dns_doctor.parse_ipv4_cidr(lower_cidr);
    return u != null && l != null && u.start <= l.start && u.end >= l.end;
}

function is_wide_catchall_cidr(cidr) {
    return cidr == "0.0.0.0/0" || cidr == "::/0";
}

function analyze_sections(raw_sections) {
    let sections = [];
    for (let sec in (type(raw_sections) == "array" ? raw_sections : [])) {
        sec = object_or_empty(sec);
        let name = as_string(sec[".name"]);
        if (name == "" || !bool_option(sec, "enabled", true))
            continue;
        let act = lc(trim(option(sec, "action", "")));
        if (act == "" || act == "dns")
            continue;
        push(sections, {
            name,
            label: trim(option(sec, "label", "")) || name,
            action: act,
            target_class: section_target_class(sec),
            sources: section_sources(sec),
            fully: list_option(sec, "fully_routed_ips"),
            ports: section_ports(sec),
            domains: section_domains(sec),
            cidrs: section_cidrs(sec),
            communities: connections.community_lists(sec),
            domain_ip_lists: list_option(sec, "domain_ip_lists"),
            nfqws_opt: as_string(option(sec, "nfqws_opt", "")),
            dpi_prefer_over_vpn: bool_option(sec, "dpi_prefer_over_vpn", false),
            dpi_fallback_to_vpn: bool_option(sec, "dpi_fallback_to_vpn", false)
        });
    }

    let has_dpi_pref = false;
    for (let s in sections) {
        if (s.dpi_prefer_over_vpn) {
            has_dpi_pref = true;
            break;
        }
    }
    if (has_dpi_pref) {
        let prefer_dpi = [];
        let fallback_dpi = [];
        let rest = [];
        for (let s in sections) {
            let is_dpi = (s.action == "zapret" || s.action == "zapret2" || s.action == "byedpi");
            if (is_dpi && s.dpi_prefer_over_vpn) {
                if (s.dpi_fallback_to_vpn)
                    push(fallback_dpi, s);
                else
                    push(prefer_dpi, s);
            }
            else {
                push(rest, s);
            }
        }
        let first_vpn = -1;
        let last_vpn = -1;
        for (let i = 0; i < length(rest); i++) {
            let act = rest[i].action;
            if (act == "connection" || act == "proxy" || act == "outbound" || act == "vpn") {
                if (first_vpn < 0)
                    first_vpn = i;
                last_vpn = i;
            }
        }
        let ordered = [];
        if (first_vpn < 0) {
            for (let s in prefer_dpi)
                push(ordered, s);
            for (let s in rest)
                push(ordered, s);
            for (let s in fallback_dpi)
                push(ordered, s);
        }
        else {
            for (let i = 0; i < length(rest); i++) {
                if (i == first_vpn)
                    for (let s in prefer_dpi)
                        push(ordered, s);
                push(ordered, rest[i]);
                if (i == last_vpn)
                    for (let s in fallback_dpi)
                        push(ordered, s);
            }
        }
        sections = ordered;
    }

    let findings = [];
    let seen_key = {};
    function add_finding(code, severity, section, shadowed_by, sample, message_ru, message_en) {
        if (length(findings) >= MAX_FINDINGS)
            return;
        let k = code + "|" + section + "|" + shadowed_by + "|" + sample;
        if (seen_key[k])
            return;
        seen_key[k] = true;
        push(findings, { code, severity, section, shadowed_by, sample, message_ru, message_en });
    }

    for (let i = 0; i < length(sections); i++) {
        let up = sections[i];
        let up_unscoped_ports = up.ports == "";

        for (let j = i + 1; j < length(sections); j++) {
            let lo = sections[j];
            if (up.target_class == lo.target_class)
                continue;

            // 1. Wide 0.0.0.0/0 catchall without narrowing ports
            if (up_unscoped_ports && sources_cover(up.sources, lo.sources)) {
                for (let c in up.cidrs) {
                    if (is_wide_catchall_cidr(c)) {
                        add_finding(
                            "wide_catchall_blocks_below", "error", lo.name, up.name, c,
                            "Правило «" + lo.label + "» полностью затенено правилом «" + up.label + "» (" + c + " выше по порядку).",
                            "Rule '" + lo.label + "' is completely shadowed by '" + up.label + "' (" + c + " above it)."
                        );
                        break;
                    }
                }
            }

            // 2. fully_routed_ips above conflicting section with overlapping devices
            if (length(up.fully) > 0 && sources_overlap(up.fully, length(lo.fully) > 0 ? lo.fully : lo.sources)) {
                add_finding(
                    "fully_routed_shadows_lower", "warning", lo.name, up.name, up.fully[0],
                    "Устройство из «" + up.label + "» (весь трафик: " + up.fully[0] + ") перехватит трафик до правила «" + lo.label + "».",
                    "Fully-routed device in '" + up.label + "' (" + up.fully[0] + ") captures traffic before '" + lo.label + "'."
                );
            }

            if (!up_unscoped_ports || !sources_overlap(up.sources, lo.sources))
                continue;

            // 3. Domain shadowing
            for (let ud in up.domains) {
                for (let ld in lo.domains) {
                    if (domain_covers(ud, ld)) {
                        add_finding(
                            "domain_shadowed", "warning", lo.name, up.name, ld.host,
                            "Домен " + ld.host + " в «" + lo.label + "» перекрыт правилом «" + up.label + "» (" + ud.host + ").",
                            "Domain " + ld.host + " in '" + lo.label + "' is shadowed by '" + up.label + "' (" + ud.host + ")."
                        );
                        break;
                    }
                }
            }

            // 4. CIDR shadowing
            for (let uc in up.cidrs) {
                if (is_wide_catchall_cidr(uc))
                    continue;
                for (let lc_item in lo.cidrs) {
                    if (cidr_covers(uc, lc_item)) {
                        add_finding(
                            "cidr_shadowed", "warning", lo.name, up.name, lc_item,
                            "Подсеть " + lc_item + " в «" + lo.label + "» перекрыта подсетью " + uc + " в «" + up.label + "».",
                            "Subnet " + lc_item + " in '" + lo.label + "' is shadowed by " + uc + " in '" + up.label + "'."
                        );
                        break;
                    }
                }
            }

            // 5. Conflicting duplicate community list
            let lo_is_vpn = (lo.action == "connection" || lo.action == "proxy" || lo.action == "outbound" || lo.action == "vpn");
            if (!(up.dpi_prefer_over_vpn && !up.dpi_fallback_to_vpn && lo_is_vpn)) {
                for (let com in up.communities) {
                    if (index(lo.communities, com) >= 0) {
                        add_finding(
                            "duplicate_community_list", "warning", lo.name, up.name, com,
                            "Список «" + com + "» в «" + lo.label + "» перекрыт тем же списком в «" + up.label + "» выше.",
                            "Built-in list '" + com + "' in '" + lo.label + "' is shadowed by the same list in '" + up.label + "' above."
                        );
                    }
                }
            }
        }
    }

    // 6. Broad UDP DPI (discord-subnets.txt + 50000-65535) and unprotected Discord TCP check
    let has_discord_udp_only = null;
    let has_discord_tcp_dpi = false;
    for (let sec in sections) {
        let is_dpi = (sec.action == "zapret" || sec.action == "zapret2" || sec.action == "byedpi");
        if (!is_dpi)
            continue;
        let lists_joined = lc(join(" ", sec.domain_ip_lists));
        let has_discord_subnets = index(lists_joined, "discord-subnets") >= 0;
        let has_wide_udp = index(sec.ports + " " + sec.nfqws_opt, "50000-65535") >= 0;
        if (sec.action == "zapret" && has_discord_subnets && has_wide_udp) {
            add_finding(
                "broad_udp_dpi_subnets", "warning", sec.name, "", "discord-subnets.txt:50000-65535",
                "Секция «" + sec.label + "» сочетает discord-subnets.txt (включает Cloudflare 104.16.0.0/12) и порты 50000-65535 — фейковые STUN-пакеты могут повышать пинг и вызывать потери пакетов в играх.",
                "Section '" + sec.label + "' combines discord-subnets.txt (includes Cloudflare 104.16.0.0/12) with ports 50000-65535; fake STUN packets may add ping/packet loss in games."
            );
        }
        let lname = lc(sec.name + " " + sec.label);
        let is_discord_sec = index(lname, "discord") >= 0 || has_discord_subnets || index(sec.communities, "discord") >= 0;
        if (is_discord_sec) {
            let opt = sec.nfqws_opt;
            if (sec.action == "zapret" && index(opt, "--filter-udp") >= 0 && index(opt, "--filter-tcp") < 0)
                has_discord_udp_only = sec;
            else
                has_discord_tcp_dpi = true;
        }
    }
    if (has_discord_udp_only != null && !has_discord_tcp_dpi) {
        add_finding(
            "discord_tcp_unprotected", "warning", has_discord_udp_only.name, "", "discord-tcp",
            "Включена только UDP-секция голоса Discord («" + has_discord_udp_only.label + "»), но нет TCP-секции DPI для чата, видео и демонстрации экрана Discord.",
            "Only Discord UDP voice ('" + has_discord_udp_only.label + "') is enabled; Discord TCP (chat, video, screen share) has no DPI bypass section."
        );
    }

    let errors = 0;
    let warnings = 0;
    for (let f in findings) {
        if (f.severity == "error")
            errors++;
        else
            warnings++;
    }

    return {
        ok: true,
        sections_checked: length(sections),
        count: length(findings),
        errors,
        warnings,
        findings
    };
}

if (sourcepath(1) != null && sourcepath(1) != "")
    return { analyze_sections };

let mode = ARGV[0] || "run";

if (mode == "run") {
    let sections = uci_core.section_objects(CONFIG_NAME, "section");
    common.write_json(analyze_sections(sections));
    exit(0);
}
else if (mode == "check-fixture") {
    let data = common.read_json_file(ARGV[1]);
    let list = type(data) == "array" ? data : (type(data) == "object" ? (data.section || data.sections || []) : []);
    common.write_json(analyze_sections(list));
    exit(0);
}
else {
    warn("Usage: diagnostics/route_guard.uc <run|check-fixture> ...\n");
    exit(1);
}
