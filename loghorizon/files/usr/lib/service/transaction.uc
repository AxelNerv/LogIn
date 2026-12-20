// The runtime snapshot lives on tmpfs. Only the last verified UCI and a
// trial marker survive reboot. Neither config values nor paths go to the UI.
let fs = require("fs");
let common = require("core.common");
let files = require("service.snapshot");

const RUN = getenv("LOGHORIZON_RUNTIME_STATE_DIR") || "/var/run/loghorizon";
const DIR = RUN + "/safety";
const ACTIVE = DIR + "/active";
const STORE = getenv("LOGHORIZON_RECOVERY_DIR") || "/etc/loghorizon/recovery";
const GOOD = STORE + "/known-good";
const HISTORY = DIR + "/history";
const WINDOW = 120;

function now_ms() {
    let c = clock(true);
    return c[0] * 1000 + int(c[1] / 1000000);
}

// A trial runs under setsid. Its PID is also its private process group and
// session ID. Field 22 distinguishes the original leader from a recycled PID.
function identity(pid) {
    if (!match(pid || "", /^[0-9]+$/) || int(pid) <= 1)
        return null;
    let stat = fs.readfile("/proc/" + pid + "/stat");
    if (!stat)
        return null;
    let f = split(substr(stat, rindex(stat, ") ") + 2), " ");
    if (length(f) < 20 || f[0] == "Z")
        return null;
    return { group: f[2], session: f[3], start: f[19] };
}

function owner_alive(tx) {
    let proc = identity(tx.owner);
    return !!(proc && proc.start === tx.owner_start &&
        proc.group === tx.owner && proc.session === tx.owner);
}

function bind_apply(tx) {
    tx.owner = fs.readlink("/proc/self");
    let proc = identity(tx.owner);
    if (!proc || proc.group !== tx.owner || proc.session !== tx.owner)
        return false;
    tx.owner_start = proc.start;
    tx.phase = "applying";
    tx.deadline = now_ms() + WINDOW * 1000;
    return true;
}

function lock() {
    if ((!fs.stat(RUN) && !fs.mkdir(RUN, 0755)) || !files.private_dir(DIR))
        return null;
    // Close-on-exec: background providers must never inherit the apply lock.
    let fd = fs.open(DIR + "/lock", "ae", 0600);
    return fd && fd.lock("xn") ? fd : null;
}

function known() {
    let data = common.read_json_file(GOOD);
    return data && data.config && data.path ? data : null;
}

function active() {
    return common.read_json_file(ACTIVE + "/manifest");
}

function save(tx) {
    // The fingerprint is the complete UCI text, needed only by the caller.
    let manifest = { ...tx };
    delete manifest.fingerprint;
    return files.write_atomic(ACTIVE + "/manifest", sprintf("%J", manifest));
}

function history() {
    return common.array_or_empty(common.read_json_file(HISTORY));
}

function record(tx, result) {
    let list = history();
    let entry = { id: tx.id, ts: time(), action: tx.action, result };
    if (list[0] && list[0].id == tx.id)
        shift(list);
    unshift(list, entry);
    let expired = length(list) > 12 ? pop(list) : null;
    if (!files.write_atomic(HISTORY, sprintf("%J", list)))
        return false;
    if (expired)
        fs.unlink(DIR + "/" + expired.id);
    return true;
}

function version(id) {
    for (let item in history())
        if (item.id === id)
            return fs.readfile(DIR + "/" + id);
    return null;
}

// Compare UCI fields, grouping repeated list items under the same option.
// Keep even section names private (some contain a subscription URL).
function fields(config) {
    let section = "", anonymous = 0, out = {};
    for (let line in split(config, "\n")) {
        let header = match(trim(line), /^config[ \t]+([^ \t]+)([ \t]+([^ \t]+))?/);
        if (header) {
            section = header[1] + "." + (header[3] || "#" + (++anonymous));
            out[section] = "";
        }
        let opt = match(trim(line), /^(option|list)[ \t]+([^ \t]+)[ \t]+(.*)$/);
        if (opt && opt[2] != "shutdown_correctly") {
            let key = section + "." + opt[2];
            out[key] = (out[key] || "") + "\n" + opt[3];
        }
    }
    return out;
}

function diff(a, b) {
    let left = fields(a), right = fields(b);
    let counts = { added: 0, removed: 0, changed: 0 };
    for (let key, value in left) {
        if (right[key] == null)
            counts.removed++;
        else if (right[key] !== value)
            counts.changed++;
    }
    for (let key in keys(right))
        if (left[key] == null)
            counts.added++;
    return counts;
}

function remaining(tx) {
    let ms = tx.deadline - now_ms();
    return ms > 0 ? int((ms + 999) / 1000) : 0;
}

function response(error) {
    let tx = active();
    let pending = !!(tx && tx.phase == "pending");
    let armed = !!(tx && tx.phase == "armed");
    let result = {
        ok: !error, pending, armed, id: (pending || armed) ? tx.id : "",
        remaining: (pending || armed) ? remaining(tx) : 0, known_good: !!known(),
        recovery_required: !!(tx && (tx.phase == "recovery" ||
            (tx.phase == "applying" && !fs.stat("/proc/" + tx.owner))))
    };
    if (error)
        result.error = error;
    return result;
}

function query(args) {
    let result = response("");
    if (args[0] == "history")
        result.history = history();
    else if (args[0] == "diff") {
        let a = version(args[1]), b = version(args[2]);
        if (a == null || b == null)
            return response("unknown_version");
        result.diff = diff(a, b);
    }
    return result;
}

function clean(staged) {
    // Keep the rollback data intact until the last fallible retirement step.
    // Publication is one same-filesystem rename. From that point onwards
    // garbage collection and history are best effort, never a failed commit.
    let retired = DIR + "/retired";
    if (!files.discard(retired) || !fs.rename(ACTIVE, retired))
        return false;
    if (staged && !fs.rename(staged, GOOD)) {
        fs.rename(retired, ACTIVE);
        return false;
    }
    if (!files.discard(retired))
        system([ "logger", "-t", "loghorizon", "[warn] Could not remove retired snapshot" ]);
    return true;
}

function prepare(tx, config, paths, dirs, rescue) {
    tx.id = time() + "-" + now_ms() + "-" + fs.readlink("/proc/self");
    tx.phase = "applying";
    tx.owner = fs.readlink("/proc/self");
    if (tx.action == "test" && !bind_apply(tx))
        return "isolation_failed";

    if (!fs.stat(fs.dirname(STORE)) && !fs.mkdir(fs.dirname(STORE), 0700))
        return "backup_failed";
    if (!files.private_dir(STORE) || (fs.lstat(GOOD) && !known()))
        return "backup_failed";
    if (!files.has_space(STORE, [ rescue ? GOOD : config ], 64))
        return "no_space";
    // If killed while copying, no manifest was published and no mutation
    // could have begun. Never discard an unreadable published manifest.
    if (fs.lstat(ACTIVE) && !fs.lstat(ACTIVE + "/manifest"))
        files.discard(ACTIVE);
    if (!fs.mkdir(ACTIVE, 0700))
        return "recovery_required";

    let error = files.capture(ACTIVE, tx, paths, dirs);
    let candidate = rescue || fs.readfile(config);
    let good = known();
    let previous = tx.live && good ? good.config : candidate;
    if (!error && (!candidate || !files.write_atomic(ACTIVE + "/previous", previous) ||
        !files.write_atomic(DIR + "/" + tx.id, candidate) || !save(tx)))
        error = "backup_failed";

    // Install the reboot guard before the first live change. A successful
    // confirmation replaces it together with the verified configuration.
    if (!error && tx.action == "test") {
        if (!good)
            error = "no_known_good";
        else {
            good.trial = tx.id;
            if (!files.write_atomic(GOOD, sprintf("%J", good)))
                error = "backup_failed";
        }
    }
    if (error) {
        fs.unlink(DIR + "/" + tx.id);
        clean();
    }
    return error;
}

function promote(config, path) {
    let previous = known();
    if (!config || !path)
        return false;
    if (previous && !previous.trial && previous.config === config && previous.path === path)
        return true;
    return files.write_atomic(GOOD, sprintf("%J", { config, path }));
}

function finish(tx, result, candidate) {
    let good = known();
    if (!candidate && good && good.trial === tx.id)
        candidate = { config: good.config, path: good.path };
    let staged = null;
    if (candidate && (!good || good.trial || good.config !== candidate.config || good.path !== candidate.path)) {
        staged = GOOD + ".next";
        if (!files.write_atomic(staged, sprintf("%J", candidate)))
            return false;
    }
    if (!clean(staged)) {
        if (staged)
            fs.unlink(staged);
        return false;
    }
    if (!record(tx, result)) {
        fs.unlink(DIR + "/" + tx.id);
        system([ "logger", "-t", "loghorizon", "[warn] Could not update apply history" ]);
    }
    return true;
}

function commit(tx, config, path, result) {
    if (!config || !path || !files.write_atomic(DIR + "/" + tx.id, config))
        return false;
    return finish(tx, result, { config, path });
}

function arm(tx) {
    tx.phase = "armed";
    tx.deadline = now_ms() + WINDOW * 1000;
    return save(tx);
}

function pending(tx, config) {
    if (!remaining(tx))
        return false;
    tx.phase = "pending";
    tx.deadline = now_ms() + WINDOW * 1000;
    return config && files.write_atomic(DIR + "/" + tx.id, config) && save(tx) && record(tx, "pending");
}

return {
    lock, active, save, known, version, response, query, remaining, record,
    identity, owner_alive, bind_apply,
    prepare, promote, finish, commit, arm, pending, dir: ACTIVE
};
