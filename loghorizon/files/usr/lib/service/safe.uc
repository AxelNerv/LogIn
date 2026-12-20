#!/usr/bin/env ucode
let fs = require("fs");
let tx = require("service.transaction");
let common = require("core.common");
const LIB = getenv("LOGHORIZON_LIB") || "/usr/lib/loghorizon";

function lifecycle(action, id) {
    let cmd = [ "ucode", "-L", LIB, "--", LIB + "/service/lifecycle.uc", "safe", action, id || "" ];
    if (action == "test" || action == "arm")
        unshift(cmd, "setsid");
    let status = system(cmd);
    if (status < 0 || status == 137)
        common.write_json(tx.response("apply_timeout"));
    return status;
}

// Stay inside the original session, pinning its process group even if
// the leader exits. Signal only our own isolated group, never a numeric PID
// read from disk. The independent watcher survives to perform the rollback.
function guard(id) {
    let first = tx.active();
    let self = tx.identity(fs.readlink("/proc/self"));
    if (!first || first.id !== id || first.action != "test" || first.phase != "applying" ||
        !self || self.group !== first.owner || self.session !== first.owner || !tx.owner_alive(first))
        return 1;
    if (!require("service.snapshot").write_atomic(tx.dir + "/guard", fs.readlink("/proc/self")))
        return 1;
    while (true) {
        let cur = tx.active();
        if (!cur || cur.id !== id || cur.phase != "applying" ||
            cur.owner !== first.owner || cur.owner_start !== first.owner_start)
            return 0;
        let alive = tx.owner_alive(cur);
        if (!alive || !tx.remaining(cur)) {
            // An owner can publish pending and exit between the two reads.
            // Never interrupt a later phase or a different process identity.
            let latest = tx.active();
            if (!latest || latest.id !== id || latest.phase != "applying" ||
                latest.owner !== first.owner || latest.owner_start !== first.owner_start ||
                (!alive && tx.identity(cur.owner)))
                return 0;
            // The group includes the synchronous helpers and their children.
            // No other session can join it. A blocked child may ignore TERM.
            return system([ "sh", "-c", "kill -KILL 0" ]);
        }
        sleep(100);
    }
}

function watch(id) {
    let current = tx.active();
    if (!current || current.id !== id || current.action != "test" || current.phase != "applying")
        return 1;
    if (!require("service.snapshot").write_atomic(tx.dir + "/watcher", fs.readlink("/proc/self")))
        return 1;

    while (true) {
        current = tx.active();
        if (!current || current.id !== id || current.phase == "recovery")
            return 0;
        // The timer is monotonic. An interrupted apply is recoverable even
        // if the caller died before publishing a confirmation deadline.
        if (!tx.remaining(current) || (current.phase == "applying" && !tx.owner_alive(current)))
            lifecycle("expire", id);
        sleep(500);
    }
}

let action = ARGV[0] || "";
if (action == "guard")
    exit(guard(ARGV[1]));
if (action == "watch")
    exit(watch(ARGV[1]));

let counts = { status: 1, history: 1, diff: 3, arm: 1, test: ARGV[1] ? 2 : 1, restore: 1, rollback: 2, confirm: 2 };
if (counts[action] !== length(ARGV)) {
    common.write_json(tx.response("invalid_arguments"));
    exit(1);
}
if (action == "status" || action == "history" || action == "diff") {
    let result = tx.query(ARGV);
    common.write_json(result);
    exit(result.ok ? 0 : 1);
}
exit(lifecycle(action, ARGV[1]));
