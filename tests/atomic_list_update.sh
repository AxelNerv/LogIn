#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGHORIZON_LIB="$ROOT_DIR/loghorizon/files/usr/lib"
UPDATES="$LOGHORIZON_LIB/components/updates.uc"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

RULESET_DIR="$WORK_DIR/rulesets"
TARGET="$RULESET_DIR/demo-lists-ruleset.json"
mkdir -p "$RULESET_DIR"

cat >"$WORK_DIR/good.lst" <<'EOF_LIST'
new.example
192.0.2.90
203.0.113.0/24
2001:db8::/32 // IPv6
EOF_LIST

write_fixture() {
  local include_missing="$1" action="${2:-dns}"
  node - "$WORK_DIR/fixture.json" "$WORK_DIR/good.lst" "$WORK_DIR/missing.lst" "$include_missing" "$action" <<'NODE'
const fs = require('node:fs');
const [output, good, missing, includeMissing, action] = process.argv.slice(2);
const lists = includeMissing === '1' ? [good, missing] : [good];
fs.writeFileSync(output, JSON.stringify({
  settings: { '.name': 'settings', '.type': 'settings' },
  sections: [{
    '.name': 'demo', '.type': 'section', enabled: '1', action,
    domain_ip_lists: lists
  }]
}));
NODE
}

old='{"version":3,"rules":[{"domain_suffix":["old.example"]}]}'
printf '%s\n' "$old" >"$TARGET"
write_fixture 1
if LOGHORIZON_LIB="$LOGHORIZON_LIB" TMP_RULESET_FOLDER="$RULESET_DIR" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
    rebuild-domain-ip-lists-fixture "$WORK_DIR/fixture.json" demo >/dev/null 2>&1; then
  fail "a missing source must fail the staged update"
fi
grep -Fq 'old.example' "$TARGET" || fail "failed update replaced the last-known-good rule set"
if grep -Fq 'new.example' "$TARGET"; then
  fail "failed update published a partial candidate"
fi
if find "$RULESET_DIR" -name '*.candidate.*' -print -quit | grep -q .; then
  fail "failed update left a candidate file behind"
fi

write_fixture 0
LOGHORIZON_LIB="$LOGHORIZON_LIB" TMP_RULESET_FOLDER="$RULESET_DIR" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
  rebuild-domain-ip-lists-fixture "$WORK_DIR/fixture.json" demo >/dev/null
grep -Fq 'new.example' "$TARGET" || fail "successful update did not publish the new rules"
if grep -Fq 'old.example' "$TARGET"; then
  fail "successful update kept stale rule contents"
fi

printf '%s\n' '# no valid rules' >"$WORK_DIR/empty.lst"
node - "$WORK_DIR/fixture.json" "$WORK_DIR/empty.lst" <<'NODE'
const fs = require('node:fs');
fs.writeFileSync(process.argv[2], JSON.stringify({
  settings: { '.name': 'settings', '.type': 'settings' },
  sections: [{ '.name': 'demo', '.type': 'section', enabled: '1', action: 'dns', domain_ip_lists: [process.argv[3]] }]
}));
NODE
if LOGHORIZON_LIB="$LOGHORIZON_LIB" TMP_RULESET_FOLDER="$RULESET_DIR" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
    rebuild-domain-ip-lists-fixture "$WORK_DIR/fixture.json" demo >/dev/null 2>&1; then
  fail "an empty candidate must not replace the working rule set"
fi
grep -Fq 'new.example' "$TARGET" || fail "empty update replaced the last-known-good rule set"

node - "$TARGET" <<'NODE'
const assert = require('node:assert/strict');
assert.deepEqual(require(process.argv[2]).rules, [{domain_suffix: ['new.example']}]);
NODE

# A periodic refresh must keep all destinations in the same headless rule.
write_fixture 0 outbound
printf 'loghorizon.demo.action=outbound\nloghorizon.demo.domain_ip_lists=%s\n' "$WORK_DIR/good.lst" >"$WORK_DIR/uci.state"
mkdir -p "$WORK_DIR/bin"
cat >"$WORK_DIR/bin/nft" <<'SH'
#!/bin/sh
if [ "$1" = -f ]; then
  cat "$2" >>"$NFT_LOG"
else
  echo "$*" >>"$NFT_LOG"
fi
SH
chmod +x "$WORK_DIR/bin/nft"
PATH="$WORK_DIR/bin:$PATH" NFT_LOG="$WORK_DIR/nft.log" LOGHORIZON_UCI_STATE_FILE="$WORK_DIR/uci.state" \
  LOGHORIZON_LIB="$LOGHORIZON_LIB" TMP_RULESET_FOLDER="$RULESET_DIR" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
  rebuild-domain-ip-lists-fixture "$WORK_DIR/fixture.json" demo >/dev/null
node - "$TARGET" <<'NODE'
const assert = require('node:assert/strict');
const {rules} = require(process.argv[2]);
assert.equal(rules.length, 1);
assert.deepEqual(rules[0].domain_suffix, ['new.example']);
assert.deepEqual(rules[0].ip_cidr.slice().sort(), ['192.0.2.90', '2001:db8::/32', '203.0.113.0/24']);
NODE
grep -Fq '192.0.2.90' "$WORK_DIR/nft.log" || fail "standalone IPv4 missing from nft update"
grep -Fq '2001:db8::/32' "$WORK_DIR/nft.log" || fail "IPv6 subnet missing from nft update"

# Local regeneration can reuse a pre-upgrade cache when remote lists are present.
# Accept either field order and preserve existing entries across chunk boundaries.
routing="$LOGHORIZON_LIB/routing/rulesets.uc"
printf '%s\n' '{"version":3,"rules":[{"ip_cidr":["192.0.2.1"]},{"domain_suffix":["old.example"]}]}' >"$WORK_DIR/cached.json"
printf '%s\n' 'new.example' 'old.example' >"$WORK_DIR/domains.lst"
ucode -L "$LOGHORIZON_LIB" "$routing" import-plain-list "$WORK_DIR/domains.lst" "$WORK_DIR/cached.json" domain_suffix domains 1
node - "$WORK_DIR/cached.json" <<'NODE'
const assert = require('node:assert/strict');
assert.deepEqual(require(process.argv[2]).rules, [
  {domain_suffix: ['new.example', 'old.example'], ip_cidr: ['192.0.2.1']}
]);
NODE

# A port constraint on an existing IP rule must not leak into imported domains.
printf '%s\n' '{"version":3,"rules":[{"port":[443],"ip_cidr":["192.0.2.1"]}]}' >"$WORK_DIR/scoped.json"
ucode -L "$LOGHORIZON_LIB" "$routing" import-plain-list "$WORK_DIR/domains.lst" "$WORK_DIR/scoped.json" domain_suffix domains 1
node - "$WORK_DIR/scoped.json" <<'NODE'
const assert = require('node:assert/strict');
assert.deepEqual(require(process.argv[2]).rules, [
  {port: [443], ip_cidr: ['192.0.2.1']},
  {domain_suffix: ['new.example', 'old.example']}
]);
NODE

cat >"$WORK_DIR/bin/sing-box" <<'EOF_SING_BOX'
#!/bin/sh
input="$3"
output="$5"
case "$(cat "$input")" in
  binary-ok) printf '{"version":3,"rules":[]}\n' >"$output" ;;
  binary-malformed) printf 'not json\n' >"$output" ;;
  *) exit 1 ;;
esac
EOF_SING_BOX
chmod +x "$WORK_DIR/bin/sing-box"
printf 'binary-ok' >"$WORK_DIR/valid.srs"
printf 'binary-malformed' >"$WORK_DIR/malformed.srs"
printf 'binary-bad' >"$WORK_DIR/invalid.srs"
LOGHORIZON_LIB="$LOGHORIZON_LIB" PATH="$WORK_DIR/bin:$PATH" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
  validate-binary-ruleset-fixture "$WORK_DIR/valid.srs" >/dev/null ||
  fail "a structurally valid community SRS was rejected"
if LOGHORIZON_LIB="$LOGHORIZON_LIB" PATH="$WORK_DIR/bin:$PATH" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
    validate-binary-ruleset-fixture "$WORK_DIR/malformed.srs" >/dev/null 2>&1; then
  fail "malformed decompiled JSON was accepted"
fi
if LOGHORIZON_LIB="$LOGHORIZON_LIB" PATH="$WORK_DIR/bin:$PATH" ucode -L "$LOGHORIZON_LIB" "$UPDATES" \
    validate-binary-ruleset-fixture "$WORK_DIR/invalid.srs" >/dev/null 2>&1; then
  fail "a rejected community SRS was accepted"
fi

printf 'atomic list update checks passed\n'
