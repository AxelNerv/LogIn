#!/usr/bin/env ucode

let fs = require("fs");
let common = require("core.common");

let as_string = common.as_string;
let read_json_file = common.read_json_file;
let write_json = common.write_json;
let write_json_file = common.write_json_file;
let array_or_empty = common.array_or_empty;
let object_or_empty = common.object_or_empty;

const LIB_DIR = getenv("LOGHORIZON_LIB") || "/usr/lib/loghorizon";
const RUNTIME_STATE_DIR = getenv("LOGHORIZON_RUNTIME_STATE_DIR") || "/var/run/loghorizon";
const SECTION_CACHE_DIR = getenv("LOGHORIZON_SECTION_CACHE_DIR") || RUNTIME_STATE_DIR + "/section-cache";
const PRIORITY_PID_FILE = getenv("LOGHORIZON_PRIORITY_PID_FILE") || RUNTIME_STATE_DIR + "/priority.pid";
const PRIORITY_WORKER_PID_FILE = getenv("LOGHORIZON_PRIORITY_WORKER_PID_FILE") || RUNTIME_STATE_DIR + "/priority-worker.pid";
const PRIORITY_RUN_FILE = getenv("LOGHORIZON_PRIORITY_RUN_FILE") || RUNTIME_STATE_DIR + "/priority.enabled";
const PRIORITY_STATE_FILE = getenv("LOGHORIZON_PRIORITY_STATE_FILE") || RUNTIME_STATE_DIR + "/priority-state.json";
const PRIORITY_UC = getenv("LOGHORIZON_PRIORITY_UC") || LIB_DIR + "/singbox/priority.uc";
const DIAGNOSTICS_UC = getenv("LOGHORIZON_DIAGNOSTICS_UC") || LIB_DIR + "/diagnostics/runtime.uc";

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
    return command_status(command_from_args(args) + " >/dev/null 2>&1") == 0;
}

function ensure_dir(path) {
    return command_success_from_args([ "mkdir", "-p", path ]);
}

function remove_file(path) {
    try {
        fs.unlink(as_string(path));
    }
    catch (e) {
    }
}

function file_first_line(path) {
    let data = fs.readfile(as_string(path));
    if (data == null)
        return "";
    let newline = index(data, "\n");
    return trim(newline >= 0 ? substr(data, 0, newline) : data);
}

function log_message(message, level) {
    level = as_string(level || "info");
    command_success_from_args([ "logger", "-t", "loghorizon", "[" + level + "] priority: " + as_string(message) ]);
}

function now_seconds() {
    return int(clock()[0]);
}

function duration_to_milliseconds(value, fallback_ms) {
    let rest = as_string(value);
    if (rest == "")
        return fallback_ms;

    let total = 0.0;
    let multipliers = {
        ns: 0.000001,
        us: 0.001,
        ms: 1,
        s: 1000,
        m: 60000,
        h: 3600000,
        d: 86400000
    };

    while (rest != "") {
        let matched = match(rest, /^([0-9]+(\.[0-9]+)?)(ns|us|ms|s|m|h|d)/);
        if (!matched)
            return fallback_ms;

        let token = as_string(matched[0]);
        total += (matched[1] * 1) * multipliers[matched[3]];
        rest = substr(rest, length(token));
    }

    return total <= 0 ? fallback_ms : int(total + 0.5);
}

function duration_to_seconds(value, fallback_seconds) {
    let ms = duration_to_milliseconds(value, fallback_seconds * 1000);
    let seconds = int((ms + 999) / 1000);
    return seconds > 0 ? seconds : fallback_seconds;
}

function bool_value(value, fallback) {
    if (value == null || value == "")
        return !!fallback;
    value = lc(as_string(value));
    return value == "1" || value == "true" || value == "yes" || value == "on";
}

function bounded_positive_int(value, fallback, maximum) {
    let parsed = int(value || fallback, 10);
    if (parsed < 1)
        return fallback;
    if (parsed > maximum)
        return maximum;
    return parsed;
}

function normalize_group(group, tag_name) {
    group = object_or_empty(group);
    let primary_health_url = as_string(group.health_url || "https://www.gstatic.com/generate_204");
    let health_urls = primary_health_url == "" ? [] : [ primary_health_url ];
    for (let health_url in array_or_empty(group.health_urls)) {
        health_url = as_string(health_url);
        if (health_url != "" && index(health_urls, health_url) < 0 && length(health_urls) < 3)
            push(health_urls, health_url);
    }
    let fallback_health_url = "https://cp.cloudflare.com/generate_204";
    if (index(health_urls, fallback_health_url) < 0 && length(health_urls) < 3)
        push(health_urls, fallback_health_url);

    let levels = [];
    for (let level in array_or_empty(group.levels)) {
        let outbounds = [];
        for (let outbound in array_or_empty(level.outbounds)) {
            outbound = as_string(outbound);
            if (outbound != "")
                push(outbounds, outbound);
        }
        if (length(outbounds) > 0) {
            push(levels, {
                id: as_string(level.id || ""),
                displayName: as_string(level.displayName || level.name || ""),
                order: int(level.order || 0),
                outbounds
            });
        }
    }

    return {
        id: as_string(group.id || ""),
        tag: as_string(group.tag || tag_name),
        section: as_string(group.section || ""),
        displayName: as_string(group.displayName || group.name || tag_name),
        health_url: primary_health_url,
        health_urls,
        probe_budget: as_string(group.probe_budget || "4s"),
        active_check_interval: as_string(group.active_check_interval || "5s"),
        check_timeout: as_string(group.check_timeout || "2s"),
        recovery_check_interval: as_string(group.recovery_check_interval || "15s"),
        pick_fastest: bool_value(group.pick_fastest, false),
        switch_to_faster_same_priority: bool_value(group.switch_to_faster_same_priority, false),
        fastest_check_interval: as_string(group.fastest_check_interval || "3m"),
        failure_threshold: bounded_positive_int(group.failure_threshold, 3, 20),
        recovery_threshold: bounded_positive_int(group.recovery_threshold, 3, 20),
        minimum_hold_time: as_string(group.minimum_hold_time || "60s"),
        latency_tolerance: bounded_positive_int(group.latency_tolerance, 50, 5000),
        levels
    };
}

function section_cache_files() {
    let result = [];
    for (let path in split(command_output_from_args([
        "find",
        SECTION_CACHE_DIR,
        "-mindepth",
        "1",
        "-maxdepth",
        "1",
        "-type",
        "f",
        "-name",
        "*.json"
    ]), "\n")) {
        path = as_string(path);
        if (path != "")
            push(result, path);
    }
    return result;
}

function priority_groups_from_cache() {
    let result = [];
    for (let path in section_cache_files()) {
        let cache = object_or_empty(read_json_file(path));
        for (let tag_name, group in object_or_empty(cache.priorityGroups)) {
            let normalized = normalize_group(group, tag_name);
            if (normalized.tag != "" && length(normalized.levels) > 0)
                push(result, normalized);
        }
    }
    return result;
}

function module_capture(args) {
    let output_path = trim(command_output_from_args([ "mktemp" ]));
    if (output_path == "")
        return { status: 1, output: "" };

    let command = command_from_args([ "ucode", "-L", LIB_DIR, DIAGNOSTICS_UC, "clash-api" ]);
    for (let arg in args)
        command += " " + shell_quote(arg);

    let status = command_status(command + " >" + shell_quote(output_path) + " 2>&1");
    let output = as_string(fs.readfile(output_path) || "");
    remove_file(output_path);
    return { status, output };
}

function parse_delay_output(output) {
    let value = null;
    try {
        value = json(output);
    }
    catch (e) {
        return null;
    }

    if (type(value) != "object")
        return null;

    let delay = value.delay;
    if (delay == null || as_string(delay) == "")
        return null;

    delay = int(delay, 10);
    return delay >= 0 ? delay : null;
}

function group_proxy_from_output(output, group_tag) {
    let value = null;
    try {
        value = json(output);
    }
    catch (e) {
        return "";
    }

    if (type(value) != "object")
        return "";

    let proxy = object_or_empty(object_or_empty(value.proxies)[as_string(group_tag)]);
    let selected = as_string(proxy.now);
    return selected;
}

function clash_group_proxy(group) {
    let result = module_capture([ "get_proxies" ]);
    if (result.status != 0)
        return "";
    return group_proxy_from_output(result.output, group.tag);
}

function summarize_probes(results) {
    results = array_or_empty(results);
    let successes = 0;
    let failures = 0;
    let unknown = 0;
    let delay = null;
    let target_index = -1;

    for (let i = 0; i < length(results); i++) {
        let result = object_or_empty(results[i]);
        if (result.status == "healthy" || result.alive === true) {
            successes++;
            let candidate_delay = int(result.delay || 0, 10);
            if (delay == null || candidate_delay < delay) {
                delay = candidate_delay;
                target_index = i;
            }
        }
        else if (result.status == "unknown")
            unknown++;
        else
            failures++;
    }

    if (successes > 0)
        return {
            alive: true,
            delay: delay == null ? 0 : delay,
            status: failures > 0 || unknown > 0 ? "degraded" : "healthy",
            successes,
            failures,
            unknown,
            targetIndex: target_index
        };
    if (unknown > 0)
        return { alive: false, delay: 0, status: "unknown", successes, failures, unknown, targetIndex: -1 };
    return { alive: false, delay: 0, status: "down", successes, failures, unknown, targetIndex: -1 };
}

function clash_probe(tag_name, group) {
    let health_urls = array_or_empty(group.health_urls);
    if (length(health_urls) == 0)
        health_urls = [ group.health_url ];
    let configured_timeout = duration_to_milliseconds(group.check_timeout, 2000);
    let total_budget = duration_to_milliseconds(group.probe_budget, 4000);
    let timeout = int(total_budget / length(health_urls));
    if (timeout < 250)
        timeout = 250;
    if (timeout > configured_timeout)
        timeout = configured_timeout;

    let results = [];
    for (let health_url in health_urls) {
        let result = module_capture([ "get_proxy_latency", tag_name, as_string(timeout), health_url ]);
        if (result.status != 0) {
            push(results, { alive: false, delay: 0, status: "unknown" });
            continue;
        }

        let delay = parse_delay_output(result.output);
        if (delay == null)
            push(results, { alive: false, delay: 0, status: "down" });
        else {
            push(results, { alive: true, delay, status: "healthy" });
            return summarize_probes(results);
        }
    }
    return summarize_probes(results);
}

function fixture_probe(latencies, tag_name) {
    let value = object_or_empty(latencies)[tag_name];
    if (value == "unknown")
        return { alive: false, delay: 0, status: "unknown" };
    if (value == null || as_string(value) == "" || int(value, 10) < 0)
        return { alive: false, delay: 0, status: "down" };
    return { alive: true, delay: int(value, 10), status: "healthy" };
}

function choose_from_level(group, level_index, probe, skip_tag) {
    let level = object_or_empty(array_or_empty(group.levels)[level_index]);
    let best = null;

    for (let tag_name in array_or_empty(level.outbounds)) {
        if (as_string(skip_tag) != "" && tag_name == skip_tag)
            continue;
        let result = probe(tag_name, group);
        if (!result.alive)
            continue;

        if (!group.pick_fastest)
            return {
                tag: tag_name,
                levelIndex: level_index,
                delay: result.delay
            };

        if (best == null || result.delay < best.delay)
            best = {
                tag: tag_name,
                levelIndex: level_index,
                delay: result.delay
            };
    }

    return best;
}

function choose_from_level_range(group, start_index, end_index, probe, skip_tag) {
    let levels = array_or_empty(group.levels);
    if (length(levels) == 0)
        return null;

    start_index = int(start_index || 0);
    end_index = int(end_index || 0);
    if (start_index < 0)
        start_index = 0;
    if (end_index >= length(levels))
        end_index = length(levels) - 1;
    if (start_index > end_index)
        return null;

    for (let i = start_index; i <= end_index; i++) {
        let selected = choose_from_level(group, i, probe, skip_tag);
        if (selected != null)
            return selected;
    }
    return null;
}

function choose_fastest_same_level(group, level_index, active_tag, probe) {
    let level = object_or_empty(array_or_empty(group.levels)[level_index]);
    let active = null;
    let best = null;

    for (let tag_name in array_or_empty(level.outbounds)) {
        let result = probe(tag_name, group);
        if (tag_name == active_tag)
            active = result;
        if (!result.alive)
            continue;
        if (best == null || result.delay < best.delay) {
            best = {
                tag: tag_name,
                levelIndex: level_index,
                delay: result.delay
            };
        }
    }

    if (best == null || best.tag == active_tag)
        return null;
    if (active == null || !active.alive || best.delay + group.latency_tolerance < active.delay)
        return best;
    return null;
}

function set_group_proxy(group, tag_name) {
    let result = module_capture([ "set_group_proxy", group.tag, tag_name, "" ]);
    if (result.status != 0)
        return false;

    let selected = clash_group_proxy(group);
    if (selected != tag_name) {
        log_message("selector API did not confirm " + group.tag + " -> " + tag_name +
            (selected == "" ? " (selection unavailable)" : " (still " + selected + ")"), "warn");
        return false;
    }
    return true;
}

function switch_group(state, group, selected, setter, now) {
    if (selected == null || selected.tag == "")
        return false;

    if (state.active == selected.tag) {
        state.levelIndex = selected.levelIndex;
        state.activeDelay = selected.delay;
        return true;
    }

    setter = setter || set_group_proxy;
    if (!setter(group, selected.tag)) {
        log_message("failed to switch " + group.tag + " to " + selected.tag, "warn");
        return false;
    }

    state.active = selected.tag;
    state.levelIndex = selected.levelIndex;
    state.activeDelay = selected.delay;
    state.lastSwitchAt = now == null ? now_seconds() : int(now);
    state.consecutiveFailures = 0;
    state.pendingRecoveryTag = "";
    state.recoverySuccesses = 0;
    state.pendingFastestTag = "";
    state.fastestSuccesses = 0;
    return true;
}

function group_level_index(group, tag_name) {
    tag_name = as_string(tag_name);
    if (tag_name == "")
        return -1;
    for (let i = 0; i < length(array_or_empty(group.levels)); i++)
        for (let candidate in array_or_empty(object_or_empty(group.levels[i]).outbounds))
            if (candidate == tag_name)
                return i;
    return -1;
}

function init_group_state(group, now, active_tag) {
    now = now == null ? now_seconds() : int(now);
    active_tag = as_string(active_tag);
    let level_index = group_level_index(group, active_tag);
    if (level_index < 0)
        active_tag = "";
    return {
        active: active_tag,
        levelIndex: level_index,
        activeDelay: 0,
        healthStatus: "unknown",
        lastProbeAt: 0,
        lastError: "not_checked",
        consecutiveFailures: 0,
        pendingRecoveryTag: "",
        recoverySuccesses: 0,
        pendingFastestTag: "",
        fastestSuccesses: 0,
        lastSwitchAt: active_tag == "" ? 0 : now,
        nextActiveCheck: now,
        nextRecoveryCheck: now + duration_to_seconds(group.recovery_check_interval, 15),
        nextFastestCheck: now + duration_to_seconds(group.fastest_check_interval, 180)
    };
}

function tick_group(state, group, runtime) {
    runtime = object_or_empty(runtime);
    let now = runtime.now == null ? now_seconds() : int(runtime.now);
    let probe = runtime.probe || clash_probe;
    let setter = runtime.setter || set_group_proxy;
    let hold_elapsed = state.lastSwitchAt == 0 ||
        now - state.lastSwitchAt >= duration_to_seconds(group.minimum_hold_time, 60);

    if (state.active == "" && now >= state.nextActiveCheck) {
        let selected = choose_from_level_range(group, 0, length(group.levels) - 1, probe);
        switch_group(state, group, selected, setter, now);
        state.nextActiveCheck = now + duration_to_seconds(group.active_check_interval, 5);
        return;
    }

    if (state.active != "" && now >= state.nextActiveCheck) {
        let active = probe(state.active, group);
        state.healthStatus = as_string(active.status || (active.alive ? "healthy" : "down"));
        state.lastProbeAt = now;
        state.lastError = active.alive ? "" : state.healthStatus;
        if (active.alive) {
            state.activeDelay = active.delay;
            state.consecutiveFailures = 0;
        }
        else if (state.healthStatus == "unknown") {
            state.nextActiveCheck = now + duration_to_seconds(group.active_check_interval, 5);
            return;
        }
        else {
            state.consecutiveFailures++;
            state.nextActiveCheck = now + duration_to_seconds(group.active_check_interval, 5);
            if (state.consecutiveFailures < group.failure_threshold)
                return;

            let selected = choose_from_level_range(
                group,
                state.levelIndex,
                length(group.levels) - 1,
                probe,
                state.active
            );
            if (switch_group(state, group, selected, setter, now)) {
                state.nextRecoveryCheck = now + duration_to_seconds(group.recovery_check_interval, 15);
                state.nextFastestCheck = now + duration_to_seconds(group.fastest_check_interval, 180);
            }
            return;
        }
        state.nextActiveCheck = now + duration_to_seconds(group.active_check_interval, 5);
    }

    if (state.active != "" && state.levelIndex > 0 && hold_elapsed && now >= state.nextRecoveryCheck) {
        let selected = choose_from_level_range(group, 0, state.levelIndex - 1, probe);
        if (selected == null) {
            state.pendingRecoveryTag = "";
            state.recoverySuccesses = 0;
        }
        else {
            if (state.pendingRecoveryTag == selected.tag)
                state.recoverySuccesses++;
            else {
                state.pendingRecoveryTag = selected.tag;
                state.recoverySuccesses = 1;
            }
            if (state.recoverySuccesses >= group.recovery_threshold &&
                switch_group(state, group, selected, setter, now))
                state.nextFastestCheck = now + duration_to_seconds(group.fastest_check_interval, 180);
        }
        state.nextRecoveryCheck = now + duration_to_seconds(group.recovery_check_interval, 15);
    }

    if (state.active != "" && group.switch_to_faster_same_priority && hold_elapsed && now >= state.nextFastestCheck) {
        let selected = choose_fastest_same_level(group, state.levelIndex, state.active, probe);
        if (selected == null) {
            state.pendingFastestTag = "";
            state.fastestSuccesses = 0;
        }
        else {
            if (state.pendingFastestTag == selected.tag)
                state.fastestSuccesses++;
            else {
                state.pendingFastestTag = selected.tag;
                state.fastestSuccesses = 1;
            }
            if (state.fastestSuccesses >= group.recovery_threshold)
                switch_group(state, group, selected, setter, now);
        }
        state.nextFastestCheck = now + duration_to_seconds(group.fastest_check_interval, 180);
    }
}

function runtime_state_groups_snapshot(groups, states) {
    let out = {};
    for (let group in groups) {
        let state = object_or_empty(states[group.tag]);
        out[group.tag] = {
            section: group.section,
            displayName: group.displayName,
            healthUrls: group.health_urls,
            active: as_string(state.active),
            levelIndex: int(state.levelIndex == null ? -1 : state.levelIndex),
            healthStatus: as_string(state.healthStatus || "unknown"),
            activeDelay: int(state.activeDelay || 0),
            consecutiveFailures: int(state.consecutiveFailures || 0),
            lastProbeAt: int(state.lastProbeAt || 0),
            lastSwitchAt: int(state.lastSwitchAt || 0),
            lastError: as_string(state.lastError)
        };
    }
    return out;
}

function write_runtime_state(groups, states) {
    let output = { updatedAt: now_seconds(), groups: runtime_state_groups_snapshot(groups, states) };

    let temporary = PRIORITY_STATE_FILE + ".tmp." + as_string(now_seconds());
    if (!write_json_file(temporary, output))
        return false;
    if (!fs.rename(temporary, PRIORITY_STATE_FILE)) {
        remove_file(temporary);
        return false;
    }
    return true;
}

function worker() {
    let groups = priority_groups_from_cache();
    if (length(groups) == 0)
        return 0;

    let snapshot = module_capture([ "get_proxies" ]);
    let snapshot_output = snapshot.status == 0 ? snapshot.output : "";
    let states = {};
    for (let group in groups) {
        let selected = group_proxy_from_output(snapshot_output, group.tag);
        states[group.tag] = init_group_state(group, null, selected);
        if (selected != "" && states[group.tag].active == "")
            log_message("ignoring unknown active selector member " + group.tag + " -> " + selected, "warn");
    }

    let last_written_body = "";
    let last_written_at = 0;

    while (true) {
        for (let group in groups)
            tick_group(states[group.tag], group);
        let now = now_seconds();
        let current_body = sprintf("%J", runtime_state_groups_snapshot(groups, states));
        if (current_body != last_written_body || now - last_written_at >= 60) {
            if (write_runtime_state(groups, states)) {
                last_written_body = current_body;
                last_written_at = now;
            }
            else {
                log_message("failed to write runtime state", "warn");
            }
        }
        sleep(1000);
    }
}

function supervisor() {
    while (fs.stat(PRIORITY_RUN_FILE) != null) {
        if (length(priority_groups_from_cache()) == 0)
            break;

        let worker_command = command_from_args([ "ucode", "-L", LIB_DIR, PRIORITY_UC, "worker" ]);
        let shell_command = worker_command + " >/dev/null 2>&1 1000>&- & child=$!; " +
            "echo \"$child\" >" + shell_quote(PRIORITY_WORKER_PID_FILE) + "; " +
            "wait \"$child\"; status=$?; rm -f " + shell_quote(PRIORITY_WORKER_PID_FILE) + "; exit \"$status\"";
        let status = command_status(command_from_args([ "sh", "-c", shell_command ]));

        if (fs.stat(PRIORITY_RUN_FILE) == null)
            break;
        log_message("worker exited unexpectedly (status " + as_string(status) + "); restarting", "warn");
        sleep(2000);
    }

    remove_file(PRIORITY_WORKER_PID_FILE);
    return 0;
}

function process_running(pid) {
    pid = trim(as_string(pid));
    return pid != "" && match(pid, /^[0-9]+$/) != null && command_success_from_args([ "kill", "-0", pid ]);
}

function stop_runtime() {
    remove_file(PRIORITY_RUN_FILE);

    let worker_pid = file_first_line(PRIORITY_WORKER_PID_FILE);
    if (process_running(worker_pid))
        command_success_from_args([ "kill", worker_pid ]);

    let supervisor_pid = file_first_line(PRIORITY_PID_FILE);
    if (process_running(supervisor_pid))
        command_success_from_args([ "kill", supervisor_pid ]);

    remove_file(PRIORITY_WORKER_PID_FILE);
    remove_file(PRIORITY_PID_FILE);
    remove_file(PRIORITY_STATE_FILE);
    return 0;
}

function start_runtime() {
    let groups = priority_groups_from_cache();
    stop_runtime();
    if (length(groups) == 0)
        return 0;

    if (!ensure_dir(RUNTIME_STATE_DIR))
        return 1;
    remove_file(PRIORITY_STATE_FILE);
    if (!fs.writefile(PRIORITY_RUN_FILE, "1\n"))
        return 1;

    let command = command_from_args([ "ucode", "-L", LIB_DIR, PRIORITY_UC, "supervisor" ]) +
        " >/dev/null 2>&1 1000>&- & echo $! >" + shell_quote(PRIORITY_PID_FILE);
    let status = command_status(command);
    if (status != 0)
        remove_file(PRIORITY_RUN_FILE);
    return status;
}

function select_fixture(group_path, latency_path, start_index, end_index, skip_tag) {
    let group = normalize_group(read_json_file(group_path), "fixture");
    let latencies = object_or_empty(read_json_file(latency_path));
    let selected = choose_from_level_range(group, start_index, end_index, function(tag_name, _group) {
        return fixture_probe(latencies, tag_name);
    }, skip_tag);
    write_json(selected == null ? {} : selected);
}

function select_faster_fixture(group_path, latency_path, level_index, active_tag) {
    let group = normalize_group(read_json_file(group_path), "fixture");
    let latencies = object_or_empty(read_json_file(latency_path));
    let selected = choose_fastest_same_level(group, int(level_index || 0), as_string(active_tag), function(tag_name, _group) {
        return fixture_probe(latencies, tag_name);
    });
    write_json(selected == null ? {} : selected);
}

function sequence_fixture(scenario_path) {
    let scenario = object_or_empty(read_json_file(scenario_path));
    let group = normalize_group(scenario.group, "fixture");
    let ticks = array_or_empty(scenario.ticks);
    let initial_now = length(ticks) > 0 ? int(object_or_empty(ticks[0]).now || 0) : 0;
    let state = init_group_state(group, initial_now, scenario.initial_active);
    let switches = [];

    for (let tick in ticks) {
        tick = object_or_empty(tick);
        let latencies = object_or_empty(tick.latencies);
        tick_group(state, group, {
            now: int(tick.now || 0),
            probe: function(tag_name, _group) {
                return fixture_probe(latencies, tag_name);
            },
            setter: function(_group, tag_name) {
                push(switches, { now: int(tick.now || 0), tag: tag_name });
                return tick.set_success !== false;
            }
        });
    }

    write_json({ state, switches });
}

function probe_summary_fixture(path) {
    write_json(summarize_probes(array_or_empty(read_json_file(path))));
}

function probe_config_fixture(path) {
    let group = normalize_group(read_json_file(path), "fixture");
    write_json({ health_urls: group.health_urls, probe_budget: group.probe_budget });
}

function status_runtime() {
    let state = object_or_empty(read_json_file(PRIORITY_STATE_FILE));
    state.running = process_running(file_first_line(PRIORITY_PID_FILE));
    if (type(state.groups) != "object")
        state.groups = {};
    write_json(state);
}

let mode = ARGV[0] || "";

if (mode == "start-runtime")
    exit(start_runtime());
else if (mode == "stop-runtime")
    exit(stop_runtime());
else if (mode == "worker")
    exit(worker());
else if (mode == "supervisor")
    exit(supervisor());
else if (mode == "select-fixture")
    select_fixture(ARGV[1], ARGV[2], ARGV[3], ARGV[4], ARGV[5]);
else if (mode == "select-faster-fixture")
    select_faster_fixture(ARGV[1], ARGV[2], ARGV[3], ARGV[4]);
else if (mode == "sequence-fixture")
    sequence_fixture(ARGV[1]);
else if (mode == "group-proxy-fixture")
    print(group_proxy_from_output(as_string(fs.readfile(ARGV[1]) || ""), ARGV[2]), "\n");
else if (mode == "probe-summary-fixture")
    probe_summary_fixture(ARGV[1]);
else if (mode == "probe-config-fixture")
    probe_config_fixture(ARGV[1]);
else if (mode == "status")
    status_runtime();
else {
    warn("Usage: singbox/priority.uc <start-runtime|stop-runtime|supervisor|worker|status|select-fixture|select-faster-fixture|sequence-fixture|group-proxy-fixture|probe-summary-fixture|probe-config-fixture>\n");
    exit(1);
}
