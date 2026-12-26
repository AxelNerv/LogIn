#!/usr/bin/env ucode

// Self-Heal planner & executor with exponential backoff, WAN-down suppression,
// and NAND flash write budgeting (all runtime state lives in tmpfs/RAM).

let fs = require("fs");
let common = require("core.common");
let uci_core = require("core.uci");
let constants = require("core.constants");

const CONFIG_NAME = getenv("LOGHORIZON_CONFIG_NAME") || constants.LOGHORIZON_CONFIG_NAME || "loghorizon";
const RUNTIME_DIR = getenv("LOGHORIZON_RUNTIME_STATE_DIR") || "/var/run/loghorizon";
const STATE_FILE = getenv("LOGHORIZON_SELF_HEAL_STATE") || (RUNTIME_DIR + "/self-heal-state.json");
const LIB_DIR = getenv("LOGHORIZON_LIB") || "/usr/lib/loghorizon";
const BIN_PATH = getenv("LOGHORIZON_BIN") || constants.LOGHORIZON_BIN || "/usr/bin/loghorizon";
const NFT_TABLE_NAME = getenv("NFT_TABLE_NAME") || constants.NFT_TABLE_NAME || "LogHorizonTable";

const BACKOFF_LADDER = [ 30, 90, 300, 900 ];
const MAX_AUTO_ACTIONS_10M = 8;
const MAX_FLASH_WRITES_1H = 2;
const MAX_ACTIONS_PER_TICK = 2;
const MAX_HISTORY = 12;

function as_string(value) {
    return value == null ? "" : "" + value;
}

function object_or_empty(value) {
    return type(value) == "object" ? value : {};
}

function array_or_empty(value) {
    return type(value) == "array" ? value : [];
}

function normalize_mode(raw) {
    raw = lc(trim(as_string(raw)));
    if (raw == "safe_auto" || raw == "auto" || raw == "1" || raw == "true")
        return "safe_auto";
    return "observe";
}

function empty_state() {
    return {
        actions_10m: [],
        flash_writes_1h: [],
        backoffs: {},
        history: [],
        last_tick: 0
    };
}

function load_state() {
    let data = common.read_json_file(STATE_FILE);
    if (type(data) != "object")
        return empty_state();
    return {
        actions_10m: array_or_empty(data.actions_10m),
        flash_writes_1h: array_or_empty(data.flash_writes_1h),
        backoffs: object_or_empty(data.backoffs),
        history: array_or_empty(data.history),
        last_tick: int(data.last_tick || 0)
    };
}

function save_state(state) {
    if (!fs.stat(RUNTIME_DIR))
        system([ "mkdir", "-p", RUNTIME_DIR ]);
    return common.write_json_file_if_changed(STATE_FILE, state).ok;
}

function prune_budget(state, now) {
    now = int(now || time());
    state.actions_10m = filter(array_or_empty(state.actions_10m), ts => (now - int(ts)) <= 600);
    state.flash_writes_1h = filter(array_or_empty(state.flash_writes_1h), ts => (now - int(ts)) <= 3600);

    let kept = {};
    for (let key, entry in object_or_empty(state.backoffs)) {
        entry = object_or_empty(entry);
        let latest = int(entry.last_attempt_ts || 0);
        if (int(entry.last_ok_ts || 0) > latest)
            latest = int(entry.last_ok_ts || 0);
        if ((now - latest) <= 7200)
            kept[key] = entry;
    }
    state.backoffs = kept;
    return state;
}

function backoff_seconds(failures) {
    failures = int(failures || 1);
    if (failures < 1)
        failures = 1;
    let idx = failures - 1;
    if (idx >= length(BACKOFF_LADDER))
        idx = length(BACKOFF_LADDER) - 1;
    return BACKOFF_LADDER[idx];
}

function can_run(state, key, now, writes_flash) {
    prune_budget(state, now);
    if (length(state.actions_10m) >= MAX_AUTO_ACTIONS_10M)
        return { allowed: false, reason: "actions_10m_budget_exhausted" };
    if (writes_flash && length(state.flash_writes_1h) >= MAX_FLASH_WRITES_1H)
        return { allowed: false, reason: "flash_writes_1h_budget_exhausted" };

    let b = object_or_empty(state.backoffs[key]);
    let next_ts = int(b.next_allowed_ts || 0);
    if (next_ts > now)
        return { allowed: false, reason: "backoff_active", retry_in: next_ts - now };
    return { allowed: true, reason: "" };
}

function record_attempt(state, key, now, writes_flash) {
    prune_budget(state, now);
    push(state.actions_10m, int(now));
    if (writes_flash)
        push(state.flash_writes_1h, int(now));
    let b = object_or_empty(state.backoffs[key]);
    b.last_attempt_ts = int(now);
    let floor = int(now) + BACKOFF_LADDER[0];
    if (int(b.next_allowed_ts || 0) < floor)
        b.next_allowed_ts = floor;
    state.backoffs[key] = b;
}

function record_outcome(state, key, now, ok, detail) {
    let b = object_or_empty(state.backoffs[key]);
    b.last_attempt_ts = int(now);
    if (ok) {
        b.consecutive_failures = 0;
        b.last_ok_ts = int(now);
        b.next_allowed_ts = int(now) + BACKOFF_LADDER[0];
    }
    else {
        b.consecutive_failures = int(b.consecutive_failures || 0) + 1;
        b.next_allowed_ts = int(now) + backoff_seconds(b.consecutive_failures);
    }
    state.backoffs[key] = b;

    push(state.history, {
        ts: int(now),
        action: key,
        ok: !!ok,
        detail: as_string(detail || "")
    });
    while (length(state.history) > MAX_HISTORY)
        shift(state.history);
}

// Pure deterministic planner: never executes system commands, safe to unit-test directly.
function plan_actions(obs, state) {
    obs = object_or_empty(obs);
    state = object_or_empty(state);
    let now = int(obs.now || time());
    let mode = normalize_mode(obs.mode);
    prune_budget(state, now);

    if (obs.manual_stop === true) {
        return {
            mode,
            suppressed: "manual_stop",
            actions: [],
            skipped: []
        };
    }

    if (obs.wan_ok === false) {
        return {
            mode,
            suppressed: "wan_down",
            actions: [],
            skipped: []
        };
    }

    let candidates = [];
    if (obs.core_running === false)
        push(candidates, { action: "restart_sing_box", writes_flash: false, reason: "sing-box process stopped unexpectedly" });
    if (obs.nft_table_present === false)
        push(candidates, { action: "rebuild_nft", writes_flash: false, reason: "LogHorizonTable missing from nftables" });
    if (obs.offload_guard_missing === true)
        push(candidates, { action: "sync_offload_guard", writes_flash: true, reason: "fw4 flow offload guard missing before flow add @ft" });
    if (obs.core_running === true && obs.local_dns_failed === true)
        push(candidates, { action: "reapply_dns", writes_flash: true, reason: "local DNS failing while WAN is up" });

    let actions = [];
    let skipped = [];

    for (let cand in candidates) {
        if (mode == "observe") {
            push(skipped, { action: cand.action, reason: "observe_mode", detail: cand.reason });
            continue;
        }
        if (length(actions) >= MAX_ACTIONS_PER_TICK) {
            push(skipped, { action: cand.action, reason: "tick_limit_reached", detail: cand.reason });
            continue;
        }
        let check = can_run(state, cand.action, now, cand.writes_flash);
        if (!check.allowed) {
            push(skipped, { action: cand.action, reason: check.reason, retry_in: check.retry_in || 0, detail: cand.reason });
            continue;
        }
        push(actions, cand);
    }

    return {
        mode,
        suppressed: "",
        actions,
        skipped
    };
}

function capture_args(args) {
    let parts = [];
    for (let arg in args)
        push(parts, "'" + replace(as_string(arg), /'/g, "'\\''") + "'");
    let pipe = fs.popen(join(" ", parts) + " 2>&1", "r");
    if (!pipe)
        return { code: 127, output: "" };
    let out = pipe.read("all");
    let raw = pipe.close();
    let code = int(raw);
    if (code > 255)
        code = int(code / 256);
    return { code, output: as_string(out) };
}

function observe_live() {
    let settings = object_or_empty(uci_core.get_all(CONFIG_NAME, "settings"));
    let mode = normalize_mode(common.option(settings, "self_heal_mode", "observe"));
    let shutdown_clean = common.option(settings, "shutdown_correctly", "0") == "1";

    let doctor = require("diagnostics.dns_doctor");
    let audit = doctor.run_audit();
    let nft_ok = system([ "nft", "list", "table", "inet", NFT_TABLE_NAME ]) == 0;

    let fw4_listing = capture_args([ "nft", "-a", "list", "chain", "inet", "fw4", "forward" ]).output;
    let offload_present = index(fw4_listing, "flow add @") >= 0;
    let preserve_offload = common.bool_option(settings, "preserve_flow_offloading", true);
    let offload_guard_missing = false;
    if (preserve_offload && offload_present) {
        let rc = system([ "ucode", "-L", LIB_DIR, LIB_DIR + "/nft/apply.uc", "fw4-flow-offload-guard-active" ]);
        offload_guard_missing = rc != 0;
    }

    let local_dns_failed = audit.local_dns != null &&
        audit.local_dns.classification != "ok" && audit.local_dns.classification != "fakeip_mapped";

    return {
        now: time(),
        mode,
        manual_stop: shutdown_clean,
        wan_ok: audit.wan_ok === true,
        core_running: audit.core_running === true,
        nft_table_present: nft_ok,
        offload_guard_missing,
        local_dns_failed
    };
}

function execute_action(cand) {
    if (cand.action == "restart_sing_box") {
        let rc = system([ "/etc/init.d/sing-box", "restart" ]);
        return rc == 0;
    }
    if (cand.action == "rebuild_nft") {
        let rc = system([ BIN_PATH, "reload" ]);
        return rc == 0;
    }
    if (cand.action == "sync_offload_guard") {
        let rc = system([ "ucode", "-L", LIB_DIR, LIB_DIR + "/nft/apply.uc", "sync-fw4-flow-offload-guard", "1" ]);
        return rc == 0;
    }
    if (cand.action == "reapply_dns") {
        let rc = system([ BIN_PATH, "reload" ]);
        return rc == 0;
    }
    return false;
}

function active_backoffs(state, now) {
    let items = [];
    for (let key, entry in object_or_empty(state.backoffs)) {
        let rem = int(entry.next_allowed_ts || 0) - int(now);
        if (rem > 0) {
            push(items, {
                action: key,
                consecutive_failures: int(entry.consecutive_failures || 0),
                retry_in: rem
            });
        }
    }
    return items;
}

function status_report() {
    let settings = object_or_empty(uci_core.get_all(CONFIG_NAME, "settings"));
    let mode = normalize_mode(common.option(settings, "self_heal_mode", "observe"));
    let now = time();
    let state = prune_budget(load_state(), now);
    return {
        ok: true,
        mode,
        actions_10m: length(state.actions_10m),
        max_actions_10m: MAX_AUTO_ACTIONS_10M,
        flash_writes_1h: length(state.flash_writes_1h),
        max_flash_writes_1h: MAX_FLASH_WRITES_1H,
        active_backoffs: active_backoffs(state, now),
        history: state.history,
        last_tick: state.last_tick
    };
}

function run_tick() {
    let now = time();
    let state = load_state();
    let obs = observe_live();
    let plan = plan_actions(obs, state);
    let executed = [];

    for (let cand in plan.actions) {
        record_attempt(state, cand.action, now, cand.writes_flash);
        let ok = execute_action(cand);
        record_outcome(state, cand.action, now, ok, cand.reason);
        push(executed, { action: cand.action, ok, writes_flash: cand.writes_flash, reason: cand.reason });
    }

    state.last_tick = now;
    save_state(state);

    return {
        ok: true,
        mode: plan.mode,
        suppressed: plan.suppressed,
        executed,
        skipped: plan.skipped,
        flash_writes_1h: length(state.flash_writes_1h),
        max_flash_writes_1h: MAX_FLASH_WRITES_1H
    };
}

if (sourcepath(1) != null && sourcepath(1) != "")
    return {
        BACKOFF_LADDER,
        MAX_AUTO_ACTIONS_10M,
        MAX_FLASH_WRITES_1H,
        MAX_ACTIONS_PER_TICK,
        normalize_mode,
        prune_budget,
        backoff_seconds,
        can_run,
        record_attempt,
        record_outcome,
        plan_actions,
        status_report,
        run_tick
    };

let mode = ARGV[0] || "status";

if (mode == "status") {
    common.write_json(status_report());
    exit(0);
}
else if (mode == "tick") {
    common.write_json(run_tick());
    exit(0);
}
else if (mode == "reset") {
    save_state(empty_state());
    common.write_json({ ok: true, reset: true });
    exit(0);
}
else if (mode == "plan-fixture") {
    let obs = common.read_json_file(ARGV[1]);
    let st = ARGV[2] ? common.read_json_file(ARGV[2]) : empty_state();
    common.write_json(plan_actions(obs, st));
    exit(0);
}
else {
    warn("Usage: service/self_heal.uc <status|tick|reset|plan-fixture> ...\n");
    exit(1);
}
