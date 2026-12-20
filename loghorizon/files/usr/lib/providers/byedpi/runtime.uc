#!/usr/bin/env ucode

let fs = require("fs");
let uci_core = require("core.uci");
let runtime_constants = require("singbox.constants");
let validator_module = null;

const CONFIG_NAME = getenv("LOGHORIZON_CONFIG_NAME") || "loghorizon";
const LIB_DIR = getenv("LOGHORIZON_LIB") || "/usr/lib/loghorizon";
const BYEDPI_BIN = getenv("BYEDPI_BIN") || "/usr/bin/ciadpi";
const BYEDPI_SERVICE_INIT = getenv("BYEDPI_SERVICE_INIT") || "/etc/init.d/byedpi";
const BYEDPI_STATE_DIR = getenv("BYEDPI_STATE_DIR") || "/var/run/loghorizon/byedpi";
const BYEDPI_PID_DIR = getenv("BYEDPI_PID_DIR") || BYEDPI_STATE_DIR + "/pid";
const BYEDPI_CHILD_PID_DIR = getenv("BYEDPI_CHILD_PID_DIR") || BYEDPI_STATE_DIR + "/child-pid";
const BYEDPI_LOG_DIR = getenv("BYEDPI_LOG_DIR") || BYEDPI_STATE_DIR + "/log";
const BYEDPI_LISTEN_ADDRESS = getenv("BYEDPI_LISTEN_ADDRESS") || "127.0.0.1";
const BYEDPI_PORT_BASE = getenv("BYEDPI_PORT_BASE") || "1080";
const BYEDPI_RESPAWN_DELAY = getenv("BYEDPI_RESPAWN_DELAY") || "5";
const BYEDPI_OPEN_FILES_LIMIT = getenv("BYEDPI_OPEN_FILES_LIMIT") || "4096";
const BYEDPI_DEFAULT_CMD_OPTS = getenv("BYEDPI_DEFAULT_CMD_OPTS") || "-o 2 --auto=t,r,a,s -d 2";
const SB_TPROXY_INBOUND_TAG = getenv("SB_TPROXY_INBOUND_TAG") || "tproxy-in";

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

function command_status(command) {
    let status = int(system(command));
    return status > 255 ? int(status / 256) : status;
}

function command_success_from_args(args) {
    return system(command_from_args(args) + " >/dev/null 2>&1") == 0;
}

function command_exists(name) {
    return command_success_from_args([ "command", "-v", name ]);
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

function validator() {
    if (validator_module == null)
        validator_module = require("providers.byedpi.validator");
    return validator_module;
}

function normalize_strategy(value) {
    return validator().strategy_or_default(value, BYEDPI_DEFAULT_CMD_OPTS);
}

function strategy_words(value) {
    value = replace(as_string(value), /[\t\r\n]/g, " ");
    value = replace(value, / +/g, " ");
    value = replace(value, /^ /, "");
    value = replace(value, / $/, "");
    return value == "" ? [] : split(value, " ");
}

function enabled_byedpi_sections() {
    let result = [];
    for (let section in uci_sections("section"))
        if (bool_option(section, "enabled", true) && option(section, "action", "") == "byedpi")
            push(result, section);
    return result;
}

function enabled_rule_count() {
    return length(enabled_byedpi_sections());
}

function rule_port(index_value) {
    return int(BYEDPI_PORT_BASE) + int(index_value) - 1;
}

function ensure_runtime_dirs() {
    return command_success_from_args([ "mkdir", "-p", BYEDPI_STATE_DIR, BYEDPI_PID_DIR, BYEDPI_CHILD_PID_DIR, BYEDPI_LOG_DIR ]);
}

function provider_available() {
    let stat = fs.stat(BYEDPI_BIN);
    return stat != null && stat.mode != null && (int(stat.mode) & 73) != 0;
}

function package_installed() {
    return command_success_from_args([ "ucode", "-L", LIB_DIR, LIB_DIR + "/core/packages.uc", "installed", "byedpi" ]);
}

function first_nonempty_field(value) {
    for (let line in split(as_string(value), "\n")) {
        line = trim(as_string(line));
        if (line == "")
            continue;
        let fields = split(line, /[ \t\r\n]+/);
        return length(fields) > 0 ? as_string(fields[0]) : "";
    }
    return "";
}

function package_version() {
    let version = trim(command_output_from_args([ "ucode", "-L", LIB_DIR, LIB_DIR + "/core/packages.uc", "version", "byedpi" ]));
    if (version != "")
        return version;

    if (provider_available())
        return first_nonempty_field(command_output_from_args([ BYEDPI_BIN, "--version" ]));
    return "";
}

function standalone_service_enabled() {
    return fs.stat(BYEDPI_SERVICE_INIT) != null && command_success_from_args([ BYEDPI_SERVICE_INIT, "enabled" ]);
}

function standalone_service_running() {
    return fs.stat(BYEDPI_SERVICE_INIT) != null && command_success_from_args([ BYEDPI_SERVICE_INIT, "status" ]);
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

function find_orphan_byedpi_pids() {
    let dir = fs.opendir("/proc");
    if (!dir)
        return { supervisors: [], children: [] };

    let me = self_pid();
    let sup_needle = LIB_DIR + "/providers/byedpi/runtime.uc supervisor ";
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
        if (index(cmdline, sup_needle) >= 0) {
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
        if (sh_map[info.ppid] && index(info.cmdline, "ciadpi") >= 0) {
            child_map[info.pid] = true;
            push(children, info.pid);
        }
    }

    return { supervisors, children };
}

function stop_runtime() {
    let orphans = find_orphan_byedpi_pids();
    let sup_pids = {};
    let child_pids = {};

    for (let pidfile in pidfiles_in_dir(BYEDPI_PID_DIR)) {
        let pid = file_first_line(pidfile);
        if (pid != "" && pid_matches_expected(pid, "supervisor"))
            sup_pids[pid] = true;
    }
    for (let pid in orphans.supervisors)
        sup_pids[pid] = true;

    for (let pidfile in pidfiles_in_dir(BYEDPI_CHILD_PID_DIR)) {
        let pid = file_first_line(pidfile);
        if (pid != "" && pid_matches_expected(pid, "ciadpi"))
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

    command_success_from_args([ "rm", "-rf", BYEDPI_PID_DIR, BYEDPI_CHILD_PID_DIR, BYEDPI_LOG_DIR ]);
}

function supervisor_command(port, raw_opt, child_pidfile) {
    let args = [ BYEDPI_BIN, "--ip", BYEDPI_LISTEN_ADDRESS, "--port", as_string(port) ];
    for (let word in strategy_words(raw_opt))
        push(args, word);

    return "ulimit -n " + shell_quote(BYEDPI_OPEN_FILES_LIMIT) + " >/dev/null 2>&1 || true; " +
        command_from_args(args) + " & child=$!; echo $child > " + shell_quote(child_pidfile) + "; wait $child; rc=$?; rm -f " + shell_quote(child_pidfile) + "; exit $rc";
}

function supervisor(section, port, raw_opt, child_pidfile, logfile) {
    let base_delay = int(BYEDPI_RESPAWN_DELAY || "5");
    if (base_delay < 1)
        base_delay = 5;
    let delay = base_delay;
    let max_delay = 30;

    while (true) {
        trim_log_file_if_large(logfile);
        if (!provider_available()) {
            print(command_output_from_args([ "date", "+%Y-%m-%d %H:%M:%S" ]), " Provider ", BYEDPI_BIN, " is not executable; retrying in ", delay, " seconds\n");
            sleep(delay * 1000);
            if (delay < max_delay)
                delay = delay * 2 > max_delay ? max_delay : delay * 2;
            continue;
        }

        let started_at = int(clock()[0]);
        let rc = command_status("sh -c " + shell_quote(supervisor_command(port, raw_opt, child_pidfile)));
        let ran_for = int(clock()[0]) - started_at;
        if (ran_for >= 30)
            delay = base_delay;
        print(command_output_from_args([ "date", "+%Y-%m-%d %H:%M:%S" ]), " ciadpi for rule ", as_string(section), " exited with code ", rc, "; respawning in ", delay, " seconds\n");
        sleep(delay * 1000);
        if (ran_for < 30 && delay < max_delay)
            delay = delay * 2 > max_delay ? max_delay : delay * 2;
    }
}

function start_rule(section, index_value) {
    let name = section_name(section);
    let port = rule_port(index_value);
    let raw_opt = normalize_strategy(option(section, "byedpi_cmd_opts", ""));
    let validation = validator().validate_byedpi_strategy(raw_opt);
    if (!validation.valid) {
        log_message("Invalid ByeDPI strategy for rule '" + name + "': " + validation.message, "fatal");
        exit(1);
    }

    let pidfile = BYEDPI_PID_DIR + "/" + name + ".pid";
    let child_pidfile = BYEDPI_CHILD_PID_DIR + "/" + name + ".pid";
    let logfile = BYEDPI_LOG_DIR + "/" + name + ".log";

    log_message("Starting ciadpi for rule '" + name + "' on " + BYEDPI_LISTEN_ADDRESS + ":" + port, "info");
    let command = command_from_args([
        "ucode",
        "-L", LIB_DIR,
        LIB_DIR + "/providers/byedpi/runtime.uc",
        "supervisor",
        name,
        "" + port,
        raw_opt,
        child_pidfile,
        logfile
    ]) + " >>" + shell_quote(logfile) + " 2>&1 1000>&- & echo $!";
    let pid = trim(command_output("sh -c " + shell_quote(command)));
    if (pid == "" || !fs.writefile(pidfile, pid + "\n")) {
        log_message("ciadpi failed to start for rule '" + name + "'. Check " + logfile + ". Aborted.", "fatal");
        exit(1);
    }

    let child_started = false;
    for (let attempt = 0; attempt < 3; attempt++) {
        sleep(500);
        if (!runtime_pid_running(pid)) {
            log_message("ciadpi failed to start for rule '" + name + "'. Check " + logfile + ". Aborted.", "fatal");
            exit(1);
        }

        let child_pid = file_first_line(child_pidfile);
        if (child_pid != "" && runtime_pid_running(child_pid)) {
            child_started = true;
            break;
        }
    }

    if (!child_started) {
        kill_pidfile_process(pidfile, "");
        sleep(200);
        kill_pidfile_process(pidfile, "9");
        log_message("ciadpi failed to start for rule '" + name + "' (child process is not running). Check " + logfile + ". Aborted.", "fatal");
        exit(1);
    }
}

function start_runtime() {
    stop_runtime();

    let sections = enabled_byedpi_sections();
    if (length(sections) == 0)
        return;

    if (!provider_available()) {
        log_message("Cannot start ByeDPI runtime: provider binary is not available at " + BYEDPI_BIN, "error");
        return;
    }

    if (standalone_service_enabled())
        log_message("Standalone byedpi service is enabled. logIn manages ciadpi itself for action 'byedpi'; disable standalone byedpi autostart to avoid boot-time port conflicts.", "warn");

    if (standalone_service_running()) {
        log_message("Stopping standalone byedpi service before starting logIn-managed ciadpi runtime", "info");
        command_success_from_args([ BYEDPI_SERVICE_INIT, "stop" ]);
        command_success_from_args([ "sleep", "1" ]);
        if (standalone_service_running()) {
            log_message("Standalone byedpi service is still running and may conflict with logIn-managed ciadpi runtime. Aborted.", "fatal");
            exit(1);
        }
    }

    if (!ensure_runtime_dirs()) {
        log_message("Failed to prepare the logIn ByeDPI state directory in " + BYEDPI_STATE_DIR + ". Aborted.", "fatal");
        exit(1);
    }

    let index_value = 1;
    for (let section in sections) {
        start_rule(section, index_value);
        index_value++;
    }
}

function live_pid_count(path) {
    let count = 0;
    for (let pidfile in pidfiles_in_dir(path)) {
        let pid = file_first_line(pidfile);
        if (runtime_pid_running(pid))
            count++;
        else
            fs.unlink(pidfile);
    }
    return count;
}

function restart_count() {
    let count = 0;
    if (fs.stat(BYEDPI_LOG_DIR) == null)
        return count;

    let output = command_output_from_args([ "find", BYEDPI_LOG_DIR, "-maxdepth", "1", "-type", "f", "-name", "*.log" ]);
    for (let path in split(output, "\n")) {
        path = trim(as_string(path));
        if (path == "")
            continue;
        let data = fs.readfile(path);
        if (data == null)
            continue;
        for (let line in split(data, "\n"))
            if (match(as_string(line), /ciadpi for rule .* exited with code/) != null)
                count++;
    }
    return count;
}

function runtime_tag(base, postfix) {
    return runtime_constants.tag(base, postfix);
}

function read_json_file(path) {
    let data = fs.readfile(path);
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

function has_socks_outbound(config, tag, address, port) {
    for (let outbound in array_or_empty(config && config.outbounds)) {
        if (type(outbound) == "object" &&
            outbound.type == "socks" &&
            outbound.tag == tag &&
            outbound.server == address &&
            int(outbound.server_port || 0) == int(port))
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

function runtime_config_status(sections) {
    let config_path = option(uci_settings(), "config_path", "");
    let config = read_json_file(config_path);
    let rules_configured = length(sections) > 0;
    let outbounds_configured = rules_configured;
    let routes_configured = rules_configured;

    let index_value = 1;
    for (let section in sections) {
        let outbound = runtime_tag(section_name(section), "out");
        let port = rule_port(index_value);
        if (!has_socks_outbound(config, outbound, BYEDPI_LISTEN_ADDRESS, port))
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

function status_json() {
    let sections = enabled_byedpi_sections();
    let configured = length(sections) > 0;
    let provider = provider_available();
    let pkg = package_installed();
    let version = pkg || provider ? package_version() : "not installed";
    if (version == "")
        version = "unknown";

    let expected = length(sections);
    let running = live_pid_count(BYEDPI_CHILD_PID_DIR);
    let supervisors = live_pid_count(BYEDPI_PID_DIR);
    let restarts = restart_count();
    let standalone_enabled = standalone_service_enabled();
    let standalone_running = standalone_service_running();
    let config_state = runtime_config_status(sections);
    let conflict = running > expected || standalone_running;
    let unstable = configured && restarts > 0;
    let ready = configured &&
        provider &&
        !standalone_running &&
        !conflict &&
        !unstable &&
        config_state.outbounds_configured &&
        config_state.routes_configured &&
        expected > 0 &&
        running == expected;

    let message = "byedpi provider status is normal";
    if (configured && !provider)
        message = "action=byedpi is configured, but ciadpi is not available at " + BYEDPI_BIN;
    else if (configured && standalone_running)
        message = "standalone byedpi service is active together with logIn action=byedpi; port conflicts are possible";
    else if (configured && standalone_enabled)
        message = "standalone byedpi service autostart is enabled; disable it to avoid boot-time port conflicts with logIn action=byedpi";
    else if (running > expected || supervisors > expected)
        message = "unexpected logIn-managed ciadpi processes are running without matching action=byedpi rules";
    else if (configured && unstable)
        message = "logIn-managed ciadpi has restarted after exiting; the ByeDPI strategy or traffic load may be unstable";
    else if (configured && !ready)
        message = "action=byedpi is configured, but the logIn-managed ciadpi runtime is not ready";
    else if (!configured && !provider && pkg)
        message = "byedpi package is installed, but ciadpi is not available at " + BYEDPI_BIN;
    else if (!configured && !provider)
        message = "byedpi package is not installed; action=byedpi is unavailable";

    write_json({
        installed: provider,
        package_installed: pkg,
        provider_available: provider,
        provider_path: BYEDPI_BIN,
        version,
        configured,
        enabled_rule_count: expected,
        expected_process_count: expected,
        running_process_count: running,
        supervisor_process_count: supervisors,
        restart_count: restarts,
        runtime_unstable: unstable,
        standalone_service_enabled: standalone_enabled,
        standalone_service_running: standalone_running,
        listen_address: BYEDPI_LISTEN_ADDRESS,
        port_base: int(BYEDPI_PORT_BASE),
        outbounds_configured: config_state.outbounds_configured,
        routes_configured: config_state.routes_configured,
        ready,
        conflict,
        status_message: message
    });
}

function check_json() {
    write_json({
        byedpi_installed: provider_available(),
        byedpi_package_installed: package_installed(),
        byedpi_provider_path: BYEDPI_BIN
    });
}

let mode = ARGV[0] || "";

if (mode == "start-runtime")
    start_runtime();
else if (mode == "stop-runtime")
    stop_runtime();
else if (mode == "supervisor")
    supervisor(ARGV[1], ARGV[2], ARGV[3], ARGV[4], ARGV[5] || "");
else if (mode == "status")
    status_json();
else if (mode == "check")
    check_json();
else if (mode == "installed" || mode == "provider-available")
    exit(provider_available() ? 0 : 1);
else if (mode == "package-installed")
    exit(package_installed() ? 0 : 1);
else if (mode == "package-version")
    print(package_version(), "\n");
else if (mode == "enabled-rule-count")
    print(enabled_rule_count(), "\n");
else {
    warn("Usage: providers/byedpi/runtime.uc <start-runtime|stop-runtime|status|check|installed|package-installed|package-version> ...\n");
    exit(1);
}
