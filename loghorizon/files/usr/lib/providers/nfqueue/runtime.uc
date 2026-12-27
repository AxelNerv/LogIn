#!/usr/bin/env ucode

let fs = require("fs");
let constants = require("core.constants");
let uci_core = require("core.uci");
let runtime_constants = require("singbox.constants");

const CONFIG_NAME = getenv("LOGHORIZON_CONFIG_NAME") || constants.LOGHORIZON_CONFIG_NAME || "loghorizon";
const LIB_DIR = getenv("LOGHORIZON_LIB") || "/usr/lib/loghorizon";
const SB_TPROXY_INBOUND_TAG = getenv("SB_TPROXY_INBOUND_TAG") || constants.SB_TPROXY_INBOUND_TAG || "tproxy-in";
const NFT_TABLE_NAME = getenv("NFT_TABLE_NAME") || constants.NFT_TABLE_NAME || "LogHorizonTable";

function as_string(value) {
    return value == null ? "" : "" + value;
}

function bool_value(value) {
    value = lc(as_string(value));
    return value == "1" || value == "true" || value == "yes" || value == "on";
}

function write_json(value) {
    print(sprintf("%J", value), "\n");
}

function read_stdin() {
    let input = fs.open("/dev/stdin", "r");
    if (!input)
        return "";
    let data = input.read("all");
    input.close();
    return data == null ? "" : as_string(data);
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

function command_output(command) {
    let pipe = fs.popen(command, "r");
    if (!pipe)
        return "";

    let data = pipe.read("all");
    let status = pipe.close();
    if (status != 0 || data == null)
        return "";
    return as_string(data);
}

function command_output_from_args(args) {
    return command_output(command_from_args(args));
}

function command_capture_from_args(args) {
    let pipe = fs.popen(command_from_args(args) + " 2>&1", "r");
    if (!pipe)
        return { status: 127, output: "failed to execute provider validation" };
    let output = pipe.read("all");
    let status = int(pipe.close());
    if (status > 255)
        status = int(status / 256);
    return { status, output: output == null ? "" : as_string(output) };
}

function command_status(command) {
    let status = int(system(command));
    return status > 255 ? int(status / 256) : status;
}

function command_success(command) {
    return command_status(command + " >/dev/null 2>&1") == 0;
}

function command_success_from_args(args) {
    return system(command_from_args(args) + " >/dev/null 2>&1") == 0;
}

function module_command(args) {
    let command_args = [ "ucode", "-L", LIB_DIR ];
    for (let arg in args)
        push(command_args, arg);
    return command_from_args(command_args);
}

function module_success(args) {
    return command_success(module_command(args));
}

function log_message(message, level) {
    level = as_string(level || "info");
    command_success_from_args([ "logger", "-t", "loghorizon", "[" + level + "] " + as_string(message) ]);
}

function object_or_empty(value) {
    return type(value) == "object" ? value : {};
}

function array_or_empty(value) {
    return type(value) == "array" ? value : [];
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

function bool_option(section, key, fallback) {
    let value = object_or_empty(section)[key];
    return value == null ? !!fallback : bool_value(value);
}

function section_name(section) {
    return as_string(object_or_empty(section)[".name"]);
}

function uci_sections(type_name) {
    return uci_core.section_objects(CONFIG_NAME, as_string(type_name));
}

function uci_settings() {
    return object_or_empty(uci_core.get_all(CONFIG_NAME, "settings"));
}

function provider_config(provider) {
    let cfg = object_or_empty(provider.config({
        constants,
        lib_dir: LIB_DIR
    }));

    cfg.kind = as_string(cfg.kind);
    cfg.action = as_string(cfg.action || cfg.kind);
    cfg.check_path = as_string(cfg.check_path || (LIB_DIR + "/providers/" + cfg.kind + "/check.uc"));
    cfg.legacy_runtime_base = as_string(cfg.legacy_runtime_base);
    cfg.provider_base_dir = as_string(cfg.provider_base_dir);
    cfg.hostlist_dir = as_string(cfg.hostlist_dir);
    cfg.base_args = array_or_empty(cfg.base_args);
    return cfg;
}

function normalize_strategy(cfg, value) {
    return cfg.validator().strategy_or_default(value, cfg.default_strategy);
}

function strategy_words(value) {
    value = replace(as_string(value), /[\t\r\n]/g, " ");
    value = replace(value, / +/g, " ");
    value = replace(value, /^ /, "");
    value = replace(value, / $/, "");
    return value == "" ? [] : split(value, " ");
}

function enabled_sections(cfg) {
    let result = [];
    for (let section in uci_sections("section"))
        if (bool_option(section, "enabled", true) && option(section, "action", "") == cfg.action)
            push(result, section);
    return result;
}

function hex_digit_value(value) {
    let pos = index("0123456789abcdef", lc(as_string(value)));
    return pos >= 0 ? pos : null;
}

function parse_number(value) {
    value = lc(trim(as_string(value)));
    if (value == "")
        return null;
    if (substr(value, 0, 2) == "0x") {
        value = substr(value, 2);
        let result = 0;
        for (let i = 0; i < length(value); i++) {
            let digit = hex_digit_value(substr(value, i, 1));
            if (digit == null)
                return null;
            result = result * 16 + digit;
        }
        return result;
    }
    return match(value, /^[0-9]+$/) == null ? null : int(value);
}

function route_mark_value(cfg, index_value) {
    return parse_number(cfg.route_mark_base) + int(index_value);
}

function route_mark_hex(cfg, index_value) {
    return sprintf("0x%08x", route_mark_value(cfg, index_value));
}

function queue_number(cfg, index_value) {
    return int(cfg.queue_base) + int(index_value) - 1;
}

function queue_range_end(cfg) {
    return int(cfg.queue_base) + int(cfg.queue_range_size) - 1;
}

function queue_counters(cfg, sections, ruleset) {
    let by_queue = {};
    for (let line in split(as_string(ruleset), "\n")) {
        let matched = match(line, /meta l4proto (tcp|udp) counter packets ([0-9]+) bytes ([0-9]+) queue[^0-9]*([0-9]+)/);
        if (matched == null)
            continue;

        let queue = as_string(int(matched[4]));
        if (by_queue[queue] == null)
            by_queue[queue] = { tcp_packets: 0, tcp_bytes: 0, udp_packets: 0, udp_bytes: 0, rule_count: 0 };

        let item = by_queue[queue];
        let protocol = as_string(matched[1]);
        item[protocol + "_packets"] += int(matched[2]);
        item[protocol + "_bytes"] += int(matched[3]);
        item.rule_count++;
    }

    let result = [];
    let index_value = 1;
    for (let section in sections) {
        let queue = queue_number(cfg, index_value);
        let counters = object_or_empty(by_queue[as_string(queue)]);
        let tcp_packets = int(counters.tcp_packets || 0);
        let udp_packets = int(counters.udp_packets || 0);
        push(result, {
            section: section_name(section),
            queue,
            rule_present: int(counters.rule_count || 0) >= 2,
            tcp_packets,
            tcp_bytes: int(counters.tcp_bytes || 0),
            udp_packets,
            udp_bytes: int(counters.udp_bytes || 0),
            total_packets: tcp_packets + udp_packets
        });
        index_value++;
    }
    return result;
}

function provider_available(cfg) {
    let stat = fs.stat(cfg.provider_bin);
    return stat != null && stat.mode != null && (int(stat.mode) & 73) != 0;
}

function package_installed(cfg) {
    return module_success([ LIB_DIR + "/core/packages.uc", "installed", cfg.package_name ]);
}

function package_version_from_manager(cfg) {
    return trim(command_output_from_args([ "ucode", "-L", LIB_DIR, LIB_DIR + "/core/packages.uc", "version", cfg.package_name ]));
}

function first_line_version_field(value) {
    let newline = index(value, "\n");
    let line = newline >= 0 ? substr(value, 0, newline) : value;
    if (match(line, /^.*version[ \t]*/) == null)
        return "";
    let fields = split(trim(replace(line, /^.*version[ \t]*/, "")), /[ \t\r\n]+/);
    return length(fields) > 0 ? as_string(fields[0]) : "";
}

function package_version(cfg) {
    let version = package_version_from_manager(cfg);
    if (version == "" && provider_available(cfg))
        version = first_line_version_field(command_output_from_args([ cfg.provider_bin, "--version" ]));
    return version;
}

function standalone_service_enabled(cfg) {
    return fs.stat(cfg.service_init) != null && command_success_from_args([ cfg.service_init, "enabled" ]);
}

function standalone_service_running(cfg) {
    return fs.stat(cfg.service_init) != null && command_success_from_args([ cfg.service_init, "status" ]);
}

function standalone_uci_config_present(cfg) {
    return fs.stat("/etc/config/" + cfg.config_name) != null && uci_core.exists(cfg.config_name + ".config");
}

function luci_app_installed(cfg) {
    return module_success([ LIB_DIR + "/core/packages.uc", "installed", cfg.luci_package ]) ||
        fs.stat(cfg.luci_menu) != null ||
        fs.stat(cfg.luci_acl) != null;
}

function runtime_pid_running(pid) {
    pid = as_string(pid);
    return match(pid, /^[0-9]+$/) != null && command_success_from_args([ "kill", "-0", pid ]);
}

function file_first_line(path) {
    let data = fs.readfile(as_string(path));
    if (data == null)
        return "";
    let newline = index(data, "\n");
    return trim(newline >= 0 ? substr(data, 0, newline) : data);
}

function read_proc_cmdline(pid) {
    let cmdline = fs.readfile("/proc/" + as_string(pid) + "/cmdline");
    if (cmdline == null)
        return null;
    return join(" ", split(cmdline, "\x00"));
}

function proc_ppid(pid) {
    let stat = fs.readfile("/proc/" + as_string(pid) + "/stat");
    if (stat == null)
        return "";
    let rparen = rindex(stat, ")");
    if (rparen < 0)
        return "";
    let fields = split(trim(substr(stat, rparen + 1)), /[ \t\r\n]+/);
    return length(fields) >= 2 && match(fields[1], /^[0-9]+$/) != null ? as_string(fields[1]) : "";
}

function self_pid() {
    let stat = fs.readfile("/proc/self/stat");
    if (stat == null)
        return "";
    let space = index(stat, " ");
    return space > 0 ? substr(stat, 0, space) : "";
}

function pid_matches_expected(pid, expected_needle) {
    expected_needle = as_string(expected_needle);
    if (expected_needle == "")
        return true;
    let cmdline = read_proc_cmdline(pid);
    if (cmdline == null)
        return true;
    return index(cmdline, expected_needle) >= 0;
}

function trim_log_file_if_large(logfile) {
    logfile = as_string(logfile);
    if (logfile == "")
        return;
    let st = fs.stat(logfile);
    if (st == null || int(st.size || 0) <= 262144)
        return;
    let data = fs.readfile(logfile);
    if (data == null || length(data) <= 32768)
        return;
    fs.writefile(logfile, substr(data, length(data) - 32768));
}

function last_nonempty_line(path) {
    let data = fs.readfile(as_string(path));
    if (data == null || data == "")
        return "";
    let last = "";
    for (let line in split(data, "\n")) {
        line = trim(replace(as_string(line), /\r/g, ""));
        if (line != "")
            last = line;
    }
    if (length(last) > 200)
        last = substr(last, 0, 200) + "...";
    return last;
}

function kill_pid_checked(pid, signal, expected_needle) {
    pid = as_string(pid);
    if (pid == "" || !pid_matches_expected(pid, expected_needle))
        return;
    if (signal == "9") {
        if (runtime_pid_running(pid))
            command_success_from_args([ "kill", "-9", pid ]);
    }
    else {
        command_success_from_args([ "kill", pid ]);
    }
}

function kill_pidfile_process(path, signal, expected_needle) {
    kill_pid_checked(file_first_line(path), signal, expected_needle);
}

function pidfiles_in_dir(path) {
    if (fs.stat(path) == null)
        return [];

    let output = command_output_from_args([ "find", path, "-maxdepth", "1", "-type", "f", "-name", "*.pid" ]);
    let result = [];
    for (let line in split(output, "\n")) {
        line = trim(as_string(line));
        if (line != "")
            push(result, line);
    }
    return result;
}

function live_pid_count(path) {
    let count = 0;
    for (let pidfile in pidfiles_in_dir(path)) {
        let pid = file_first_line(pidfile);
        if (runtime_pid_running(pid))
            count++;
        else {
            try { fs.unlink(pidfile); } catch (e) {}
        }
    }
    return count;
}

function ensure_runtime_dirs(cfg) {
    return command_success_from_args([ "mkdir", "-p", cfg.state_dir, cfg.pid_dir, cfg.child_pid_dir, cfg.log_dir ]);
}

function uci_value_contains(value, needle) {
    needle = as_string(needle);
    if (needle == "")
        return false;

    if (type(value) == "array") {
        for (let item in value)
            if (uci_value_contains(item, needle))
                return true;
        return false;
    }

    if (type(value) == "object") {
        for (let key in keys(value))
            if (uci_value_contains(value[key], needle))
                return true;
        return false;
    }

    return index(as_string(value), needle) >= 0;
}

function legacy_runtime_path_present(cfg) {
    if (cfg.legacy_runtime_base == "")
        return false;

    if (uci_value_contains(uci_settings(), cfg.legacy_runtime_base))
        return true;
    for (let section in uci_sections("section"))
        if (uci_value_contains(section, cfg.legacy_runtime_base))
            return true;

    return fs.stat(cfg.legacy_runtime_base) != null;
}

function stop_legacy_runtime_processes(cfg) {
    if (cfg.legacy_runtime_base == "")
        return;
    let needle = cfg.legacy_runtime_base + "/nfq/nfqws";
    for (let line in split(command_output_from_args([ "ps", "w" ]), "\n")) {
        if (index(line, needle) < 0)
            continue;
        let fields = split(trim(as_string(line)), /[ \t\r\n]+/);
        if (length(fields) > 0)
            command_success_from_args([ "kill", fields[0] ]);
    }
}

function cleanup_legacy_runtime(cfg) {
    if (cfg.legacy_runtime_base == "")
        return;
    stop_legacy_runtime_processes(cfg);
    command_success_from_args([ "rm", "-rf", cfg.legacy_runtime_base ]);
}

function expand_strategy(cfg, value) {
    value = as_string(value);
    if (cfg.legacy_runtime_base == "" || cfg.provider_base_dir == "")
        return value;
    return replace(value, cfg.legacy_runtime_base, cfg.provider_base_dir);
}

function base_args(cfg) {
    return cfg.base_args;
}

function raw_strategy(cfg, section) {
    return normalize_strategy(cfg, option(section, cfg.strategy_option, ""));
}

function strategy_args(cfg, queue, raw_opt, dry_run) {
    let args = [ cfg.binary, "--qnum=" + as_string(queue) ];
    for (let arg in base_args(cfg))
        push(args, arg);
    if (dry_run)
        push(args, "--dry-run");
    for (let word in strategy_words(raw_opt))
        push(args, word);
    return args;
}

function native_strategy_validation(cfg, queue, raw_opt) {
    let captured = command_capture_from_args(strategy_args(cfg, queue, raw_opt, true));
    let message = trim(replace(as_string(captured.output), /[\r\n\t]+/g, " "));
    message = replace(message, / +/g, " ");
    if (length(message) > 512)
        message = substr(message, 0, 512) + "...";
    return {
        valid: captured.status == 0,
        status: captured.status,
        message: captured.status == 0 ? "" : (message != "" ? message : "provider dry-run failed without output")
    };
}

function validate_strategy_or_exit(cfg, section_name_value, queue, raw_opt) {
    let result = cfg.validator().validate_strategy(cfg.validator_kind, raw_opt, cfg.legacy_default_strategy);
    if (!result.valid) {
        log_message("Invalid " + cfg.binary_name + " strategy for rule '" + section_name_value + "': " + result.message, "fatal");
        exit(1);
    }
    let native_result = native_strategy_validation(cfg, queue, raw_opt);
    if (!native_result.valid) {
        log_message("Invalid " + cfg.binary_name + " strategy for rule '" + section_name_value +
            "' (provider dry-run exit " + native_result.status + "): " + native_result.message, "fatal");
        exit(1);
    }
}

function supervisor_command(cfg, queue, raw_opt, child_pidfile) {
    let args = strategy_args(cfg, queue, raw_opt, false);
    return command_from_args(args) + " & child=$!; echo $child > " + shell_quote(child_pidfile) + "; wait $child; rc=$?; rm -f " + shell_quote(child_pidfile) + "; exit $rc";
}

function supervisor(cfg, section, queue, raw_opt, child_pidfile, logfile) {
    let base_delay = int(cfg.respawn_delay || "5");
    if (base_delay < 1)
        base_delay = 5;
    let delay = base_delay;
    let max_delay = 30;

    while (true) {
        trim_log_file_if_large(logfile);
        if (!provider_available(cfg)) {
            print(command_output_from_args([ "date", "+%Y-%m-%d %H:%M:%S" ]), " Provider ", cfg.binary, " is not executable; retrying in ", delay, " seconds\n");
            sleep(delay * 1000);
            if (delay < max_delay)
                delay = delay * 2 > max_delay ? max_delay : delay * 2;
            continue;
        }

        let started_at = int(clock()[0]);
        let rc = command_status("sh -c " + shell_quote(supervisor_command(cfg, queue, raw_opt, child_pidfile)));
        let ran_for = int(clock()[0]) - started_at;
        if (ran_for >= 30)
            delay = base_delay;
        print(command_output_from_args([ "date", "+%Y-%m-%d %H:%M:%S" ]), " ", cfg.binary_name, " for rule ", as_string(section), " exited with code ", rc, "; respawning in ", delay, " seconds\n");
        sleep(delay * 1000);
        if (ran_for < 30 && delay < max_delay)
            delay = delay * 2 > max_delay ? max_delay : delay * 2;
    }
}

function find_orphan_provider_pids(cfg) {
    let dir = fs.opendir("/proc");
    if (!dir)
        return { supervisors: [], children: [] };

    let me = self_pid();
    let sup_needle = as_string(cfg.runtime_path) + " supervisor ";
    let bin_prefix = as_string(cfg.binary) + " --qnum=";
    let q_min = int(cfg.queue_base || 4000);
    // Keep strictly below autotune/switch/endurance queues (4201..4235 for zapret).
    let q_max = q_min + 199;
    let entries = [];
    let entry;
    while ((entry = dir.read()) != null) {
        if (entry != me && match(entry, /^[0-9]+$/) != null)
            push(entries, entry);
    }
    dir.close();

    let sup_map = {};
    let supervisors = [];
    let proc_info = [];
    for (let pid in entries) {
        let cmdline = read_proc_cmdline(pid);
        if (cmdline == null || cmdline == "")
            continue;
        let ppid = proc_ppid(pid);
        push(proc_info, { pid, ppid, cmdline });
        if (sup_needle != " supervisor " && index(cmdline, sup_needle) >= 0) {
            sup_map[pid] = true;
            push(supervisors, pid);
        }
    }

    let sh_map = {};
    let child_map = {};
    let children = [];
    for (let info in proc_info) {
        if (sup_map[info.ppid]) {
            sh_map[info.pid] = true;
            child_map[info.pid] = true;
            push(children, info.pid);
        }
    }
    for (let info in proc_info) {
        if (child_map[info.pid] || sup_map[info.pid])
            continue;
        if (sh_map[info.ppid] && index(info.cmdline, cfg.binary_name) >= 0) {
            child_map[info.pid] = true;
            push(children, info.pid);
            continue;
        }
        if (info.ppid == "1" && index(info.cmdline, bin_prefix) >= 0) {
            let m = match(info.cmdline, /--qnum=([0-9]+)/);
            if (m != null) {
                let q = int(m[1], 10);
                if (q >= q_min && q <= q_max) {
                    child_map[info.pid] = true;
                    push(children, info.pid);
                }
            }
        }
    }

    return { supervisors, children };
}

function stop_runtime(cfg) {
    let orphans = find_orphan_provider_pids(cfg);
    let sup_pids = {};
    let child_pids = {};

    for (let pidfile in pidfiles_in_dir(cfg.pid_dir)) {
        let pid = file_first_line(pidfile);
        if (pid != "" && pid_matches_expected(pid, "supervisor"))
            sup_pids[pid] = true;
    }
    for (let pid in orphans.supervisors)
        sup_pids[pid] = true;

    for (let pidfile in pidfiles_in_dir(cfg.child_pid_dir)) {
        let pid = file_first_line(pidfile);
        if (pid != "" && pid_matches_expected(pid, cfg.binary_name))
            child_pids[pid] = true;
    }
    for (let pid in orphans.children)
        child_pids[pid] = true;

    let any_sent = false;
    for (let pid in keys(sup_pids)) {
        kill_pid_checked(pid, "", "supervisor");
        any_sent = true;
    }
    for (let pid in keys(child_pids)) {
        kill_pid_checked(pid, "", "");
        any_sent = true;
    }

    if (any_sent) {
        sleep(1000);
        for (let pid in keys(sup_pids))
            kill_pid_checked(pid, "9", "supervisor");
        for (let pid in keys(child_pids))
            kill_pid_checked(pid, "9", "");
    }

    let remove_args = [ "rm", "-rf", cfg.pid_dir, cfg.child_pid_dir, cfg.log_dir ];
    if (cfg.hostlist_dir != "")
        push(remove_args, cfg.hostlist_dir);
    if (cfg.legacy_runtime_base != "")
        push(remove_args, cfg.legacy_runtime_base);
    command_success_from_args(remove_args);
}

function start_rule(cfg, section, index_value) {
    let name = section_name(section);
    let queue = queue_number(cfg, index_value);
    let mark = route_mark_hex(cfg, index_value);
    let raw_opt = expand_strategy(cfg, raw_strategy(cfg, section));
    validate_strategy_or_exit(cfg, name, queue, raw_opt);

    let pidfile = cfg.pid_dir + "/" + name + ".pid";
    let child_pidfile = cfg.child_pid_dir + "/" + name + ".pid";
    let logfile = cfg.log_dir + "/" + name + ".log";

    log_message("Starting " + cfg.binary_name + " for rule '" + name + "' on queue " + queue + " with mark " + mark, "info");
    let command = command_from_args([
        "ucode",
        "-L", LIB_DIR,
        cfg.runtime_path,
        "supervisor",
        name,
        "" + queue,
        raw_opt,
        child_pidfile,
        logfile
    ]) + " >>" + shell_quote(logfile) + " 2>&1 1000>&- & echo $!";
    let pid = trim(command_output("sh -c " + shell_quote(command)));
    if (pid == "" || fs.writefile(pidfile, pid + "\n") == null) {
        log_message(cfg.binary_name + " failed to start for rule '" + name + "'. Check " + logfile + ". Aborted.", "fatal");
        exit(1);
    }

    let child_started = false;
    for (let attempt = 0; attempt < 3; attempt++) {
        sleep(500);
        if (!runtime_pid_running(pid)) {
            log_message(cfg.binary_name + " failed to start for rule '" + name + "'. Check " + logfile + ". Aborted.", "fatal");
            exit(1);
        }

        let child_pid = file_first_line(child_pidfile);
        if (child_pid != "" && runtime_pid_running(child_pid)) {
            child_started = true;
            break;
        }
    }

    if (!child_started) {
        kill_pidfile_process(pidfile, "", "supervisor");
        kill_pidfile_process(child_pidfile, "", cfg.binary_name);
        sleep(200);
        kill_pidfile_process(pidfile, "9", "supervisor");
        kill_pidfile_process(child_pidfile, "9", cfg.binary_name);
        let detail = last_nonempty_line(logfile);
        let suffix = detail != "" ? " Last log: " + detail + "." : "";
        log_message(cfg.binary_name + " failed to start for rule '" + name + "' (child process is not running). Check " + logfile + "." + suffix + " Aborted.", "fatal");
        exit(1);
    }
}

function queue_owned_in_proc(queue) {
    let data = fs.readfile("/proc/net/netfilter/nfnetlink_queue");
    if (data == null || data == "")
        return false;
    let needle = "" + int(queue);
    for (let line in split(data, "\n")) {
        let fields = split(trim(as_string(line)), /[ \t]+/);
        if (length(fields) >= 2 && as_string(fields[0]) == needle)
            return true;
    }
    return false;
}

function resolve_live_rule_queue(cfg, target_name, mangle_output) {
    let config_path = option(uci_settings(), "config_path", "/etc/sing-box/config.json");
    let raw_cfg = fs.readfile(config_path);
    if (raw_cfg == null || raw_cfg == "")
        return null;
    let parsed = null;
    try { parsed = json(raw_cfg); } catch (e) { return null; }
    let tag_name = runtime_constants.tag(target_name, "out");
    let mark_num = null;
    for (let outbound in array_or_empty(parsed && parsed.outbounds)) {
        if (type(outbound) == "object" && outbound.type == "direct" && outbound.tag == tag_name && outbound.routing_mark != null) {
            mark_num = int(outbound.routing_mark);
            break;
        }
    }
    if (mark_num == null)
        return null;
    let mark_hex = sprintf("0x%08x", mark_num);
    let mark_short = sprintf("0x%x", mark_num);
    for (let line in split(as_string(mangle_output), "\n")) {
        if (index(line, mark_hex) < 0 && index(line, mark_short) < 0)
            continue;
        let m = match(line, /queue[^0-9]*([0-9]+)/);
        if (m != null)
            return int(m[1], 10);
    }
    return null;
}

function kill_rule_processes(cfg, target_name, queue, pidfile, child_pidfile) {
    let sup_pid = file_first_line(pidfile);
    let child_pid = file_first_line(child_pidfile);
    let to_kill_sup = {};
    let to_kill_child = {};

    if (sup_pid != "" && pid_matches_expected(sup_pid, "supervisor"))
        to_kill_sup[sup_pid] = true;
    if (child_pid != "" && pid_matches_expected(child_pid, cfg.binary_name))
        to_kill_child[child_pid] = true;

    let dir = fs.opendir("/proc");
    if (dir) {
        let me = self_pid();
        let sup_needle = as_string(cfg.runtime_path) + " supervisor " + target_name + " ";
        let bin_q_needle = "--qnum=" + as_string(queue);
        let entry;
        let procs = [];
        while ((entry = dir.read()) != null) {
            if (entry != me && match(entry, /^[0-9]+$/) != null) {
                let cmd = read_proc_cmdline(entry);
                if (cmd != null && cmd != "")
                    push(procs, { pid: entry, ppid: proc_ppid(entry), cmdline: cmd });
            }
        }
        dir.close();

        for (let p in procs) {
            if (index(p.cmdline, sup_needle) >= 0)
                to_kill_sup[p.pid] = true;
        }
        for (let p in procs) {
            if (to_kill_sup[p.ppid])
                to_kill_child[p.pid] = true;
            if (index(p.cmdline, cfg.binary_name) >= 0 && index(p.cmdline, bin_q_needle) >= 0)
                to_kill_child[p.pid] = true;
        }
    }

    let sent = false;
    for (let pid in keys(to_kill_sup)) {
        kill_pid_checked(pid, "", "supervisor");
        sent = true;
    }
    for (let pid in keys(to_kill_child)) {
        kill_pid_checked(pid, "", "");
        sent = true;
    }
    if (sent) {
        sleep(300);
        for (let pid in keys(to_kill_sup))
            kill_pid_checked(pid, "9", "supervisor");
        for (let pid in keys(to_kill_child))
            kill_pid_checked(pid, "9", "");
    }

    for (let attempt = 0; attempt < 20; attempt++) {
        if (!queue_owned_in_proc(queue))
            break;
        sleep(100);
    }

    try { fs.unlink(pidfile); } catch (e) {}
    try { fs.unlink(child_pidfile); } catch (e) {}
}

function restart_rule(cfg, target_name) {
    target_name = as_string(target_name);
    if (target_name == "") {
        log_message("restart-rule requires a section name", "error");
        exit(1);
    }

    let sections = enabled_sections(cfg);
    let found_section = null;
    let found_index = 0;
    let index_value = 1;
    for (let section in sections) {
        if (section_name(section) == target_name) {
            found_section = section;
            found_index = index_value;
            break;
        }
        index_value++;
    }

    if (found_section == null) {
        log_message("Cannot restart " + cfg.status_label + " rule '" + target_name + "': enabled section not found", "error");
        exit(1);
    }

    if (!provider_available(cfg)) {
        log_message("Cannot restart " + cfg.status_label + " rule '" + target_name + "': provider binary is not available at " + cfg.provider_bin, "error");
        exit(1);
    }

    let expected_queue = queue_number(cfg, found_index);
    let raw_opt = expand_strategy(cfg, raw_strategy(cfg, found_section));
    validate_strategy_or_exit(cfg, target_name, expected_queue, raw_opt);

    // Never spawn orphan nfqws processes when logIn runtime / nftables table is not active.
    let mangle_output = command_output_from_args([ "nft", "list", "chain", "inet", NFT_TABLE_NAME, "mangle_output" ]);
    if (trim(mangle_output) == "") {
        log_message("logIn runtime is not active; validated " + cfg.binary_name + " strategy for rule '" + target_name + "' without starting process", "info");
        return;
    }

    // Verify active queue from live sing-box config + nftables to prevent queue drift or collision.
    let live_queue = resolve_live_rule_queue(cfg, target_name, mangle_output);
    if (live_queue == null) {
        log_message("Rule '" + target_name + "' has no active NFQUEUE binding yet; strategy saved and will apply on next reload", "info");
        return;
    }
    let effective_index = live_queue - int(cfg.queue_base) + 1;
    if (effective_index < 1 || effective_index > int(cfg.queue_range_size)) {
        log_message("Live queue " + live_queue + " for rule '" + target_name + "' is outside configured range", "error");
        exit(1);
    }

    if (!ensure_runtime_dirs(cfg)) {
        log_message("Failed to prepare the logIn " + cfg.status_label + " state directory in " + cfg.state_dir + ". Aborted.", "fatal");
        exit(1);
    }

    let pidfile = cfg.pid_dir + "/" + target_name + ".pid";
    let child_pidfile = cfg.child_pid_dir + "/" + target_name + ".pid";
    kill_rule_processes(cfg, target_name, live_queue, pidfile, child_pidfile);

    start_rule(cfg, found_section, effective_index);
}

function start_runtime(cfg) {
    stop_runtime(cfg);

    let sections = enabled_sections(cfg);
    if (length(sections) == 0)
        return;

    if (!provider_available(cfg)) {
        log_message("Cannot start " + cfg.status_label + " runtime: provider binary is not available at " + cfg.provider_bin, "error");
        return;
    }

    cleanup_legacy_runtime(cfg);
    if (!ensure_runtime_dirs(cfg)) {
        log_message("Failed to prepare the logIn " + cfg.status_label + " state directory in " + cfg.state_dir + ". Aborted.", "fatal");
        exit(1);
    }

    let index_value = 1;
    for (let section in sections) {
        start_rule(cfg, section, index_value);
        index_value++;
    }
}

function runtime_tag(base, postfix) {
    return runtime_constants.tag(base, postfix);
}

function read_json_file(path) {
    let data = fs.readfile(as_string(path));
    if (data == null)
        return null;
    try {
        return json(data);
    }
    catch (e) {
        return null;
    }
}

function value_contains(value, needle) {
    if (type(value) == "array") {
        for (let item in value)
            if (as_string(item) == needle)
                return true;
        return false;
    }
    return as_string(value) == needle;
}

function has_direct_mark_outbound(config, tag, routing_mark) {
    for (let outbound in array_or_empty(config && config.outbounds)) {
        if (type(outbound) == "object" &&
            outbound.type == "direct" &&
            outbound.tag == tag &&
            int(outbound.routing_mark || 0) == int(routing_mark))
            return true;
    }
    return false;
}

function has_route_rule(config, inbound, outbound) {
    for (let rule in array_or_empty(config && config.route && config.route.rules)) {
        if (type(rule) == "object" &&
            rule.action == "route" &&
            value_contains(rule.inbound, inbound) &&
            value_contains(rule.outbound, outbound))
            return true;
    }
    return false;
}

function runtime_config_status(cfg, sections) {
    let config_path = option(uci_settings(), "config_path", "");
    let config = read_json_file(config_path);
    let rules_configured = length(sections) > 0;
    let outbounds_configured = rules_configured;
    let routes_configured = rules_configured;

    let index_value = 1;
    for (let section in sections) {
        let outbound = runtime_tag(section_name(section), "out");
        let mark = route_mark_value(cfg, index_value);
        if (!has_direct_mark_outbound(config, outbound, mark))
            outbounds_configured = false;
        if (!has_route_rule(config, SB_TPROXY_INBOUND_TAG, outbound))
            routes_configured = false;
        index_value++;
    }

    return {
        rules_configured,
        outbounds_configured,
        routes_configured
    };
}

function external_queue_overlap(cfg) {
    let command = "nft list ruleset 2>/dev/null | " + module_command([
        cfg.check_path,
        "nft-queue-overlap",
        NFT_TABLE_NAME,
        cfg.queue_base,
        "" + queue_range_end(cfg)
    ]);
    return command_success(command);
}

function status_json(cfg) {
    let sections = enabled_sections(cfg);
    let configured = length(sections) > 0;
    let provider = provider_available(cfg);
    let pkg = package_installed(cfg);
    let version = pkg || provider ? package_version(cfg) : "not installed";
    if (version == "")
        version = "unknown";

    let expected = length(sections);
    let running = live_pid_count(cfg.child_pid_dir);
    let supervisors = live_pid_count(cfg.pid_dir);
    let standalone_enabled = standalone_service_enabled(cfg);
    let standalone_running = standalone_service_running(cfg);
    let standalone_config = standalone_uci_config_present(cfg);
    let queue_overlap = external_queue_overlap(cfg);
    let standalone_conflict = configured && standalone_running;
    let legacy_runtime = legacy_runtime_path_present(cfg);
    let luci_installed = luci_app_installed(cfg);
    let config_state = runtime_config_status(cfg, sections);
    let nft_ruleset = command_output_from_args([ "nft", "list", "chain", "inet", NFT_TABLE_NAME, "mangle_output" ]);
    let counters = queue_counters(cfg, sections, nft_ruleset);
    let conflict = running > expected || queue_overlap || legacy_runtime;
    let ready = configured &&
        provider &&
        !conflict &&
        config_state.outbounds_configured &&
        config_state.routes_configured &&
        expected > 0 &&
        running == expected;

    let message = cfg.status_label + " provider status is normal";
    if (configured && !provider)
        message = "action=" + cfg.action + " is configured, but " + cfg.status_label + " provider is not available at " + cfg.provider_bin;
    else if (queue_overlap)
        message = "external NFQUEUE rules overlap with the logIn " + cfg.status_label + " range " + cfg.queue_base + "-" + queue_range_end(cfg);
    else if (legacy_runtime)
        message = "legacy zapret runtime paths are still present and should be migrated";
    else if (running > expected || supervisors > expected)
        message = "unexpected logIn-managed " + cfg.binary_name + " processes are running without matching action=" + cfg.action + " rules";
    else if (configured && !ready)
        message = "action=" + cfg.action + " is configured, but the logIn-managed " + cfg.binary_name + " runtime is not ready";
    else if (standalone_conflict)
        message = "standalone " + cfg.status_label + " is active together with logIn action=" + cfg.action + "; queues are separate, but packet-level policy overlap is possible";
    else if (!configured && !provider && pkg)
        message = cfg.status_label + " package is installed, but the provider binary is not available at " + cfg.provider_bin;
    else if (!configured && !provider)
        message = cfg.status_label + " provider is not installed; action=" + cfg.action + " is unavailable";

    let value = {
        installed: provider,
        package_installed: pkg,
        provider_available: provider,
        provider_path: cfg.provider_bin,
        files_available: fs.stat(cfg.provider_files_dir) != null,
        ipset_available: fs.stat(cfg.provider_ipset_dir) != null,
        version,
        configured,
        enabled_rule_count: expected,
        expected_process_count: expected,
        running_process_count: running,
        supervisor_process_count: supervisors,
        standalone_service_enabled: standalone_enabled,
        standalone_service_running: standalone_running,
        standalone_config_present: standalone_config,
        standalone_conflict,
        luci_app_installed: luci_installed,
        queue_base: int(cfg.queue_base),
        queue_range_end: queue_range_end(cfg),
        queue_overlap,
        ready,
        conflict,
        outbounds_configured: config_state.outbounds_configured,
        routes_configured: config_state.routes_configured,
        queue_counters: counters,
        status_message: message
    };

    if (cfg.legacy_runtime_base != "")
        value.legacy_runtime_present = legacy_runtime;

    write_json(value);
}

function check_json(cfg) {
    let value = {};
    value[cfg.check_prefix + "_installed"] = provider_available(cfg);
    value[cfg.check_prefix + "_package_installed"] = package_installed(cfg);
    value[cfg.check_prefix + "_provider_path"] = cfg.provider_bin;
    write_json(value);
}

function create_nft_rules(cfg) {
    let sections = enabled_sections(cfg);
    if (length(sections) == 0)
        return;

    if (!provider_available(cfg)) {
        log_message("Skipping " + cfg.status_label + " NFQUEUE nftables rules: provider binary is not available at " + cfg.provider_bin, "error");
        return;
    }

    if (!command_success_from_args([ "nft", "add", "rule", "inet", NFT_TABLE_NAME, "mangle_output", "meta", "mark", "&", cfg.desync_mark, "==", cfg.desync_mark, "return" ]) ||
        !command_success_from_args([ "nft", "add", "rule", "inet", NFT_TABLE_NAME, "mangle_output", "meta", "mark", "&", cfg.desync_mark_postnat, "==", cfg.desync_mark_postnat, "return" ])) {
        log_message("Failed to add " + cfg.status_label + " desync bypass nftables rules in " + NFT_TABLE_NAME + ". Aborted.", "fatal");
        exit(1);
    }

    let index_value = 1;
    for (let section in sections) {
        let mark = route_mark_hex(cfg, index_value);
        let queue = "" + queue_number(cfg, index_value);
        if (!command_success_from_args([ "nft", "add", "rule", "inet", NFT_TABLE_NAME, "mangle_output", "meta", "mark", mark, "meta", "l4proto", "tcp", "counter", "queue", "num", queue, "bypass" ]) ||
            !command_success_from_args([ "nft", "add", "rule", "inet", NFT_TABLE_NAME, "mangle_output", "meta", "mark", mark, "meta", "l4proto", "udp", "counter", "queue", "num", queue, "bypass" ])) {
            log_message("Failed to add " + cfg.status_label + " NFQUEUE nftables rules for queue " + queue + " (check kmod-nft-queue and " + NFT_TABLE_NAME + "). Aborted.", "fatal");
            exit(1);
        }
        index_value++;
    }
}

function run(provider, argv) {
    argv = type(argv) == "array" ? argv : [];
    let mode = argv[0] || "";
    let cfg = provider_config(provider);
    let kind = cfg.kind;

    if (mode == "supervisor")
        supervisor(cfg, argv[1], argv[2], argv[3], argv[4], argv[5] || "");
    else if (mode == "start-runtime")
        start_runtime(cfg);
    else if (mode == "restart-rule")
        restart_rule(cfg, argv[1]);
    else if (mode == "stop-runtime")
        stop_runtime(cfg);
    else if (mode == "create-nft-rules")
        create_nft_rules(cfg);
    else if (mode == "queue-counters-fixture") {
        let count = int(argv[1] || "0");
        let sections = [];
        for (let i = 1; i <= count; i++)
            push(sections, { ".name": "rule" + i });
        write_json(queue_counters(cfg, sections, read_stdin()));
    }
    else if (mode == "validate-strategy-fixture") {
        let raw_opt = normalize_strategy(cfg, argv[2]);
        let result = cfg.validator().validate_strategy(cfg.validator_kind, raw_opt, cfg.legacy_default_strategy);
        if (result.valid)
            result = native_strategy_validation(cfg, argv[1], raw_opt);
        write_json(result);
        exit(result.valid ? 0 : 1);
    }
    else if (mode == "status")
        status_json(cfg);
    else if (mode == "check")
        check_json(cfg);
    else if (mode == "installed" || mode == "provider-available")
        exit(provider_available(cfg) ? 0 : 1);
    else if (mode == "package-installed")
        exit(package_installed(cfg) ? 0 : 1);
    else if (mode == "package-version")
        print(package_version(cfg), "\n");
    else if (mode == "enabled-rule-count")
        print(length(enabled_sections(cfg)), "\n");
    else {
        warn("Usage: providers/" + kind + "/runtime.uc <start-runtime|stop-runtime|create-nft-rules|queue-counters-fixture|validate-strategy-fixture|status|check|installed|package-installed|package-version|enabled-rule-count>\n");
        exit(1);
    }
}

return {
    run
};
