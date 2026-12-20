#!/bin/sh
# Exercise the updater's pre-stop decisions without real package or init commands.
set -eu
# An inherited setting must not bypass the migration gate.
export LOGHORIZON_SING_BOX_MAX_SUPPORTED_MINOR=1.14
if [ "$#" -gt 0 ]; then lib=$1
else lib=$(cd "$(dirname "$0")/../loghorizon/files/usr/lib" && pwd)
fi
action=$lib/components/action.uc
test -r "$action"
work=$(mktemp -d)
trap 'rm -f "$work/test.uc" "$work/control" "$work/control.tar.gz" "$work/extended.ipk"; rmdir "$work"' EXIT
cat > "$work/test.uc" <<'UC'
let fs = require("fs");
const LIB_DIR = ARGV[0];
let constants = require("core.constants");
let refreshed = false;
function is_apk() { return false; }
function installed_package_version(name) { return "1.13.17-r1"; }
function available_package_version(name) { return refreshed ? ARGV[4] : ARGV[3]; }
function sing_box_runtime_output(mode) { return ""; }
function sing_box_runtime_success(mode) { return mode == "is-tiny"; }
function pkg_list_update_command() { return "simulated"; }
function run_logged(label, command) { refreshed = true; return true; }
function action_fail(component, action, msg, current, latest) {
    if (latest) exit(3);
    print("blocked"); exit(0);
}
function check_success() { print("offered"); exit(0); }
function snapshot_sing_box_config() {}
function stop_loghorizon_before_sing_box_change() {
    if (ARGV[5] == null) { print("eligible"); exit(0); }
}
function file_exists() { return false; }
function replace_sing_box_package_variant() { return true; }
function read_sing_box_binary_version() { return ARGV[5]; }
function accepts_sing_box_config() { return ARGV[6] == "valid"; }
function fail_package_sing_box_install() { print("rollback"); exit(0); }
function write_sing_box_variant_state() { print("activated"); exit(0); }
function updates_log() {}
function file_nonempty(name) { return name == "backup"; }
function restore_sing_box_backup(name) { print("local"); return true; }
function restore_sing_box_package_variant() { print("network"); return false; }
UC
# Import only the functions under test. All mutation points are stubs.
awk '
/^const SING_BOX_MAX_SUPPORTED_MINOR = / {print}
/^function (as_string|shell_quote|command_from_args|command_status|command_success|command_output|module_command|module_output|module_success|helper_output|helper_success|normalize_sing_box_version|sing_box_version_supported|extended_package_matches_release|restore_sing_box_install_backup|require_supported_package_version)\(/ {copy=1}
/^function install_package_sing_box\(/ {copy=1}
copy {print}
copy && /^}/ {copy=0}
' "$action" >> "$work/test.uc"
cat >> "$work/test.uc" <<'UC'
if (ARGV[1] == "rollback")
    restore_sing_box_install_backup(ARGV[2], "backup");
else if (ARGV[1] == "ipk")
    print(extended_package_matches_release(ARGV[2], ARGV[3]) ? "accepted" : "blocked");
else
    install_package_sing_box(ARGV[1], ARGV[2] == "tiny");
UC
count=0
expect() {
    expected=$1
    shift
    actual=$(ucode -L "$lib" "$work/test.uc" "$lib" "$@")
    if [ "$actual" != "$expected" ]; then
        echo "FAIL $* expected $expected got $actual" >&2
        exit 1
    fi
    count=$((count+1))
}
for variant in stable tiny; do
    expect blocked check_update "$variant" 1.14.3-r1
    expect offered check_update "$variant" 1.13.18-r1
    expect eligible install "$variant" '' 1.13.18-r1
    expect rollback install "$variant" '' 1.13.18-r1 1.14.3 valid
    expect rollback install "$variant" '' 1.13.18-r1 1.13.18 invalid
    expect activated install "$variant" '' 1.13.18-r1 1.13.18 valid
    for new in 1.14.3-r1 2.0.0 1.014.0 '' 1.13garbage; do
        expect blocked install "$variant" 1.13.17-r1 "$new"
    done
done
for variant in stable tiny extended extended-compressed; do
    expect local rollback "$variant"
done
build_ipk() {
    printf 'Package: %s\nVersion: %s\n' "$1" "$2" > "$work/control"
    (cd "$work" && tar -czf control.tar.gz ./control && tar -czf extended.ipk control.tar.gz)
}
tag=v1.13.18-extended-2.6.5
build_ipk sing-box-extended '1.13.18~extended~2.6.5'
expect accepted ipk "$work/extended.ipk" "$tag"
expect blocked ipk "$work/extended.ipk" v1.13.17-extended-2.6.4
build_ipk sing-box-extended '1.14.3~extended~2.7.3'
expect blocked ipk "$work/extended.ipk" "$tag"
expect blocked ipk "$work/extended.ipk" v1.14.3-extended-2.7.3
build_ipk other '1.13.18~extended~2.6.5'
expect blocked ipk "$work/extended.ipk" "$tag"
expect blocked ipk "$work/control" "$tag"
if [ "$#" -gt 1 ]; then expect accepted ipk "$2" "$tag"; fi
echo "OK sing-box update guard ($count checks)"
