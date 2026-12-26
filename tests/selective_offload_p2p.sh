#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT_DIR/loghorizon/files/usr/lib"
NFT_UC="$LIB/nft/apply.uc"
STATE_UC="$LIB/service/state.uc"
VALIDATOR_UC="$LIB/config/validator.uc"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_contains() {
  grep -Fq "$2" "$1" || fail "$3: expected '$2'"
}

assert_line_before() {
  local first second
  first="$(grep -Fn "$2" "$1" | head -n 1 | cut -d: -f1 || true)"
  second="$(grep -Fn "$3" "$1" | head -n 1 | cut -d: -f1 || true)"
  [ -n "$first" ] || fail "$4: missing first '$2'"
  [ -n "$second" ] || fail "$4: missing second '$3'"
  [ "$first" -lt "$second" ] || fail "$4: expected first before second"
}

mkdir -p "$W/bin" "$W/fw4"
export NFT_LOG="$W/nft.log"
export NFT_BATCH_LOG="$W/nft-batch.log"
export FW4_LISTING_FILE="$W/fw4-listing.txt"
export LOGHORIZON_FW4_INCLUDE_ROOT="$W/fw4"

cat >"$W/bin/nft" <<'NFT'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'nft'
  for arg in "$@"; do
    printf '\t%s' "$arg"
  done
  printf '\n'
} >> "${NFT_LOG:?}"

if [ "$#" -eq 6 ] && [ "$1" = "-a" ] && [ "$2" = "list" ] && [ "$3" = "chain" ] &&
  [ "$4" = "inet" ] && [ "$5" = "fw4" ] && [ "$6" = "forward" ]; then
  if [ -f "${FW4_LISTING_FILE:?}" ]; then
    cat "$FW4_LISTING_FILE"
  fi
  exit 0
fi

if [ "$#" -eq 2 ] && [ "$1" = "-f" ]; then
  cat "$2" >> "${NFT_BATCH_LOG:?}"
  printf '%s\n' '---END-BATCH---' >> "${NFT_BATCH_LOG:?}"
  exit 0
fi
NFT
chmod 0755 "$W/bin/nft"

cat >"$W/bin/logger" <<'LOGGER'
#!/usr/bin/env bash
exit 0
LOGGER
chmod 0755 "$W/bin/logger"

export PATH="$W/bin:$PATH"

# 1. P2P port parsing
parsed="$(ucode -L "$LIB" "$NFT_UC" parse-p2p-bypass-ports "6881-6889, 51413 tcp:51414 udp:6881-6889 badport")"
node - "$parsed" <<'JS'
const assert = require('node:assert/strict');
const p = JSON.parse(process.argv[2]);
assert.deepEqual(p.tcp, ['6881-6889', '51413', '51414']);
assert.deepEqual(p.udp, ['6881-6889', '51413']);
assert.deepEqual(p.invalid, ['badport']);
JS

# 2. P2P bypass rules in LogHorizonTable mangle: after localv4/localv6, before priority_rules, FakeIP-safe
: >"$NFT_LOG"
ucode -L "$LIB" "$NFT_UC" nft-create-runtime-base \
  LogHorizonTable localv4 loghorizon_subnets loghorizon_ports loghorizon_ip_ports \
  loghorizon_interfaces "br-lan" 0x04000000 0x08000000 198.18.0.0/15 1602 0 \
  localv6 loghorizon_subnets6 loghorizon_ip6_ports fc00::/18 ::1 \
  1 "6881-6889, 51413, udp:51415"

assert_contains "$NFT_LOG" $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tiifname\t@loghorizon_interfaces\tip\tdaddr\t!=\t198.18.0.0/15\ttcp\tdport\t{ 6881-6889, 51413 }\tcounter\treturn\tcomment\tlogIn: p2p bypass' "ipv4 tcp p2p bypass"
assert_contains "$NFT_LOG" $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tiifname\t@loghorizon_interfaces\tip6\tdaddr\t!=\tfc00::/18\ttcp\tdport\t{ 6881-6889, 51413 }\tcounter\treturn\tcomment\tlogIn: p2p bypass' "ipv6 tcp p2p bypass"
assert_contains "$NFT_LOG" $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tiifname\t@loghorizon_interfaces\tip\tdaddr\t!=\t198.18.0.0/15\tudp\tdport\t{ 6881-6889, 51413, 51415 }\tcounter\treturn\tcomment\tlogIn: p2p bypass' "ipv4 udp p2p bypass"
assert_line_before "$NFT_LOG" \
  $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tiifname\t@loghorizon_interfaces\tip6\tdaddr\t@localv6\tip6\tdaddr\t!=\tfc00::/18\treturn' \
  $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tiifname\t@loghorizon_interfaces\tip\tdaddr\t!=\t198.18.0.0/15\ttcp\tdport\t{ 6881-6889, 51413 }\tcounter\treturn\tcomment\tlogIn: p2p bypass' \
  "p2p bypass after local return"
assert_line_before "$NFT_LOG" \
  $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tiifname\t@loghorizon_interfaces\tip\tdaddr\t!=\t198.18.0.0/15\ttcp\tdport\t{ 6881-6889, 51413 }\tcounter\treturn\tcomment\tlogIn: p2p bypass' \
  $'nft\tadd\trule\tinet\tLogHorizonTable\tmangle\tjump\tpriority_rules' \
  "p2p bypass before priority_rules"

# 3. Signature parity between nft/apply.uc and service/state.uc
cat >"$W/sig-default.json" <<'JSON'
{ "settings": { "source_network_interfaces": ["br-lan"], "exclude_ntp": "0" }, "section": [] }
JSON
cat >"$W/sig-p2p.json" <<'JSON'
{ "settings": { "source_network_interfaces": ["br-lan"], "exclude_ntp": "0", "p2p_bypass_enabled": "1", "p2p_bypass_ports": "6881-6889, 51413" }, "section": [] }
JSON
cat >"$W/sig-no-offload.json" <<'JSON'
{ "settings": { "source_network_interfaces": ["br-lan"], "exclude_ntp": "0", "preserve_flow_offloading": "0" }, "section": [] }
JSON

sig_def_nft="$(ucode -L "$LIB" "$NFT_UC" nft-runtime-signature-fixture "$W/sig-default.json")"
sig_def_state="$(ucode -L "$LIB" "$STATE_UC" nft-signature-fixture "$W/sig-default.json")"
sig_p2p_nft="$(ucode -L "$LIB" "$NFT_UC" nft-runtime-signature-fixture "$W/sig-p2p.json")"
sig_p2p_state="$(ucode -L "$LIB" "$STATE_UC" nft-signature-fixture "$W/sig-p2p.json")"
sig_no_off_nft="$(ucode -L "$LIB" "$NFT_UC" nft-runtime-signature-fixture "$W/sig-no-offload.json")"
sig_no_off_state="$(ucode -L "$LIB" "$STATE_UC" nft-signature-fixture "$W/sig-no-offload.json")"

[ "$sig_def_nft" = "$sig_def_state" ] || fail "default signature mismatch nft vs state"
[ "$sig_p2p_nft" = "$sig_p2p_state" ] || fail "p2p signature mismatch nft vs state"
[ "$sig_no_off_nft" = "$sig_no_off_state" ] || fail "preserve_flow_offloading signature mismatch nft vs state"
[ "$sig_def_nft" != "$sig_p2p_nft" ] || fail "p2p_bypass_enabled did not change nft signature"
[ "$sig_def_nft" != "$sig_no_off_nft" ] || fail "preserve_flow_offloading=0 did not change nft signature"

# 4. fw4 Flow Offloading guard: install, write-if-changed, idempotency, and cleanup
cat >"$FW4_LISTING_FILE" <<'EOF'
table inet fw4 {
	chain forward {
		type filter hook forward priority filter; policy drop;
		meta l4proto { tcp, udp } flow add @ft # handle 99
		ct state vmap { established : accept, related : accept } # handle 100
	}
}
EOF

: >"$NFT_BATCH_LOG"
ucode -L "$LIB" "$NFT_UC" sync-fw4-flow-offload-guard 1 0x04000000 0x08000000 198.18.0.0/15 fc00::/18
include_file="$W/fw4/ruleset-post/10-loghorizon-offload.nft"
[ -f "$include_file" ] || fail "fw4 offload include file not created"
assert_contains "$include_file" 'insert rule inet fw4 forward meta mark & 0x04000000 != 0 ct state established,related accept comment "logIn: skip flow offload"' "include fakeip mark rule"
assert_contains "$include_file" 'insert rule inet fw4 forward ip daddr 198.18.0.0/15 ct state established,related accept comment "logIn: skip flow offload"' "include fakeip v4 rule"
assert_contains "$NFT_BATCH_LOG" 'insert rule inet fw4 forward meta mark & 0x04000000 != 0' "live batch installed guard rules"

# Simulate already-installed guards before flow add @ft -> idempotent no-op
cat >"$FW4_LISTING_FILE" <<'EOF'
table inet fw4 {
	chain forward {
		type filter hook forward priority filter; policy drop;
		meta mark & 0x04000000 != 0 ct state established,related accept comment "logIn: skip flow offload" # handle 11
		meta mark & 0x08000000 != 0 ct state established,related accept comment "logIn: skip flow offload" # handle 12
		ip daddr 198.18.0.0/15 ct state established,related accept comment "logIn: skip flow offload" # handle 13
		ip saddr 198.18.0.0/15 ct state established,related accept comment "logIn: skip flow offload" # handle 14
		ip6 daddr fc00::/18 ct state established,related accept comment "logIn: skip flow offload" # handle 15
		ip6 saddr fc00::/18 ct state established,related accept comment "logIn: skip flow offload" # handle 16
		meta l4proto { tcp, udp } th dport 53 ct state established,related accept comment "logIn: skip flow offload" # handle 17
		meta l4proto { tcp, udp } th sport 53 ct state established,related accept comment "logIn: skip flow offload" # handle 18
		meta l4proto { tcp, udp } flow add @ft # handle 99
	}
}
EOF
ucode -L "$LIB" "$NFT_UC" fw4-flow-offload-guard-active || fail "guard should report active"
: >"$NFT_BATCH_LOG"
ucode -L "$LIB" "$NFT_UC" sync-fw4-flow-offload-guard 1 0x04000000 0x08000000 198.18.0.0/15 fc00::/18
[ ! -s "$NFT_BATCH_LOG" ] || fail "already-active fw4 guard must not reapply batch"

# Cleanup removes include file and live handles
: >"$NFT_BATCH_LOG"
ucode -L "$LIB" "$NFT_UC" cleanup-fw4-flow-offload-guard
[ ! -e "$include_file" ] || fail "cleanup did not remove fw4 include file"
assert_contains "$NFT_BATCH_LOG" 'delete rule inet fw4 forward handle 11' "cleanup deleted handle 11"
assert_contains "$NFT_BATCH_LOG" 'delete rule inet fw4 forward handle 18' "cleanup deleted handle 18"

# 5. Validator rejects invalid p2p_bypass_ports when enabled
cat >"$W/bad-p2p.uci" <<'EOF'
loghorizon.settings=settings
loghorizon.settings.dns_type=udp
loghorizon.settings.dns_server=1.1.1.1
loghorizon.settings.bootstrap_dns_server=1.1.1.1
loghorizon.settings.p2p_bypass_enabled=1
loghorizon.settings.p2p_bypass_ports=6881-6889,99999
loghorizon.demo=section
loghorizon.demo.enabled=1
loghorizon.demo.action=bypass
loghorizon.demo.domain=example.com
EOF
if LOGHORIZON_UCI_STATE_FILE="$W/bad-p2p.uci" ucode -L "$LIB" "$VALIDATOR_UC" validate-runtime >"$W/val.out" 2>&1; then
  fail "validator accepted invalid p2p_bypass_ports"
fi
grep -Fq 'Invalid P2P bypass port' "$W/val.out" || fail "validator failed for unexpected reason: $(cat "$W/val.out")"

printf 'selective offloading and p2p bypass checks passed\n'
