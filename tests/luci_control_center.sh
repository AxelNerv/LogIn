#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
node tests/luci_control_center.cjs
lib=loghorizon/files/usr/lib
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
node tests/luci_control_center.cjs --fixture > "$work/uci.json"
LOGHORIZON_LIB="$PWD/$lib" ucode -L "$lib" "$lib/config/validator.uc" validate-runtime-fixture "$work/uci.json" "{}"
mkdir -p "$work/runtime.json.section-cache"
ucode -L "$lib" "$lib/singbox/generator.uc" generate-config-fixture "$work/uci.json" "$work/runtime.json" 127.0.0.1 0
node - "$work/runtime.json" <<'NODE'
const assert = require("node:assert/strict");
const cfg = require(process.argv[2]);
const rule = cfg.route.rules.find(r=>r.domain?.includes("example.org"));
assert.deepEqual(rule.domain, ["example.org","api.example.net"]);
assert.deepEqual(rule.source_ip_cidr, ["192.168.10.2","2001:db8::1"]);
assert.ok(cfg.dns.rules.some(r=>r.domain?.includes("example.org") && r.source_ip_cidr?.includes("192.168.10.2")));
assert.ok(cfg.route.rules.some(r=>r.domain_suffix?.includes("example.org") && r.outbound==="bypass-out"));
const timed=cfg.route.rule_set.find(s=>s.tag.startsWith("timed-qr_"));
assert.deepEqual(require(timed.path).rules[0].domain_suffix,["timed.example"]);
assert.ok(cfg.route.rules.some(r=>r.rule_set===timed.tag));
assert.ok(cfg.dns.rules.some(r=>r.rule_set===timed.tag));
const get = tag => cfg.outbounds.find(o=>o.tag===tag);
assert.deepEqual(get(get(rule.outbound).default).outbounds, ["nl-out"]);
assert.ok(get("nl-out"));
console.log("Quick route generator and DNS checks passed");
NODE
node tests/luci_control_ui.cjs
node tests/faq_ui.cjs
