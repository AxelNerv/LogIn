let fs = require("fs");
let common = require("core.common");
let constants = require("core.constants");
let uci_core = require("core.uci");

function atomic(path, value) {
    let data = sprintf("%J\n", value);
    let tmp = sprintf("%s.%d.%d.tmp", path, clock()[0], clock()[1]);
    let f = fs.open(tmp, "w", 0600);
    if (!f)
        return false;
    let written = f.write(data);
    let ok = f.close() && written == length(data);
    if (ok && fs.rename(tmp, path))
        return true;
    fs.unlink(tmp);
    return false;
}

function expire_tick() {
    let settings = uci_core.get_all(constants.LOGHORIZON_CONFIG_NAME, "settings");
    let config_path = common.option(settings, "config_path", "/etc/sing-box/config.json");
    let config = common.read_json_file(config_path);
    if (type(config) != "object" || type(config.route) != "object")
        return 0;

    let folder = getenv("TMP_RULESET_FOLDER") ||
        (fs.stat(config_path + ".rulesets") ? config_path + ".rulesets" : constants.TMP_RULESET_FOLDER);
    let now = time();
    for (let set in common.array_or_empty(config.route.rule_set)) {
        if (type(set) != "object" || set.type != "local")
            continue;
        let key = match(common.as_string(set.tag), /^timed-qr_[0-9]{10}_[0-9a-f]{8}-([0-9]{1,10})$/);
        if (key && now >= int(key[1]) && set.path == folder + "/" + set.tag + ".json") {
            if (!atomic(set.path, { version: 3, rules: [] }))
                return 1;
        }
    }
    return 0;
}

if (sourcepath(1) != null && sourcepath(1) != "")
    return { atomic, expire_tick };

if ((ARGV[0] || "") == "tick")
    exit(expire_tick());

warn("Usage: routing/timed_rules.uc tick\n");
exit(1);
