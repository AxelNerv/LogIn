#!/usr/bin/env ucode

let fs = require("fs");
let constants = require("core.constants");
let uci_core = require("core.uci");

const LIB_DIR = getenv("LOGHORIZON_LIB") || "/usr/lib/loghorizon";
const BIN_PATH = getenv("LOGHORIZON_BIN") || constants.LOGHORIZON_BIN || "/usr/bin/loghorizon";
const SERVICE_INIT = getenv("LOGHORIZON_SERVICE_INIT") || constants.LOGHORIZON_SERVICE_INIT || "/etc/init.d/loghorizon";
const LOGHORIZON_VERSION = constants.LOGHORIZON_VERSION;
const LOGHORIZON_RELEASE_REPO = constants.LOGHORIZON_RELEASE_REPO;
let release_preview = null;
const RUNTIME_STATE_DIR = getenv("LOGHORIZON_RUNTIME_STATE_DIR") || "/var/run/loghorizon";
const SYSTEM_INFO_CACHE_FILE = getenv("LOGHORIZON_SYSTEM_INFO_CACHE_FILE") || RUNTIME_STATE_DIR + "/system-info.json";
const COMPONENT_LOCK_DIR = getenv("UPDATES_LOCK_DIR") || RUNTIME_STATE_DIR + "/component-action.lock";
const COMPONENT_VERSIONS_CACHE_DIR = getenv("LOGHORIZON_COMPONENT_VERSIONS_CACHE_DIR") || RUNTIME_STATE_DIR + "/component-versions";
const COMPONENT_VERSIONS_CACHE_TTL = int(getenv("LOGHORIZON_COMPONENT_VERSIONS_CACHE_TTL") || "1800");
const TMP_STALE_TTL_MINUTES = getenv("UPDATES_TMP_STALE_TTL_MINUTES") || "30";
const TMP_FILE_STALE_TTL_MINUTES = getenv("UPDATES_TMP_FILE_STALE_TTL_MINUTES") || "10";
const SB_MANAGED_SERVICE_MARKER = getenv("SB_MANAGED_SERVICE_MARKER") || constants.SB_MANAGED_SERVICE_MARKER || "logIn managed sing-box service for binary variants";

let tmp_dir = "";
let lock_held = false;
let loghorizon_was_running = false;
let loghorizon_stopped_for_sing_box_change = false;

function as_string(value) {
    return value == null ? "" : "" + value;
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

function command_env(assignments) {
    let parts = [];
    for (let name, value in assignments)
        push(parts, name + "=" + shell_quote(value));
    return join(" ", parts);
}

function command_status(command) {
    let status = int(system(command));
    return status > 255 ? int(status / 256) : status;
}

function command_success(command) {
    return command_status("(" + command + ") >/dev/null 2>&1") == 0;
}

function command_success_from_args(args) {
    return command_success(command_from_args(args));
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

function command_exists(name) {
    return command_success_from_args([ "command", "-v", name ]);
}

function write_json(value) {
    print(sprintf("%J", value), "\n");
}

function write_file(path, value) {
    return fs.writefile(as_string(path), as_string(value)) != null;
}

function read_file(path) {
    let data = fs.readfile(as_string(path));
    return data == null ? "" : as_string(data);
}

function remove_file(path) {
    try {
        fs.unlink(as_string(path));
    }
    catch (e) {
    }
}

function ensure_dir(path) {
    return command_success_from_args([ "mkdir", "-p", as_string(path) ]);
}

function file_exists(path) {
    return fs.stat(as_string(path)) != null;
}

function file_nonempty(path) {
    let stat = fs.stat(as_string(path));
    return stat != null && int(stat.size || 0) > 0;
}

function path_basename(path) {
    let parts = split(as_string(path), "/");
    return length(parts) > 0 ? as_string(parts[length(parts) - 1]) : "";
}

function now_seconds() {
    return int(clock()[0]);
}

function owner_pid() {
    let pid = trim(command_output_from_args([ "sh", "-c", "echo $PPID" ]));
    return match(pid, /^[0-9]+$/) != null ? pid : "0";
}

function pid_running(pid) {
    pid = as_string(pid);
    return match(pid, /^[0-9]+$/) != null && command_success_from_args([ "kill", "-0", pid ]);
}

function log_message(message, level) {
    level = as_string(level || "info");
    command_success_from_args([ "logger", "-t", "loghorizon", "[" + level + "] " + as_string(message) ]);
}

function updates_log(message, level) {
    log_message("Updates: " + as_string(message), level || "info");
}

function module_command(args) {
    let command_args = [ "ucode", "-L", LIB_DIR ];
    for (let arg in args)
        push(command_args, arg);
    return command_from_args(command_args);
}

function module_output(args) {
    return command_output(module_command(args));
}

function module_success(args) {
    return command_success(module_command(args));
}

function helper_output(mode, args) {
    let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
    for (let arg in (type(args) == "array" ? args : []))
        push(command_args, arg);
    return module_output(command_args);
}

function helper_success(mode, args) {
    let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
    for (let arg in (type(args) == "array" ? args : []))
        push(command_args, arg);
    return module_success(command_args);
}

function cleanup_stale_tmp_files() {
    command_success_from_args([ "find", "/tmp", "-maxdepth", "1", "-type", "d", "-name", "loghorizon-updates.*", "-mmin", "+" + as_string(TMP_STALE_TTL_MINUTES), "-exec", "rm", "-rf", "{}", "+" ]);
    command_success_from_args([ "find", "/tmp", "-maxdepth", "1", "-type", "f", "(", "-name", "loghorizon-updates-command.*", "-o", "-name", "loghorizon-updates-http.*", ")", "-mmin", "+" + as_string(TMP_FILE_STALE_TTL_MINUTES), "-delete" ]);
}

function init_tmp_dir() {
    if (tmp_dir != "")
        return true;

    cleanup_stale_tmp_files();
    tmp_dir = trim(command_output_from_args([ "mktemp", "-d", "/tmp/loghorizon-updates.XXXXXX" ]));
    if (tmp_dir == "") {
        tmp_dir = "/tmp/loghorizon-updates." + owner_pid();
        if (!ensure_dir(tmp_dir)) {
            tmp_dir = "";
            return false;
        }
    }
    return true;
}

function make_tmp_file(prefix) {
    init_tmp_dir();
    let base = tmp_dir != "" ? tmp_dir + "/" + as_string(prefix) + ".XXXXXX" : "/tmp/loghorizon-updates-" + as_string(prefix) + ".XXXXXX";
    let path = trim(command_output_from_args([ "mktemp", base ]));
    if (path == "") {
        path = (tmp_dir != "" ? tmp_dir : "/tmp") + "/" + as_string(prefix) + "." + owner_pid() + "." + now_seconds();
        if (!write_file(path, ""))
            return "";
    }
    return path;
}

function helper_output_input(input, mode, args) {
    let input_path = make_tmp_file("helper-input");
    if (input_path == "")
        return "";
    write_file(input_path, as_string(input));

    let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
    for (let arg in (type(args) == "array" ? args : []))
        push(command_args, arg);
    let output = command_output(command_from_args([ "cat", input_path ]) + " | " + module_command(command_args));
    remove_file(input_path);
    return output;
}

function helper_success_input(input, mode, args) {
    let input_path = make_tmp_file("helper-input");
    if (input_path == "")
        return false;
    write_file(input_path, as_string(input));

    let command_args = [ LIB_DIR + "/components/updater.uc", mode ];
    for (let arg in (type(args) == "array" ? args : []))
        push(command_args, arg);
    let ok = command_success(command_from_args([ "cat", input_path ]) + " | " + module_command(command_args));
    remove_file(input_path);
    return ok;
}

function cleanup_tmp_dir() {
    if (tmp_dir != "") {
        command_success_from_args([ "rm", "-rf", tmp_dir ]);
        tmp_dir = "";
    }
    cleanup_stale_tmp_files();
}

function acquire_component_lock() {
    ensure_dir(RUNTIME_STATE_DIR);
    if (command_success_from_args([ "mkdir", COMPONENT_LOCK_DIR ])) {
        write_file(COMPONENT_LOCK_DIR + "/pid", owner_pid() + "\n");
        lock_held = true;
        return true;
    }

    let current_owner = trim(read_file(COMPONENT_LOCK_DIR + "/pid"));
    if (current_owner != "" && pid_running(current_owner))
        return false;

    remove_file(COMPONENT_LOCK_DIR + "/pid");
    command_success_from_args([ "rmdir", COMPONENT_LOCK_DIR ]);
    if (!command_success_from_args([ "mkdir", COMPONENT_LOCK_DIR ]))
        return false;

    write_file(COMPONENT_LOCK_DIR + "/pid", owner_pid() + "\n");
    lock_held = true;
    return true;
}

function release_component_lock() {
    if (!lock_held)
        return;
    remove_file(COMPONENT_LOCK_DIR + "/pid");
    command_success_from_args([ "rmdir", COMPONENT_LOCK_DIR ]);
    lock_held = false;
}

function cleanup_action() {
    cleanup_tmp_dir();
    release_component_lock();
}

function updates_response(success, component, action, message, current_version, latest_version, changed, status, release_url) {
    let response = {
        success: !!success,
        kind: "component",
        component: as_string(component),
        action: as_string(action),
        message: as_string(message),
        current_version: as_string(current_version),
        latest_version: as_string(latest_version),
        changed: int(changed || 0),
        status: as_string(status),
        release_url: as_string(release_url)
    };
    if (component == "loghorizon") {
        response.release_repo = LOGHORIZON_RELEASE_REPO;
        response.build_commit = constants.LOGHORIZON_BUILD_COMMIT;
        response.compatibility = "OpenWrt >= 24.10, sing-box 1.12–" +
            constants.LOGHORIZON_SING_BOX_MAX_SUPPORTED_MINOR + " (1.14 migration blocked)";
        if (release_preview) {
            response.release_commit = release_preview.release_commit;
            response.release_size_bytes = release_preview.release_size_bytes;
        }
    }
    write_json(response);
}

function restart_loghorizon_after_failed_sing_box_change() {
    if (!loghorizon_stopped_for_sing_box_change || !loghorizon_was_running || !file_exists(SERVICE_INIT))
        return;
    updates_log("Restarting logIn after failed sing-box component change");
    if (!command_success_from_args([ SERVICE_INIT, "start" ]))
        command_success_from_args([ SERVICE_INIT, "restart" ]);
}

function action_success(component, action, message, current_version, latest_version, changed, status, release_url) {
    updates_response(true, component, action, message, current_version, latest_version, changed || 0, status || "", release_url || "");
    cleanup_action();
    exit(0);
}

function action_fail(component, action, message, current_version, latest_version, status, release_url) {
    updates_log(message, "error");
    restart_loghorizon_after_failed_sing_box_change();
    updates_response(false, component, action, message, current_version || "", latest_version || "", 0, status || "", release_url || "");
    cleanup_action();
    exit(1);
}

function run_logged(description, command) {
    init_tmp_dir();
    let output_file = make_tmp_file("command");
    if (output_file == "")
        output_file = "/tmp/loghorizon-updates-command." + owner_pid();

    updates_log(description);
    let status = command_status(as_string(command) + " >" + shell_quote(output_file) + " 2>&1");
    for (let line in split(read_file(output_file), "\n"))
        if (trim(as_string(line)) != "")
            updates_log(line);
    remove_file(output_file);
    if (status != 0)
        updates_log(description + " failed with exit code " + status, "warn");
    return status == 0;
}

function is_apk() {
    return command_exists("apk");
}

function pkg_is_installed(package_name) {
    package_name = as_string(package_name);
    if (is_apk())
        return command_success_from_args([ "apk", "info", "-e", package_name ]);
    return module_success([ LIB_DIR + "/core/packages.uc", "opkg-installed", package_name ]);
}

function installed_package_version(package_name) {
    package_name = as_string(package_name);
    if (is_apk()) {
        if (!pkg_is_installed(package_name))
            return "";
        return trim(module_output([ LIB_DIR + "/core/packages.uc", "apk-version", package_name ]));
    }
    return trim(module_output([ LIB_DIR + "/core/packages.uc", "opkg-version", package_name ]));
}

function opkg_package_version_from_list(package_name, output) {
    return trim(helper_output_input(output, "updates-opkg-package-version", [ package_name ]));
}

function available_package_version(package_name) {
    package_name = as_string(package_name);
    if (is_apk())
        return trim(module_output([ LIB_DIR + "/core/packages.uc", "apk-available-version", package_name ]));
    return opkg_package_version_from_list(package_name, command_output_from_args([ "opkg", "list", package_name ]));
}

function pkg_list_update_command() {
    return is_apk() ? "apk update </dev/null" : "opkg update </dev/null";
}

function pkg_install_name_command(package_name) {
    return is_apk() ? command_from_args([ "apk", "add", package_name ]) + " </dev/null" :
        command_from_args([ "opkg", "install", package_name ]) + " </dev/null";
}

function pkg_install_name_downgrade(package_name, package_version) {
    package_name = as_string(package_name);
    if (is_apk()) {
        package_version = as_string(package_version);
        if (package_version == "")
            return false;
        let package_spec = package_name + "=" + package_version;
        if (pkg_is_installed(package_name))
            return command_success(command_from_args([ "apk", "fix", "--reinstall", "--upgrade", package_spec ]) + " </dev/null");
        return command_success(command_from_args([ "apk", "add", package_spec ]) + " </dev/null");
    }

    return command_success(command_from_args([ "opkg", "install", "--force-overwrite", "--force-reinstall", "--force-downgrade", package_name ]) + " </dev/null") ||
        command_success(command_from_args([ "opkg", "install", "--force-downgrade", package_name ]) + " </dev/null");
}

function pkg_install_files_command(files) {
    let args = is_apk() ? [ "apk", "add", "--allow-untrusted" ] : [ "opkg", "install", "--force-overwrite", "--force-downgrade" ];
    for (let file in files)
        push(args, file);
    return command_from_args(args) + " </dev/null";
}

function pkg_install_files_version_command(files) {
    let args = is_apk() ? [ "apk", "add", "--allow-untrusted", "--no-network", "--force-overwrite" ] : [ "opkg", "install", "--force-overwrite", "--force-reinstall", "--force-downgrade" ];
    for (let file in files)
        push(args, file);
    return command_from_args(args) + " </dev/null";
}

function pkg_install_files(files) {
    return command_success(pkg_install_files_command(files));
}

function pkg_remove_sing_box_conflict(package_name) {
    package_name = as_string(package_name);
    if (!pkg_is_installed(package_name))
        return true;
    if (is_apk())
        return command_success(command_from_args([ "apk", "del", "--force-broken-world", package_name ]) + " </dev/null");
    return command_success(command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null");
}

function run_logged_pkg_remove_sing_box_conflict(package_name, description) {
    if (!pkg_is_installed(package_name)) {
        updates_log(description);
        return true;
    }

    let command = is_apk() ?
        command_from_args([ "apk", "del", "--force-broken-world", package_name ]) + " </dev/null" :
        command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null";
    return run_logged(description, command);
}

function compare_versions(lhs, rhs) {
    lhs = as_string(lhs);
    rhs = as_string(rhs);
    if (lhs == "" || rhs == "")
        return null;
    if (lhs == rhs)
        return 0;

    if (is_apk()) {
        let apk_result = trim(command_output_from_args([ "apk", "version", "-t", lhs, rhs ]));
        if (apk_result == ">")
            return 1;
        if (apk_result == "<")
            return -1;
        if (apk_result == "=")
            return 0;
    }

    if (command_exists("opkg")) {
        if (command_success_from_args([ "opkg", "compare-versions", lhs, ">", rhs ]))
            return 1;
        if (command_success_from_args([ "opkg", "compare-versions", lhs, "<", rhs ]))
            return -1;
        if (command_success_from_args([ "opkg", "compare-versions", lhs, "=", rhs ]))
            return 0;
    }

    return module_success([ LIB_DIR + "/core/helpers.uc", "version-at-least", lhs, rhs ]) ? 1 : -1;
}

function status_from_compare(compare_result) {
    if (compare_result == -1)
        return "outdated";
    if (compare_result == 0)
        return "latest";
    if (compare_result == 1)
        return "dev";
    return "";
}

function check_success_compared(component, current_version, latest_version, compare_current_version, compare_latest_version, release_url) {
    let compare_result = compare_versions(compare_current_version, compare_latest_version);
    if (compare_result == null)
        action_fail(component, "check_update", "Failed to compare versions", current_version, latest_version);

    let status = status_from_compare(compare_result);
    if (status == "")
        action_fail(component, "check_update", "Failed to compare versions", current_version, latest_version);

    let result_row = trim(helper_output("updates-check-result-row", [ component, current_version, latest_version, status ]));
    if (result_row == "")
        action_fail(component, "check_update", "Failed to compare versions", current_version, latest_version);

    let fields = split(result_row, "\t");
    let message = as_string(fields[0] || "");
    let log_line = length(fields) > 1 ? as_string(fields[1]) : message;
    updates_log(log_line);
    action_success(component, "check_update", message, current_version, latest_version, 0, status, release_url || "");
}

function check_success(component, current_version, latest_version, release_url) {
    check_success_compared(component, current_version, latest_version, current_version, latest_version, release_url || "");
}

function read_openwrt_release_value(key) {
    return trim(helper_output("openwrt-release-value", [ "/etc/openwrt_release", key ]));
}

function service_proxy_address() {
    if (!file_exists(LIB_DIR + "/singbox/runtime.uc"))
        return "";
    if (file_exists(LIB_DIR + "/service/state.uc") &&
        !module_success([ LIB_DIR + "/service/state.uc", "sing-box-service-running" ]))
        return "";
    return trim(module_output([ LIB_DIR + "/singbox/runtime.uc", "service-proxy-address", "components" ]));
}

function http_get_once(url, output_path, proxy_address, timeout) {
    url = as_string(url);
    output_path = as_string(output_path);
    proxy_address = as_string(proxy_address);
    timeout = as_string(timeout || "30");

    if (command_exists("curl")) {
        let args = [ "curl", "--connect-timeout", "5", "-m", timeout, "-fsSL", "--proto", "=https", "--proto-redir", "=https" ];
        if (proxy_address != "") {
            push(args, "-x");
            push(args, "http://" + proxy_address);
        }
        push(args, url);
        push(args, "-o");
        push(args, output_path);
        return command_success_from_args(args);
    }

    if (command_exists("wget")) {
        let command = command_from_args([ "wget", "-T", timeout, "-q", "-O", output_path, url ]);
        if (proxy_address != "")
            command = command_env({ http_proxy: "http://" + proxy_address, https_proxy: "http://" + proxy_address }) + " " + command;
        return command_success(command);
    }

    return false;
}

function http_get(url) {
    init_tmp_dir();
    let output_path = make_tmp_file("http");
    if (output_path == "")
        return "";

    let proxy_address = service_proxy_address();
    if (proxy_address != "") {
        if (http_get_once(url, output_path, proxy_address, "30")) {
            let data = read_file(output_path);
            remove_file(output_path);
            return data;
        }
        remove_file(output_path);
        updates_log("HTTP request via service proxy failed, retrying directly", "warn");
    }

    if (http_get_once(url, output_path, "", "30")) {
        let data = read_file(output_path);
        remove_file(output_path);
        return data;
    }

    remove_file(output_path);
    return "";
}

function download_file_once(url, output_path) {
    let proxy_address = service_proxy_address();
    if (proxy_address != "") {
        if (http_get_once(url, output_path, proxy_address, "120"))
            return true;
        remove_file(output_path);
        updates_log("Download via service proxy failed, retrying directly", "warn");
    }
    return http_get_once(url, output_path, "", "120");
}

function download_with_retry(url, output_path, label) {
    for (let attempt = 1; attempt <= 3; attempt++) {
        updates_log("Downloading " + as_string(label) + " (" + attempt + "/3)");
        if (download_file_once(url, output_path) && file_nonempty(output_path))
            return true;
        remove_file(output_path);
        updates_log("Retrying " + as_string(label), "warn");
    }
    return false;
}

function safe_asset_filename(name) {
    let base = path_basename(as_string(name || ""));
    if (base == "" || base == "." || base == ".." || match(base, /^[A-Za-z0-9][A-Za-z0-9._-]{0,180}$/) == null)
        return "";
    return base;
}

function safe_github_download_url(url, owner, repo) {
    url = as_string(url || "");
    let prefix = "https://github.com/" + as_string(owner) + "/" + as_string(repo) + "/releases/download/";
    if (substr(url, 0, length(prefix)) != prefix)
        return "";
    if (match(url, /[ \t\r\n"'<>]/) != null)
        return "";
    return url;
}

function safe_github_release_url(url) {
    url = as_string(url || "");
    if (substr(url, 0, 19) != "https://github.com/" || match(url, /[ \t\r\n"'<>]/) != null)
        return "";
    return url;
}

function extract_asset_sha256(asset) {
    if (type(asset) != "object")
        return "";
    let d = as_string(asset.digest || "");
    if (substr(d, 0, 7) != "sha256:")
        return "";
    let hex = lc(substr(d, 7));
    return match(hex, /^[0-9a-f]{64}$/) != null ? hex : "";
}

function verify_optional_asset_integrity(path, expected_sha256, expected_size) {
    let st = fs.stat(as_string(path));
    if (st == null || int(st.size || 0) <= 0)
        return false;
    if (expected_size != null && int(expected_size) > 0 && int(st.size) != int(expected_size)) {
        updates_log("Downloaded file size mismatch for " + path_basename(path), "error");
        return false;
    }
    expected_sha256 = lc(trim(as_string(expected_sha256 || "")));
    if (expected_sha256 != "" && match(expected_sha256, /^[0-9a-f]{64}$/) != null) {
        let actual = lc(substr(command_output_from_args([ "sha256sum", path ]), 0, 64));
        if (actual != expected_sha256) {
            updates_log("SHA-256 verification failed for " + path_basename(path), "error");
            return false;
        }
    }
    return true;
}

function http_get_raw_once(url, output_path, proxy_address, timeout) {
    url = as_string(url);
    output_path = as_string(output_path);
    proxy_address = as_string(proxy_address);
    timeout = as_string(timeout || "30");

    if (command_exists("curl")) {
        let args = [ "curl", "--connect-timeout", "5", "-m", timeout, "-sSL", "--proto", "=https", "--proto-redir", "=https", "-w", "%{http_code}" ];
        if (proxy_address != "") {
            push(args, "-x");
            push(args, "http://" + proxy_address);
        }
        push(args, "-o");
        push(args, output_path);
        push(args, url);
        let code = trim(command_output_from_args(args));
        return {
            ok: code == "200",
            http_code: int(code || "0"),
            body: read_file(output_path)
        };
    }

    if (http_get_once(url, output_path, proxy_address, timeout)) {
        return {
            ok: true,
            http_code: 200,
            body: read_file(output_path)
        };
    }

    return { ok: false, http_code: 0, body: "" };
}

function http_get_github_api(url) {
    init_tmp_dir();
    let output_path = make_tmp_file("ghapi");
    if (output_path == "")
        return { ok: false, rate_limited: false, data: null, raw: "" };

    let proxy_address = service_proxy_address();
    let res = null;
    if (proxy_address != "") {
        res = http_get_raw_once(url, output_path, proxy_address, "30");
        if (!res.ok && res.http_code != 403 && res.http_code != 429) {
            remove_file(output_path);
            updates_log("GitHub API request via service proxy failed, retrying directly", "warn");
            res = http_get_raw_once(url, output_path, "", "30");
        }
    }
    else {
        res = http_get_raw_once(url, output_path, "", "30");
    }
    remove_file(output_path);

    let parsed = null;
    if (res.body != "") {
        try {
            parsed = json(res.body);
        }
        catch (e) {
            parsed = null;
        }
    }

    let rate_limited = res.http_code == 403 || res.http_code == 429;
    if (type(parsed) == "object") {
        let msg = as_string(parsed.message || "");
        if (match(msg, /API rate limit/) != null || match(msg, /rate limit exceeded/) != null)
            rate_limited = true;
        if (msg == "Not Found")
            return { ok: false, rate_limited: false, data: null, raw: "" };
    }

    if (rate_limited)
        return { ok: false, rate_limited: true, data: null, raw: "" };
    if (!res.ok || parsed == null)
        return { ok: false, rate_limited: false, data: null, raw: "" };

    return { ok: true, rate_limited: false, data: parsed, raw: res.body };
}

function fetch_github_release_json(owner, repo) {
    let response = http_get("https://api.github.com/repos/" + as_string(owner) + "/" + as_string(repo) + "/releases/latest");
    if (response == "" || !helper_success_input(response, "github-response-ok", []))
        return "";
    return response;
}

function fetch_github_release_by_tag_json(owner, repo, tag) {
    let response = http_get("https://api.github.com/repos/" + as_string(owner) + "/" + as_string(repo) + "/releases/tags/" + as_string(tag));
    if (response == "" || !helper_success_input(response, "github-response-ok", []))
        return "";
    return response;
}

function fetch_github_releases_json(owner, repo, per_page) {
    let response = http_get("https://api.github.com/repos/" + as_string(owner) + "/" + as_string(repo) + "/releases?per_page=" + as_string(per_page || "30"));
    if (response == "" || !helper_success_input(response, "github-response-ok", []))
        return "";
    return response;
}

function fetch_github_atom_releases(owner, repo) {
    let xml = http_get("https://github.com/" + as_string(owner) + "/" + as_string(repo) + "/releases.atom");
    if (xml == "")
        return [];
    let entries = split(xml, "<entry>");
    let out = [];
    for (let i = 1; i < length(entries); i++) {
        let chunk = as_string(entries[i]);
        let tag_m = match(chunk, /\/releases\/tag\/([^"<'[:space:]]+)/);
        if (!tag_m || !tag_m[1])
            continue;
        let tag = as_string(tag_m[1]);
        let upd_m = match(chunk, /<updated>([^<]+)<\/updated>/);
        let ttl_m = match(chunk, /<title>([^<]+)<\/title>/);
        push(out, {
            tag,
            title: ttl_m ? as_string(ttl_m[1]) : tag,
            published_at: upd_m ? as_string(upd_m[1]) : "",
            release_url: "https://github.com/" + as_string(owner) + "/" + as_string(repo) + "/releases/tag/" + tag
        });
    }
    return out;
}

function versions_cache_path(cache_key) {
    cache_key = replace(as_string(cache_key), /[^A-Za-z0-9._-]/g, "_");
    return COMPONENT_VERSIONS_CACHE_DIR + "/" + cache_key + ".json";
}

function read_versions_cache(cache_key) {
    let data = read_file(versions_cache_path(cache_key));
    if (data == "")
        return null;
    try {
        let parsed = json(data);
        return type(parsed) == "object" ? parsed : null;
    }
    catch (e) {
        return null;
    }
}

function write_versions_cache(cache_key, payload) {
    if (!ensure_dir(COMPONENT_VERSIONS_CACHE_DIR))
        return false;
    let path = versions_cache_path(cache_key);
    let tmp = path + ".tmp." + owner_pid();
    if (!write_file(tmp, sprintf("%J\n", payload))) {
        remove_file(tmp);
        return false;
    }
    if (!fs.rename(tmp, path)) {
        remove_file(tmp);
        return false;
    }
    return true;
}

function find_cached_version_entry(cache_key, target_version) {
    target_version = trim(as_string(target_version || ""));
    if (target_version == "")
        return null;
    let cache = read_versions_cache(cache_key);
    if (!cache || type(cache.items) != "array")
        return null;
    for (let item in cache.items) {
        if (type(item) != "object")
            continue;
        if (as_string(item.tag || "") == target_version || as_string(item.version || "") == target_version)
            return item;
    }
    return null;
}

function str_starts_with(value, prefix) {
    value = as_string(value);
    prefix = as_string(prefix);
    return substr(value, 0, length(prefix)) == prefix;
}

function str_ends_with(value, suffix) {
    value = as_string(value);
    suffix = as_string(suffix);
    return length(value) >= length(suffix) && substr(value, length(value) - length(suffix)) == suffix;
}

function strip_prefix_and_ext_version(name, arch, ext) {
    let ver = as_string(name);
    if (str_ends_with(ver, "." + ext))
        ver = substr(ver, 0, length(ver) - length(ext) - 1);
    for (let prefix in [ "zapret2_", "zapret2-", "zapret_", "zapret-", "byedpi_", "byedpi-" ]) {
        if (str_starts_with(ver, prefix)) {
            ver = substr(ver, length(prefix));
            break;
        }
    }
    if (as_string(arch) != "") {
        if (str_ends_with(ver, "_" + arch))
            ver = substr(ver, 0, length(ver) - length(arch) - 1);
        else if (str_ends_with(ver, "-" + arch))
            ver = substr(ver, 0, length(ver) - length(arch) - 1);
    }
    return ver;
}

function extract_bundle_ver_local(bundle_name, prefixes) {
    let name = path_basename(bundle_name);
    for (let prefix in prefixes) {
        if (!str_starts_with(name, prefix))
            continue;
        let rest = substr(name, length(prefix));
        let sep = index(rest, "_");
        if (sep <= 0)
            continue;
        let ver = substr(rest, 0, sep);
        if (str_starts_with(ver, "v"))
            ver = substr(ver, 1);
        return ver;
    }
    return "";
}

function normalize_sing_box_ver_local(value) {
    value = as_string(value);
    if (str_starts_with(value, "v"))
        value = substr(value, 1);
    let plus = index(value, "+");
    if (plus >= 0)
        value = substr(value, 0, plus);
    let sp = match(value, /^([^ \t\r\n]+)/);
    return sp ? sp[1] : value;
}

function normalize_zapret_ver_local(value) {
    value = as_string(value);
    if (str_starts_with(value, "v"))
        value = substr(value, 1);
    let rev = match(value, /^(.*)-r[0-9]+$/);
    if (rev)
        value = rev[1];
    let plus = index(value, "+");
    if (plus >= 0)
        value = substr(value, 0, plus);
    let sp = match(value, /^([^ \t\r\n]+)/);
    return sp ? sp[1] : value;
}

function sing_box_tag_within_minor_local(tag, max_minor) {
    if (as_string(max_minor) == "")
        return true;
    let have = match(as_string(tag), /^v?([0-9]+)\.([0-9]+)\.[0-9]+([-+~_][a-zA-Z0-9.+~_-]+)?$/);
    let limit = match(as_string(max_minor), /^([0-9]+)\.([0-9]+)$/);
    if (have == null || limit == null)
        return false;
    let major = int(have[1], 10), minor = int(have[2], 10);
    let max_major = int(limit[1], 10), max_minor_num = int(limit[2], 10);
    return major < max_major || (major == max_major && minor <= max_minor_num);
}

function latest_loghorizon_release_json() {
    let parts = split(LOGHORIZON_RELEASE_REPO, "/");
    if (!match(LOGHORIZON_RELEASE_REPO, /^[a-zA-Z0-9][a-zA-Z0-9-]*\/[a-zA-Z0-9][a-zA-Z0-9._-]*$/))
        return "";
    return fetch_github_release_json(parts[0], parts[1]);
}

// Standalone install.sh and components/action.uc share this release contract.
// Only exact GitHub URLs and unambiguous, digest-bearing package assets qualify.
function release_plan(release, repo, ext, russian) {
    if (type(release) != "object" || type(release.assets) != "array" ||
        release.draft !== false || release.prerelease !== false ||
        type(release.tag_name) != "string" || !match(release.tag_name, /^[0-9]+[.][0-9]+[.][0-9]+$/) ||
        type(release.target_commitish) != "string" || !match(release.target_commitish, /^[0-9a-f]{40}$/))
        return null;

    let tag = release.tag_name;
    let base = "https://github.com/" + repo + "/releases/";
    if (release.html_url !== base + "tag/" + tag)
        return null;

    let packages = [ "loghorizon", "luci-app-loghorizon" ];
    if (russian)
        push(packages, "luci-i18n-loghorizon-ru");
    let assets = [];
    let size = 0;
    for (let pkg in packages) {
        let name = pkg + "_" + tag + "." + ext;
        let url = base + "download/" + tag + "/" + name;
        let found = null;
        for (let asset in release.assets) {
            if (type(asset) != "object" || asset.name !== name)
                continue;
            if (found || asset.browser_download_url !== url ||
                type(asset.size) != "int" || asset.size <= 0 ||
                type(asset.digest) != "string" || !match(asset.digest, /^sha256:[0-9a-f]{64}$/))
                return null;
            found = { name, url, size: asset.size, sha256: substr(asset.digest, 7) };
        }
        if (!found)
            return null;
        push(assets, found);
        size += found.size;
    }
    return { release_repo: repo, tag, release_commit: release.target_commitish,
             release_url: release.html_url, release_size_bytes: size, assets };
}

function resolve_loghorizon_release(response) {
    let release;
    try {
        release = json(response);
    }
    catch (e) {
        return null;
    }
    let plan = release_plan(release, LOGHORIZON_RELEASE_REPO, is_apk() ? "apk" : "ipk",
        pkg_is_installed("luci-i18n-loghorizon-ru"));
    if (plan)
        plan.current_version = LOGHORIZON_VERSION;
    return plan;
}

function clear_release_preview() {
    remove_file(constants.LOGHORIZON_RELEASE_CACHE);
    remove_file(SYSTEM_INFO_CACHE_FILE);
}

function retry_resolve(description, fn) {
    for (let attempt = 1; attempt <= 3; attempt++) {
        if (fn())
            return true;
        updates_log(as_string(description) + " failed (" + attempt + "/3)", "warn");
        command_success_from_args([ "sleep", "2" ]);
    }
    return false;
}

function ensure_package_tool(tool_name, package_name, component, action) {
    if (command_exists(tool_name))
        return true;
    if (!run_logged("Updating package lists before installing " + as_string(package_name), pkg_list_update_command()))
        return false;
    return run_logged("Installing bootstrap package " + as_string(package_name), pkg_install_name_command(package_name));
}

function clear_version_caches() {
    clear_release_preview();
    remove_file("/tmp/loghorizon/system-info.json");
}

function managed_sing_box_service_installed() {
    return file_exists("/etc/init.d/sing-box") && index(read_file("/etc/init.d/sing-box"), SB_MANAGED_SERVICE_MARKER) >= 0;
}

function managed_sing_box_service_text() {
    return "#!/bin/sh /etc/rc.common\n" +
        "# " + SB_MANAGED_SERVICE_MARKER + "\n\n" +
        "USE_PROCD=1\n" +
        "START=99\n" +
        "PROG=\"/usr/bin/sing-box\"\n\n" +
        "start_service() {\n" +
        "    config_load \"sing-box\"\n" +
        "    local enabled config_file working_directory\n" +
        "    local log_stderr\n\n" +
        "    config_get_bool enabled \"main\" \"enabled\" \"0\"\n" +
        "    [ \"$enabled\" -eq \"1\" ] || return 0\n\n" +
        "    config_get config_file \"main\" \"conffile\" \"/etc/sing-box/config.json\"\n" +
        "    config_get working_directory \"main\" \"workdir\" \"/usr/share/sing-box\"\n" +
        "    config_get_bool log_stderr \"main\" \"log_stderr\" \"1\"\n\n" +
        "    procd_open_instance\n" +
        "    procd_set_param command \"$PROG\" run -c \"$config_file\" -D \"$working_directory\"\n" +
        "    procd_set_param file \"$config_file\"\n" +
        "    procd_set_param stderr \"$log_stderr\"\n" +
        "    procd_set_param limits core=\"unlimited\"\n" +
        "    procd_set_param limits nofile=\"1000000 1000000\"\n" +
        "    procd_set_param respawn\n" +
        "    procd_close_instance\n" +
        "}\n\n" +
        "service_triggers() {\n" +
        "    procd_add_reload_trigger \"sing-box\"\n" +
        "}\n";
}

function install_managed_sing_box_service_script() {
    let tmp = "/etc/init.d/sing-box.loghorizon." + owner_pid();
    if (!write_file(tmp, managed_sing_box_service_text()))
        return false;
    if (!command_success_from_args([ "chmod", "0755", tmp ])) {
        remove_file(tmp);
        return false;
    }
    return fs.rename(tmp, "/etc/init.d/sing-box");
}

function remove_managed_sing_box_service_script() {
    if (!managed_sing_box_service_installed())
        return true;
    command_success_from_args([ "/etc/init.d/sing-box", "stop" ]);
    command_success_from_args([ "/etc/init.d/sing-box", "disable" ]);
    remove_file("/etc/init.d/sing-box");
    return true;
}

function disable_sing_box_service_config() {
    if (!uci_core.available())
        return true;
    if (!uci_core.exists("sing-box.main") && !uci_core.set_section("sing-box.main", "sing-box"))
        return false;
    if (!uci_core.set("sing-box.main.enabled", "0"))
        return false;
    return uci_core.commit("sing-box");
}

function prepare_sing_box_service_disabled() {
    disable_sing_box_service_config();
    if (file_exists("/etc/init.d/sing-box")) {
        command_success_from_args([ "/etc/init.d/sing-box", "stop" ]);
        command_success_from_args([ "/etc/init.d/sing-box", "disable" ]);
    }
}

function prepare_sing_box_package_service_install() {
    prepare_sing_box_service_disabled();
    remove_managed_sing_box_service_script();
}

function loghorizon_status_running_with_timeout() {
    init_tmp_dir();
    let output_file = make_tmp_file("loghorizon-status");
    if (output_file == "")
        return false;

    let command = command_from_args([ BIN_PATH, "get_status" ]) + " >" + shell_quote(output_file) + " 2>/dev/null & pid=$!; " +
        "( sleep 6; kill $pid 2>/dev/null || true ) & watcher=$!; " +
        "wait $pid 2>/dev/null; rc=$?; kill $watcher 2>/dev/null || true; wait $watcher 2>/dev/null || true; exit $rc";
    let ok = command_status("sh -c " + shell_quote(command)) == 0 &&
        match(read_file(output_file), /"running"[ \t]*:[ \t]*1/) != null;
    remove_file(output_file);
    return ok;
}

function capture_loghorizon_running_state() {
    loghorizon_was_running = file_exists(BIN_PATH) && loghorizon_status_running_with_timeout();
}

function restart_loghorizon_after_successful_change() {
    if (!file_exists(SERVICE_INIT))
        return;
    if (!loghorizon_was_running) {
        updates_log("logIn was not running before component change; restart skipped");
        prepare_sing_box_service_disabled();
        return;
    }
    run_logged("Restarting logIn after successful component change", command_from_args([ SERVICE_INIT, "restart" ]));
}

// Package scripts may replace /etc/sing-box/config.json. Keep a private copy
// for a syntax check before starting the new binary with the active rules.
let sing_box_check_snapshot = "";

function snapshot_sing_box_config(action, current_version) {
    sing_box_check_snapshot = "";
    let active_path = uci_core.available() ? uci_core.get("sing-box.main.conffile") : "";
    let config = getenv("LOGHORIZON_SING_BOX_CONFIG_PATH") || active_path || "/etc/sing-box/config.json";
    if (!loghorizon_was_running && (substr(config, 0, 1) != "/" || !file_nonempty(config)))
        return;
    if (!init_tmp_dir())
        action_fail("sing_box", action, "Failed to prepare configuration validation", current_version);
    sing_box_check_snapshot = tmp_dir + "/previous-config.json";
    if (substr(config, 0, 1) != "/" || !file_nonempty(config) || !command_success("umask 077 && " +
        command_from_args([ "cp", config, sing_box_check_snapshot ])))
        action_fail("sing_box", action, "Failed to save the sing-box configuration for validation", current_version);
}

function accepts_sing_box_config(binary_path, library_dir) {
    if (!file_nonempty(sing_box_check_snapshot))
        return !loghorizon_was_running;
    binary_path = as_string(binary_path) != "" ? as_string(binary_path) : "/usr/bin/sing-box";
    let env_prefix = as_string(library_dir) != "" ? "LD_LIBRARY_PATH=" + shell_quote(library_dir) + " " : "";
    if (command_success(env_prefix + command_from_args([ binary_path, "check", "-c", sing_box_check_snapshot ])))
        return true;
    updates_log("New sing-box rejected the previous configuration; restoring the working version", "error");
    return false;
}

function stop_loghorizon_before_sing_box_change() {
    if (loghorizon_stopped_for_sing_box_change)
        return;
    loghorizon_stopped_for_sing_box_change = true;

    if (loghorizon_was_running && file_exists(SERVICE_INIT))
        run_logged("Stopping logIn before sing-box package change", command_from_args([ SERVICE_INIT, "stop" ]));

    if (loghorizon_was_running && file_exists(BIN_PATH))
        command_success_from_args([ BIN_PATH, "restore_dnsmasq" ]);

    prepare_sing_box_service_disabled();
}

function wait_loghorizon_running_after_sing_box_change() {
    if (!loghorizon_was_running)
        return true;
    if (!file_exists(BIN_PATH))
        return false;

    let waited = 0;
    while (waited < 60) {
        if (loghorizon_status_running_with_timeout()) {
            command_success_from_args([ "sleep", "8" ]);
            if (loghorizon_status_running_with_timeout())
                return true;
        }
        command_success_from_args([ "sleep", "4" ]);
        waited += 4;
    }
    return false;
}

function opkg_arch_list() {
    return trim(helper_output_input(command_output_from_args([ "opkg", "print-architecture" ]), "updates-opkg-arch-list", []));
}

function resolve_arch_candidates() {
    let arch_list = "";
    if (is_apk()) {
        if (file_exists("/etc/apk/arch"))
            arch_list += " " + trim(helper_output("file-whitespace-list", [ "/etc/apk/arch" ]));
        arch_list += " " + trim(command_output_from_args([ "apk", "--print-arch" ]));
    }
    else {
        arch_list = opkg_arch_list();
    }

    let release_arch = read_openwrt_release_value("DISTRIB_ARCH");
    if (release_arch != "")
        arch_list += " " + release_arch;
    if (!helper_success("string-has-whitespace-field", [ arch_list ]))
        arch_list = trim(command_output_from_args([ "uname", "-m" ]));

    let resolved = trim(helper_output("updates-arch-candidates", [ arch_list ]));
    let fields = split(resolved, "\t");
    if (length(fields) < 2 || as_string(fields[0]) == "" || as_string(fields[1]) == "")
        return null;

    updates_log("Detected package architecture candidates: " + fields[1]);
    return {
        target: as_string(fields[0]),
        candidates: as_string(fields[1])
    };
}

function select_inner_package_path(bundle_file, component, arch, ext) {
    return trim(helper_output_input(command_output_from_args([ "unzip", "-l", bundle_file ]), "updates-zip-inner-package-path", [ component, arch, ext ]));
}

function select_archive_member_path(archive_file, member_name) {
    return trim(helper_output_input(command_output_from_args([ "tar", "-tzf", archive_file ]), "updates-archive-member-path", [ member_name ]));
}

function extract_arch_package_version(package_name, package_arch) {
    return trim(helper_output("updates-arch-package-version", [ package_name, package_arch ]));
}

function extract_zapret_bundle_version(bundle_name) {
    return trim(helper_output("updates-zapret-bundle-version", [ bundle_name ]));
}

function extract_zapret2_bundle_version(bundle_name) {
    return trim(helper_output("updates-zapret2-bundle-version", [ bundle_name ]));
}

function normalize_zapret_version(value) {
    return trim(helper_output("updates-normalize-zapret-version", [ value ]));
}

function normalize_sing_box_version(value) {
    return trim(helper_output("updates-normalize-sing-box-version", [ value ]));
}

function resolve_zapret_release(arch, target_version) {
    target_version = trim(as_string(target_version || ""));
    if (target_version != "") {
        let releases_api = http_get_github_api("https://api.github.com/repos/remittor/zapret-openwrt/releases?per_page=30");
        if (releases_api.ok && type(releases_api.data) == "array") {
            for (let rel in releases_api.data) {
                if (type(rel) != "object" || rel.draft === true)
                    continue;
                if (str_starts_with(as_string(rel.name || ""), "zapret2 "))
                    continue;
                let tag = as_string(rel.tag_name || "");
                for (let cand in split(as_string(arch.candidates), " ")) {
                    if (cand == "")
                        continue;
                    let suffix = "_" + cand + ".zip";
                    for (let asset in (type(rel.assets) == "array" ? rel.assets : [])) {
                        if (type(asset) != "object")
                            continue;
                        let name = safe_asset_filename(asset.name || "");
                        let url = safe_github_download_url(asset.browser_download_url || "", "remittor", "zapret-openwrt");
                        if (name == "" || url == "" ||
                            !(str_starts_with(name, "zapret_") || str_starts_with(name, "zapret-")) ||
                            !str_ends_with(name, suffix))
                            continue;
                        let ver = extract_bundle_ver_local(name, [ "zapret_v", "zapret_" ]);
                        if (ver == "")
                            ver = substr(name, 0, length(name) - 4);
                        if (tag == target_version || ver == target_version ||
                            normalize_zapret_ver_local(ver) == normalize_zapret_ver_local(target_version)) {
                            return {
                                arch: cand,
                                bundle_name: name,
                                bundle_url: url,
                                release_url: safe_github_release_url(rel.html_url || ""),
                                sha256: extract_asset_sha256(asset),
                                size: int(asset.size || 0),
                                version: ver
                            };
                        }
                    }
                }
            }
        }
        let cached = find_cached_version_entry("zapret", target_version);
        if (cached && safe_github_download_url(cached.asset_url || "", "remittor", "zapret-openwrt") != "") {
            let cname = safe_asset_filename(cached.asset_name || path_basename(cached.asset_url));
            if (cname != "") {
                return {
                    arch: as_string(cached.arch || arch.target),
                    bundle_name: cname,
                    bundle_url: as_string(cached.asset_url),
                    release_url: safe_github_release_url(cached.release_url || ""),
                    sha256: as_string(cached.sha256 || ""),
                    size: int(cached.size || 0),
                    version: as_string(cached.version || target_version)
                };
            }
        }
        return null;
    }

    let release_json = fetch_github_release_json("remittor", "zapret-openwrt");
    if (release_json == "")
        return null;
    let resolved = trim(helper_output_input(release_json, "release-select-arch-suffix-asset", [ "zip", arch.candidates ]));
    let fields = split(resolved, "\t");
    if (length(fields) < 4)
        return null;
    let bname = safe_asset_filename(fields[1]);
    let burl = safe_github_download_url(fields[2], "remittor", "zapret-openwrt");
    if (bname == "" || burl == "")
        return null;
    let version = extract_zapret_bundle_version(bname);
    if (version == "")
        version = trim(helper_output("string-remove-suffix", [ bname, ".zip" ]));
    return {
        arch: fields[0],
        bundle_name: bname,
        bundle_url: burl,
        release_url: safe_github_release_url(fields[3]),
        version
    };
}

function resolve_zapret2_release(arch, target_version) {
    target_version = trim(as_string(target_version || ""));
    if (target_version != "") {
        let releases_api = http_get_github_api("https://api.github.com/repos/remittor/zapret-openwrt/releases?per_page=30");
        if (releases_api.ok && type(releases_api.data) == "array") {
            for (let rel in releases_api.data) {
                if (type(rel) != "object" || rel.draft === true)
                    continue;
                if (!str_starts_with(as_string(rel.name || ""), "zapret2 "))
                    continue;
                let tag = as_string(rel.tag_name || "");
                for (let cand in split(as_string(arch.candidates), " ")) {
                    if (cand == "")
                        continue;
                    for (let asset in (type(rel.assets) == "array" ? rel.assets : [])) {
                        if (type(asset) != "object")
                            continue;
                        let name = safe_asset_filename(asset.name || "");
                        let url = safe_github_download_url(asset.browser_download_url || "", "remittor", "zapret-openwrt");
                        if (name == "" || url == "" ||
                            !(str_starts_with(name, "zapret2_") || str_starts_with(name, "zapret2-")) ||
                            !str_ends_with(name, ".zip") ||
                            (index(name, "_" + cand + ".zip") < 0 && index(name, "-" + cand + ".zip") < 0))
                            continue;
                        let ver = extract_bundle_ver_local(name, [ "zapret2_v", "zapret2_", "zapret_v", "zapret_" ]);
                        if (ver == "")
                            ver = substr(name, 0, length(name) - 4);
                        if (tag == target_version || ver == target_version ||
                            normalize_zapret_ver_local(ver) == normalize_zapret_ver_local(target_version)) {
                            return {
                                arch: cand,
                                bundle_name: name,
                                bundle_url: url,
                                release_url: safe_github_release_url(rel.html_url || ""),
                                sha256: extract_asset_sha256(asset),
                                size: int(asset.size || 0),
                                version: ver
                            };
                        }
                    }
                }
            }
        }
        let cached = find_cached_version_entry("zapret2", target_version);
        if (cached && safe_github_download_url(cached.asset_url || "", "remittor", "zapret-openwrt") != "") {
            let cname = safe_asset_filename(cached.asset_name || path_basename(cached.asset_url));
            if (cname != "") {
                return {
                    arch: as_string(cached.arch || arch.target),
                    bundle_name: cname,
                    bundle_url: as_string(cached.asset_url),
                    release_url: safe_github_release_url(cached.release_url || ""),
                    sha256: as_string(cached.sha256 || ""),
                    size: int(cached.size || 0),
                    version: as_string(cached.version || target_version)
                };
            }
        }
        return null;
    }

    let releases_json = fetch_github_releases_json("remittor", "zapret-openwrt", "30");
    if (releases_json == "")
        return null;
    let resolved = trim(helper_output_input(releases_json, "named-release-select-asset", [ "zapret2 ", "zapret2", "zip", arch.candidates ]));
    let fields = split(resolved, "\t");
    if (length(fields) < 4)
        return null;
    let bname = safe_asset_filename(fields[1]);
    let burl = safe_github_download_url(fields[2], "remittor", "zapret-openwrt");
    if (bname == "" || burl == "")
        return null;
    let version = extract_zapret2_bundle_version(bname);
    if (version == "")
        version = trim(helper_output("string-remove-suffix", [ bname, ".zip" ]));
    return {
        arch: fields[0],
        bundle_name: bname,
        bundle_url: burl,
        release_url: safe_github_release_url(fields[3]),
        version
    };
}

function download_and_extract_zip_package(release, component) {
    let safe_bundle = safe_asset_filename(release.bundle_name);
    if (safe_bundle == "" || safe_github_download_url(release.bundle_url, "remittor", "zapret-openwrt") == "")
        return null;
    let bundle_file = tmp_dir + "/" + safe_bundle;
    if (!download_with_retry(release.bundle_url, bundle_file, safe_bundle) ||
        !verify_optional_asset_integrity(bundle_file, release.sha256, release.size)) {
        remove_file(bundle_file);
        return null;
    }

    let inner_package_path = is_apk() ?
        select_inner_package_path(bundle_file, component, "", "apk") :
        select_inner_package_path(bundle_file, component, release.arch, "ipk");
    if (inner_package_path == "")
        return null;

    let package_name = safe_asset_filename(inner_package_path);
    if (package_name == "")
        return null;
    let package_file = tmp_dir + "/" + package_name;
    if (!command_success(command_from_args([ "unzip", "-p", bundle_file, inner_package_path ]) + " >" + shell_quote(package_file)) ||
        !file_nonempty(package_file))
        return null;

    let version = as_string(release.version || "");
    if (version == "")
        version = component == "zapret2" ? extract_zapret2_bundle_version(safe_bundle) : extract_zapret_bundle_version(safe_bundle);
    if (version == "")
        version = extract_arch_package_version(package_name, release.arch);

    return {
        name: package_name,
        file: package_file,
        version
    };
}

function resolve_byedpi_release(arch, target_version) {
    let asset_ext = is_apk() ? "apk" : "ipk";
    target_version = trim(as_string(target_version || ""));
    if (target_version != "") {
        let releases_api = http_get_github_api("https://api.github.com/repos/DPITrickster/ByeDPI-OpenWrt/releases?per_page=30");
        if (releases_api.ok && type(releases_api.data) == "array") {
            for (let rel in releases_api.data) {
                if (type(rel) != "object" || rel.draft === true || rel.prerelease === true)
                    continue;
                let tag = as_string(rel.tag_name || "");
                for (let cand in split(as_string(arch.candidates), " ")) {
                    if (cand == "")
                        continue;
                    for (let asset in (type(rel.assets) == "array" ? rel.assets : [])) {
                        if (type(asset) != "object")
                            continue;
                        let name = safe_asset_filename(asset.name || "");
                        let url = safe_github_download_url(asset.browser_download_url || "", "DPITrickster", "ByeDPI-OpenWrt");
                        if (name == "" || url == "" ||
                            !(str_starts_with(name, "byedpi_") || str_starts_with(name, "byedpi-")) ||
                            !str_ends_with(name, "." + asset_ext) ||
                            (index(name, "_" + cand + "." + asset_ext) < 0 && index(name, "-" + cand + "." + asset_ext) < 0))
                            continue;
                        let ver = strip_prefix_and_ext_version(name, cand, asset_ext);
                        if (tag == target_version || ver == target_version) {
                            return {
                                arch: cand,
                                package_name: name,
                                package_url: url,
                                release_url: safe_github_release_url(rel.html_url || ""),
                                sha256: extract_asset_sha256(asset),
                                size: int(asset.size || 0),
                                version: ver
                            };
                        }
                    }
                }
            }
        }
        let cached = find_cached_version_entry("byedpi", target_version);
        if (cached && safe_github_download_url(cached.asset_url || "", "DPITrickster", "ByeDPI-OpenWrt") != "") {
            let cname = safe_asset_filename(cached.asset_name || path_basename(cached.asset_url));
            if (cname != "") {
                return {
                    arch: as_string(cached.arch || arch.target),
                    package_name: cname,
                    package_url: as_string(cached.asset_url),
                    release_url: safe_github_release_url(cached.release_url || ""),
                    sha256: as_string(cached.sha256 || ""),
                    size: int(cached.size || 0),
                    version: as_string(cached.version || target_version)
                };
            }
        }
        return null;
    }

    let release_series = trim(helper_output("openwrt-release-series", [ "/etc/openwrt_release" ]));
    let releases_json = fetch_github_releases_json("DPITrickster", "ByeDPI-OpenWrt", "30");
    if (releases_json == "")
        return null;
    let resolved = trim(helper_output_input(releases_json, "byedpi-select-asset", [ release_series, asset_ext, arch.candidates ]));
    let fields = split(resolved, "\t");
    if (length(fields) < 4)
        return null;
    let pname = safe_asset_filename(fields[1]);
    let purl = safe_github_download_url(fields[2], "DPITrickster", "ByeDPI-OpenWrt");
    if (pname == "" || purl == "")
        return null;
    return {
        arch: fields[0],
        package_name: pname,
        package_url: purl,
        release_url: safe_github_release_url(fields[3]),
        version: extract_arch_package_version(pname, fields[0])
    };
}

function download_byedpi_package(release) {
    let safe_name = safe_asset_filename(release.package_name);
    if (safe_name == "" || safe_github_download_url(release.package_url, "DPITrickster", "ByeDPI-OpenWrt") == "")
        return null;
    let package_file = tmp_dir + "/" + safe_name;
    if (!download_with_retry(release.package_url, package_file, safe_name) ||
        !verify_optional_asset_integrity(package_file, release.sha256, release.size)) {
        remove_file(package_file);
        return null;
    }
    let version = as_string(release.version || "");
    if (version == "")
        version = extract_arch_package_version(safe_name, release.arch);
    return {
        name: safe_name,
        file: package_file,
        version
    };
}

function disable_standalone_service(name) {
    let init = "/etc/init.d/" + as_string(name);
    if (!file_exists(init))
        return;
    run_logged("Stopping standalone " + as_string(name) + " service", command_from_args([ init, "stop" ]));
    run_logged("Disabling standalone " + as_string(name) + " autostart", command_from_args([ init, "disable" ]));
}

function provider_installed(runtime_module) {
    return module_success([ runtime_module, "installed" ]);
}

function provider_package_version(runtime_module) {
    return trim(module_output([ runtime_module, "package-version" ]));
}

function install_zapret_like(component, action, runtime_module, resolve_fn, label, target_version) {
    target_version = trim(as_string(target_version || ""));
    init_tmp_dir() || action_fail(component, action, "Failed to create temporary directory");
    let arch = resolve_arch_candidates();
    if (arch == null)
        action_fail(component, action, "Failed to detect package architecture");
    let release = null;
    retry_resolve("Resolving " + label + " package", function() {
        release = resolve_fn(arch, target_version);
        return release != null;
    });
    if (release == null)
        action_fail(component, action, "Failed to resolve " + label + " package for this router architecture");

    let installed = provider_installed(runtime_module);
    let current_version = provider_package_version(runtime_module);
    if (action == "check_update") {
        if (!installed)
            action_fail(component, action, label + " is not installed", current_version, release.version, "", release.release_url || "");
        check_success_compared(component, current_version, release.version, normalize_zapret_version(current_version), normalize_zapret_version(release.version), release.release_url || "");
    }

    if (!ensure_package_tool("unzip", "unzip", component, action))
        action_fail(component, action, "Failed to install unzip");
    let pkg = download_and_extract_zip_package(release, component);
    if (pkg == null)
        action_fail(component, action, "Failed to download " + label + " package", current_version, release.version, "", release.release_url || "");

    let install_cmd = target_version != "" ? pkg_install_files_version_command([ pkg.file ]) : pkg_install_files_command([ pkg.file ]);
    if (!run_logged("Installing " + label + " package " + pkg.name, install_cmd))
        action_fail(component, action, "Failed to install " + label + " package", current_version, pkg.version, "", release.release_url || "");

    disable_standalone_service(component);
    restart_loghorizon_after_successful_change();
    clear_version_caches();
    current_version = provider_package_version(runtime_module);
    if (current_version == "")
        current_version = "unknown";
    let result_status = "latest";
    let reported_latest = pkg.version;
    let reported_release_url = release.release_url || "";
    let cache = target_version != "" ? read_versions_cache(component) : null;
    if (cache && type(cache.items) == "array" && length(cache.items) > 0) {
        let newest = as_string(cache.items[0].version || "");
        if (newest != "") {
            let cmp = compare_versions(normalize_zapret_ver_local(current_version), normalize_zapret_ver_local(newest));
            if (cmp != null) {
                result_status = status_from_compare(cmp) || "latest";
                if (result_status == "outdated") {
                    reported_latest = newest;
                    if (as_string(cache.items[0].release_url || "") != "")
                        reported_release_url = as_string(cache.items[0].release_url);
                }
            }
        }
    }
    action_success(component, action, label + " package has been installed", current_version, reported_latest, 1, result_status, reported_release_url);
}

function install_zapret(action, target_version) {
    install_zapret_like("zapret", action, LIB_DIR + "/providers/zapret/runtime.uc", resolve_zapret_release, "zapret", target_version);
}

function install_zapret2(action, target_version) {
    install_zapret_like("zapret2", action, LIB_DIR + "/providers/zapret2/runtime.uc", resolve_zapret2_release, "zapret2", target_version);
}

function install_byedpi(action, target_version) {
    target_version = trim(as_string(target_version || ""));
    init_tmp_dir() || action_fail("byedpi", action, "Failed to create temporary directory");
    let arch = resolve_arch_candidates();
    if (arch == null)
        action_fail("byedpi", action, "Failed to detect package architecture");
    let release = null;
    retry_resolve("Resolving ByeDPI package", function() {
        release = resolve_byedpi_release(arch, target_version);
        return release != null;
    });
    if (release == null)
        action_fail("byedpi", action, "Failed to resolve ByeDPI package for this router architecture");

    let runtime_module = LIB_DIR + "/providers/byedpi/runtime.uc";
    let installed = provider_installed(runtime_module);
    let current_version = provider_package_version(runtime_module);
    if (action == "check_update") {
        if (!installed)
            action_fail("byedpi", action, "ByeDPI is not installed", current_version, release.version);
        check_success("byedpi", current_version, release.version, release.release_url || "");
    }

    let pkg = download_byedpi_package(release);
    if (pkg == null)
        action_fail("byedpi", action, "Failed to download ByeDPI package");
    let install_cmd = target_version != "" ? pkg_install_files_version_command([ pkg.file ]) : pkg_install_files_command([ pkg.file ]);
    if (!run_logged("Installing ByeDPI package " + pkg.name, install_cmd))
        action_fail("byedpi", action, "Failed to install ByeDPI package", current_version, pkg.version);

    disable_standalone_service("byedpi");
    restart_loghorizon_after_successful_change();
    clear_version_caches();
    current_version = provider_package_version(runtime_module);
    if (current_version == "")
        current_version = "unknown";
    let result_status = "latest";
    let reported_latest = pkg.version;
    let reported_release_url = release.release_url || "";
    let cache = target_version != "" ? read_versions_cache("byedpi") : null;
    if (cache && type(cache.items) == "array" && length(cache.items) > 0) {
        let newest = as_string(cache.items[0].version || "");
        if (newest != "") {
            let cmp = compare_versions(current_version, newest);
            if (cmp != null) {
                result_status = status_from_compare(cmp) || "latest";
                if (result_status == "outdated") {
                    reported_latest = newest;
                    if (as_string(cache.items[0].release_url || "") != "")
                        reported_release_url = as_string(cache.items[0].release_url);
                }
            }
        }
    }
    action_success("byedpi", action, "ByeDPI package has been installed", current_version, reported_latest, 1, result_status, reported_release_url);
}

function remove_optional_component(component, package_name, label, runtime_module) {
    if (!pkg_is_installed(package_name)) {
        if (provider_installed(runtime_module))
            action_fail(component, "remove", label + " exists outside the package manager and was not removed automatically");
        action_success(component, "remove", label + " is already removed", "", "", 0);
    }

    let current_version = provider_package_version(runtime_module);
    let command = is_apk() ?
        command_from_args([ "apk", "del", package_name ]) + " </dev/null" :
        command_from_args([ "opkg", "remove", "--force-depends", package_name ]) + " </dev/null";
    if (!run_logged("Removing " + label + " package", command))
        action_fail(component, "remove", "Failed to remove " + label + " package", current_version);

    clear_version_caches();
    if (provider_installed(runtime_module))
        action_fail(component, "remove", label + " package was removed, but provider files are still present", current_version);
    restart_loghorizon_after_successful_change();
    action_success(component, "remove", label + " package has been removed", current_version, "", 1);
}

function read_sing_box_binary_version(binary, library_dir) {
    binary = as_string(binary);
    if (binary == "" || !file_exists(binary))
        return "";

    let command = command_from_args([ binary, "version" ]);
    if (as_string(library_dir || "") != "")
        command = command_env({ LD_LIBRARY_PATH: as_string(library_dir) }) + " " + command;

    return trim(helper_output_input(command_output(command), "stdin-first-line-last-field", []));
}

// The generator still emits an ip_cidr response filter in logical DNS rules.
// Enforce the same limit for all variants until the 1.14 migration is tested.
const SING_BOX_MAX_SUPPORTED_MINOR = constants.LOGHORIZON_SING_BOX_MAX_SUPPORTED_MINOR;

function sing_box_version_supported(version) {
    return helper_success("sing-box-tag-within-minor", [ version, SING_BOX_MAX_SUPPORTED_MINOR ]);
}

function validate_sing_box_extended_binary(binary, library_dir) {
    let version = read_sing_box_binary_version(binary, library_dir || "");
    return index(version, "extended") >= 0 && sing_box_version_supported(version) ? version : "";
}

function move_file_portable(source_path, target_path) {
    if (fs.rename(source_path, target_path))
        return true;

    let staged_path = as_string(target_path) + ".loghorizon-move." + owner_pid();
    remove_file(staged_path);
    if (!command_success_from_args([ "cp", "-p", source_path, staged_path ]) ||
        !fs.rename(staged_path, target_path)) {
        remove_file(staged_path);
        return false;
    }
    remove_file(source_path);
    return true;
}

function install_staged_file(source_path, target_path, mode) {
    let staged_path = as_string(target_path) + ".loghorizon-new." + owner_pid();
    remove_file(staged_path);
    if (!command_success_from_args([ "cp", "-f", source_path, staged_path ]) ||
        !command_success_from_args([ "chmod", mode, staged_path ]) ||
        !fs.rename(staged_path, target_path)) {
        remove_file(staged_path);
        return false;
    }
    remove_file(source_path);
    return true;
}

function move_file_to_backup(target_path, backup_path) {
    if (!file_exists(target_path))
        return true;
    remove_file(backup_path);
    return move_file_portable(target_path, backup_path);
}

function restore_sing_box_backup(backup_binary) {
    if (as_string(backup_binary) != "" && file_nonempty(backup_binary)) {
        if (!move_file_portable(backup_binary, "/usr/bin/sing-box"))
            return false;
        return command_success_from_args([ "chmod", "0755", "/usr/bin/sing-box" ]);
    }
    remove_file("/usr/bin/sing-box");
    return true;
}

function restore_file_backup(target_path, backup_path) {
    if (as_string(backup_path) != "" && file_nonempty(backup_path))
        return move_file_portable(backup_path, target_path);
    remove_file(target_path);
    return true;
}

function restore_sing_box_service_from_marker(marker) {
    if (as_string(marker) == "extended-compressed" ||
        (!file_exists("/etc/init.d/sing-box") && file_nonempty("/usr/bin/sing-box")))
        return install_managed_sing_box_service_script();
    remove_managed_sing_box_service_script();
    return true;
}

function resolve_sing_box_extended_arch_suffix() {
    let host_arch = trim(command_output_from_args([ "uname", "-m" ]));
    let distrib_arch = read_openwrt_release_value("DISTRIB_ARCH");
    return trim(helper_output("sing-box-extended-arch-suffix", [ host_arch, distrib_arch ]));
}

function sing_box_extended_tag_is_stable(tag) {
    tag = lc(as_string(tag));
    return tag != "" && index(tag, "alpha") < 0 && index(tag, "beta") < 0 && index(tag, "rc") < 0;
}

// The release tag alone does not identify the contents of an OpenWrt IPK.
// Read the control record without unpacking files or running package scripts.
function extended_package_matches_release(package_file, release_tag) {
    if (is_apk())
        return true; // APK has a different container. Check the tag and installed binary.
    let control = "";
    for (let prefix in [ "", "./" ]) {
        let archive = command_from_args([ "tar", "-xOzf", package_file, prefix + "control.tar.gz" ]);
        control = command_output(archive + " 2>/dev/null | tar -xOzf - ./control 2>/dev/null");
        if (control != "")
            break;
    }
    let pkg = match(control, /(^|\n)Package: ([^ \r\n]+)/);
    let ver = match(control, /(^|\n)Version: ([^ \r\n]+)/);
    if (!pkg || pkg[2] != "sing-box-extended" || !ver)
        return false;
    let version = replace(ver[2], /~/g, "-");
    return sing_box_version_supported(version) &&
        normalize_sing_box_version(version) == normalize_sing_box_version(release_tag);
}

function stage_verify_extended_ipk_before_stop(package_file, latest_version) {
    if (is_apk() || !init_tmp_dir())
        return true;

    let stage_dir = tmp_dir + "/ipk-precheck." + owner_pid();
    if (!ensure_dir(stage_dir))
        return true;

    let data_tar = stage_dir + "/data.tar.gz";
    let extracted_data = false;
    for (let prefix in [ "", "./" ]) {
        if (command_success(command_from_args([ "tar", "-xOzf", package_file, prefix + "data.tar.gz" ]) +
            " >" + shell_quote(data_tar) + " 2>/dev/null") && file_nonempty(data_tar)) {
            extracted_data = true;
            break;
        }
    }
    if (!extracted_data) {
        command_success_from_args([ "rm", "-rf", stage_dir ]);
        return true;
    }

    let bin_member = select_archive_member_path(data_tar, "sing-box");
    if (bin_member == "") {
        command_success_from_args([ "rm", "-rf", stage_dir ]);
        return true;
    }

    let staged_bin = stage_dir + "/sing-box";
    if (!command_success(command_from_args([ "tar", "-xzf", data_tar, "-O", bin_member ]) +
        " >" + shell_quote(staged_bin) + " 2>/dev/null") ||
        !file_nonempty(staged_bin) ||
        !command_success_from_args([ "chmod", "0755", staged_bin ])) {
        command_success_from_args([ "rm", "-rf", stage_dir ]);
        return true;
    }

    let cronet_member = select_archive_member_path(data_tar, "libcronet.so");
    if (cronet_member != "") {
        let staged_cronet = stage_dir + "/libcronet.so";
        if (command_success(command_from_args([ "tar", "-xzf", data_tar, "-O", cronet_member ]) +
            " >" + shell_quote(staged_cronet) + " 2>/dev/null") && file_nonempty(staged_cronet))
            command_success_from_args([ "chmod", "0644", staged_cronet ]);
    }

    let staged_version = validate_sing_box_extended_binary(staged_bin, stage_dir);
    let ok = staged_version != "" &&
        normalize_sing_box_version(staged_version) == latest_version &&
        accepts_sing_box_config(staged_bin, stage_dir);
    command_success_from_args([ "rm", "-rf", stage_dir ]);
    return ok;
}

function set_sing_box_extended_release_from_json(release_json, compressed) {
    if (as_string(release_json) == "")
        return null;
    let tag = trim(helper_output_input(release_json, "object-get-default", [ "tag_name", "" ]));
    if (!sing_box_extended_tag_is_stable(tag) || !sing_box_version_supported(tag))
        return null;

    let asset_url = "";
    if (compressed) {
        let arch_suffix = resolve_sing_box_extended_arch_suffix();
        if (arch_suffix == "")
            return null;
        asset_url = trim(helper_output_input(release_json, "sing-box-extended-asset-url", [ arch_suffix, "0", "1" ]));
    }
    else {
        let distrib_arch = read_openwrt_release_value("DISTRIB_ARCH");
        if (distrib_arch == "")
            return null;
        let asset_ext = is_apk() ? "apk" : "ipk";
        asset_url = trim(helper_output_input(release_json, "sing-box-extended-package-asset-url", [ distrib_arch, asset_ext ]));
    }

    if (asset_url == "")
        return null;

    return {
        tag,
        release_url: trim(helper_output_input(release_json, "object-get-default", [ "html_url", "" ])),
        asset_url,
        asset_name: path_basename(asset_url)
    };
}

function resolve_sing_box_extended_release(compressed, target_version) {
    target_version = trim(as_string(target_version || ""));
    if (target_version != "") {
        let tag_candidates = [ target_version ];
        if (!str_starts_with(target_version, "v"))
            push(tag_candidates, "v" + target_version);
        for (let tag in tag_candidates) {
            if (!sing_box_extended_tag_is_stable(tag) || !sing_box_version_supported(tag))
                continue;
            let rel_json = fetch_github_release_by_tag_json("shtorm-7", "sing-box-extended", tag);
            let resolved = set_sing_box_extended_release_from_json(rel_json, compressed);
            if (resolved != null)
                return resolved;
        }
        let cache_key = compressed ? "sing_box_extended-compressed" : "sing_box_extended";
        let cached = find_cached_version_entry(cache_key, target_version);
        if (cached && safe_github_download_url(cached.asset_url || "", "shtorm-7", "sing-box-extended") != "" &&
            sing_box_extended_tag_is_stable(cached.tag) &&
            sing_box_version_supported(cached.tag)) {
            let cname = safe_asset_filename(cached.asset_name || path_basename(cached.asset_url));
            if (cname != "") {
                return {
                    tag: as_string(cached.tag),
                    release_url: safe_github_release_url(cached.release_url || ""),
                    asset_url: as_string(cached.asset_url),
                    asset_name: cname,
                    sha256: as_string(cached.sha256 || ""),
                    size: int(cached.size || 0)
                };
            }
        }
        return null;
    }

    let release_json = fetch_github_release_json("shtorm-7", "sing-box-extended");
    let resolved = set_sing_box_extended_release_from_json(release_json, compressed);
    if (resolved != null)
        return resolved;

    let releases_json = fetch_github_releases_json("shtorm-7", "sing-box-extended", "100");
    if (releases_json == "")
        return null;
    let tag = trim(helper_output_input(releases_json, "sing-box-extended-release-tag", [ SING_BOX_MAX_SUPPORTED_MINOR ]));
    if (tag == "")
        return null;
    release_json = helper_output_input(releases_json, "release-by-tag", [ tag ]);
    return set_sing_box_extended_release_from_json(release_json, compressed);
}

function sing_box_runtime_output(mode, args) {
    let command_args = [ LIB_DIR + "/singbox/runtime.uc", mode ];
    for (let arg in (type(args) == "array" ? args : []))
        push(command_args, arg);
    return trim(module_output(command_args));
}

function sing_box_runtime_success(mode, args) {
    let command_args = [ LIB_DIR + "/singbox/runtime.uc", mode ];
    for (let arg in (type(args) == "array" ? args : []))
        push(command_args, arg);
    return module_success(command_args);
}

function write_sing_box_variant_state(marker, version) {
    if (!sing_box_runtime_success("write-variant-marker", [ marker ]))
        updates_log("Failed to write sing-box variant marker", "warn");
    if (!sing_box_runtime_success("write-version-state", [ version ]))
        updates_log("Failed to write sing-box version state", "warn");
}

function restore_sing_box_variant_state(previous_marker, previous_version_state) {
    sing_box_runtime_success("restore-variant-marker", [ previous_marker ]);
    sing_box_runtime_success("restore-version-state", [ previous_version_state ]);
}

function restore_sing_box_extended_package_variant() {
    init_tmp_dir();
    let release = resolve_sing_box_extended_release(false);
    if (release == null)
        return false;
    let package_file = tmp_dir + "/" + release.asset_name;
    if (!download_with_retry(release.asset_url, package_file, release.asset_name) ||
        !extended_package_matches_release(package_file, release.tag))
        return false;
    prepare_sing_box_package_service_install();
    pkg_remove_sing_box_conflict("sing-box-tiny");
    pkg_remove_sing_box_conflict("sing-box");
    if (!pkg_install_files([ package_file ])) {
        remove_file(package_file);
        return false;
    }
    remove_file(package_file);
    let new_version = validate_sing_box_extended_binary("/usr/bin/sing-box", "/usr/lib");
    if (new_version == "")
        return false;
    write_sing_box_variant_state("extended", new_version);
    return true;
}

function replace_sing_box_package_variant(target_package, conflict_package, target_version) {
    // opkg selects by name. Recheck the index before removing a conflicting package.
    if (!sing_box_version_supported(target_version) ||
        (!is_apk() && available_package_version(target_package) != target_version))
        return false;
    prepare_sing_box_package_service_install();
    if ((as_string(conflict_package) == "" || !pkg_is_installed(conflict_package)) &&
        (target_package == "sing-box-extended" || !pkg_is_installed("sing-box-extended")))
        return pkg_install_name_downgrade(target_package, target_version);

    if (target_package != "sing-box-extended" && !pkg_remove_sing_box_conflict("sing-box-extended"))
        return false;
    if (as_string(conflict_package) != "" && !pkg_remove_sing_box_conflict(conflict_package))
        return false;
    return pkg_install_name_downgrade(target_package, target_version);
}

function restore_sing_box_package_variant(previous_variant) {
    if (previous_variant == "tiny")
        return replace_sing_box_package_variant("sing-box-tiny", "sing-box", available_package_version("sing-box-tiny"));
    if (previous_variant == "stable")
        return replace_sing_box_package_variant("sing-box", "sing-box-tiny", available_package_version("sing-box"));
    if (previous_variant == "extended")
        return restore_sing_box_extended_package_variant();
    if (previous_variant == "not-installed") {
        pkg_remove_sing_box_conflict("sing-box-extended");
        pkg_remove_sing_box_conflict("sing-box-tiny");
        pkg_remove_sing_box_conflict("sing-box");
        remove_managed_sing_box_service_script();
        remove_file("/usr/bin/sing-box");
        return true;
    }
    return false;
}

function restore_sing_box_install_backup(previous_variant, backup_binary) {
    // Resolving "latest" during rollback can reinstall the exact build that failed.
    if (as_string(backup_binary) != "" && file_nonempty(backup_binary)) {
        let restored = restore_sing_box_backup(backup_binary);
        updates_log(restored ? "Restored the previous sing-box binary" :
            "Failed to restore the previous sing-box binary", restored ? "warn" : "error");
        return restored;
    }
    return restore_sing_box_package_variant(previous_variant);
}

function restore_sing_box_after_failed_extended_install(previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched) {
    if (as_string(archive_file) != "")
        remove_file(archive_file);
    let restore_status = true;
    if (cronet_touched && !restore_file_backup("/usr/lib/libcronet.so", backup_cronet))
        restore_status = false;
    if (!restore_sing_box_install_backup(previous_variant, backup_binary))
        restore_status = false;
    restore_sing_box_variant_state(previous_marker, previous_version_state);
    if (!restore_sing_box_service_from_marker(previous_marker))
        restore_status = false;
    clear_version_caches();
    return restore_status;
}

function restore_sing_box_after_failed_package_install(target_package, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched) {
    pkg_remove_sing_box_conflict(target_package);
    let restore_status = restore_sing_box_install_backup(previous_variant, backup_binary);
    if (cronet_touched) {
        if (!restore_file_backup("/usr/lib/libcronet.so", backup_cronet))
            restore_status = false;
        if (file_nonempty("/usr/lib/libcronet.so") && !command_success_from_args([ "chmod", "0644", "/usr/lib/libcronet.so" ]))
            restore_status = false;
    }
    restore_sing_box_variant_state(previous_marker, previous_version_state);
    if (!restore_sing_box_service_from_marker(previous_marker))
        restore_status = false;
    if (restore_status) {
        remove_file(backup_binary);
        remove_file(backup_cronet);
    }
    clear_version_caches();
    return restore_status;
}

function restore_sing_box_after_failed_extended_package_install(previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched) {
    if (as_string(package_file) != "")
        remove_file(package_file);
    return restore_sing_box_after_failed_package_install("sing-box-extended", previous_variant,
        backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
}

function fail_package_sing_box_install(action, tiny, reason, current_version, latest_version,
    target_package, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched) {
    let restored = restore_sing_box_after_failed_package_install(
        target_package,
        previous_variant,
        backup_binary,
        backup_cronet,
        previous_marker,
        previous_version_state,
        cronet_touched
    );

    let prefix = tiny ? "sing-box-tiny" : "Stable sing-box";
    if (restored)
        action_fail("sing_box", action, prefix + " " + reason + "; previous sing-box variant was restored", current_version, latest_version);
    action_fail("sing_box", action, prefix + " " + reason + " and previous sing-box variant could not be restored", current_version, latest_version);
}

function install_sing_box_extended_package(action, target_version) {
    target_version = trim(as_string(target_version || ""));
    init_tmp_dir() || action_fail("sing_box", action, "Failed to create temporary directory");
    let current_version = sing_box_runtime_output("version", []);
    let current_variant = sing_box_runtime_output("variant", []);
    let previous_marker = sing_box_runtime_output("read-variant-marker", []);
    let previous_version_state = sing_box_runtime_output("read-version-state", []);
    if (target_version != "" && !sing_box_version_supported(target_version))
        action_fail("sing_box", action, "Unsupported sing-box-extended version. Maximum supported branch is " +
            SING_BOX_MAX_SUPPORTED_MINOR, current_version);
    let release = resolve_sing_box_extended_release(false, target_version);
    if (release == null)
        action_fail("sing_box", action, "Failed to resolve sing-box-extended package release", current_version);
    let latest_version = normalize_sing_box_version(release.tag);

    if (action == "check_update") {
        if (!sing_box_runtime_success("is-extended", [ current_version ]))
            action_fail("sing_box", action, "sing-box-extended is not installed", current_version, latest_version);
        check_success("sing_box", normalize_sing_box_version(current_version), normalize_sing_box_version(latest_version), release.release_url);
    }

    let safe_asset = safe_asset_filename(release.asset_name);
    if (safe_asset == "" || safe_github_download_url(release.asset_url, "shtorm-7", "sing-box-extended") == "")
        action_fail("sing_box", action, "Invalid sing-box-extended download URL or filename", current_version, latest_version);
    let package_file = tmp_dir + "/" + safe_asset;
    if (!download_with_retry(release.asset_url, package_file, safe_asset) ||
        !verify_optional_asset_integrity(package_file, release.sha256, release.size)) {
        remove_file(package_file);
        action_fail("sing_box", action, "Failed to download or verify sing-box-extended package", current_version, latest_version);
    }
    if (!extended_package_matches_release(package_file, release.tag))
        action_fail("sing_box", action, "Incompatible or mismatched sing-box-extended package", current_version);

    snapshot_sing_box_config(action, current_version);
    if (!stage_verify_extended_ipk_before_stop(package_file, latest_version)) {
        remove_file(package_file);
        action_fail("sing_box", action, "Downloaded sing-box-extended package failed pre-install validation; running service was not stopped", current_version, latest_version);
    }

    if (!run_logged("Updating package lists before sing-box-extended package installation", pkg_list_update_command()))
        action_fail("sing_box", action, "Failed to update package lists", current_version, latest_version);

    stop_loghorizon_before_sing_box_change();

    // Preserve the installed files before opkg removes any conflicting variant.
    let backup_binary = "";
    let backup_cronet = "";
    let cronet_touched = file_exists("/usr/lib/libcronet.so");
    if (file_exists("/usr/bin/sing-box")) {
        backup_binary = "/usr/bin/sing-box.loghorizon-backup." + owner_pid();
        if (!move_file_to_backup("/usr/bin/sing-box", backup_binary))
            action_fail("sing_box", action, "Failed to backup current sing-box binary", current_version, latest_version);
    }
    if (cronet_touched) {
        backup_cronet = "/usr/lib/libcronet.so.loghorizon-backup." + owner_pid();
        if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
            if (backup_binary != "")
                restore_sing_box_backup(backup_binary);
            action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
        }
    }

    prepare_sing_box_package_service_install();
    if (!run_logged_pkg_remove_sing_box_conflict("sing-box-tiny", "Removing sing-box-tiny before sing-box-extended package installation")) {
        restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
        action_fail("sing_box", action, "Failed to remove sing-box-tiny before sing-box-extended package installation", current_version, latest_version);
    }
    if (!run_logged_pkg_remove_sing_box_conflict("sing-box", "Removing sing-box before sing-box-extended package installation")) {
        restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
        action_fail("sing_box", action, "Failed to remove sing-box before sing-box-extended package installation", current_version, latest_version);
    }

    let install_cmd = target_version != "" ? pkg_install_files_version_command([ package_file ]) : pkg_install_files_command([ package_file ]);
    if (!run_logged("Installing sing-box-extended package " + release.asset_name, install_cmd)) {
        restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched);
        action_fail("sing_box", action, "Failed to install sing-box-extended package", current_version, latest_version);
    }
    remove_file(package_file);

    let new_version = validate_sing_box_extended_binary("/usr/bin/sing-box", "/usr/lib");
    if (new_version == "" || normalize_sing_box_version(new_version) != latest_version || !accepts_sing_box_config()) {
        if (restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched))
            action_fail("sing_box", action, "Installed sing-box-extended package failed validation; previous sing-box variant was restored", current_version, latest_version);
        action_fail("sing_box", action, "Installed sing-box-extended package failed validation and previous sing-box variant could not be restored", current_version, latest_version);
    }

    write_sing_box_variant_state("extended", new_version);
    restart_loghorizon_after_successful_change();
    if (!wait_loghorizon_running_after_sing_box_change()) {
        updates_log("sing-box-extended package did not start cleanly; restoring previous sing-box variant", "error");
        if (file_exists(SERVICE_INIT))
            command_success_from_args([ SERVICE_INIT, "stop" ]);
        if (restore_sing_box_after_failed_extended_package_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, package_file, cronet_touched)) {
            remove_file(backup_binary);
            remove_file(backup_cronet);
            action_fail("sing_box", action, "sing-box-extended package was installed but logIn did not start cleanly; previous sing-box variant was restored", current_version, latest_version);
        }
        action_fail("sing_box", action, "sing-box-extended package was installed but logIn did not start cleanly and previous sing-box variant could not be restored", current_version, latest_version);
    }

    remove_file(backup_binary);
    remove_file(backup_cronet);
    clear_version_caches();
    let result_status = "latest";
    let reported_latest = latest_version;
    let reported_release_url = release.release_url;
    let sb_cache = target_version != "" ? read_versions_cache("sing_box_extended") : null;
    if (sb_cache && type(sb_cache.items) == "array" && length(sb_cache.items) > 0) {
        let newest = as_string(sb_cache.items[0].version || "");
        if (newest != "") {
            let cmp = compare_versions(normalize_sing_box_ver_local(new_version), normalize_sing_box_ver_local(newest));
            if (cmp != null) {
                result_status = status_from_compare(cmp) || "latest";
                if (result_status == "outdated") {
                    reported_latest = newest;
                    if (as_string(sb_cache.items[0].release_url || "") != "")
                        reported_release_url = as_string(sb_cache.items[0].release_url);
                }
            }
        }
    }
    updates_log("Installed sing-box-extended " + (new_version != "" ? new_version : "unknown") + " from package");
    action_success("sing_box", action, "sing-box-extended has been installed", new_version, reported_latest, new_version == current_version ? 0 : 1, result_status, reported_release_url);
}

function install_sing_box_extended(action, compressed, target_version) {
    target_version = trim(as_string(target_version || ""));
    if (!compressed) {
        install_sing_box_extended_package(action, target_version);
        return;
    }

    init_tmp_dir() || action_fail("sing_box", action, "Failed to create temporary directory");
    let label = "sing-box-extended compressed";
    let current_version = sing_box_runtime_output("version", []);
    let current_variant = sing_box_runtime_output("variant", []);
    let previous_marker = sing_box_runtime_output("read-variant-marker", []);
    let previous_version_state = sing_box_runtime_output("read-version-state", []);
    if (target_version != "" && !sing_box_version_supported(target_version))
        action_fail("sing_box", action, "Unsupported " + label + " version. Maximum supported branch is " +
            SING_BOX_MAX_SUPPORTED_MINOR, current_version);
    let release = resolve_sing_box_extended_release(true, target_version);
    if (release == null)
        action_fail("sing_box", action, "Failed to resolve " + label + " release", current_version);
    let latest_version = normalize_sing_box_version(release.tag);

    if (action == "check_update") {
        if (!sing_box_runtime_success("is-extended", [ current_version ]))
            action_fail("sing_box", action, "sing-box-extended is not installed", current_version, latest_version);
        if (!sing_box_runtime_success("marker-is", [ "extended-compressed" ]))
            action_fail("sing_box", action, "sing-box-extended compressed is not installed", current_version, latest_version);
        check_success("sing_box", normalize_sing_box_version(current_version), normalize_sing_box_version(latest_version), release.release_url);
    }

    let safe_asset = safe_asset_filename(release.asset_name);
    if (safe_asset == "" || safe_github_download_url(release.asset_url, "shtorm-7", "sing-box-extended") == "")
        action_fail("sing_box", action, "Invalid " + label + " download URL or filename", current_version, latest_version);
    let archive_file = tmp_dir + "/" + safe_asset;
    if (!download_with_retry(release.asset_url, archive_file, safe_asset) ||
        !verify_optional_asset_integrity(archive_file, release.sha256, release.size)) {
        remove_file(archive_file);
        action_fail("sing_box", action, "Failed to download or verify " + label, current_version, latest_version);
    }

    let binary_path = select_archive_member_path(archive_file, "sing-box");
    if (binary_path == "") {
        remove_file(archive_file);
        action_fail("sing_box", action, "sing-box binary was not found in the downloaded archive", current_version, latest_version);
    }
    let cronet_path = select_archive_member_path(archive_file, "libcronet.so");
    let extract_error = tmp_dir + "/sing-box-extract.err";
    let tmp_binary = tmp_dir + "/sing-box.compressed." + owner_pid();
    let tmp_cronet = "";
    if (!command_success(command_from_args([ "tar", "-xzf", archive_file, "-O", binary_path ]) + " >" + shell_quote(tmp_binary) + " 2>" + shell_quote(extract_error)) ||
        !file_nonempty(tmp_binary) ||
        !command_success_from_args([ "chmod", "0755", tmp_binary ])) {
        for (let line in split(read_file(extract_error), "\n"))
            if (trim(as_string(line)) != "")
                updates_log(line);
        remove_file(tmp_binary);
        remove_file(archive_file);
        action_fail("sing_box", action, "Failed to extract " + label, current_version, latest_version);
    }

    if (cronet_path != "") {
        tmp_cronet = tmp_dir + "/libcronet.so";
        if (!command_success(command_from_args([ "tar", "-xzf", archive_file, "-O", cronet_path ]) + " >" + shell_quote(tmp_cronet) + " 2>" + shell_quote(extract_error)) ||
            !file_nonempty(tmp_cronet) ||
            !command_success_from_args([ "chmod", "0644", tmp_cronet ])) {
            for (let line in split(read_file(extract_error), "\n"))
                if (trim(as_string(line)) != "")
                    updates_log(line);
            remove_file(tmp_binary);
            remove_file(tmp_cronet);
            remove_file(archive_file);
            action_fail("sing_box", action, "Failed to extract libcronet.so from sing-box-extended archive", current_version, latest_version);
        }
    }

    snapshot_sing_box_config(action, current_version);
    remove_file(archive_file);
    stop_loghorizon_before_sing_box_change();
    let new_version = validate_sing_box_extended_binary(tmp_binary, tmp_dir);
    if (new_version == "" || normalize_sing_box_version(new_version) != latest_version || !accepts_sing_box_config(tmp_binary, tmp_dir)) {
        remove_file(tmp_binary);
        remove_file(tmp_cronet);
        action_fail("sing_box", action, "Downloaded " + label + " failed validation; installed sing-box was not modified", current_version, latest_version);
    }

    let backup_binary = "";
    let backup_cronet = "";
    let cronet_touched = false;
    if (file_exists("/usr/bin/sing-box")) {
        backup_binary = "/usr/bin/sing-box.loghorizon-backup." + owner_pid();
        if (!move_file_to_backup("/usr/bin/sing-box", backup_binary)) {
            remove_file(backup_binary);
            remove_file(tmp_binary);
            remove_file(tmp_cronet);
            remove_file(archive_file);
            action_fail("sing_box", action, "Failed to backup current sing-box binary", current_version, latest_version);
        }
    }
    if (cronet_path != "") {
        cronet_touched = true;
        if (file_exists("/usr/lib/libcronet.so")) {
            backup_cronet = "/usr/lib/libcronet.so.loghorizon-backup." + owner_pid();
            if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
                restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
                remove_file(tmp_binary);
                remove_file(tmp_cronet);
                action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
            }
        }
    }

    for (let item in [
        [ "sing-box-extended", "Removing sing-box-extended package before " + label + " installation" ],
        [ "sing-box-tiny", "Removing sing-box-tiny package before " + label + " installation" ],
        [ "sing-box", "Removing sing-box package before " + label + " installation" ]
    ]) {
        if (!run_logged_pkg_remove_sing_box_conflict(item[0], item[1])) {
            restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
            remove_file(tmp_binary);
            remove_file(tmp_cronet);
            action_fail("sing_box", action, "Failed to remove " + item[0] + " before " + label + " installation", current_version, latest_version);
        }
    }

    remove_managed_sing_box_service_script();
    if (!install_managed_sing_box_service_script()) {
        restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
        remove_file(tmp_binary);
        remove_file(tmp_cronet);
        action_fail("sing_box", action, "Failed to install managed sing-box service for " + label, current_version, latest_version);
    }

    remove_file("/usr/bin/sing-box");
    if (!install_staged_file(tmp_binary, "/usr/bin/sing-box", "0755")) {
        remove_file("/usr/bin/sing-box");
        restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
        action_fail("sing_box", action, "Failed to install " + label + " binary", current_version, latest_version);
    }
    if (tmp_cronet != "") {
        remove_file("/usr/lib/libcronet.so");
        if (!install_staged_file(tmp_cronet, "/usr/lib/libcronet.so", "0644")) {
            remove_file("/usr/lib/libcronet.so");
            restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched);
            action_fail("sing_box", action, "Failed to install libcronet.so for " + label, current_version, latest_version);
        }
    }
    remove_file(archive_file);

    new_version = validate_sing_box_extended_binary("/usr/bin/sing-box", "/usr/lib");
    if (new_version == "" || !accepts_sing_box_config()) {
        if (restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched))
            action_fail("sing_box", action, "Installed " + label + " failed validation; previous sing-box variant was restored", current_version, latest_version);
        action_fail("sing_box", action, "Installed " + label + " failed validation and previous sing-box variant could not be restored", current_version, latest_version);
    }

    write_sing_box_variant_state("extended-compressed", new_version);
    restart_loghorizon_after_successful_change();
    if (!wait_loghorizon_running_after_sing_box_change()) {
        updates_log(label + " did not start cleanly; restoring previous sing-box binary", "error");
        if (file_exists(SERVICE_INIT))
            command_success_from_args([ SERVICE_INIT, "stop" ]);
        if (restore_sing_box_after_failed_extended_install(current_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, archive_file, cronet_touched)) {
            remove_file(backup_binary);
            remove_file(backup_cronet);
            action_fail("sing_box", action, label + " was installed but logIn did not start cleanly; previous sing-box variant was restored", current_version, latest_version);
        }
        action_fail("sing_box", action, label + " was installed but logIn did not start cleanly and previous sing-box variant could not be restored", current_version, latest_version);
    }

    remove_file(backup_binary);
    remove_file(backup_cronet);
    clear_version_caches();
    let result_status = "latest";
    let reported_latest = latest_version;
    let reported_release_url = release.release_url;
    let sbc_cache = target_version != "" ? read_versions_cache("sing_box_extended-compressed") : null;
    if (sbc_cache && type(sbc_cache.items) == "array" && length(sbc_cache.items) > 0) {
        let newest = as_string(sbc_cache.items[0].version || "");
        if (newest != "") {
            let cmp = compare_versions(normalize_sing_box_ver_local(new_version), normalize_sing_box_ver_local(newest));
            if (cmp != null) {
                result_status = status_from_compare(cmp) || "latest";
                if (result_status == "outdated") {
                    reported_latest = newest;
                    if (as_string(sbc_cache.items[0].release_url || "") != "")
                        reported_release_url = as_string(sbc_cache.items[0].release_url);
                }
            }
        }
    }
    updates_log("Installed " + label + " " + (new_version != "" ? new_version : "unknown"));
    action_success("sing_box", action, label + " has been installed", new_version, reported_latest, 1, result_status, reported_release_url);
}

function require_supported_package_version(action, package_name, version, current_version) {
    if (version == "")
        action_fail("sing_box", action, "Failed to resolve " + package_name + " package version", current_version);
    if (!sing_box_version_supported(version))
        action_fail("sing_box", action, "Unsupported " + package_name + " version. Maximum supported branch is " +
            SING_BOX_MAX_SUPPORTED_MINOR, current_version);
}

function install_package_sing_box(action, tiny) {
    let package_name = tiny ? "sing-box-tiny" : "sing-box";
    let conflict = tiny ? "sing-box" : "sing-box-tiny";
    let label = tiny ? "tiny sing-box" : "stable sing-box";
    let package_version = installed_package_version(package_name);
    let binary_version = sing_box_runtime_output("version", []);
    let current_version = package_version;
    if (sing_box_runtime_success("is-extended", [ binary_version ]))
        current_version = binary_version;
    if (current_version == "")
        current_version = binary_version;
    let latest_version = available_package_version(package_name);

    if (action == "check_update") {
        require_supported_package_version(action, package_name, latest_version, current_version);
        if (tiny && !sing_box_runtime_success("is-tiny", [ binary_version ]))
            action_fail("sing_box", action, "sing-box-tiny is not installed", current_version, latest_version);
        check_success("sing_box", current_version, latest_version, "");
    }

    if (!run_logged("Updating package lists before " + package_name + " installation", pkg_list_update_command()))
        action_fail("sing_box", action, "Failed to update package lists", current_version);
    latest_version = available_package_version(package_name);
    require_supported_package_version(action, package_name, latest_version, current_version);

    let previous_variant = sing_box_runtime_output("variant", []);
    let previous_marker = sing_box_runtime_output("read-variant-marker", []);
    let previous_version_state = sing_box_runtime_output("read-version-state", []);
    snapshot_sing_box_config(action, current_version);
    stop_loghorizon_before_sing_box_change();

    let backup_binary = "";
    let backup_cronet = "";
    let cronet_touched = false;
    let backup_on_tmpfs = previous_variant == "extended-compressed";
    if (file_exists("/usr/bin/sing-box")) {
        backup_binary = backup_on_tmpfs ? tmp_dir + "/sing-box.loghorizon-backup" :
            "/usr/bin/sing-box.loghorizon-backup." + owner_pid();
        if (!move_file_to_backup("/usr/bin/sing-box", backup_binary))
            action_fail("sing_box", action, "Failed to backup current sing-box binary", current_version, latest_version);
    }
    if (file_exists("/usr/lib/libcronet.so")) {
        cronet_touched = true;
        backup_cronet = backup_on_tmpfs ? tmp_dir + "/libcronet.so.loghorizon-backup" :
            "/usr/lib/libcronet.so.loghorizon-backup." + owner_pid();
        if (!move_file_to_backup("/usr/lib/libcronet.so", backup_cronet)) {
            restore_sing_box_backup(backup_binary);
            action_fail("sing_box", action, "Failed to backup current libcronet.so", current_version, latest_version);
        }
    }

    updates_log("Installing " + label + " package");
    if (!replace_sing_box_package_variant(package_name, conflict, latest_version))
        fail_package_sing_box_install(action, tiny, "package installation failed", current_version, latest_version,
            package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);

    let new_version = read_sing_box_binary_version("/usr/bin/sing-box", "");
    if (new_version == "")
        fail_package_sing_box_install(action, tiny, "package was installed, but sing-box binary is not available", current_version, latest_version,
            package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
    if (sing_box_runtime_success("is-extended", [ new_version ]))
        fail_package_sing_box_install(action, tiny, "package was installed, but the active binary is still sing-box-extended", new_version, latest_version,
            package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
    if (!sing_box_version_supported(new_version) || !accepts_sing_box_config())
        fail_package_sing_box_install(action, tiny, "failed version or configuration validation", current_version, latest_version,
            package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
    write_sing_box_variant_state(tiny ? "tiny" : "stable", new_version);
    restart_loghorizon_after_successful_change();
    if (!wait_loghorizon_running_after_sing_box_change())
        fail_package_sing_box_install(action, tiny, "was installed, but logIn did not start cleanly", new_version, latest_version,
            package_name, previous_variant, backup_binary, backup_cronet, previous_marker, previous_version_state, cronet_touched);
    remove_file(backup_binary);
    remove_file(backup_cronet);
    clear_version_caches();
    action_success("sing_box", action, label + " has been installed", new_version, latest_version, new_version == current_version ? 0 : 1, "latest");
}

function check_loghorizon() {
    clear_release_preview();
    release_preview = resolve_loghorizon_release(latest_loghorizon_release_json());
    if (!release_preview)
        action_fail("loghorizon", "check_update", "No verifiable stable release for " + LOGHORIZON_RELEASE_REPO,
            LOGHORIZON_VERSION, "unknown");

    let latest = release_preview.tag;
    let status = "dev";
    if (helper_success("loghorizon-release-version-valid", [ LOGHORIZON_VERSION ])) {
        let compare = trim(helper_output("loghorizon-release-version-compare", [ LOGHORIZON_VERSION, latest ]));
        if (compare == "")
            action_fail("loghorizon", "check_update", "Failed to compare logIn versions", LOGHORIZON_VERSION, latest);
        status = status_from_compare(int(compare));
    }
    if (!write_file(constants.LOGHORIZON_RELEASE_CACHE, sprintf("%J", release_preview)))
        action_fail("loghorizon", "check_update", "Failed to save release preview", LOGHORIZON_VERSION, latest);
    let message = status == "outdated" ? "Update is available" :
        (status == "latest" ? "Latest version is installed" : "Installed version is newer than release");
    updates_log(message + " (" + LOGHORIZON_RELEASE_REPO + "@" + latest + ")");
    action_success("loghorizon", "check_update", message, LOGHORIZON_VERSION, latest, 0, status, release_preview.release_url);
}

function install_loghorizon(target_version) {
    target_version = trim(as_string(target_version || ""));
    let release = null;
    let latest_version = "";
    let is_pinned_target = target_version != "";

    if (is_pinned_target) {
        if (!match(target_version, /^[0-9]+[.][0-9]+[.][0-9]+$/))
            action_fail("loghorizon", "install", "Invalid logIn target version", LOGHORIZON_VERSION);
        let parts = split(LOGHORIZON_RELEASE_REPO, "/");
        if (length(parts) != 2)
            action_fail("loghorizon", "install", "Invalid logIn release repository", LOGHORIZON_VERSION);
        let rel_json = fetch_github_release_by_tag_json(parts[0], parts[1], target_version);
        if (rel_json != "")
            release = resolve_loghorizon_release(rel_json);
        if (!release) {
            let cached = find_cached_version_entry("loghorizon", target_version);
            let want_ext = is_apk() ? "apk" : "ipk";
            let want_ru = pkg_is_installed("luci-i18n-loghorizon-ru");
            if (cached && type(cached.plan) == "object" &&
                cached.plan.tag == target_version &&
                cached.plan.release_repo == LOGHORIZON_RELEASE_REPO &&
                cached.ext == want_ext &&
                !!cached.russian == !!want_ru) {
                release = cached.plan;
            }
        }
        if (!release)
            action_fail("loghorizon", "install", "Verifiable release " + target_version + " is unavailable for " + LOGHORIZON_RELEASE_REPO, LOGHORIZON_VERSION, target_version);
        release_preview = release;
        latest_version = release.tag;
    }
    else {
        let cache = constants.LOGHORIZON_RELEASE_CACHE;
        let saved = read_file(cache);
        let stat = fs.stat(cache);
        clear_release_preview();
        if (!stat || saved == "" || time() < stat.mtime || time() - stat.mtime > 3600)
            action_fail("loghorizon", "install", "Check the release before installation", LOGHORIZON_VERSION);

        // Re-fetch once under the component lock. A different digest, tag, repository,
        // language selection or commit requires a new preview.
        release = resolve_loghorizon_release(latest_loghorizon_release_json());
        if (!release || saved != sprintf("%J", release))
            action_fail("loghorizon", "install", "Release changed or unavailable. Check again", LOGHORIZON_VERSION);
        release_preview = release;
        latest_version = release.tag;
        if (trim(helper_output("loghorizon-release-version-compare", [ LOGHORIZON_VERSION, latest_version ])) != "-1")
            action_fail("loghorizon", "install", "Only a newer stable release can be installed", LOGHORIZON_VERSION, latest_version);
    }

    if (command_exists("sing-box")) {
        let version = sing_box_runtime_output("version", []);
        if (!sing_box_version_supported(version) ||
            !module_success([ LIB_DIR + "/core/helpers.uc", "version-at-least", normalize_sing_box_version(version), constants.SB_REQUIRED_VERSION ]))
            action_fail("loghorizon", "install", "Unsupported sing-box. Maximum supported branch is " +
                SING_BOX_MAX_SUPPORTED_MINOR, LOGHORIZON_VERSION, latest_version);
    }

    let files = [];
    for (let asset in release.assets) {
        let path = tmp_dir + "/" + asset.name;
        if (!download_with_retry(asset.url, path, asset.name) || fs.stat(path).size != asset.size ||
            substr(command_output_from_args([ "sha256sum", path ]), 0, 64) !== asset.sha256)
            action_fail("loghorizon", "install", "Download or SHA-256 verification failed for " + asset.name,
                LOGHORIZON_VERSION, latest_version);
        push(files, path);
    }
    let install_cmd = is_pinned_target ? pkg_install_files_version_command(files) : pkg_install_files_command(files);
    if (!run_logged("Installing verified logIn release " + latest_version, install_cmd))
        action_fail("loghorizon", "install", "Failed to install logIn packages", LOGHORIZON_VERSION, latest_version);

    remove_file("/var/luci-indexcache");
    command_success("rm -f /var/luci-indexcache* /tmp/luci-indexcache* 2>/dev/null");
    command_success("rm -rf /tmp/luci-modulecache/ 2>/dev/null");
    if (file_exists("/etc/init.d/rpcd") && !command_success_from_args([ "/etc/init.d/rpcd", "reload" ]))
        command_success_from_args([ "/etc/init.d/rpcd", "restart" ]);
    command_success_from_args([ "killall", "-HUP", "rpcd" ]);

    restart_loghorizon_after_successful_change();
    clear_version_caches();
    let new_version = installed_package_version("loghorizon");
    if (is_pinned_target && new_version != "" && new_version != latest_version)
        action_fail("loghorizon", "install", "Package manager kept version " + new_version + " instead of requested " + latest_version, new_version, latest_version);
    if (new_version == "")
        new_version = latest_version;
    let result_status = "latest";
    let reported_latest = latest_version;
    let reported_release_url = release.release_url;
    if (is_pinned_target) {
        let vcache = read_versions_cache("loghorizon");
        if (vcache && type(vcache.items) == "array" && length(vcache.items) > 0) {
            let newest = as_string(vcache.items[0].version || "");
            if (newest != "") {
                let cmp = trim(helper_output("loghorizon-release-version-compare", [ new_version, newest ]));
                if (cmp == "-1" || cmp == "0" || cmp == "1") {
                    result_status = status_from_compare(int(cmp)) || "latest";
                    if (result_status == "outdated") {
                        reported_latest = newest;
                        if (as_string(vcache.items[0].release_url || "") != "")
                            reported_release_url = as_string(vcache.items[0].release_url);
                    }
                }
            }
        }
    }
    updates_log("logIn installed version " + new_version);
    action_success("loghorizon", "install", "logIn has been installed", new_version, reported_latest, 1, result_status, reported_release_url);
}

function dispatch_sing_box(action, target_version) {
    target_version = trim(as_string(target_version || ""));
    if (action == "install_extended") {
        install_sing_box_extended(action, false, target_version);
        return;
    }
    if (action == "install_extended_compressed") {
        install_sing_box_extended(action, true, target_version);
        return;
    }
    if (action == "install_tiny") {
        if (target_version != "")
            action_fail("sing_box", action, "Version selection is only supported for sing-box-extended variants");
        install_package_sing_box(action, true);
        return;
    }
    if (action == "install_stable") {
        if (target_version != "")
            action_fail("sing_box", action, "Version selection is only supported for sing-box-extended variants");
        install_package_sing_box(action, false);
        return;
    }

    let variant = sing_box_runtime_output("variant", []);
    if (variant == "extended-compressed")
        install_sing_box_extended(action, true, target_version);
    else if (variant == "extended")
        install_sing_box_extended(action, false, target_version);
    else if (target_version != "")
        install_sing_box_extended(action, false, target_version);
    else if (variant == "tiny")
        install_package_sing_box(action, true);
    else
        install_package_sing_box(action, false);
}

function normalize_component_name(component) {
    component = as_string(component);
    if (component == "sing-box" || component == "singbox")
        return "sing_box";
    if (component == "loghorizon")
        return "loghorizon";
    return component;
}

function annotate_version_items(component, items, current_version, variant_matches) {
    let out = [];
    let idx = 0;
    let cur = trim(as_string(current_version || ""));
    let installed = cur != "" && cur != "not installed" && cur != "unknown";
    let same_variant = variant_matches !== false;

    for (let item in (type(items) == "array" ? items : [])) {
        if (type(item) != "object")
            continue;
        let ver = as_string(item.version || item.tag || "");
        let tag = as_string(item.tag || ver);
        let relation = "install";
        let is_current = false;

        if (installed && same_variant) {
            let cmp = null;
            if (component == "loghorizon") {
                if (helper_success("loghorizon-release-version-valid", [ cur ]) &&
                    helper_success("loghorizon-release-version-valid", [ ver ])) {
                    let c = trim(helper_output("loghorizon-release-version-compare", [ cur, ver ]));
                    if (c == "-1" || c == "0" || c == "1")
                        cmp = int(c);
                }
            }
            else if (component == "sing_box") {
                cmp = compare_versions(normalize_sing_box_ver_local(cur), normalize_sing_box_ver_local(ver));
            }
            else if (component == "zapret" || component == "zapret2") {
                cmp = compare_versions(normalize_zapret_ver_local(cur), normalize_zapret_ver_local(ver));
            }
            else {
                cmp = compare_versions(cur, ver);
            }

            if (cmp == 0) {
                relation = "current";
                is_current = true;
            }
            else if (cmp == -1) {
                relation = "newer";
            }
            else if (cmp == 1) {
                relation = "older";
            }
            else if (cur == ver || cur == tag) {
                relation = "current";
                is_current = true;
            }
            else {
                relation = idx == 0 ? "newer" : "older";
            }
        }

        push(out, {
            version: ver,
            tag,
            release_url: safe_github_release_url(item.release_url || ""),
            published_at: as_string(item.published_at || ""),
            installable: item.installable !== false,
            is_latest: idx == 0,
            is_current,
            relation
        });
        idx++;
    }
    return out;
}

function collect_loghorizon_versions() {
    let parts = split(LOGHORIZON_RELEASE_REPO, "/");
    if (!match(LOGHORIZON_RELEASE_REPO, /^[a-zA-Z0-9][a-zA-Z0-9-]*\/[a-zA-Z0-9][a-zA-Z0-9._-]*$/))
        return { ok: false, rate_limited: false, items: [], source: "none", message: "Invalid release repository" };

    let ext = is_apk() ? "apk" : "ipk";
    let russian = pkg_is_installed("luci-i18n-loghorizon-ru");
    let api = http_get_github_api("https://api.github.com/repos/" + parts[0] + "/" + parts[1] + "/releases?per_page=20");
    if (api.ok && type(api.data) == "array") {
        let items = [];
        for (let rel in api.data) {
            let plan = release_plan(rel, LOGHORIZON_RELEASE_REPO, ext, russian);
            if (!plan)
                continue;
            push(items, {
                version: plan.tag,
                tag: plan.tag,
                release_url: plan.release_url,
                published_at: as_string(rel.published_at || rel.created_at || ""),
                installable: true,
                ext,
                russian,
                plan
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: true, rate_limited: false, items, source: "github_api", message: "" };
    }

    if (api.rate_limited) {
        let atom = fetch_github_atom_releases(parts[0], parts[1]);
        let items = [];
        for (let entry in atom) {
            if (!match(entry.tag, /^[0-9]+[.][0-9]+[.][0-9]+$/))
                continue;
            push(items, {
                version: entry.tag,
                tag: entry.tag,
                release_url: entry.release_url,
                published_at: entry.published_at,
                installable: false
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: length(items) > 0, rate_limited: true, items, source: "github_atom", message: "GitHub API rate limit reached" };
    }

    return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to fetch releases from GitHub" };
}

function collect_sing_box_versions(compressed) {
    let arch_suffix = compressed ? resolve_sing_box_extended_arch_suffix() : "";
    let distrib_arch = compressed ? "" : read_openwrt_release_value("DISTRIB_ARCH");
    let asset_ext = is_apk() ? "apk" : "ipk";
    if ((compressed && arch_suffix == "") || (!compressed && distrib_arch == ""))
        return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to detect router architecture" };

    let api = http_get_github_api("https://api.github.com/repos/shtorm-7/sing-box-extended/releases?per_page=100");
    if (api.ok && type(api.data) == "array") {
        let items = [];
        let want_suffix = compressed ? ("linux-" + arch_suffix + "-compressed.tar.gz") : ("_openwrt_" + distrib_arch + "." + asset_ext);
        for (let rel in api.data) {
            if (type(rel) != "object" || rel.draft === true || rel.prerelease === true)
                continue;
            let tag = as_string(rel.tag_name || "");
            if (!sing_box_extended_tag_is_stable(tag) || !sing_box_tag_within_minor_local(tag, SING_BOX_MAX_SUPPORTED_MINOR))
                continue;
            let asset_name = "";
            let asset_url = "";
            let asset_sha256 = "";
            let asset_size = 0;
            for (let asset in (type(rel.assets) == "array" ? rel.assets : [])) {
                if (type(asset) != "object")
                    continue;
                let name = safe_asset_filename(asset.name || "");
                let url = safe_github_download_url(asset.browser_download_url || "", "shtorm-7", "sing-box-extended");
                if (name == "" || url == "")
                    continue;
                if (compressed) {
                    if (str_ends_with(name, want_suffix)) {
                        asset_name = name;
                        asset_url = url;
                        asset_sha256 = extract_asset_sha256(asset);
                        asset_size = int(asset.size || 0);
                        break;
                    }
                }
                else {
                    if (str_starts_with(name, "sing-box-extended_") && str_ends_with(name, want_suffix)) {
                        asset_name = name;
                        asset_url = url;
                        asset_sha256 = extract_asset_sha256(asset);
                        asset_size = int(asset.size || 0);
                        break;
                    }
                }
            }
            if (asset_url == "")
                continue;
            push(items, {
                version: normalize_sing_box_ver_local(tag),
                tag,
                release_url: safe_github_release_url(rel.html_url || ""),
                published_at: as_string(rel.published_at || rel.created_at || ""),
                installable: true,
                asset_name,
                asset_url,
                sha256: asset_sha256,
                size: asset_size
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: true, rate_limited: false, items, source: "github_api", message: "" };
    }

    if (api.rate_limited) {
        let atom = fetch_github_atom_releases("shtorm-7", "sing-box-extended");
        let items = [];
        for (let entry in atom) {
            if (!sing_box_extended_tag_is_stable(entry.tag) || !sing_box_tag_within_minor_local(entry.tag, SING_BOX_MAX_SUPPORTED_MINOR))
                continue;
            push(items, {
                version: normalize_sing_box_ver_local(entry.tag),
                tag: entry.tag,
                release_url: entry.release_url,
                published_at: entry.published_at,
                installable: false
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: length(items) > 0, rate_limited: true, items, source: "github_atom", message: "GitHub API rate limit reached" };
    }

    return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to fetch sing-box-extended releases" };
}

function collect_zapret_versions(is_v2) {
    let arch = resolve_arch_candidates();
    if (arch == null)
        return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to detect package architecture" };

    let api = http_get_github_api("https://api.github.com/repos/remittor/zapret-openwrt/releases?per_page=30");
    if (api.ok && type(api.data) == "array") {
        let items = [];
        let cands = split(as_string(arch.candidates), " ");
        for (let rel in api.data) {
            if (type(rel) != "object" || rel.draft === true)
                continue;
            let rel_name = as_string(rel.name || "");
            let rel_is_v2 = str_starts_with(rel_name, "zapret2 ");
            if (is_v2 && !rel_is_v2)
                continue;
            if (!is_v2 && rel_is_v2)
                continue;
            let found = null;
            for (let cand in cands) {
                if (cand == "" || found != null)
                    continue;
                for (let asset in (type(rel.assets) == "array" ? rel.assets : [])) {
                    if (type(asset) != "object")
                        continue;
                    let name = safe_asset_filename(asset.name || "");
                    let url = safe_github_download_url(asset.browser_download_url || "", "remittor", "zapret-openwrt");
                    if (name == "" || url == "" || !str_ends_with(name, ".zip"))
                        continue;
                    if (is_v2) {
                        if ((str_starts_with(name, "zapret2_") || str_starts_with(name, "zapret2-")) &&
                            (index(name, "_" + cand + ".zip") >= 0 || index(name, "-" + cand + ".zip") >= 0)) {
                            found = { arch: cand, name, url, sha256: extract_asset_sha256(asset), size: int(asset.size || 0) };
                            break;
                        }
                    }
                    else {
                        if ((str_starts_with(name, "zapret_") || str_starts_with(name, "zapret-")) &&
                            str_ends_with(name, "_" + cand + ".zip")) {
                            found = { arch: cand, name, url, sha256: extract_asset_sha256(asset), size: int(asset.size || 0) };
                            break;
                        }
                    }
                }
            }
            if (!found)
                continue;
            let ver = is_v2
                ? extract_bundle_ver_local(found.name, [ "zapret2_v", "zapret2_", "zapret_v", "zapret_" ])
                : extract_bundle_ver_local(found.name, [ "zapret_v", "zapret_" ]);
            if (ver == "")
                ver = substr(found.name, 0, length(found.name) - 4);
            push(items, {
                version: ver,
                tag: as_string(rel.tag_name || ver),
                release_url: as_string(rel.html_url || ""),
                published_at: as_string(rel.published_at || rel.created_at || ""),
                installable: true,
                arch: found.arch,
                asset_name: found.name,
                asset_url: found.url,
                sha256: found.sha256,
                size: found.size
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: true, rate_limited: false, items, source: "github_api", message: "" };
    }

    if (api.rate_limited) {
        let atom = fetch_github_atom_releases("remittor", "zapret-openwrt");
        let items = [];
        for (let entry in atom) {
            let entry_is_v2 = str_starts_with(entry.title, "zapret2 ") || str_starts_with(entry.tag, "zapret2");
            if (is_v2 && !entry_is_v2)
                continue;
            if (!is_v2 && entry_is_v2)
                continue;
            push(items, {
                version: entry.tag,
                tag: entry.tag,
                release_url: entry.release_url,
                published_at: entry.published_at,
                installable: false
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: length(items) > 0, rate_limited: true, items, source: "github_atom", message: "GitHub API rate limit reached" };
    }

    return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to fetch zapret releases" };
}

function collect_byedpi_versions() {
    let arch = resolve_arch_candidates();
    if (arch == null)
        return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to detect package architecture" };

    let asset_ext = is_apk() ? "apk" : "ipk";
    let series = trim(helper_output("openwrt-release-series", [ "/etc/openwrt_release" ]));
    let api = http_get_github_api("https://api.github.com/repos/DPITrickster/ByeDPI-OpenWrt/releases?per_page=30");
    if (api.ok && type(api.data) == "array") {
        let cands = split(as_string(arch.candidates), " ");
        let primary = [];
        let secondary = [];
        for (let rel in api.data) {
            if (type(rel) != "object" || rel.draft === true || rel.prerelease === true)
                continue;
            let found = null;
            for (let cand in cands) {
                if (cand == "" || found != null)
                    continue;
                for (let asset in (type(rel.assets) == "array" ? rel.assets : [])) {
                    if (type(asset) != "object")
                        continue;
                    let name = safe_asset_filename(asset.name || "");
                    let url = safe_github_download_url(asset.browser_download_url || "", "DPITrickster", "ByeDPI-OpenWrt");
                    if (name == "" || url == "" ||
                        !(str_starts_with(name, "byedpi_") || str_starts_with(name, "byedpi-")) ||
                        !str_ends_with(name, "." + asset_ext) ||
                        (index(name, "_" + cand + "." + asset_ext) < 0 && index(name, "-" + cand + "." + asset_ext) < 0))
                        continue;
                    found = { arch: cand, name, url, sha256: extract_asset_sha256(asset), size: int(asset.size || 0) };
                    break;
                }
            }
            if (!found)
                continue;
            let ver = strip_prefix_and_ext_version(found.name, found.arch, asset_ext);
            let tag = as_string(rel.tag_name || ver);
            let name_str = as_string(rel.name || "");
            let item = {
                version: ver,
                tag,
                release_url: safe_github_release_url(rel.html_url || ""),
                published_at: as_string(rel.published_at || rel.created_at || ""),
                installable: true,
                arch: found.arch,
                asset_name: found.name,
                asset_url: found.url,
                sha256: found.sha256,
                size: found.size
            };
            if (series != "" && (index(tag, series) >= 0 || index(name_str, series) >= 0))
                push(primary, item);
            else
                push(secondary, item);
        }
        let items = [];
        for (let item in primary) {
            push(items, item);
            if (length(items) >= 15)
                break;
        }
        if (length(items) < 15) {
            for (let item in secondary) {
                push(items, item);
                if (length(items) >= 15)
                    break;
            }
        }
        return { ok: true, rate_limited: false, items, source: "github_api", message: "" };
    }

    if (api.rate_limited) {
        let atom = fetch_github_atom_releases("DPITrickster", "ByeDPI-OpenWrt");
        let items = [];
        for (let entry in atom) {
            push(items, {
                version: entry.tag,
                tag: entry.tag,
                release_url: entry.release_url,
                published_at: entry.published_at,
                installable: false
            });
            if (length(items) >= 15)
                break;
        }
        return { ok: length(items) > 0, rate_limited: true, items, source: "github_atom", message: "GitHub API rate limit reached" };
    }

    return { ok: false, rate_limited: false, items: [], source: "none", message: "Failed to fetch ByeDPI releases" };
}

function component_versions(component, option_arg) {
    component = normalize_component_name(component);
    option_arg = trim(as_string(option_arg || ""));
    let force_refresh = false;
    let variant = "";

    for (let tok in split(option_arg, ":")) {
        tok = trim(as_string(tok));
        if (tok == "refresh" || tok == "force")
            force_refresh = true;
        else if (tok != "")
            variant = tok;
    }

    let current_version = "";
    let cache_key = component;
    let compressed = false;
    let variant_matches = true;

    if (component == "loghorizon") {
        current_version = LOGHORIZON_VERSION;
    }
    else if (component == "sing_box") {
        current_version = sing_box_runtime_output("version", []);
        let current_variant = sing_box_runtime_output("variant", []);
        if (variant == "")
            variant = current_variant == "extended-compressed" ? "extended-compressed" : "extended";
        compressed = variant == "extended-compressed";
        variant_matches = current_variant == variant;
        cache_key = compressed ? "sing_box_extended-compressed" : "sing_box_extended";
    }
    else if (component == "zapret") {
        current_version = provider_installed(LIB_DIR + "/providers/zapret/runtime.uc")
            ? provider_package_version(LIB_DIR + "/providers/zapret/runtime.uc") : "";
    }
    else if (component == "zapret2") {
        current_version = provider_installed(LIB_DIR + "/providers/zapret2/runtime.uc")
            ? provider_package_version(LIB_DIR + "/providers/zapret2/runtime.uc") : "";
    }
    else if (component == "byedpi") {
        current_version = provider_installed(LIB_DIR + "/providers/byedpi/runtime.uc")
            ? provider_package_version(LIB_DIR + "/providers/byedpi/runtime.uc") : "";
    }
    else {
        write_json({
            success: false,
            component,
            current_version: "",
            variant: "",
            cached: false,
            rate_limited: false,
            source: "none",
            message: "Unknown component",
            versions: []
        });
        cleanup_tmp_dir();
        exit(1);
    }

    let cached = read_versions_cache(cache_key);
    let now = now_seconds();
    let fetched_at = cached ? int(cached.fetched_at || 0) : 0;
    if (!force_refresh && cached && type(cached.items) == "array" && length(cached.items) > 0 &&
        fetched_at > 0 && now >= fetched_at && now - fetched_at < COMPONENT_VERSIONS_CACHE_TTL) {
        write_json({
            success: true,
            component,
            current_version,
            variant,
            cached: true,
            rate_limited: false,
            source: as_string(cached.source || "cache"),
            message: "",
            versions: annotate_version_items(component, cached.items, current_version, variant_matches)
        });
        cleanup_tmp_dir();
        exit(0);
    }

    let res = null;
    if (component == "loghorizon")
        res = collect_loghorizon_versions();
    else if (component == "sing_box")
        res = collect_sing_box_versions(compressed);
    else if (component == "zapret")
        res = collect_zapret_versions(false);
    else if (component == "zapret2")
        res = collect_zapret_versions(true);
    else if (component == "byedpi")
        res = collect_byedpi_versions();

    if (res && res.ok && !res.rate_limited && length(res.items) > 0) {
        write_versions_cache(cache_key, {
            fetched_at: now,
            component,
            variant,
            source: res.source,
            items: res.items
        });
        write_json({
            success: true,
            component,
            current_version,
            variant,
            cached: false,
            rate_limited: false,
            source: res.source,
            message: "",
            versions: annotate_version_items(component, res.items, current_version, variant_matches)
        });
        cleanup_tmp_dir();
        exit(0);
    }

    if (cached && type(cached.items) == "array" && length(cached.items) > 0) {
        write_json({
            success: true,
            component,
            current_version,
            variant,
            cached: true,
            rate_limited: !!(res && res.rate_limited),
            source: "stale_cache",
            message: (res && res.rate_limited)
                ? "GitHub API rate limit reached; showing cached versions"
                : "Using cached versions",
            versions: annotate_version_items(component, cached.items, current_version, variant_matches)
        });
        cleanup_tmp_dir();
        exit(0);
    }

    if (res && res.ok && length(res.items) > 0) {
        write_json({
            success: true,
            component,
            current_version,
            variant,
            cached: false,
            rate_limited: !!res.rate_limited,
            source: res.source,
            message: as_string(res.message || ""),
            versions: annotate_version_items(component, res.items, current_version, variant_matches)
        });
        cleanup_tmp_dir();
        exit(0);
    }

    write_json({
        success: false,
        component,
        current_version,
        variant,
        cached: false,
        rate_limited: !!(res && res.rate_limited),
        source: res ? as_string(res.source || "none") : "none",
        message: res && as_string(res.message || "") != "" ? as_string(res.message) : "No compatible releases found",
        versions: []
    });
    cleanup_tmp_dir();
    exit(1);
}

function component_action(component, action, target_version) {
    component = normalize_component_name(component);
    action = as_string(action);
    target_version = trim(as_string(target_version || ""));
    if (!acquire_component_lock())
        action_fail(component != "" ? component : "unknown", action != "" ? action : "unknown", "Another component action is already running");
    if (!init_tmp_dir())
        action_fail(component != "" ? component : "unknown", action != "" ? action : "unknown", "Failed to create temporary directory");
    capture_loghorizon_running_state();

    if (component == "loghorizon" && action == "check_update")
        check_loghorizon();
    else if (component == "loghorizon" && action == "install")
        install_loghorizon(target_version);
    else if (component == "sing_box" && (action == "check_update" || action == "install" ||
        action == "install_extended" || action == "install_extended_compressed" ||
        action == "install_tiny" || action == "install_stable"))
        dispatch_sing_box(action, target_version);
    else if (component == "zapret" && (action == "check_update" || action == "install"))
        install_zapret(action, target_version);
    else if (component == "zapret" && action == "remove")
        remove_optional_component("zapret", "zapret", "zapret", LIB_DIR + "/providers/zapret/runtime.uc");
    else if (component == "zapret2" && (action == "check_update" || action == "install"))
        install_zapret2(action, target_version);
    else if (component == "zapret2" && action == "remove")
        remove_optional_component("zapret2", "zapret2", "zapret2", LIB_DIR + "/providers/zapret2/runtime.uc");
    else if (component == "byedpi" && (action == "check_update" || action == "install"))
        install_byedpi(action, target_version);
    else if (component == "byedpi" && action == "remove")
        remove_optional_component("byedpi", "byedpi", "ByeDPI", LIB_DIR + "/providers/byedpi/runtime.uc");
    else
        action_fail(component != "" ? component : "unknown", action != "" ? action : "unknown", "Unknown component action");
}

let mode = ARGV[0] || "";

if (mode == "component-action")
    component_action(ARGV[1], ARGV[2], ARGV[3]);
else if (mode == "component-versions")
    component_versions(ARGV[1], ARGV[2]);
else if (mode == "latest-loghorizon-release-json" || mode == "latest-loghorizon-version" ||
         mode == "loghorizon-release-metadata") {
    let response = latest_loghorizon_release_json();
    let plan = resolve_loghorizon_release(response);
    cleanup_tmp_dir();
    if (!plan)
        exit(1);
    if (mode == "latest-loghorizon-release-json")
        print(response);
    else if (mode == "latest-loghorizon-version")
        print(plan.tag, "\n");
    else
        print(plan.tag, "\t", plan.release_url, "\n");
}
else {
    warn("Usage: components/action.uc <component-action|latest-loghorizon-version|loghorizon-release-metadata> ...\n");
    exit(1);
}
