#!/usr/bin/env ucode

let fs = require("fs");
let ip = require("core.ip");
let domain_config = require("config.domain");
let rule_config = require("config.rule");

function as_string(value) {
    return value == null ? "" : "" + value;
}

function json_decode_text(text) {
    try {
        return json(as_string(text));
    }
    catch (e) {
        return null;
    }
}

function read_json_file(path) {
    let data = fs.readfile(path);
    return data == null ? null : json_decode_text(data);
}

function write_text_file(path, text) {
    if (fs.writefile(path, text) !== length(text))
        return false;
    let info = fs.stat(path);
    return info && info.size == length(text);
}

function write_json_file(path, value) {
    return write_text_file(path, sprintf("%J", value) + "\n");
}

function array_or_empty(value) {
    return type(value) == "array" ? value : [];
}

function array_from_value(value) {
    if (value == null)
        return [];
    if (type(value) == "array")
        return value;
    return [ value ];
}

function object_or_empty(value) {
    return type(value) == "object" ? value : {};
}

function trim_string(value) {
    let text = as_string(value);
    let start_match = match(text, /^[ \t\r\n]*/);
    let start = start_match ? length(start_match[0]) : 0;
    let end = length(text);

    while (end > start && match(substr(text, end - 1, 1), /[ \t\r\n]/))
        end--;

    return substr(text, start, end - start);
}

function sort_values(values) {
    sort(values, function(first, second) {
        first = sprintf("%J", first);
        second = sprintf("%J", second);
        return first == second ? 0 : (first < second ? -1 : 1);
    });
    return values;
}

function unique_values(values) {
    values = sort_values(values);
    let result = [];
    let previous = null;
    let has_previous = false;

    for (let value in values) {
        let encoded = sprintf("%J", value);
        if (!has_previous || encoded != previous) {
            push(result, value);
            previous = encoded;
            has_previous = true;
        }
    }

    return result;
}

function create_source(path) {
    if (!write_json_file(path, { version: 3, rules: [] }))
        exit(1);
}

function ruleset_tag(section, name, kind) {
    kind = as_string(kind);
    return kind == ""
        ? as_string(section) + "-" + as_string(name) + "-ruleset"
        : as_string(section) + "-" + as_string(name) + "-" + kind + "-ruleset";
}

// sing-box merges a single default rule into the parent destination matchers.
// Separate domain/IP rules can instead require a match on the parent as well.
// Only fold the two plain-list fields, never scoped or logical rules.
function combine_plain_destinations(ruleset) {
    if (length(ruleset.rules) != 2)
        return;

    let combined = {};
    for (let rule in ruleset.rules) {
        if (type(rule) != "object" || length(keys(rule)) != 1)
            return;
        let key = keys(rule)[0];
        if ((key != "domain_suffix" && key != "ip_cidr") || type(rule[key]) != "array" || combined[key] != null)
            return;
        combined[key] = rule[key];
    }
    ruleset.rules = [ combined ];
}

function candidate_path(path) {
    let stamp = clock();
    return sprintf("%s.candidate.%d.%d", path, stamp[0], stamp[1]);
}

function patch_source_values(path, key, values, plain_list) {
    let ruleset = object_or_empty(read_json_file(path));
    values = array_or_empty(values);

    // Patching a file that is not there yet starts from an empty object, and
    // writing that back produced a rule set with rules but no version. sing-box
    // refuses to parse one - "missing rule-set version" - and refuses to start
    // at all, which after a reboot left a router with no service and nothing
    // pointing at the cause.
    if (int(ruleset.version || 0) < 1)
        ruleset.version = 3;

    if (type(ruleset.rules) != "array")
        ruleset.rules = [];

    let found = false;
    for (let rule in ruleset.rules) {
        if (type(rule) == "object" && rule[key] != null) {
            if (plain_list) {
                let plain = true;
                for (let field in keys(rule))
                    if (field != "domain_suffix" && field != "ip_cidr")
                        plain = false;
                if (!plain)
                    continue;
            }
            let merged = [];
            for (let item in array_or_empty(rule[key]))
                push(merged, item);
            for (let item in values)
                push(merged, item);
            if (plain_list) {
                let seen = {};
                for (let item in merged)
                    seen[item] = true;
                rule[key] = sort(keys(seen));
            }
            else
                rule[key] = unique_values(merged);
            found = true;
            break;
        }
    }

    if (!found) {
        let rule = {};
        rule[key] = values;
        push(ruleset.rules, rule);
    }

    if (plain_list)
        combine_plain_destinations(ruleset);

    let candidate = candidate_path(path);
    if (!write_json_file(candidate, ruleset) || !fs.rename(candidate, path)) {
        fs.unlink(candidate);
        exit(1);
    }
}

function patch_source(path, key, value_text) {
    patch_source_values(path, key, json_decode_text(value_text));
}

// Normalized, tagged records allow BusyBox sort -u to deduplicate across
// sources without building a second copy of the complete JSON in ucode.
function plain_record(value) {
    if (match(value, /[:\/]/) || match(value, /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\.?$/))
        return substr(value, -1) != "." && ip.nft_ip_or_cidr(value) ? "i" + value : null;

    let domain = domain_config.suffix_to_ascii(value);
    return domain != null ? "d" + domain : null;
}

function write_chunk(file, values) {
    if (!length(values))
        return true;
    let data = join("\n", values) + "\n";
    return file.write(data) === length(data);
}

// A buffered write can appear to succeed and fail only on close (ENOSPC).
function close_output(file, path) {
    if (!file)
        return false;
    let size = file.tell();
    file.close();
    let stat = fs.stat(path);
    return stat && size != null && stat.size === size;
}

function scan_plain(path, output, kind, chunk_size, invalid_path, counts_path) {
    let input = fs.open(path, "r");
    let records = fs.open(output, "w");
    let invalid = invalid_path ? fs.open(invalid_path, "w") : null;
    let counts = counts_path ? fs.open(counts_path, "w") : null;
    let ok = input && records && (!invalid_path || invalid) && (!counts_path || counts);
    let rejected = 0, accepted = 0, bytes = 0;
    let chunk = [];
    while (ok) {
        let line = input.read("line");
        if (!length(line))
            break;
        bytes += length(line);
        line = trim(rule_config.strip_list_comment(line));
        if (!length(line))
            continue;

        let record = plain_record(line);
        if (!record || (kind == "domains" && substr(record, 0, 1) != "d") ||
            (kind == "subnets" && substr(record, 0, 1) != "i")) {
            rejected++;
            if (invalid && invalid.write(line + "\n") !== length(line) + 1)
                ok = false;
            continue;
        }
        push(chunk, record);
        accepted++;
        if (length(chunk) >= chunk_size) {
            ok = write_chunk(records, chunk) && (!counts || write_chunk(counts, [ "" + length(chunk) ]));
            chunk = [];
        }
    }

    if (ok && length(chunk))
        ok = write_chunk(records, chunk) && (!counts || write_chunk(counts, [ "" + length(chunk) ]));
    // getline returns null on both EOF and read failure.
    let stat = fs.stat(path);
    ok = ok && stat && stat.size == bytes;
    if (input)
        input.close();
    ok = close_output(records, output) && ok;
    if (invalid)
        ok = close_output(invalid, invalid_path) && ok;
    if (counts)
        ok = close_output(counts, counts_path) && ok;
    return { ok: !!ok, rejected, accepted };
}

function write_part(file, text) {
    return file.write(text) === length(text);
}

// Each record has already been normalized. Stream a single headless rule
// (domain OR IP), including when a single source spans many input chunks.
function merge_records(paths, output, domains_only, addresses) {
    let result = { ok: false, domains: false, ips: false };
    if (!length(paths)) {
        result.ok = write_json_file(output, { version: 3, rules: [] });
        return result;
    }

    let command = "LC_ALL=C sort -u";
    for (let path in paths)
        command += " '" + replace(path, /'/g, "'\\''") + "'";
    let records = fs.popen(command, "r");
    if (!records)
        return result;
    let file = fs.open(output, "w");
    let ok = file && write_part(file, '{"version":3,"rules":[');
    let previous = "";
    while (ok) {
        let line = records.read("line");
        if (!length(line))
            break;
        let kind = substr(line, 0, 1);
        let value = rtrim(substr(line, 1));
        if ((kind != "d" && kind != "i") || !length(value)) {
            ok = false;
            break;
        }
        if (kind == "i" && domains_only)
            continue;
        if (kind == "i" && addresses != null)
            push(addresses, value);
        let prefix = ",";
        if (previous != kind) {
            prefix = (previous == "" ? "{" : "],") + (kind == "d" ? '"domain_suffix":[' : '"ip_cidr":[');
            result.domains = result.domains || kind == "d";
            result.ips = result.ips || kind == "i";
            previous = kind;
        }
        ok = write_part(file, prefix + sprintf("%J", value));
    }

    if (records.close() != 0)
        ok = false;
    if (file) {
        ok = ok && write_part(file, (previous == "" ? "" : "]}") + "]}\n");
        result.ok = close_output(file, output) && ok;
    }
    return result;
}

function import_plain_list(plain_path, ruleset_path, key, kind, chunk_size_text, invalid_path, counts_path) {
    let chunk_size = int(chunk_size_text || 5000);
    let records = candidate_path(ruleset_path);
    let stats = scan_plain(plain_path, records, kind, chunk_size > 0 ? chunk_size : 5000, invalid_path, counts_path);
    let ok = stats.ok;
    if (ok && stats.accepted) {
        let candidate = candidate_path(ruleset_path);
        ok = merge_records([ records ], candidate, false).ok;
        if (ok && (fs.stat(ruleset_path) || key != (kind == "domains" ? "domain_suffix" : "ip_cidr"))) {
            // Compatibility with patching pre-existing scoped or logical
            // rules. Merge once, independent of the number of input chunks.
            let value = read_json_file(candidate);
            fs.unlink(candidate);
            fs.unlink(records);
            if (!value)
                exit(1);
            patch_source_values(ruleset_path, key, value.rules[0][kind == "domains" ? "domain_suffix" : "ip_cidr"], true);
            return;
        }
        ok = ok && fs.rename(candidate, ruleset_path);
        if (!ok)
            fs.unlink(candidate);
    }
    fs.unlink(records);
    if (!ok)
        exit(1);
}

function extract_ip_cidr(json_path, output_path) {
    let ruleset = object_or_empty(read_json_file(json_path));
    let lines = [];

    for (let rule in array_or_empty(ruleset.rules)) {
        if (type(rule) != "object")
            continue;
        for (let ip in array_or_empty(rule.ip_cidr))
            push(lines, as_string(ip));
    }

    if (!write_text_file(output_path, length(lines) > 0 ? join("\n", lines) + "\n" : ""))
        exit(1);
}

function parse_port_number(value) {
    let text = trim_string(value);
    if (text == "" || match(text, /[^0-9]/))
        return null;

    let number = int(text);
    if (number < 1 || number > 65535)
        return null;

    return number;
}

function parse_port_interval(value, allow_open) {
    let text = trim_string(value);
    if (text == "")
        return null;

    let separator = index(text, ":") >= 0 ? ":" : (index(text, "-") >= 0 ? "-" : "");
    if (separator == "") {
        let port = parse_port_number(text);
        return port == null ? null : { start: port, end: port };
    }

    let parts = split(text, separator);
    if (length(parts) != 2)
        return null;

    let start = parts[0] == "" && allow_open ? 1 : parse_port_number(parts[0]);
    let end = parts[1] == "" && allow_open ? 65535 : parse_port_number(parts[1]);

    if (start == null || end == null || start > end)
        return null;

    return { start, end };
}

function normalize_port_intervals(intervals) {
    let sorted = [];
    for (let interval in array_or_empty(intervals)) {
        if (type(interval) == "object" && interval.start != null && interval.end != null)
            push(sorted, { start: int(interval.start), end: int(interval.end) });
    }

    sort(sorted, function(first, second) {
        if (first.start == second.start)
            return first.end - second.end;
        return first.start - second.start;
    });

    let result = [];
    for (let interval in sorted) {
        if (length(result) == 0) {
            push(result, interval);
            continue;
        }

        let last = result[length(result) - 1];
        if (interval.start <= last.end + 1) {
            if (interval.end > last.end)
                last.end = interval.end;
        }
        else {
            push(result, interval);
        }
    }

    return result;
}

function direct_port_filter(rule) {
    if (type(rule) != "object")
        return null;

    let intervals = [];
    for (let port in array_from_value(rule.port)) {
        let interval = parse_port_interval(port, false);
        if (interval != null)
            push(intervals, interval);
    }

    for (let port_range in array_from_value(rule.port_range)) {
        let interval = parse_port_interval(port_range, true);
        if (interval != null)
            push(intervals, interval);
    }

    return length(intervals) == 0 ? null : normalize_port_intervals(intervals);
}

function filter_is_empty(filter) {
    return type(filter) == "array" && length(filter) == 0;
}

function intersect_port_filters(first, second) {
    if (first == null)
        return second;
    if (second == null)
        return first;
    if (filter_is_empty(first) || filter_is_empty(second))
        return [];

    let result = [];
    for (let left in first) {
        for (let right in second) {
            let start = left.start > right.start ? left.start : right.start;
            let end = left.end < right.end ? left.end : right.end;
            if (start <= end)
                push(result, { start, end });
        }
    }

    return normalize_port_intervals(result);
}

function union_port_filters(first, second) {
    if (first == null || second == null)
        return null;

    let result = [];
    for (let item in first)
        push(result, item);
    for (let item in second)
        push(result, item);

    return normalize_port_intervals(result);
}

function extract_port_filter(rule) {
    if (type(rule) != "object")
        return null;

    let own_filter = direct_port_filter(rule);
    if (rule.type != "logical" || type(rule.rules) != "array")
        return own_filter;

    let mode = as_string(rule.mode);
    if (mode == "or") {
        let result = null;
        let initialized = false;

        for (let child in rule.rules) {
            let child_filter = extract_port_filter(child);
            if (!initialized) {
                result = child_filter;
                initialized = true;
            }
            else {
                result = union_port_filters(result, child_filter);
            }

            if (result == null)
                break;
        }

        return intersect_port_filters(own_filter, result);
    }

    let result = own_filter;
    for (let child in rule.rules) {
        result = intersect_port_filters(result, extract_port_filter(child));
        if (filter_is_empty(result))
            return result;
    }

    return result;
}

function nft_port_value(interval) {
    return interval.start == interval.end ? "" + interval.start : interval.start + "-" + interval.end;
}

function add_line(lines, value) {
    if (value != "")
        lines[value] = true;
}

function add_ip_cidr_values_to_nft_outputs(rule, port_filter, unscoped_lines, scoped_lines) {
    for (let ip in array_from_value(rule.ip_cidr)) {
        ip = trim_string(ip);
        if (ip == "")
            continue;

        if (port_filter == null) {
            add_line(unscoped_lines, ip);
            continue;
        }

        if (filter_is_empty(port_filter))
            continue;

        for (let interval in port_filter)
            add_line(scoped_lines, ip + " . " + nft_port_value(interval));
    }
}

function collect_ip_cidr_nft_outputs(rule, inherited_filter, unscoped_lines, scoped_lines) {
    if (type(rule) != "object")
        return;

    let own_filter = direct_port_filter(rule);
    let filter = intersect_port_filters(inherited_filter, own_filter);

    if (filter_is_empty(filter))
        return;

    if (rule.type == "logical" && type(rule.rules) == "array") {
        if (as_string(rule.mode) == "and") {
            for (let child in rule.rules) {
                filter = intersect_port_filters(filter, extract_port_filter(child));
                if (filter_is_empty(filter))
                    return;
            }
        }

        add_ip_cidr_values_to_nft_outputs(rule, filter, unscoped_lines, scoped_lines);

        for (let child in rule.rules)
            collect_ip_cidr_nft_outputs(child, filter, unscoped_lines, scoped_lines);

        return;
    }

    add_ip_cidr_values_to_nft_outputs(rule, filter, unscoped_lines, scoped_lines);
}

function write_lines(path, lines_object) {
    let lines = keys(lines_object);
    sort(lines, function(first, second) {
        return first == second ? 0 : (first < second ? -1 : 1);
    });

    if (!write_text_file(path, length(lines) > 0 ? join("\n", lines) + "\n" : ""))
        exit(1);
}

function collect_ruleset_subnets(ruleset, ports, ranges, unscoped, scoped) {
    if (type(ruleset) != "object" || type(ruleset.rules) != "array")
        return false;
    let filter = direct_port_filter({ port: ports, port_range: ranges });
    for (let rule in ruleset.rules)
        collect_ip_cidr_nft_outputs(rule, filter, unscoped, scoped);
    return true;
}

function extract_ip_cidr_nft_elements(json_path, unscoped_output_path, scoped_output_path, ports_text, port_ranges_text) {
    let ruleset = object_or_empty(read_json_file(json_path));
    let unscoped_lines = {};
    let scoped_lines = {};
    collect_ruleset_subnets(ruleset, array_or_empty(json_decode_text(ports_text)),
        array_or_empty(json_decode_text(port_ranges_text)), unscoped_lines, scoped_lines);

    write_lines(unscoped_output_path, unscoped_lines);
    write_lines(scoped_output_path, scoped_lines);
}

function value_has_domain_matchers(value) {
    if (type(value) == "array") {
        for (let item in value) {
            if (value_has_domain_matchers(item))
                return true;
        }
        return false;
    }

    if (type(value) != "object")
        return false;

    for (let key, item in value) {
        if (key == "domain" || key == "domain_suffix" || key == "domain_keyword" || key == "domain_regex") {
            if (type(item) == "array" && length(item) > 0)
                return true;
            if (type(item) == "string" && item != "")
                return true;
        }

        if (value_has_domain_matchers(item))
            return true;
    }

    return false;
}

function has_domain_matchers(path) {
    return value_has_domain_matchers(read_json_file(path));
}

function has_rules(path) {
    let ruleset = object_or_empty(read_json_file(path));
    return length(array_or_empty(ruleset.rules)) > 0;
}

function source_label(reference) {
    reference = as_string(reference);
    if (substr(reference, 0, 1) == "/")
        return replace(reference, /[[:cntrl:]]/g, "");
    if (!match(reference, /^https?:\/\//i))
        return "remote source";
    let host = require("core.url").host(reference);
    return match(host, /^[A-Za-z0-9.:-]+$/) ? host : "remote source";
}

function mask_urls(message) {
    return replace(as_string(message), /[A-Za-z][A-Za-z0-9+.-]*:\/\/[^[:space:]]+/g, source_label);
}

function list_error(reference, target, reason) {
    let stat = fs.stat(target);
    return source_label(reference) + ": " + reason + (stat && has_rules(target)
        ? ", keeping previous list, last_applied=" + stat.mtime
        : ", inactive (no usable cache)");
}

function new_batch() {
    return { files: [], temporary: [], obsolete: [] };
}

function stage_file(batch, target) {
    let candidate = candidate_path(target);
    push(batch.files, { target, candidate });
    push(batch.temporary, candidate);
    return candidate;
}

function discard_batch(batch) {
    for (let path in batch.temporary)
        fs.unlink(path);
}

function files_identical(first, second) {
    let a = fs.stat(first);
    let b = fs.stat(second);
    if (!a || !b || a.size !== b.size)
        return false;
    let fa = fs.open(first, "r");
    let fb = fs.open(second, "r");
    if (!fa || !fb) {
        if (fa) fa.close();
        if (fb) fb.close();
        return false;
    }
    let same = true;
    while (true) {
        let ca = fa.read(16384);
        let cb = fb.read(16384);
        if (ca !== cb) {
            same = false;
            break;
        }
        if (ca == null || length(ca) == 0)
            break;
    }
    fa.close();
    fb.close();
    return same;
}

// Prepare rollback links before replacing any file. A rejected nft transaction
// leaves the kernel untouched, and all published files must revert together.
function publish_batch(batch, apply) {
    let ok = true;
    for (let file in batch.files) {
        if (!fs.stat(file.target))
            continue;
        if (files_identical(file.candidate, file.target)) {
            file.unchanged = true;
            continue;
        }
        let backup = file.candidate + ".previous";
        if (system([ "ln", file.target, backup ]) != 0) {
            ok = false;
            break;
        }
        file.backup = backup;
    }
    for (let file in batch.files) {
        if (!ok)
            break;
        if (file.unchanged) {
            fs.unlink(file.candidate);
            continue;
        }
        ok = file.published = !!fs.rename(file.candidate, file.target);
    }
    if (ok && apply) {
        try {
            ok = apply();
        }
        catch (e) {
            ok = false;
        }
    }
    for (let file in batch.files) {
        if (!ok && file.published) {
            if (file.backup) {
                if (!fs.rename(file.backup, file.target))
                    warn("Failed to restore list ", file.target, "; backup retained at ", file.backup, "\n");
            }
            else
                fs.unlink(file.target);
        }
        else if (file.backup)
            fs.unlink(file.backup);
    }
    if (ok)
        for (let path in batch.obsolete)
            fs.unlink(path);
    discard_batch(batch);
    return ok;
}

// Only remote parts have to survive between generations. Local files are
// always read fresh. Never seed the new result from an old combined rule.
function stage_lists(batch, target, references, domains_only, download, report, kind) {
    let paths = [];
    let seen = {};
    let cache_prefix = target + ".source.";
    let available = {};
    let ok = true;
    for (let reference in references) {
        if (seen[reference])
            continue;
        seen[reference] = true;
        let remote = match(reference, /^https?:\/\//i);
        let source = reference;
        let cache;
        if (remote) {
            cache = cache_prefix + require("singbox.rulesets").hash12(reference);
            available[cache] = true;
            if (!download) {
                if (fs.stat(cache))
                    push(paths, cache);
                else
                    report(source_label(reference) + ": inactive (waiting for first download)");
                continue;
            }
            source = candidate_path(target);
            push(batch.temporary, source);
            if (!download(reference, source)) {
                report(list_error(reference, target, "download failed"));
                ok = false;
                continue;
            }
        }

        let records = remote ? stage_file(batch, cache) : candidate_path(target);
        if (!remote)
            push(batch.temporary, records);
        let stats = scan_plain(source, records, kind || "", 5000);
        if (remote)
            fs.unlink(source);
        if (!stats.ok || stats.rejected || !stats.accepted) {
            report(list_error(reference, target, !stats.ok ? "not found or unreadable" :
                "invalid or empty list, rejected=" + stats.rejected));
            ok = false;
            continue;
        }
        push(paths, records);
    }
    if (!ok)
        return null;

    let candidate = stage_file(batch, target);
    let addresses = download && !domains_only ? [] : null;
    let merged = merge_records(paths, candidate, domains_only, addresses);
    merged.addresses = addresses;
    if (!merged.ok || (length(paths) && !merged.domains && !merged.ips)) {
        report("Failed to build a usable domain/IP list for " + target);
        return null;
    }
    for (let path in fs.glob(cache_prefix + "*"))
        if (!available[path] && match(substr(path, length(cache_prefix)), /^[0-9a-f]{12}$/))
            push(batch.obsolete, path);
    return merged;
}

function module_exports() {
    return {
        new_batch,
        stage_file,
        stage_lists,
        publish_batch,
        discard_batch,
        source_label,
        mask_urls,
        create_source,
        patch_source,
        patch_source_values,
        import_plain_list,
        extract_ip_cidr,
        collect_ruleset_subnets,
        extract_ip_cidr_nft_elements,
        has_domain_matchers,
        has_rules,
        ruleset_tag,
        read_json_file,
        write_json_file
    };
}

if (sourcepath(1) != null && sourcepath(1) != "")
    return module_exports();

let mode = ARGV[0] || "";

if (mode == "create-source")
    create_source(ARGV[1]);
else if (mode == "tag")
    print(ruleset_tag(ARGV[1], ARGV[2], ARGV[3]), "\n");
else if (mode == "patch-source")
    patch_source(ARGV[1], ARGV[2], ARGV[3]);
else if (mode == "import-plain-list")
    import_plain_list(ARGV[1], ARGV[2], ARGV[3], ARGV[4], ARGV[5], ARGV[6], ARGV[7]);
else if (mode == "extract-ip-cidr")
    extract_ip_cidr(ARGV[1], ARGV[2]);
else if (mode == "extract-ip-cidr-nft")
    extract_ip_cidr_nft_elements(ARGV[1], ARGV[2], ARGV[3], ARGV[4] || "[]", ARGV[5] || "[]");
else if (mode == "has-domain-matchers")
    exit(has_domain_matchers(ARGV[1]) ? 0 : 1);
else if (mode == "has-rules")
    exit(has_rules(ARGV[1]) ? 0 : 1);
else {
    warn("Usage: routing/rulesets.uc <create-source|tag|patch-source|import-plain-list|extract-ip-cidr|extract-ip-cidr-nft|has-domain-matchers|has-rules> ...\n");
    exit(1);
}
