#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT_DIR/loghorizon/files/usr/lib"
SELF_HEAL="$LIB/service/self_heal.uc"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

# 1. Verify write_file_if_changed skips identical NAND writes and updates changed bytes
cat >"$W/test_nand.uc" <<'UC'
let common = require("core.common");
let fs = require("fs");
let p = ARGV[0];

let r1 = common.write_file_if_changed(p, "alpha\n");
if (!r1.ok || !r1.written) exit(1);
let ino1 = fs.stat(p).inode;

let r2 = common.write_file_if_changed(p, "alpha\n");
if (!r2.ok || r2.written) exit(2);
if (fs.stat(p).inode !== ino1) exit(3);

let r3 = common.write_file_if_changed(p, "beta\n");
if (!r3.ok || !r3.written) exit(4);
if (fs.readfile(p) !== "beta\n") exit(5);

if (common.is_flash_path("/tmp/sing-box/config.json")) exit(6);
if (common.is_flash_path("/var/run/loghorizon/state.json")) exit(7);
if (!common.is_flash_path("/etc/sing-box/config.json")) exit(8);
UC
ucode -L "$LIB" "$W/test_nand.uc" "$W/test.conf"

# 2. Verify Self-Heal planner: WAN-down suppression, manual_stop suppression, observe mode,
#    safe_auto tick cap (2), exponential backoff (30 -> 90 -> 300 -> 900), and 2/h flash write budget
plan_case() {
  local obs="$1"
  local st="$2"
  printf '%s\n' "$obs" >"$W/obs.json"
  printf '%s\n' "$st" >"$W/st.json"
  ucode -L "$LIB" "$SELF_HEAL" plan-fixture "$W/obs.json" "$W/st.json"
}

empty_st='{"actions_10m":[],"flash_writes_1h":[],"backoffs":{},"history":[]}'

out_wan="$(plan_case '{"now":10000,"mode":"safe_auto","wan_ok":false,"core_running":false,"nft_table_present":false}' "$empty_st")"
out_stop="$(plan_case '{"now":10000,"mode":"safe_auto","manual_stop":true,"wan_ok":true,"core_running":false}' "$empty_st")"
out_obs="$(plan_case '{"now":10000,"mode":"observe","wan_ok":true,"core_running":false,"nft_table_present":false}' "$empty_st")"
out_auto="$(plan_case '{"now":10000,"mode":"safe_auto","wan_ok":true,"core_running":false,"nft_table_present":false,"offload_guard_missing":true}' "$empty_st")"
out_flash_cap="$(plan_case '{"now":10000,"mode":"safe_auto","wan_ok":true,"core_running":true,"nft_table_present":false,"offload_guard_missing":true,"local_dns_failed":true}' '{"actions_10m":[9900,9950],"flash_writes_1h":[8000,9000],"backoffs":{},"history":[]}')"
out_backoff="$(plan_case '{"now":10000,"mode":"safe_auto","wan_ok":true,"core_running":false}' '{"actions_10m":[],"flash_writes_1h":[],"backoffs":{"restart_sing_box":{"consecutive_failures":2,"next_allowed_ts":10050,"last_attempt_ts":9960}},"history":[]}')"

node - "$out_wan" "$out_stop" "$out_obs" "$out_auto" "$out_flash_cap" "$out_backoff" <<'JS'
const assert = require('node:assert/strict');
const [wan, stop, obs, auto, flashCap, backoff] = process.argv.slice(2).map(JSON.parse);

assert.equal(wan.suppressed, 'wan_down');
assert.equal(wan.actions.length, 0);

assert.equal(stop.suppressed, 'manual_stop');
assert.equal(stop.actions.length, 0);

assert.equal(obs.mode, 'observe');
assert.equal(obs.actions.length, 0);
assert.equal(obs.skipped.length, 2);

// Max 2 actions per tick: restart_sing_box + rebuild_nft scheduled; 3rd skipped by tick_limit_reached
assert.deepEqual(auto.actions.map((a) => a.action), ['restart_sing_box', 'rebuild_nft']);
assert.equal(auto.skipped[0].action, 'sync_offload_guard');
assert.equal(auto.skipped[0].reason, 'tick_limit_reached');

// Flash budget 2/h exhausted: RAM rebuild_nft still allowed, flash actions blocked
assert.deepEqual(flashCap.actions.map((a) => a.action), ['rebuild_nft']);
assert(flashCap.skipped.some((s) => s.action === 'sync_offload_guard' && s.reason === 'flash_writes_1h_budget_exhausted'));
assert(flashCap.skipped.some((s) => s.action === 'reapply_dns' && s.reason === 'flash_writes_1h_budget_exhausted'));

// Active backoff suppresses action with remaining retry_in
assert.equal(backoff.actions.length, 0);
assert.equal(backoff.skipped[0].reason, 'backoff_active');
assert.equal(backoff.skipped[0].retry_in, 50);
JS

# 3. Verify exponential backoff ladder 30 -> 90 -> 300 -> 900 -> 900
cat >"$W/test_backoff.uc" <<'UC'
let sh = require("service.self_heal");
if (sh.backoff_seconds(1) !== 30) exit(1);
if (sh.backoff_seconds(2) !== 90) exit(2);
if (sh.backoff_seconds(3) !== 300) exit(3);
if (sh.backoff_seconds(4) !== 900) exit(4);
if (sh.backoff_seconds(9) !== 900) exit(5);
UC
ucode -L "$LIB" "$W/test_backoff.uc"

printf 'Self-Heal and NAND protection checks passed\n'
