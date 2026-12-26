#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT_DIR/loghorizon/files/usr/lib"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
cd "$W"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

run() { ucode -L "$LIB" "$LIB/$1.uc" "${@:2}"; }

# 1. Verify exact 1:1 parity across core/constants.uc, singbox/rulesets.uc, and fe-app-loghorizon/src/constants.ts
COMMUNITY_LIST="$(run core/constants get COMMUNITY_SERVICES)"
TACHYON_BASE="$(run core/constants get SRS_TACHYON_URL)"
[ "$TACHYON_BASE" = "https://github.com/Dushnilin/tachyon-lists/releases/latest/download" ] ||
  fail "unexpected SRS_TACHYON_URL: $TACHYON_BASE"

node - "$ROOT_DIR" "$COMMUNITY_LIST" <<'JS'
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');

const [rootDir, communityList] = process.argv.slice(2);
const constantsServices = communityList.trim().split(/\s+/).filter(Boolean);
const tsSource = fs.readFileSync(path.join(rootDir, 'fe-app-loghorizon/src/constants.ts'), 'utf8');
const match = tsSource.match(/export const DOMAIN_LIST_OPTIONS\s*=\s*\{([\s\S]*?)\n\};/);
assert(match, 'DOMAIN_LIST_OPTIONS block not found');
const tsKeys = [...match[1].matchAll(/^\s*([a-z0-9_]+)\s*:/gm)].map((m) => m[1]);

const rulesetsSource = fs.readFileSync(path.join(rootDir, 'loghorizon/files/usr/lib/singbox/rulesets.uc'), 'utf8');
const legacyBlock = rulesetsSource.match(/const LEGACY_COMMUNITY_SERVICES\s*=\s*\{([\s\S]*?)\n\};/);
const tachyonBlock = rulesetsSource.match(/const TACHYON_COMMUNITY_SERVICES\s*=\s*\{([\s\S]*?)\n\};/);
assert(legacyBlock && tachyonBlock, 'rulesets.uc service tables not found');
const legacyKeys = [...legacyBlock[1].matchAll(/^\s*([a-z0-9_]+)\s*:\s*true/gm)].map((m) => m[1]);
const tachyonKeys = [...tachyonBlock[1].matchAll(/^\s*([a-z0-9_]+)\s*:\s*true/gm)].map((m) => m[1]);
const rulesetKeys = [...legacyKeys, ...tachyonKeys];

assert.equal(new Set(constantsServices).size, constantsServices.length, 'duplicate entries in core/constants.uc');
assert.equal(new Set(tsKeys).size, tsKeys.length, 'duplicate entries in constants.ts');
assert.equal(new Set(rulesetKeys).size, rulesetKeys.length, 'duplicate entries in rulesets.uc');
assert.deepEqual([...constantsServices].sort(), [...rulesetKeys].sort(), 'constants.uc vs rulesets.uc mismatch');
assert.deepEqual([...constantsServices].sort(), [...tsKeys].sort(), 'constants.uc vs constants.ts mismatch');
assert(tachyonKeys.length >= 60, 'expected curated tachyon-lists catalog');
JS

# 2. Verify URL resolution, fallback mirror, and kind classification
[ "$(run singbox/rulesets community-url youtube)" = "https://github.com/itdoginfo/allow-domains/releases/latest/download/youtube.srs" ] ||
  fail "legacy youtube URL changed"
[ "$(run singbox/rulesets community-fallback-url youtube)" = "$TACHYON_BASE/youtube.srs" ] ||
  fail "legacy youtube fallback URL missing"
[ "$(run singbox/rulesets community-url crypto)" = "$TACHYON_BASE/crypto.srs" ] ||
  fail "tachyon crypto URL mismatch"
[ "$(run singbox/rulesets community-fallback-url crypto)" = "" ] ||
  fail "tachyon list must not duplicate fallback URL"
[ "$(run singbox/rulesets community-source crypto)" = "tachyon" ] ||
  fail "crypto source should be tachyon"
[ "$(run singbox/rulesets community-source youtube)" = "legacy" ] ||
  fail "youtube source should be legacy"
[ "$(run singbox/rulesets community-kind crypto)" = "domains" ] ||
  fail "crypto kind should be domains"
[ "$(run singbox/rulesets community-kind aws)" = "subnets" ] ||
  fail "aws kind should be subnets"
[ "$(run singbox/rulesets community-kind discord_voice)" = "domains" ] ||
  fail "discord_voice kind should be domains"

# 3. Verify generator binding: domain tachyon lists bind to route + DNS; subnet-only tachyon lists bind to route only
export TMP_RULESET_FOLDER="$W/rulesets"
export LOGHORIZON_PERSISTENT_RULESET_FOLDER="$W/persistent"
mkdir -p "$TMP_RULESET_FOLDER" "$LOGHORIZON_PERSISTENT_RULESET_FOLDER" out.json.section-cache
printf 'srs-stub\n' >"$LOGHORIZON_PERSISTENT_RULESET_FOLDER/crypto.srs"
printf 'srs-stub\n' >"$LOGHORIZON_PERSISTENT_RULESET_FOLDER/aws.srs"

cat >fixture.json <<'JSON'
{
  "settings": { "dns_server": "1.1.1.1" },
  "section": [
    {
      ".type": "section",
      ".name": "demo",
      "action": "outbound",
      "outbound_json": "{\"type\":\"direct\"}",
      "community_lists": ["crypto", "aws"]
    }
  ]
}
JSON

run singbox/generator generate-config-fixture fixture.json "$W/out.json" 127.0.0.1 0
node - "$W/out.json" "$LOGHORIZON_PERSISTENT_RULESET_FOLDER" <<'JS'
const assert = require('node:assert/strict');
const cfg = require(process.argv[2]);
const persistent = process.argv[3];

const cryptoTag = 'demo-crypto-community-ruleset';
const awsTag = 'demo-aws-community-ruleset';
const cryptoSet = cfg.route.rule_set.find((x) => x.tag === cryptoTag);
const awsSet = cfg.route.rule_set.find((x) => x.tag === awsTag);
assert.equal(cryptoSet?.path, `${persistent}/crypto.srs`);
assert.equal(awsSet?.path, `${persistent}/aws.srs`);

const usesTag = (rules, tag) =>
  (rules || []).some((r) => r.rule_set === tag || (Array.isArray(r.rule_set) && r.rule_set.includes(tag)) || usesTag(r.rules, tag));

assert(usesTag(cfg.route.rules, cryptoTag), 'crypto missing from route.rules');
assert(usesTag(cfg.dns.rules, cryptoTag), 'crypto missing from dns.rules');
assert(usesTag(cfg.route.rules, awsTag), 'aws missing from route.rules');
assert(!usesTag(cfg.dns.rules, awsTag), 'subnet-only aws must not bind into FakeIP dns.rules');
JS

# 4. Verify updates.uc tachyon-lists mirror fallback & inline SRS subnet extraction for aws
export PATH="$W/bin:$PATH" LOGHORIZON_LIB="$W/lib"
export LOGHORIZON_UCI_STATE_FILE="$W/uci" LOGHORIZON_RUNTIME_STATE_DIR="$W/state"
export LOGHORIZON_LIST_UPDATE_PID_FILE="$W/pid" LOGHORIZON_RELOAD_LOCK_DIR="$W/lock"
mkdir -p bin lib/{service,singbox}
for dir in config core routing nft; do ln -s "$LIB/$dir" "lib/$dir"; done
for file in constants rulesets; do ln -s "$LIB/singbox/$file.uc" "lib/singbox/$file.uc"; done

stub() { printf '#!/bin/sh\nset -eu\n%s\n' "$2" >"bin/$1"; chmod +x "bin/$1"; }
stub logger 'echo "$*" >>events'
stub sleep ':'
stub dig 'echo 192.0.2.1'
stub curl 'exit 0'
stub wget 'case "$5" in
  *itdoginfo*/youtube.srs) exit 1 ;;
  *tachyon-lists*/youtube.srs) printf "good-yt\n" >"$4" ;;
  *tachyon-lists*/aws.srs) printf "good-aws\n" >"$4" ;;
  *) exit 1 ;;
esac'
stub nft 'if test "$1" = -f; then cat "$2" >applied; fi'
stub sing-box 'test "$1 $2" = "rule-set decompile"
if grep -q good-aws "$3"; then
  echo "{\"version\":2,\"rules\":[{\"ip_cidr\":[\"198.51.100.0/24\"]}]}" >"$5"
elif grep -q good-yt "$3"; then
  echo "{\"version\":2,\"rules\":[{\"domain_suffix\":[\"youtube.com\"]}]}" >"$5"
else
  exit 1
fi'

cat >lib/service/state.uc <<'UC'
if (ARGV[0] == "sing-box-service-runtime-pid")
    print("42\n");
else if (ARGV[0] == "reload-sing-box-runtime" || match(ARGV[0], /runtime-dir-lock/))
    exit(0);
else
    exit(1);
UC

export REAL_LIB="$LIB"
cat >lib/singbox/runtime.uc <<'UC'
let fs = require("fs"), lib = getenv("REAL_LIB");
if (ARGV[0] != "init-config" || ARGV[1] != "0")
    exit(1);
exit(system(["ucode", "-L", lib, lib + "/singbox/generator.uc", "generate-config-fixture",
    "fixture2.json", fs.getcwd() + "/out2.json", "127.0.0.1", "0"]));
UC

cat >uci <<EOF
loghorizon.settings=settings
loghorizon.settings.config_path=$W/out2.json
loghorizon.settings.dns_server=1.1.1.1
loghorizon.demo=section
loghorizon.demo.action=outbound
loghorizon.demo.outbound_json={"type":"direct"}
loghorizon.demo.community_lists=youtube aws
EOF

cat >fixture2.json <<'JSON'
{
  "settings": { "dns_server": "1.1.1.1" },
  "section": [
    {
      ".type": "section",
      ".name": "demo",
      "action": "outbound",
      "outbound_json": "{\"type\":\"direct\"}",
      "community_lists": ["youtube", "aws"]
    }
  ]
}
JSON

rm -f "$LOGHORIZON_PERSISTENT_RULESET_FOLDER"/*
run singbox/generator generate-config-fixture fixture2.json "$W/out2.json" 127.0.0.1 0
run components/updates list-update

grep -q 'Built-in youtube: validated (tachyon-lists mirror)' events || fail 'youtube mirror fallback did not trigger'
grep -q 'Built-in aws: validated' events || fail 'aws tachyon list did not validate'
grep -Fq '198.51.100.0/24' applied || fail 'aws ip_cidr not pushed to nftables'
grep -Fxq 'good-yt' "$LOGHORIZON_PERSISTENT_RULESET_FOLDER/youtube.srs" || fail 'youtube mirror file not persisted'
grep -Fxq 'good-aws' "$LOGHORIZON_PERSISTENT_RULESET_FOLDER/aws.srs" || fail 'aws srs file not persisted'

printf 'tachyon lists checks passed\n'
