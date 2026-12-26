#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/loghorizon/files/usr/lib"
BIN="$ROOT/loghorizon/files/usr/bin/loghorizon"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

export PATH="$WORK/bin:$PATH"
export LOGHORIZON_LIB="$LIB"
export LOGHORIZON_RUNTIME_STATE_DIR="$WORK/run"
export LOGHORIZON_SMART_DETECT_FILE="$WORK/etc/smart-detect.json"
export LOGHORIZON_SMART_DETECT_STATE_FILE="$WORK/run/smart-detect-state.json"
export LOGHORIZON_SMART_DETECT_LOCK_DIR="$WORK/run/smart-detect.lock"
export LOGHORIZON_UCI_STATE_FILE="$WORK/uci"
export TMP_RULESET_FOLDER="$WORK/rulesets"
export LOGHORIZON_CLASH_API_URL="http://127.0.0.1:9090"
export LOGHORIZON_SMART_DETECT_PROXY="http://127.0.0.1:4540"
export LOGHORIZON_SMART_DETECT_CANARY_URL="https://canary.test/generate_204"

mkdir -p "$WORK/bin" "$WORK/run" "$WORK/etc" "$WORK/rulesets"

cat >"$WORK/bin/logger" <<'SH'
#!/bin/sh
exit 0
SH

cat >"$WORK/bin/curl" <<'SH'
#!/bin/sh
proxy=0
hdr=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -x) proxy=1; shift 2 ;;
    -D) hdr="$2"; shift 2 ;;
    -H|-w|-o|-m|--connect-timeout|--proto|--proto-redir|--max-redirs|--noproxy) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done

case "$url" in
  */connections)
    cat "$WORK/connections.json"
    exit 0
    ;;
  *canary.test*)
    if [ -f "$WORK/wan_down" ]; then
      printf '000'
      exit 7
    fi
    printf '204'
    exit 0
    ;;
  https://app.lighter.xyz/)
    [ -n "$hdr" ] && printf 'HTTP/2 200 \r\n\r\n' >"$hdr"
    printf '<!doctype html><script src="/assets/app.js"></script>'
    exit 0
    ;;
  https://app.lighter.xyz/assets/app.js)
    [ -n "$hdr" ] && printf 'HTTP/2 200 \r\n\r\n' >"$hdr"
    if [ "$proxy" -eq 0 ]; then
      dd if=/dev/zero bs=1024 count=16 2>/dev/null
      exit 28
    fi
    dd if=/dev/zero bs=1024 count=64 2>/dev/null
    exit 0
    ;;
  https://yoyo.market/*)
    [ -n "$hdr" ] && printf 'HTTP/2 200 \r\n\r\n' >"$hdr"
    if [ "$proxy" -eq 0 ]; then
      dd if=/dev/zero bs=1024 count=15 2>/dev/null
      exit 28
    fi
    dd if=/dev/zero bs=1024 count=64 2>/dev/null
    exit 0
    ;;
  https://ok.example.org/*)
    [ -n "$hdr" ] && printf 'HTTP/2 200 \r\n\r\n' >"$hdr"
    dd if=/dev/zero bs=1024 count=64 2>/dev/null
    exit 0
    ;;
  https://dead.example.org/*)
    exit 28
    ;;
esac
exit 7
SH
chmod +x "$WORK/bin/logger" "$WORK/bin/curl"

# 1. Pure unit tests: normalization, registrable domain, shared hosting, exclusions
cat >"$WORK/unit.uc" <<'UC'
let sd = require("routing.smart_detect");
function eq(a, b, msg) {
    if (a !== b) {
        warn("FAIL ", msg, ": got ", a, " expected ", b, "\n");
        exit(1);
    }
}
eq(sd.normalize_host("App.Lighter.XYZ."), "app.lighter.xyz", "normalize");
eq(sd.normalize_host("188.114.96.0"), null, "reject IPv4");
eq(sd.normalize_host("router.lan"), null, "reject .lan");
eq(sd.normalize_host("bad/path"), null, "reject path");

let r1 = sd.registrable_domain("app.lighter.xyz");
eq(r1.domain, "lighter.xyz", "collapse normal subdomain");
eq(r1.exact, false, "suffix mode");

let r2 = sd.registrable_domain("shop.example.co.uk");
eq(r2.domain, "example.co.uk", "preserve 2-level TLD");

let r3 = sd.registrable_domain("my-app.pages.dev");
eq(r3.domain, "my-app.pages.dev", "do not collapse shared host");
eq(r3.exact, true, "shared host exact");

let excl = sd.collect_exclusion_domains([
    { ".name": "byp", "enabled": "1", "action": "bypass", "domain": "bank.example.com" },
    { ".name": "Main", "enabled": "1", "action": "connection", "domain": "already.org" }
], "Main");
eq(sd.host_is_excluded("bank.example.com", excl), "protected_rule", "bypass protected");
eq(sd.host_is_excluded("sub.already.org", excl), "already_in_target", "already in target");
let r4 = sd.choose_rule_entry("api.example.com", excl);
eq(r4.domain, "api.example.com", "sibling bypass prevents collapse");
eq(r4.exact, true, "sibling bypass forces exact");
UC
ucode -L "$LIB" "$WORK/unit.uc"

# 2. Generator integration: off by default, wired when enabled
cat >"$WORK/fixture-off.json" <<'JSON'
{"settings":{},"section":[
  {".name":"Main","enabled":"1","action":"connection","outbound_json":"{\"type\":\"socks\",\"server\":\"127.0.0.1\",\"server_port\":19001}"}
]}
JSON
ucode -L "$LIB" "$LIB/singbox/generator.uc" generate-config-fixture "$WORK/fixture-off.json" "$WORK/out-off.json" 127.0.0.1 0
jq -e 'all(.route.rule_set[]; .tag != "smart-detect-ruleset")' "$WORK/out-off.json" >/dev/null || fail "disabled must not emit ruleset"

cat >"$WORK/fixture-on.json" <<'JSON'
{"settings":{"smart_detect_enabled":"1","smart_detect_target":"Main"},"section":[
  {".name":"Main","enabled":"1","action":"connection","outbound_json":"{\"type\":\"socks\",\"server\":\"127.0.0.1\",\"server_port\":19001}"}
]}
JSON
ucode -L "$LIB" "$LIB/singbox/generator.uc" generate-config-fixture "$WORK/fixture-on.json" "$WORK/out-on.json" 127.0.0.1 0
jq -e 'any(.route.rule_set[]; .tag == "smart-detect-ruleset")' "$WORK/out-on.json" >/dev/null || fail "missing smart-detect-ruleset"
jq -e 'any(.inbounds[]; .tag == "smart-detect-probe-in" and .listen == "127.0.0.1")' "$WORK/out-on.json" >/dev/null || fail "missing probe inbound"
jq -e 'any(.route.rules[]; .rule_set == "smart-detect-ruleset" and .outbound == "Main-out")' "$WORK/out-on.json" >/dev/null || fail "missing route rule"
jq -e 'any(.dns.rules[]; .rule_set == "smart-detect-ruleset" and .server == "fakeip-server")' "$WORK/out-on.json" >/dev/null || fail "missing dns rule"

# 3. End-to-end tick, WAN canary, SPA probe, suggest/approve, forget, clear
cat >"$WORK/uci" <<EOF
loghorizon.settings=settings
loghorizon.settings.config_path=$WORK/out-on.json
loghorizon.settings.smart_detect_enabled=1
loghorizon.settings.smart_detect_target=Main
loghorizon.settings.smart_detect_mode=auto
loghorizon.Main=section
loghorizon.Main.enabled=1
loghorizon.Main.action=connection
loghorizon.byp=section
loghorizon.byp.enabled=1
loghorizon.byp.action=bypass
loghorizon.byp.domain=direct.only.org
EOF

cat >"$WORK/connections.json" <<'JSON'
{"connections":[
  {"id":"c1","download":15539,"start":"2020-01-01T00:00:00Z","chains":["direct-out"],"metadata":{"network":"tcp","destinationPort":"443","host":"yoyo.market"}},
  {"id":"c2","download":15539,"start":"2020-01-01T00:00:00Z","chains":["direct-out"],"metadata":{"network":"tcp","destinationPort":"443","host":"ok.example.org"}},
  {"id":"c3","download":15539,"start":"2020-01-01T00:00:00Z","chains":["direct-out"],"metadata":{"network":"tcp","destinationPort":"443","host":"direct.only.org"}}
]}
JSON

# WAN down suppresses auto-add
touch "$WORK/wan_down"
export WORK
ucode "$BIN" smart_detect_tick >/dev/null
[ ! -f "$LOGHORIZON_SMART_DETECT_FILE" ] || fail "WAN down must not add domains"
rm -f "$WORK/wan_down"

# Normal tick detects yoyo.market 16KB stall, ignores ok.example.org & protected direct.only.org
tick_out="$(ucode "$BIN" smart_detect_tick)"
printf '%s\n' "$tick_out" | jq -e '.state == "tick_done" and .probed == 2' >/dev/null || fail "unexpected tick output: $tick_out"
jq -e '.rules[0].domain_suffix == ["yoyo.market"]' "$TMP_RULESET_FOLDER/smart-detect-ruleset.json" >/dev/null || fail "ruleset not hot-reloaded with yoyo.market"

# Manual SPA probe catches app.lighter.xyz stalling on /assets/app.js -> collapses to lighter.xyz
probe_out="$(ucode "$BIN" smart_detect_probe app.lighter.xyz)"
printf '%s\n' "$probe_out" | jq -e '.state == "learned" and .domain == "lighter.xyz"' >/dev/null || fail "SPA probe failed: $probe_out"
jq -e '.rules[0].domain_suffix | index("lighter.xyz") != null' "$TMP_RULESET_FOLDER/smart-detect-ruleset.json" >/dev/null || fail "lighter.xyz missing from ruleset"

# Dead host (both direct and proxy fail) must NOT be added
dead_out="$(ucode "$BIN" smart_detect_probe dead.example.org)"
printf '%s\n' "$dead_out" | jq -e '.state == "proxy_failed"' >/dev/null || fail "dead host should return proxy_failed: $dead_out"

# Forget & Clear hot-reload ruleset
ucode "$BIN" smart_detect_forget yoyo.market | jq -e '.state == "removed"' >/dev/null || fail "forget failed"
jq -e '.rules[0].domain_suffix == ["lighter.xyz"]' "$TMP_RULESET_FOLDER/smart-detect-ruleset.json" >/dev/null || fail "yoyo.market still in ruleset"

ucode "$BIN" smart_detect_clear | jq -e '.state == "cleared"' >/dev/null || fail "clear failed"
jq -e '.rules == []' "$TMP_RULESET_FOLDER/smart-detect-ruleset.json" >/dev/null || fail "clear did not empty ruleset"

printf 'smart detect 16KB checks passed\n'
