#!/usr/bin/env ucode

let fs = require("fs");
let uci_core = require("core.uci");

function as_string(value) {
    return value == null ? "" : "" + value;
}

function env(name, fallback) {
    let value = getenv(name);
    return value == null ? as_string(fallback) : as_string(value);
}

const CONFIG_NAME = env("LOGHORIZON_CONFIG_NAME", "loghorizon");
const CONFIG_PATH = env("LOGHORIZON_CONFIG", "/etc/config/" + CONFIG_NAME);
const CONFIG_OWNER = env("LOGHORIZON_CONFIG_OWNER", "root:root");
const RT_TABLES_PATH = env("LOGHORIZON_RT_TABLES", "/etc/iproute2/rt_tables");
const BIN_PATH = env("LOGHORIZON_BIN", "/usr/bin/loghorizon");
const INIT_PATH = env("LOGHORIZON_INIT", "/etc/init.d/loghorizon");
const DNS_APPLY_UC = env("LOGHORIZON_DNS_APPLY_UC", "/usr/lib/loghorizon/dns/apply.uc");
const SING_BOX_INIT = env("LOGHORIZON_SING_BOX_INIT", "/etc/init.d/sing-box");
const SING_BOX_BIN = env("LOGHORIZON_SING_BOX_BIN", "/usr/bin/sing-box");
const SING_BOX_CRONET = env("LOGHORIZON_SING_BOX_CRONET", "/usr/lib/libcronet.so");
const SING_BOX_MANAGED_MARKER = env("SB_MANAGED_SERVICE_MARKER", "logIn managed sing-box service for binary variants");
const PACKAGE_UPGRADE_STATE = env("LOGHORIZON_PACKAGE_UPGRADE_STATE", "/tmp/loghorizon-package-was-running");
const PACKAGE_TEST_MODE = env("LOGHORIZON_PACKAGE_TEST_MODE", "") != "";

function shell_quote(value) {
    return "'" + replace(as_string(value), /'/g, "'\\''") + "'";
}

function command_from_args(args) {
    let parts = [];
    for (let arg in args)
        push(parts, shell_quote(arg));
    return join(" ", parts);
}

function normalize_status(status) {
    status = int(status);
    return status > 255 ? int(status / 256) : status;
}

function command_success_from_args(args) {
    return normalize_status(system(command_from_args(args) + " >/dev/null 2>&1")) == 0;
}

function path_exists(path) {
    return fs.stat(as_string(path)) != null;
}

function unlink_if_exists(path) {
    if (path_exists(path))
        fs.unlink(as_string(path));
}

function remove_rt_tables_entry() {
    let data = fs.readfile(RT_TABLES_PATH);
    if (data == null)
        return true;

    let changed = false;
    let lines = [];
    for (let line in split(data, "\n")) {
        if (index(line, "105 loghorizon") >= 0) {
            changed = true;
            continue;
        }
        push(lines, line);
    }

    return !changed || fs.writefile(RT_TABLES_PATH, join("\n", lines)) != null;
}

function ascii_lower(value) {
    let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    let lower = "abcdefghijklmnopqrstuvwxyz";
    return replace(as_string(value), /[A-Z]/g, function(ch) {
        return substr(lower, index(upper, ch), 1);
    });
}

function truthy(value) {
    value = ascii_lower(trim(as_string(value)));
    return value == "1" || value == "true" || value == "yes" || value == "on";
}

function dont_touch_dhcp_enabled() {
    return truthy(uci_core.get(CONFIG_NAME + ".settings.dont_touch_dhcp"));
}

function restore_dnsmasq_if_needed() {
    if (dont_touch_dhcp_enabled())
        return;

    command_success_from_args([ BIN_PATH, "restore_dnsmasq" ]);
    if (path_exists(DNS_APPLY_UC))
        command_success_from_args([ "ucode", DNS_APPLY_UC, "failsafe-restore" ]);
}

function remove_managed_sing_box() {
    let data = fs.readfile(SING_BOX_INIT);
    if (data == null || index(data, SING_BOX_MANAGED_MARKER) < 0)
        return true;

    command_success_from_args([ SING_BOX_INIT, "stop" ]);
    command_success_from_args([ SING_BOX_INIT, "disable" ]);
    unlink_if_exists(SING_BOX_INIT);
    unlink_if_exists(SING_BOX_BIN);
    unlink_if_exists(SING_BOX_CRONET);
    return true;
}

function remember_runtime_state() {
    unlink_if_exists(PACKAGE_UPGRADE_STATE);
    if (command_success_from_args([ INIT_PATH, "status" ]))
        fs.writefile(PACKAGE_UPGRADE_STATE, "1\n");
}

function secure_config_file() {
    if (!path_exists(CONFIG_PATH))
        return false;

    return command_success_from_args([ "chown", CONFIG_OWNER, CONFIG_PATH ]) &&
        command_success_from_args([ "chmod", "0600", CONFIG_PATH ]);
}

function prerm_cleanup(action) {
    if (env("IPKG_INSTROOT", "") != "")
        return true;

    /*
     * OpenWrt opkg may replace a locally installed IPK through its remove
     * path, passing `remove` with PKG_UPGRADE=0 before installing the new
     * package. Remember the runtime state for every live prerm invocation;
     * postinst is the reliable indication that a replacement followed.
     */
    remember_runtime_state();
    if (!PACKAGE_TEST_MODE) {
        command_success_from_args([ INIT_PATH, "stop" ]);
        restore_dnsmasq_if_needed();
    }
    return remove_rt_tables_entry();
}

function postinst_restore() {
    if (env("IPKG_INSTROOT", "") != "")
        return true;

    if (!secure_config_file())
        return false;

    let was_running = path_exists(PACKAGE_UPGRADE_STATE);
    let is_enabled = command_success_from_args([ INIT_PATH, "enabled" ]);
    if (!was_running && !is_enabled)
        return true;

    if (!command_success_from_args([ INIT_PATH, "start" ]))
        return false;

    unlink_if_exists(PACKAGE_UPGRADE_STATE);
    return true;
}

function luci_cache_globs() {
    let configured = env("LOGHORIZON_LUCI_CACHE_GLOBS", "");
    if (configured != "")
        return split(configured, /[ \t\r\n]+/);

    return [ "/var/luci-indexcache*", "/tmp/luci-indexcache*" ];
}

function remove_luci_index_cache() {
    for (let pattern in luci_cache_globs()) {
        pattern = as_string(pattern);
        if (pattern == "")
            continue;

        for (let path in fs.glob(pattern))
            unlink_if_exists(path);
    }
}

function luci_postinst() {
    remove_luci_index_cache();
    if (!PACKAGE_TEST_MODE) {
        if (path_exists("/etc/init.d/rpcd"))
            command_success_from_args([ "/etc/init.d/rpcd", "reload" ]);
        command_success_from_args([ "logger", "-t", "loghorizon", "[info] Package defaults applied" ]);
    }
    return true;
}

let mode = ARGV[0] || "";

if (mode == "prerm")
    exit(prerm_cleanup(ARGV[1]) ? 0 : 1);
else if (mode == "postinst")
    exit(postinst_restore() ? 0 : 1);
else if (mode == "remove-rt-tables-entry")
    exit(remove_rt_tables_entry() ? 0 : 1);
else if (mode == "luci-postinst")
    exit(luci_postinst() ? 0 : 1);
else if (mode == "secure-config")
    exit(secure_config_file() ? 0 : 1);
else if (mode == "remove-managed-sing-box")
    exit(remove_managed_sing_box() ? 0 : 1);
else {
    warn("Usage: service/package.uc <prerm|postinst|remove-rt-tables-entry|luci-postinst|secure-config|remove-managed-sing-box>\n");
    exit(1);
}
