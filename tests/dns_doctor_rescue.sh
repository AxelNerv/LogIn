#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT_DIR/loghorizon/files/usr/lib"
DOCTOR_UC="$LIB/diagnostics/dns_doctor.uc"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

run_doc() { ucode -L "$LIB" "$DOCTOR_UC" "$@"; }

# 1. FakeIP CIDR collision detection
cat >"$W/ip-collision.txt" <<'EOF'
1: lo    inet 127.0.0.1/8 scope host lo
2: br-lan    inet 192.168.9.1/24 brd 192.168.9.255 scope global br-lan
3: wg0    inet 198.18.10.1/24 scope global wg0
EOF
cat >"$W/ip-clean.txt" <<'EOF'
1: lo    inet 127.0.0.1/8 scope host lo
2: br-lan    inet 192.168.9.1/24 brd 192.168.9.255 scope global br-lan
3: eth0    inet 100.64.10.2/24 scope global eth0
EOF

col_hit="$(run_doc check-collision-fixture 198.18.0.0/15 "$W/ip-collision.txt")"
col_ok="$(run_doc check-collision-fixture 198.18.0.0/15 "$W/ip-clean.txt")"
node - "$col_hit" "$col_ok" <<'JS'
const assert = require('node:assert/strict');
const hit = JSON.parse(process.argv[2]);
const ok = JSON.parse(process.argv[3]);
assert.match(hit.collision, /wg0.*198\.18\.10\.1\/24/);
assert.equal(ok.collision, null);
JS

# 2. dig RCODE / TC=1 / FakeIP classification
cat >"$W/dig-ok.txt" <<'EOF'
;; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1234
;; flags: qr rd ra; QUERY: 1, ANSWER: 1, AUTHORITY: 0, ADDITIONAL: 0

;; ANSWER SECTION:
connectivitycheck.gstatic.com. 60 IN A 142.250.74.3
EOF
cat >"$W/dig-fakeip.txt" <<'EOF'
;; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1235
;; flags: qr rd ra; QUERY: 1, ANSWER: 1, AUTHORITY: 0, ADDITIONAL: 0

;; ANSWER SECTION:
connectivitycheck.gstatic.com. 60 IN A 198.18.0.42
EOF
cat >"$W/dig-servfail.txt" <<'EOF'
;; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 1236
;; flags: qr rd ra; QUERY: 1, ANSWER: 0, AUTHORITY: 0, ADDITIONAL: 0
EOF
cat >"$W/dig-tc.txt" <<'EOF'
;; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1237
;; flags: qr tc rd ra; QUERY: 1, ANSWER: 0, AUTHORITY: 0, ADDITIONAL: 0
EOF

res_ok="$(run_doc classify-dns-fixture 0 198.18.0.0/15 "$W/dig-ok.txt")"
res_fake="$(run_doc classify-dns-fixture 0 198.18.0.0/15 "$W/dig-fakeip.txt")"
res_sf="$(run_doc classify-dns-fixture 0 198.18.0.0/15 "$W/dig-servfail.txt")"
res_tc="$(run_doc classify-dns-fixture 0 198.18.0.0/15 "$W/dig-tc.txt")"
node - "$res_ok" "$res_fake" "$res_sf" "$res_tc" <<'JS'
const assert = require('node:assert/strict');
assert.equal(JSON.parse(process.argv[2]).classification, 'ok');
assert.equal(JSON.parse(process.argv[3]).classification, 'fakeip_mapped');
assert.equal(JSON.parse(process.argv[4]).classification, 'servfail');
assert.equal(JSON.parse(process.argv[5]).classification, 'truncated');
assert.equal(JSON.parse(process.argv[5]).truncated, true);
JS

# 3. Bootstrap endpoint parser
b_udp="$(run_doc parse-bootstrap '77.88.8.8')"
b_doh="$(run_doc parse-bootstrap 'https://dns.google/dns-query?address=8.8.8.8')"
b_host="$(run_doc parse-bootstrap 'https://dns.google/dns-query')"
node - "$b_udp" "$b_doh" "$b_host" <<'JS'
const assert = require('node:assert/strict');
assert.deepEqual(JSON.parse(process.argv[2]).kind, 'udp');
const doh = JSON.parse(process.argv[3]);
assert.equal(doh.kind, 'tcp');
assert.equal(doh.host, '8.8.8.8');
assert.equal(doh.port, '443');
assert.equal(JSON.parse(process.argv[4]).kind, 'invalid');
JS

# 4. All 6 verdicts: wan_down, fakeip_loop_or_collision, bootstrap_unreachable, local_dns_fault, proxy_only_fault, healthy
check_verdict() {
  local expected="$1"
  local json="$2"
  printf '%s\n' "$json" >"$W/v.json"
  local out
  out="$(run_doc classify-fixture "$W/v.json")"
  node - "$expected" "$out" <<'JS'
const assert = require('node:assert/strict');
const rep = JSON.parse(process.argv[3]);
assert.equal(rep.verdict, process.argv[2]);
assert(rep.summary_ru.length > 5 && rep.summary_en.length > 5);
assert(rep.hint_ru.length > 5 && rep.hint_en.length > 5);
JS
}

check_verdict wan_down '{"wan_ok":false,"core_running":true,"proxy_fault":true}'
check_verdict fakeip_loop_or_collision '{"wan_ok":true,"core_running":true,"fakeip_collision":"wg0 (198.18.10.1/24)"}'
check_verdict fakeip_loop_or_collision '{"wan_ok":true,"core_running":true,"bootstrap_probes":[{"kind":"udp","reachable":true,"fakeip_loop":true}]}'
check_verdict bootstrap_unreachable '{"wan_ok":true,"core_running":true,"bootstrap_probes":[{"kind":"udp","reachable":false,"fakeip_loop":false}]}'
check_verdict local_dns_fault '{"wan_ok":true,"core_running":true,"local_dns":{"classification":"servfail"},"bootstrap_probes":[{"kind":"udp","reachable":true}],"proxy_fault":true}'
check_verdict proxy_only_fault '{"wan_ok":true,"core_running":true,"local_dns":{"classification":"ok"},"dnsmasq_dns":{"classification":"ok"},"bootstrap_probes":[{"kind":"udp","reachable":true}],"proxy_fault":true}'
check_verdict healthy '{"wan_ok":true,"core_running":true,"local_dns":{"classification":"fakeip_mapped"},"dnsmasq_dns":{"classification":"fakeip_mapped"},"bootstrap_probes":[{"kind":"tcp","reachable":true}],"proxy_fault":false}'

# 5. CLI wiring for dns_doctor and restore_native_internet
grep -Fq 'dns_doctor: [ "diagnostics/dns_doctor.uc", "run", 0 ]' "$ROOT_DIR/loghorizon/files/usr/bin/loghorizon" ||
  fail "loghorizon CLI missing dns_doctor dispatch"
grep -Fq 'restore_native_internet: [ "service/lifecycle.uc", "restore-native-internet", 0 ]' "$ROOT_DIR/loghorizon/files/usr/bin/loghorizon" ||
  fail "loghorizon CLI missing restore_native_internet dispatch"
grep -Fq 'function restore_native_internet()' "$LIB/service/lifecycle.uc" ||
  fail "service/lifecycle.uc missing restore_native_internet()"

printf 'DNS Path Doctor and rescue checks passed\n'
