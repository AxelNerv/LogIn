#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT_DIR/loghorizon/files/usr/lib"
GUARD_UC="$LIB/diagnostics/route_guard.uc"
GEN_UC="$LIB/singbox/generator.uc"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

# 1. Route Guard detects wide catchall, fully_routed, domain, CIDR, and duplicate community conflicts
cat >"$W/conflicts.json" <<'JSON'
[
  {
    ".name": "upper_vpn",
    "enabled": "1",
    "action": "outbound",
    "domain_suffix": ["google.com"],
    "ip_cidr": ["188.114.96.0/22"],
    "community_lists": ["youtube"],
    "fully_routed_ips": ["192.168.9.10/32"]
  },
  {
    ".name": "lower_bypass",
    "enabled": "1",
    "action": "bypass",
    "domain": ["mail.google.com"],
    "ip_cidr": ["188.114.96.5/32"],
    "community_lists": ["youtube"],
    "source_ip_cidr": ["192.168.9.10/32"]
  },
  {
    ".name": "catchall_block",
    "enabled": "1",
    "action": "block",
    "ip_cidr": ["0.0.0.0/0"]
  },
  {
    ".name": "unreachable_vpn",
    "enabled": "1",
    "action": "outbound",
    "domain_suffix": ["example.org"]
  }
]
JSON

out_conflicts="$(ucode -L "$LIB" "$GUARD_UC" check-fixture "$W/conflicts.json")"

# Clean non-overlapping device rules must produce 0 findings
cat >"$W/clean.json" <<'JSON'
[
  {
    ".name": "pc_vpn",
    "enabled": "1",
    "action": "outbound",
    "source_ip_cidr": ["192.168.9.10/32"],
    "domain_suffix": ["youtube.com"]
  },
  {
    ".name": "tv_bypass",
    "enabled": "1",
    "action": "bypass",
    "source_ip_cidr": ["192.168.9.20/32"],
    "domain_suffix": ["youtube.com"]
  }
]
JSON

out_clean="$(ucode -L "$LIB" "$GUARD_UC" check-fixture "$W/clean.json")"

# Broad UDP DPI + missing Discord TCP warning check
cat >"$W/discord_udp_only.json" <<'JSON'
[
  {
    ".name": "discord_voice",
    "label": "Discord голос",
    "enabled": "1",
    "action": "zapret",
    "domain_ip_lists": ["/etc/loghorizon/lists/discord-subnets.txt"],
    "ports": ["19294-19344", "50000-65535"],
    "nfqws_opt": "--filter-udp=19294-19344,50000-65535 --dpi-desync=fake --dpi-desync-any-protocol=1"
  }
]
JSON

out_discord_udp="$(ucode -L "$LIB" "$GUARD_UC" check-fixture "$W/discord_udp_only.json")"

node - "$out_conflicts" "$out_clean" "$out_discord_udp" <<'JS'
const assert = require('node:assert/strict');
const rep = JSON.parse(process.argv[2]);
const clean = JSON.parse(process.argv[3]);
const discUdp = JSON.parse(process.argv[4]);

const codes = new Set(rep.findings.map((f) => f.code));
for (const expected of [
  'fully_routed_shadows_lower',
  'domain_shadowed',
  'cidr_shadowed',
  'duplicate_community_list',
  'wide_catchall_blocks_below',
]) {
  assert(codes.has(expected), 'missing finding: ' + expected);
}
assert(rep.errors >= 1, 'wide_catchall must raise an error');
assert.equal(clean.count, 0, 'disjoint devices must not produce false conflicts');
const discCodes = new Set(discUdp.findings.map((f) => f.code));
assert(discCodes.has('broad_udp_dpi_subnets'), 'missing broad_udp_dpi_subnets warning');
assert(discCodes.has('discord_tcp_unprotected'), 'missing discord_tcp_unprotected warning');
JS

# 2. singbox/generator.uc emits default_mode="rule" and 0 ms clash_mode direct/global rules
export TMP_RULESET_FOLDER="$W/rulesets"
export LOGHORIZON_PERSISTENT_RULESET_FOLDER="$W/persistent"
mkdir -p "$TMP_RULESET_FOLDER" "$LOGHORIZON_PERSISTENT_RULESET_FOLDER" "$W/out.json.section-cache"

cat >"$W/gen.json" <<'JSON'
{
  "settings": { "dns_server": "1.1.1.1" },
  "section": [
    {
      ".type": "section",
      ".name": "Main",
      "enabled": "1",
      "action": "outbound",
      "outbound_json": "{\"type\":\"direct\"}",
      "domain_suffix": ["example.com"]
    }
  ]
}
JSON

ucode -L "$LIB" "$GEN_UC" generate-config-fixture "$W/gen.json" "$W/out.json" 127.0.0.1 0

node - "$W/out.json" <<'JS'
const assert = require('node:assert/strict');
const cfg = require(process.argv[2]);

assert.equal(cfg.experimental.clash_api.default_mode, 'rule');
assert(cfg.route.rules.some((r) => r.clash_mode === 'direct' && r.outbound === 'direct-out'), 'missing clash_mode direct route');
assert(cfg.route.rules.some((r) => r.clash_mode === 'global' && r.outbound === 'Main-out' && r.ip_is_private === false), 'missing clash_mode global route');
assert(cfg.dns.rules.some((r) => r.clash_mode === 'direct' && r.server === 'dns-server'), 'missing clash_mode direct dns rule');
assert(cfg.dns.rules.some((r) => r.clash_mode === 'global' && r.server === 'fakeip-server'), 'missing clash_mode global dns rule');
JS

# 3. diagnostics/rule_match.uc skips direct/global clash_mode rules under default "rule" mode
cat >"$W/test_match.uc" <<'UC'
let fs = require("fs");
let match_mod = require("diagnostics.rule_match");
let cfg = json(fs.readfile(ARGV[0]));
let req = {
    domain: "example.com",
    context: { network: "tcp", port: 443, protocol: "tls", ip_version: 4, destination_ip: "93.184.216.34", source_ip: "" }
};
let found = match_mod.find(cfg, req, function() { return { matched: false }; }, false, { Main: { action: "outbound" } });
if (!found.winner || found.winner.outbound !== "Main-out") {
    warn("unexpected winner in rule mode: ", sprintf("%J", found), "\n");
    exit(1);
}
UC
ucode -L "$LIB" "$W/test_match.uc" "$W/out.json"

# 4. dpi_prefer_over_vpn places working DPI above VPN, and dpi_fallback_to_vpn drops it below VPN
cat >"$W/dpi_pref.json" <<'JSON'
{
  "settings": { "dns_server": "1.1.1.1" },
  "section": [
    {
      ".type": "section",
      ".name": "Main",
      "enabled": "1",
      "action": "outbound",
      "outbound_json": "{\"type\":\"direct\"}",
      "domain_suffix": ["telegram.org"]
    },
    {
      ".type": "section",
      ".name": "telegram",
      "enabled": "1",
      "action": "zapret",
      "dpi_prefer_over_vpn": "1",
      "domain_suffix": ["telegram.org"],
      "nfqws_opt": "--filter-tcp=443 --filter-l7=tls --dpi-desync=fake"
    }
  ]
}
JSON

cat >"$W/dpi_fb.json" <<'JSON'
{
  "settings": { "dns_server": "1.1.1.1" },
  "section": [
    {
      ".type": "section",
      ".name": "Main",
      "enabled": "1",
      "action": "outbound",
      "outbound_json": "{\"type\":\"direct\"}",
      "domain_suffix": ["telegram.org"]
    },
    {
      ".type": "section",
      ".name": "telegram",
      "enabled": "1",
      "action": "zapret",
      "dpi_prefer_over_vpn": "1",
      "dpi_fallback_to_vpn": "1",
      "domain_suffix": ["telegram.org"],
      "nfqws_opt": "--filter-tcp=443 --filter-l7=tls --dpi-desync=fake"
    }
  ]
}
JSON

ucode -L "$LIB" "$GEN_UC" generate-config-fixture "$W/dpi_pref.json" "$W/out_pref.json" 127.0.0.1 0
ucode -L "$LIB" "$GEN_UC" generate-config-fixture "$W/dpi_fb.json" "$W/out_fb.json" 127.0.0.1 0

cat >"$W/rg_dpi_pref.json" <<'JSON'
[
  {
    ".name": "Main",
    "enabled": "1",
    "action": "outbound",
    "community_lists": ["telegram"]
  },
  {
    ".name": "telegram",
    "enabled": "1",
    "action": "zapret",
    "dpi_prefer_over_vpn": "1",
    "community_lists": ["telegram"],
    "nfqws_opt": "--filter-tcp=443 --filter-l7=tls --dpi-desync=fake"
  }
]
JSON
out_rg_dpi="$(ucode -L "$LIB" "$GUARD_UC" check-fixture "$W/rg_dpi_pref.json")"

node - "$W/out_pref.json" "$W/out_fb.json" "$out_rg_dpi" <<'JS'
const assert = require('node:assert/strict');
const pref = require(process.argv[2]);
const fb = require(process.argv[3]);
const rg = JSON.parse(process.argv[4]);

const idx = (cfg, tag) =>
  cfg.route.rules.findIndex((r) => r.outbound === tag && Array.isArray(r.domain_suffix) && r.domain_suffix.includes('telegram.org'));
const pTg = idx(pref, 'telegram-out');
const pMain = idx(pref, 'Main-out');
assert(pTg >= 0 && pMain >= 0 && pTg < pMain, `expected telegram-out (${pTg}) before Main-out (${pMain})`);

const fTg = idx(fb, 'telegram-out');
const fMain = idx(fb, 'Main-out');
assert(fTg >= 0 && fMain >= 0 && fMain < fTg, `expected Main-out (${fMain}) before telegram-out (${fTg}) on fallback`);

assert(!rg.findings.some((f) => f.code === 'duplicate_community_list'), 'intentional DPI>VPN fallback must not trigger duplicate_community_list');
JS

printf 'Route Guard and clash_mode profile checks passed\n'
