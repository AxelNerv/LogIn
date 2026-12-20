#!/usr/bin/env ucode

// Keep credentials, paths, query strings and fragments out of results and probes.
function parse_target(raw) {
    let value = lc(trim(raw || ""));
    let scheme = match(value, /^(https?):\/\//);
    if (scheme) value = substr(value, length(scheme[0]));
    let authority = split(value, /[\/?#]/)[0];
    if (scheme) authority = substr(authority, rindex(authority, "@") + 1);
    let host = authority;
    let port = null;
    if (substr(authority, 0, 1) == "[") {
        let parts = match(authority, /^\[([^]]+)\](:([0-9]+))?$/);
        if (!parts || length(iptoarr(parts[1])) != 16) return null;
        host = parts[1];
        port = parts[3];
    }
    else if (!iptoarr(authority)) {
        let parts = match(authority, /^([^:]+)(:([0-9]+))?$/);
        if (!parts) return null;
        host = replace(parts[1], /\.$/, "");
        port = parts[3];
    }

    let ip = iptoarr(host);
    if (ip) host = arrtoip(ip);
    else {
        if (!host || length(host) > 253 || match(host, /^[0-9.]+$/)) return null;
        for (let label in split(host, "."))
            if (!match(label, /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/)) return null;
    }
    if (port != null && (!match(port, /^[0-9]{1,5}$/) || int(port, 10) < 1 || int(port, 10) > 65535))
        return null;
    return { host, ip, port: port != null ? int(port, 10) : null, scheme: scheme ? scheme[1] : "" };
}

function family(bytes) {
    return bytes ? (length(bytes) == 16 ? 6 : 4) : null;
}

function parse(raw, options_json) {
    let target = parse_target(raw);
    if (!target) return { error: "target" };

    // Existing two-argument BlockCheck calls require a real health check.
    let options = { mode: "manual" };
    if (options_json) {
        try { options = json(options_json); } catch (e) { return { error: "options" }; }
        if (type(options) != "object") return { error: "options" };
    }
    let allowed = [ "mode", "network", "protocol", "ip_version", "port", "source_ip", "destination_ip" ];
    for (let key, value in options) {
        if (index(allowed, key) < 0) return { error: "options" };
        if (type(value) != "string" && !((key == "port" || key == "ip_version") && type(value) == "int"))
            return { error: key };
    }

    let mode = options.mode ?? "simulate";
    if (mode != "simulate" && mode != "manual") return { error: "mode" };
    let network = lc(options.network ?? "tcp");
    if (network != "tcp" && network != "udp") return { error: "network" };
    let source = options.source_ip ? iptoarr(trim(options.source_ip)) : null;
    if (options.source_ip && !source) return { error: "source_ip" };
    let destination = options.destination_ip ? iptoarr(trim(options.destination_ip)) : target.ip;
    if ((options.destination_ip && !destination) || (target.ip && arrtoip(destination) != target.host))
        return { error: "destination_ip" };
    let version = options.ip_version ?? family(destination) ?? family(source) ?? 4;
    if (!match("" + version, /^[46]$/) ||
        (destination && family(destination) != version) || (source && family(source) != version))
        return { error: "ip_version" };

    let protocol = lc(options.protocol ?? "");
    let http = target.scheme == "http" || (target.scheme == "" && protocol == "http");
    let port = options.port ?? target.port ?? (http ? 80 : 443);
    if (!match("" + port, /^[0-9]{1,5}$/)) return { error: "port" };
    port = int(port, 10);
    if (port < 1 || port > 65535) return { error: "port" };
    if (!protocol) {
        if (port == 53 && !target.scheme) protocol = "dns";
        else if (network == "udp") protocol = target.scheme == "https" || port == 443 ? "quic" : "unknown";
        else protocol = http || (!target.scheme && port == 80) ? "http" : "tls";
    }
    if (index([ "tls", "http", "quic", "dns", "stun", "bittorrent", "dtls", "ssh", "rdp", "ntp", "unknown" ], protocol) < 0 ||
        (network == "tcp" && (protocol == "quic" || protocol == "dtls")) ||
        (network == "udp" && (protocol == "tls" || protocol == "http")))
        return { error: "protocol" };

    return {
        mode, domain: target.host,
        context: {
            network, protocol, port, ip_version: int(version),
            source_ip: source ? arrtoip(source) : "",
            destination_ip: destination ? arrtoip(destination) : ""
        }
    };
}

// Compare bytes rather than packing an IPv6 address into an integer. A missing
// address is only ambiguous when the CIDR could apply to the requested family.
function matches_cidrs(values, address, version) {
    let bytes = address ? iptoarr(address) : null;
    let unknown = false;
    for (let value in type(values) == "array" ? values : [ values ]) {
        let parts = split("" + value, "/");
        let base = iptoarr(parts[0]);
        let limit = length(base) * 8;
        let prefix = length(parts) == 1 ? limit : int(parts[1], 10);
        if (!base || length(parts) > 2 || (length(parts) == 2 && !match(parts[1], /^[0-9]{1,3}$/)) || prefix > limit) {
            unknown = true;
            continue;
        }
        if (family(base) != version) continue;
        if (!bytes) {
            unknown = true;
            continue;
        }
        let bit = 0;
        for (; bit < prefix; bit += 8) {
            let shift = prefix - bit < 8 ? 8 - (prefix - bit) : 0;
            let pos = int(bit / 8);
            if ((bytes[pos] >> shift) != (base[pos] >> shift)) break;
        }
        if (bit >= prefix) return true;
    }
    return unknown ? null : false;
}

return { parse, matches_cidrs };
