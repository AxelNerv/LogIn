#!/usr/bin/env bash
# No network, init scripts, real UCI, or OpenWrt installation required.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export W PATH="$W/bin:$PATH" LOGHORIZON_LIB="$W/lib" LOGHORIZON_RUNTIME_STATE_DIR="$W/run"
export LOGHORIZON_RECOVERY_DIR="$W/persistent" LOGHORIZON_CONFIG_FILE="$W/etc/loghorizon"
export LOGHORIZON_DHCP_FILE="$W/etc/dhcp" LOGHORIZON_SING_BOX_UCI_FILE="$W/etc/sing-box"
export LOGHORIZON_CRONTAB_FILE="$W/etc/root" LOGHORIZON_INTERNAL_CONFIG_TRIGGER_GUARD="$W/guard"
export LOGHORIZON_RELOAD_LOCK_DIR="$W/reload.lock" LOGHORIZON_PERSISTENT_SUBSCRIPTION_CACHE_DIR="$W/sub-cache"
export LOGHORIZON_UI_ACTION_TRACKED=1 TMP_SING_BOX_FOLDER="$W/tmp" DNSMASQ_INIT="$W/bin/dnsmasq"
export LOGHORIZON_UCI_STATE_FILE="$W/uci" LOGHORIZON_LIST_UPDATE_PID_FILE="$W/list.pid"
mkdir -p "$W"/{bin,run,etc,lib/{service,config,nft,singbox,server,subscription,dns,components,providers/{zapret,zapret2,byedpi}},tmp/rulesets}
lib="$ROOT/loghorizon/files/usr/lib"
export REAL_RM="$(command -v rm)" REAL_LIB="$lib" REAL_CP="$(command -v cp)" REAL_DF="$(command -v df)"
cp -R "$lib/core" "$W/lib/"
cp "$lib/service/"*.uc "$W/lib/service/"
sed -i "s|/etc/init.d/sing-box|$W/bin/sing-box|g" "$W/lib/service/lifecycle.uc"
printf 'loghorizon.settings.config_path=%s\nsing-box.main.conffile=%s\n' "$W/etc/config.json" "$W/etc/config.json" >"$W/uci"

cat >"$W/bin/nft" <<'SH'
#!/bin/sh
case "$*" in
  'list tables') if [ -f "$W/table" ]; then echo "table inet LogHorizonTable"; fi;;
  'delete table inet LogHorizonTable') rm -f "$W/table";;
  *'list table inet LogHorizonTable')
    [ "$FAIL" != dump ] || exit 1
    cat "$W/table";;
  *'-c -f '*) [ "$FAIL" != invalid_dump ];;
  '-f '*)
    grep '^table inet ' "$2" >"$W/table" || rm -f "$W/table"
    echo restore-table >>"$W/events";;
  *) exit 44;;
esac
SH
cat >"$W/bin/df" <<'SH'
#!/bin/sh
if [ "$FAIL" = space ]; then
  printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nfake 99 99 0 100%% /\n'
else
  "$REAL_DF" "$@"
fi
SH
cat >"$W/bin/cp" <<'SH'
#!/bin/sh
case "$*" in *"$W/etc/config.json"*) [ "$FAIL" != copy ] || exit 1;; esac
"$REAL_CP" "$@"
SH
cat >"$W/bin/rm" <<'SH'
#!/bin/sh
if [ "$2" = "$W/run/safety/retired" ] && [ -f "$W/fail-retire" ]; then
    "$REAL_RM" "$W/fail-retire"
    exit 1
fi
exec "$REAL_RM" "$@"
SH
cat >"$W/bin/dnsmasq" <<'SH'
#!/bin/sh
echo "dnsmasq $1 $(cat "$W/etc/dhcp")" >>"$W/events"
[ "$FAIL" != recovery ]
SH
printf '#!/bin/sh\nexit 0\n' >"$W/bin/logger"
printf '#!/bin/sh\nexit 0\n' >"$W/bin/crontab"
cat >"$W/bin/sing-box" <<'SH'
#!/bin/sh
case "$1" in
  start) cat "$W/etc/config.json" >"$W/process";;
  stop) rm -f "$W/process";;
  *) exit 44;;
esac
SH
printf '#!/bin/sh\nexit 0\n' >"$W/bin/ip"
chmod +x "$W/bin/"*

# Only replace the external service boundary. The orchestration, snapshot
# handling, deadline, history, filesystem and command wrappers are real.
cat >"$W/mock.uc" <<'UC'
let fs = require("fs"), w = getenv("W"), op = ARGV[0], fail = getenv("FAIL");
let target = fs.readfile(w + "/etc/loghorizon") || "";
let version = index(target, "new-secret") >= 0 ? "new" : "old";
function event(text) {
    let f = fs.open(w + "/events", "a");
    f.write(text + "\n");
    f.close();
}
function update(path) {
    event(op + " " + version);
    fs.writefile(w + path, version + "\n");
    if (fail == op && version == "new")
        exit(23);
}
switch (op) {
case "acquire-runtime-dir-lock":
case "release-runtime-dir-lock":
    let lib = getenv("REAL_LIB");
    exit(system([ "ucode", "-L", lib, lib + "/service/state.uc", ...ARGV ]));
case "has-managed-state":
case "runtime-cache-needs-rebuild":
case "has-list-update-sources":
case "has-nft-list-update-sources":
    exit(1);
case "write-current-reload-state-clean":
case "capture-reload-state":
    fs.writefile(ARGV[1], version + "\n");
    break;
case "write-captured-reload-state":
    fs.writefile(ARGV[1], version + "\n");
    if (ARGV[5] == "1" && fail == "publish") exit(24);
    break;
case "plan-state-files":
    for (let k in ["has_work","needs_nft_rebuild","needs_sing_box_reload","needs_zapret_restart",
        "needs_dnsmasq_configure","needs_cron_refresh","needs_list_update"])
        print(k, "\t1\n");
    break;
case "nft-rebuild-runtime-from-uci":
    update("/table");
    fs.writefile(w + "/table", "table inet LogHorizonTable { # " + version + "\n");
    break;
case "configure-service":
    update("/etc/sing-box");
    break;
case "init-config":
    update("/tmp/rulesets/current");
    if (version == "new") fs.writefile(w + "/tmp/rulesets/added", "stale");
    else fs.unlink(w + "/tmp/rulesets/added");
    update("/etc/config.json");
    break;
case "reload-sing-box-runtime":
    update("/process");
    break;
case "configure":
    update("/etc/dhcp");
    if (fail == "hang" && version == "new")
        system([ "sh", "-c", 'trap "" TERM; echo $$ >"$W/descendant"; sleep 6; echo late >"$W/late"' ]);
    break;
case "refresh-cron-from-uci":
    update("/etc/root");
    break;
case "start-runtime":
case "stop-runtime":
case "list-update":
case "ensure-tproxy-route-rule":
    event(op + " " + version);
    if (op == fail && version == "new") exit(25);
    if (op == "start-runtime" && fail == "ready" && version == "new")
        fs.writefile(w + "/unhealthy", "1");
    break;
case "loghorizon-running":
    if (!fs.stat(w + "/process")) exit(1);
    if (version == "new" && fs.stat(w + "/unhealthy")) exit(1);
    break;
case "validate-runtime":
    if (fail == "validate") exit(1);
    break;
}
UC
for name in service/{state,reload} config/validator nft/apply server/service dns/apply singbox/{runtime,priority,dns_failover} \
    components/updates subscription/cache providers/{zapret,zapret2,byedpi}/runtime diagnostics/runtime; do
    mkdir -p "$W/lib/$(dirname "$name")"
    cp "$W/mock.uc" "$W/lib/$name.uc"
done
lifecycle() { ucode -L "$W/lib" "$W/lib/service/lifecycle.uc" "$@"; }
safe() { ucode "$ROOT/loghorizon/files/usr/bin/loghorizon-safe" "$@"; }
fail() { echo "FAIL $*" >&2; cat "$W/events" >&2; exit 1; }
candidate() { printf "config settings 'settings'\n option password '%s-secret'\n" "$1" >"$W/etc/loghorizon"; }
old_runtime() {
    local f
    for f in etc/config.json etc/dhcp etc/sing-box etc/root tmp/rulesets/current process run/reload-state; do
        [[ "$(cat "$W/$f")" == old ]] || fail "$FAIL left $f changed"
    done
    grep -q '# old' "$W/table" || fail "$FAIL left nft changed"
    [[ ! -e "$W/tmp/rulesets/added" ]] || fail "stale rule"
}
export FAIL=""
candidate new
echo old >"$W/etc/dhcp"
: >"$W/events"
if safe arm >/dev/null; then fail "armed without known good"; fi
FAIL=configure
if lifecycle start; then fail "cold startup partial failure"; fi
for f in etc/config.json etc/sing-box etc/root tmp/rulesets/current process run/reload-state table; do
    [[ ! -e "$W/$f" ]] || fail "cold failure created $f"
done
[[ $(cat "$W/etc/dhcp") == old ]] || fail "cold failure changed DNS"
[[ ! -e "$W/persistent/known-good" ]] || fail "failed start promoted"
FAIL=""
candidate old
lifecycle start || fail "cold startup"
old_runtime
echo 'cold startup passed'
lifecycle reload || fail "initial successful apply"
sleep 0.1
candidate new
for FAIL in space copy dump invalid_dump; do
    : >"$W/events"
    if lifecycle reload; then fail "$FAIL must block apply"; fi
    [[ ! -s "$W/events" ]] || fail "$FAIL mutated runtime before backup"
    old_runtime
done

for FAIL in nft-rebuild-runtime-from-uci init-config reload-sing-box-runtime start-runtime configure refresh-cron-from-uci publish ready; do
    candidate new
    : >"$W/events"
    if lifecycle reload; then fail "$FAIL must fail"; fi
    rm -f "$W/unhealthy"
    old_runtime
    grep -q old-secret "$W/etc/loghorizon" || fail "$FAIL lost known-good UCI"
    if [[ "$FAIL" == configure ]]; then grep -q 'dnsmasq restart old' "$W/events" || fail "DNS not restarted"; fi
    if grep -q list-update "$W/events"; then fail "premature background update"; fi
done
echo 'transaction failures passed'
export FAIL=""
field() { python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
expect_error() {
    local error="$1" data
    shift
    if data=$(safe "$@"); then fail "$* unexpectedly succeeded"; fi
    [[ $(field error <<<"$data") == "$error" ]] || fail "$* returned $data"
}

jump_to_deadline() {
    python3 - "$W/run/safety/active/manifest" <<'PY'
import json, pathlib, sys
p=pathlib.Path(sys.argv[1])
d=json.loads(p.read_text())
d['deadline']=1
q=p.with_suffix(".jump")
q.write_text(json.dumps(d))
q.replace(p)
PY
}

# Fault at the final ACTIVE -> retired transition after a successful trial.
candidate new
id=$(safe test | field id)
touch "$W/fail-retire"
expect_error commit_failed confirm "$id"
old_runtime
grep -q old-secret "$W/persistent/known-good" || fail "failed confirm promoted candidate"
safe restore >/dev/null || fail "restore after failed promotion"
old_runtime
echo 'known-good survives retirement failure'

# Simulate a recycled PID while keeping the session and group identical.
setsid ucode -L "$W/lib" -e '
    let tx = require("service.transaction"), owner = {};
    if (!tx.bind_apply(owner) || !tx.owner_alive(owner) || tx.remaining(owner) != 120)
        exit(1);
    owner.owner_start = "0";
    if (tx.owner_alive(owner))
        exit(1);
' || fail "stale PID accepted"

# Both entry points must bound application itself, including a TERM-resistant
# grandchild. An unrelated process in the calling session must survive.
for how in armed direct; do
    args=(test)
    if [[ $how == armed ]]; then args+=("$(safe arm | field id)"); fi
    candidate new
    rm -f "$W/descendant"
    sleep 12 & unrelated=$!
    FAIL=hang safe "${args[@]}" >"$W/hung-response" & client=$!
    for ((i=0;i<60;i++)); do
        [[ -s "$W/descendant" ]] && break
        sleep 0.05
    done
    [[ -s "$W/descendant" ]] || fail "did not reach DNS"
    child=$(cat "$W/descendant")
    jump_to_deadline
    for ((i=0;i<75;i++)); do
        [[ ! -d "$W/run/safety/active" && ! -d "$W/reload.lock" ]] && break
        sleep 0.05
    done
    kill -0 "$unrelated" || fail "unrelated process killed"
    kill "$unrelated"
    wait "$unrelated" || :
    if wait "$client"; then fail "hung apply was accepted"; fi
    [[ $(field error <"$W/hung-response") == apply_timeout ]] || fail "missing timeout JSON"
    [[ ! -e "$W/run/safety/active" && ! -e "$W/late" ]] || fail "hung apply not recovered"
    [[ ! -e "/proc/$child/stat" || $(awk '{print $3}' "/proc/$child/stat") == Z ]] || fail "descendant survived"
    old_runtime
done
echo 'hung trial and process isolation passed'

# Simulate volatile storage loss after commit, before a client can confirm.
# A new lifecycle process must consume the persistent marker before startup.
candidate old
safe arm >/dev/null
candidate new
mv "$W/run/safety" "$W/pre-reboot"
mv "$W/reload.lock" "$W/pre-reboot-lock"
lifecycle reload || fail "reboot recovery"
grep -q old-secret "$W/etc/loghorizon" || fail "unconfirmed boot config"
old_runtime
sleep 0.1

candidate old
: >"$W/events"
id=$(safe arm | field id)
candidate new
jump_to_deadline
for ((i=0;i<50;i++)); do
    [[ ! -d "$W/run/safety/active" && ! -d "$W/reload.lock" ]] && break
    sleep 0.1
done
[[ ! -d "$W/run/safety/active" ]] || fail "orphaned prepare"
grep -q old-secret "$W/etc/loghorizon" || fail "client left between commit and test"
old_runtime

arm=$(safe arm) || fail "arm $arm"
id=$(field id <<<"$arm")
[[ -n "$id" && $(field armed <<<"$arm") == True ]] || fail "arm state"
if ucode -L "$lib" "$lib/service/state.uc" acquire-runtime-dir-lock "$W/reload.lock" "$$"; then
    fail "arm allowed parallel publisher"
fi
candidate new # emulate rpcd uci.commit(loghorizon) after uci.save()
lifecycle reload on_config_change || fail "config trigger must be absorbed"
[[ ! -s "$W/events" ]] || fail "config trigger escaped arm"
expect_error stale_id test wrong
data=$(safe test "$id") || fail "apply committed candidate $data"
[[ $(field pending <<<"$data") == True && $(field armed <<<"$data") == False ]] || fail "trial state"
[[ $(field id <<<"$data") == "$id" ]] || fail "trial changed id"
if ucode -L "$lib" "$lib/service/state.uc" acquire-runtime-dir-lock "$W/reload.lock" "$$"; then
    fail "trial allowed parallel publisher"
fi
safe rollback "$id" >/dev/null || fail "armed rollback"
[[ ! -e "$W/reload.lock" ]] || fail "rollback leaked publisher lock"
old_runtime

id=$(safe arm | field id)
candidate new
safe rollback "$id" >/dev/null || fail "commit cancelled"
grep -q old-secret "$W/etc/loghorizon" || fail "cancel left committed candidate"
old_runtime
id=$(safe arm | field id)
candidate new
export FAIL=configure
expect_error apply_failed test "$id"
export FAIL=""
old_runtime
grep -q old-secret "$W/etc/loghorizon" || fail "failed trial left committed candidate"
id=$(safe arm | field id)
candidate new
export FAIL=validate
expect_error apply_failed test "$id"
export FAIL=""
old_runtime
grep -q old-secret "$W/etc/loghorizon" || fail "invalid candidate survived"
echo 'arm before session commit passed'

candidate new
: >"$W/events"
data=$(safe test) || fail "trial start $data"
id=$(field id <<<"$data")
[[ -n "$id" && $(field pending <<<"$data") == True ]] || fail "missing pending id $data"
remaining=$(field remaining <<<"$data")
(( remaining >= 118 && remaining <= 120 )) || fail "not a 120s trial"
expect_error stale_id confirm wrong
expect_error stale_id rollback "${id}x"
expect_error invalid_arguments confirm
if lifecycle reload; then fail "overlapping reload"; fi
if grep -q list-update "$W/events"; then fail "remote update before confirmation"; fi
safe rollback "$id" >/dev/null || fail "manual rollback"
old_runtime
expect_error no_trial confirm "$id"
candidate new
id=$(safe test | field id)
candidate old
expect_error config_changed confirm "$id"
old_runtime

candidate new
data=$(safe test) || fail "second trial $data"
id=$(field id <<<"$data")
safe confirm "$id" >/dev/null || fail "confirmation"
sleep 0.1
grep -q 'list-update new' "$W/events" || fail "deferred list update not launched"
[[ $(safe status | field pending) == False ]] || fail "still pending"
[[ $(stat -c %a "$W/persistent/known-good") == 600 ]] || fail "known-good permissions"
[[ $(stat -c %a "$W/run/safety") == 700 ]] || fail "snapshot permissions"
candidate old
rm "$W/etc/loghorizon" "$W/etc/sing-box"
safe restore >/dev/null || fail "emergency restore"
grep -q new-secret "$W/etc/loghorizon" || fail "wrong restored config"
[[ $(cat "$W/process") == new ]] || fail "emergency restore didn't apply"
history=$(safe history)
[[ $history != *secret* ]] || fail "unmasked history"
read -r first last < <(python3 -c '
import json,sys
entries=json.load(sys.stdin)["history"]
assert len(entries)<=12 and entries[0]["action"]=="restore"
print(entries[0]["id"],next(e["id"] for e in entries if e["result"]=="confirmed"))
' <<<"$history")
[[ -n "$last" ]] || fail "history missing confirmation"
expect_error unknown_version diff "$first" ../known-good
candidate old
lifecycle reload || fail "restore baseline"
newest=$(safe history | python3 -c 'import json,sys; print(json.load(sys.stdin)["history"][0]["id"])')
diff=$(safe diff "$newest" "$last")
[[ $diff != *secret* ]] || fail "unmasked diff"
python3 -c 'import json,sys; assert json.load(sys.stdin)["diff"] == {"added":0,"removed":0,"changed":1}' <<<"$diff"
echo 'confirmation, history and emergency restore passed'

candidate new
data=$(safe test)
id=$(field id <<<"$data")
export FAIL=recovery
expect_error rollback_failed rollback "$id"
[[ $(safe status | field recovery_required) == True ]] || fail "lost failed rollback"
export FAIL=""
safe restore >/dev/null || fail "retry recovery"
old_runtime

candidate new
data=$(safe test)
id=$(field id <<<"$data")
# Discard the original client and leave the actual watchdog running. By
# default jump to its deadline, with a real two-minute run available for CI.
if [[ "${REAL_TIMER:-0}" == 0 ]]; then
    jump_to_deadline
fi
limit=50
if [[ "${REAL_TIMER:-0}" == 1 ]]; then limit=1300; fi
for ((i=0;i<limit;i++)); do
    [[ -d "$W/run/safety/active" || -d "$W/reload.lock" ]] || break
    sleep 0.1
done
[[ ! -d "$W/run/safety/active" ]] || fail "watchdog didn't roll back"
old_runtime
[[ "$(safe history | python3 -c 'import json,sys; print(json.load(sys.stdin)["history"][0]["result"])')" == expired ]] || fail "no timeout history"
[[ ! -e "$W/reload.lock" ]] || fail "timeout leaked publisher lock"
echo 'rollback retry and detached timer passed'
