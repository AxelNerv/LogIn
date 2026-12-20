"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

const lib = path.resolve(__dirname, "../loghorizon/files/usr/lib");
const dir = fs.mkdtempSync("/tmp/login-rule-path-");
const file = (name) => path.join(dir, name);
function stub(name, script) {
  fs.writeFileSync(
    file(name),
    '#!/bin/sh\necho "' + name + ' $*" >>"$CALLS"\n' + script,
    { mode: 0o700 },
  );
  return file(name);
}
const env = {
  ...process.env,
  LOGHORIZON_LIB: lib,
  CALLS: file("calls"),
  LOGHORIZON_RULE_PATH_CONFIG: file("config"),
  LOGHORIZON_UCI_STATE_FILE: file("uci"),
  LOGHORIZON_RULE_PATH_SING_BOX: stub("sing-box", 'echo "match rules.[0]" >&2'),
  LOGHORIZON_RULE_PATH_DIG: stub(
    "dig",
    'case "$*" in *AAAA) echo "fc00:0:1::1";; *) echo 192.0.2.3;; esac',
  ),
  LOGHORIZON_RULE_PATH_BIN: stub(
    "api",
    'echo \'{"delay":12,"private":"DO_NOT_ECHO"}\'',
  ),
};
fs.writeFileSync(
  file("uci"),
  ["wanted", "other", "skip"]
    .map(
      (name) =>
        "loghorizon." +
        name +
        "=section\nloghorizon." +
        name +
        ".action=" +
        (name === "skip" ? "bypass" : "connection") +
        "\n",
    )
    .join(""),
);
fs.writeFileSync(file("local.json"), "{}");

const wanted = { action: "route", outbound: "wanted-out" };
const other = { action: "route", outbound: "other-out" };
const reject = { action: "reject" };
const domain = "sub.example.net";
const phone = "192.0.2.129";
const calls = () => fs.readFileSync(env.CALLS, "utf8");

function run(
  rules,
  target = domain,
  options = {},
  dns = [],
  section = "wanted",
) {
  fs.writeFileSync(env.CALLS, "");
  fs.writeFileSync(
    env.LOGHORIZON_RULE_PATH_CONFIG,
    JSON.stringify({
      route: {
        rules,
        final: "direct-out",
        rule_set: [
          {
            type: "local",
            tag: "local",
            format: "source",
            path: file("local.json"),
          },
        ],
      },
      dns: { rules: dns },
      outbounds: ["wanted-out", "other-out", "bypass-out"].map((tag) => ({
        tag,
      })),
    }),
  );
  const r = spawnSync(
    "ucode",
    [
      "--",
      path.join(lib, "../bin/loghorizon"),
      "check_rule_path",
      section,
      target,
      typeof options === "string" ? options : JSON.stringify(options),
    ],
    { env, encoding: "utf8" },
  );
  assert.equal(r.stderr, "");
  assert.doesNotMatch(r.stdout + calls(), /DO_NOT_ECHO/);
  const data = JSON.parse(r.stdout);
  assert.equal(r.status, data.success ? 0 : data.status === "invalid" ? 1 : 2);
  if (options.mode !== "manual") assert.doesNotMatch(calls(), /dig |api /);
  return data;
}

try {
  const conditions = [
    { ...other, network: "udp", rule_set: "missing" },
    { ...other, inbound: "tproxy6-in", rule_set: "missing" },
    { ...other, source_ip_cidr: "192.0.2.0/25", rule_set: "missing" },
    { ...other, port_range: "8444:", rule_set: "missing" },
    {
      ...wanted,
      domain_suffix: ".EXAMPLE.NET",
      source_ip_cidr: ["192.0.2.128/25"],
      port_range: [":80", "8440:8443"],
      protocol: "tls",
      ip_version: 4,
    },
    { ...other, domain_suffix: "example.net", port: [443, 8443] },
    { ...reject, rule_set: "missing" },
    { ...reject, domain },
  ];
  let data = run(
    conditions,
    " HTTPS://user:DO_NOT_ECHO@Sub.Example.NET.:8443/a?DO_NOT_ECHO#x ",
    {
      mode: "simulate",
      source_ip: phone,
    },
  );
  assert.equal(data.status, "matched");
  assert.equal(data.success, true);
  assert.equal(data.domain, domain);
  assert.equal(data.flow_context.port, 8443);
  assert.equal(data.flow_context.source_ip, phone);
  assert.equal(data.route.index, 4);
  assert.equal(data.route.number, 5);
  assert.equal(data.route.section, "wanted");
  assert.deepEqual(
    data.overlaps.map((r) => [r.number, r.action]),
    [
      [6, "route"],
      [8, "reject"],
    ],
  );
  assert.equal(data.connection.attempted, false);
  assert.equal(calls(), "");

  const withSource = [
    { ...other, domain, source_ip_cidr: phone },
    { ...wanted, domain },
  ];
  data = run(withSource);
  assert.equal(data.status, "indeterminate");
  assert.equal(data.route.index, 0);
  assert.equal(data.route.outbound, "");
  assert.equal(
    run(withSource, domain, { source_ip: "192.0.2.128" }).status,
    "matched",
  );
  data = run(withSource, domain, { source_ip: phone });
  assert.equal(data.status, "not_matched");
  assert.equal(data.route.section, "other");
  assert.equal(data.overlaps[0].section, "wanted");
  assert.equal(
    run([{ ...other, source_ip_cidr: phone, domain: "other.net" }, wanted])
      .status,
    "matched",
  );
  assert.equal(
    run([{ ...other, rule_set: "missing" }, wanted]).status,
    "indeterminate",
  );
  assert.equal(
    run([{ ...reject, protocol: "quic" }, wanted], domain, {
      network: "udp",
      protocol: "quic",
    }).route.action,
    "reject",
  );
  assert.equal(
    run([{ ...reject, domain }, wanted], domain, { mode: "manual" }).status,
    "not_matched",
  );
  assert.equal(calls(), "");

  data = run([{ ...wanted, outbound: "bypass-out" }], domain, {}, [], "skip");
  assert.equal(data.status, "matched");
  assert.equal(data.route.section, "skip");
  fs.appendFileSync(
    file("uci"),
    "loghorizon.skip2=section\nloghorizon.skip2.action=bypass\n",
  );
  data = run([{ ...wanted, outbound: "bypass-out" }], domain, {}, [], "skip");
  assert.equal(
    data.status,
    "indeterminate",
    "shared bypass tag cannot identify a section",
  );
  assert.equal(data.route.section, "");
  fs.appendFileSync(
    file("uci"),
    "loghorizon.stop=section\nloghorizon.stop.action=block\n",
  );
  assert.equal(run([{ ...reject, domain }, wanted]).route.section, "stop");
  assert.equal(
    run([{ ...reject, protocol: "quic" }, wanted], domain, { network: "udp" })
      .route.section,
    "",
  );
  assert.equal(
    run([{ ...reject, port: 53, action: "hijack-dns" }, wanted], domain, {
      network: "udp",
      port: 53,
    }).route.action,
    "hijack-dns",
  );
  assert.equal(
    run([{ ...other, protocol: "quic", rule_set: "missing" }, wanted], domain, {
      protocol: "unknown",
    }).status,
    "matched",
  );
  assert.equal(
    run([{ ...other, network: "tcp", rule_set: "local" }, wanted], domain, {
      network: "udp",
    }).status,
    "matched",
  );
  assert.equal(calls(), "");
  assert.equal(
    run([{ ...wanted, rule_set: "missing", domain }]).status,
    "matched",
  );
  assert.equal(
    run([{ ...wanted, rule_set: ["missing", "local"] }]).status,
    "matched",
  );
  assert.equal(
    run(
      [{ ...other, source_ip_cidr: "192.0.2.0/24", invert: true }, wanted],
      domain,
      { source_ip: phone },
    ).status,
    "matched",
  );
  assert.equal(
    run([
      {
        ...other,
        type: "logical",
        mode: "and",
        rules: [{ source_ip_cidr: phone }, { domain: "different.example.net" }],
      },
      wanted,
    ]).status,
    "matched",
  );
  assert.equal(
    run([{ ...wanted, domain_regex: "(?i)^SUB[.]example" }]).status,
    "matched",
  );
  assert.equal(run([{ ...wanted, domain_regex: "[" }]).status, "indeterminate");
  data = run(
    [
      {
        ...wanted,
        source_ip_cidr: "2001:db8::/32",
        ip_version: 6,
        inbound: "tproxy6-in",
      },
    ],
    domain,
    { source_ip: "2001:db8:0::2", port: "8443" },
  );
  assert.equal(data.status, "matched");
  assert.equal(data.flow_context.source_ip, "2001:db8::2");
  assert.equal(data.flow_context.ip_version, 6);
  assert.equal(data.flow_context.port, 8443);

  for (const host of ["example.net", "evil-example.net", "example.net.evil"]) {
    data = run([{ ...wanted, domain_suffix: ".example.net" }], host);
    assert.equal(data.status, "not_matched");
    assert.equal(data.route.outbound, "direct-out");
  }
  assert.equal(
    run([{ ...wanted, domain_suffix: "example.net" }], "EXAMPLE.NET.").status,
    "matched",
  );
  for (const [range, port, matches] of [
    ["8000:8100", 8000, true],
    ["8000:8100", 8101, false],
    ["8000:", 65535, true],
    ["8000:", 7999, false],
    [":80", 80, true],
    [":80", 81, false],
    ["443", 443, true],
  ])
    assert.equal(
      run([{ ...wanted, port_range: range }], domain, { port }).success,
      matches,
    );

  const v6 = [
    { ...reject, inbound: "tproxy-in" },
    {
      ...wanted,
      ip_cidr: "2001:db8:0:0:8000::/65",
      source_ip_cidr: "fd00::/8",
      ip_version: 6,
      inbound: "tproxy6-in",
      port: 8080,
      protocol: "http",
    },
  ];
  data = run(v6, "http://[2001:0db8::8abc:0:0:1]:8080/DO_NOT_ECHO", {
    source_ip: "fd12::1",
    mode: "manual",
  });
  assert.equal(data.status, "confirmed");
  assert.equal(data.flow_context.ip_version, 6);
  assert.match(calls(), /http:\/\/\[2001:db8::8abc:0:0:1\]:8080\/\n$/);
  assert.doesNotMatch(calls(), /dig /);
  assert.equal(
    run(v6, "2001:db8::1", {
      port: 8080,
      protocol: "http",
      source_ip: "fd00::1",
    }).status,
    "not_matched",
  );
  assert.equal(
    run([{ ...wanted, ip_cidr: ["192.0.2.0/24"] }], "192.0.2.255:443").success,
    true,
  );
  assert.equal(
    run([{ ...wanted, ip_cidr: "192.0.2.0/24" }], "192.0.3.0").success,
    false,
  );
  assert.equal(
    run([{ ...wanted, ip_cidr: "192.0.2.0/24" }]).status,
    "indeterminate",
  );

  data = run(
    [{ ...wanted, domain, protocol: "tls", port: 8443 }],
    domain + ":8443",
    {
      ip_version: 6,
      mode: "manual",
    },
    [
      { ...reject, query_type: "A" },
      {
        action: "route",
        query_type: 28,
        server: "fakeip-server",
        domain_suffix: ".example.net",
      },
    ],
  );
  assert.equal(data.status, "confirmed");
  assert.equal(data.connection.confirmed, true);
  assert.match(calls(), /dig .*sub\.example\.net AAAA/);
  assert.match(
    calls(),
    /api .*wanted-out .*https:\/\/sub\.example\.net:8443\//,
  );
  data = run([wanted], "http://sub.example.net/DO_NOT_ECHO", {
    mode: "manual",
  });
  assert.equal(data.flow_context.port, 80);
  assert.match(calls(), /http:\/\/sub\.example\.net\//);
  data = run([wanted], domain, {
    network: "udp",
    port: 3478,
    protocol: "stun",
    mode: "manual",
  });
  assert.equal(data.success, false);
  assert.equal(data.connection.attempted, false);
  assert.equal(calls(), "");

  data = run(
    [
      { ...other, network: "udp", rule_set: "local" },
      { ...wanted, rule_set: "local" },
      { ...other, rule_set: "local" },
    ],
    domain,
    { mode: "manual" },
    [{ action: "route", server: "dns", rule_set: "local" }],
  );
  assert.equal(data.status, "confirmed");
  assert.equal(
    calls().split("sing-box ").length,
    2,
    "one local set inspection per target",
  );

  data = run(
    [
      { ...other, ip_cidr: "192.0.2.0/24" },
      { ...wanted, domain },
    ],
    domain,
    {
      destination_ip: "192.0.2.5",
      source_ip: phone,
      network: "udp",
      port: 3478,
      protocol: "stun",
    },
  );
  assert.equal(data.route.outbound, "other-out");
  assert.equal(data.overlaps[0].matcher, "domain");
  data = run(
    [{ ...wanted, domain }],
    domain,
    { source_ip: phone, mode: "manual" },
    [
      {
        action: "route",
        inbound: "source-dns-in",
        source_ip_cidr: phone,
        server: "fakeip-server",
      },
      { action: "route", server: "dns" },
    ],
  );
  assert.equal(data.status, "confirmed");
  const dns = data.steps.find((step) => step.name === "dns");
  assert.equal(dns.details.scope, "router");
  assert.equal(dns.details.server, "dns");
  assert.equal(dns.details.source_policy.server, "fakeip-server");

  const ref = "bypass-dns-5";
  const deviceRule = { inbound: "source-dns-in", source_ip_cidr: phone, domain };
  data = run([{ ...wanted, domain }], domain, { source_ip: phone, mode: "manual" }, [
    { ...deviceRule, action: "evaluate", tag: ref, server: "dnsmasq-server", rewrite_ttl: 60 },
    { action: "route", match_response: ref, ip_cidr: ["198.18.0.0/15","fc00::/18"], server: "dns-server" },
    { ...deviceRule, action: "respond", match_response: ref },
    { action: "route", server: "dns" },
  ]);
  const byDevice = data.steps.find((step) => step.name === "dns").details;
  assert.equal(byDevice.server, "dns");
  assert.equal(byDevice.source_policy.server, "dnsmasq-server");
  assert.equal(byDevice.source_policy.fakeip_fallback, "dns-server");

  for (const [target, opts] of [
    ["bad..host"],
    ["-bad"],
    ["256.1.1.1"],
    ["example.net:0"],
    ["example.net:65536"],
    ["https://[::1"],
    ["[example.net]"],
    ["ftp://x.net"],
    ["x;echo"],
    ["x.net", "{"],
    ["x.net", "[]"],
    ["x.net", { port: "1abc" }],
    ["x.net", { ip_version: 5 }],
    ["x.net", { network: "sctp" }],
    ["x.net", { source_ip: "192.0.2.3/24" }],
    ["x.net", { mode: "guess" }],
    ["::1", { ip_version: 4 }],
    ["::1", { source_ip: phone }],
    ["::1", { destination_ip: "192.0.2.1" }],
    ["x.net", { source_ip: "192.0.2.3;echo" }],
  ]) {
    assert.equal(run([wanted], target, opts).status, "invalid", target);
    assert.equal(calls(), "");
  }
  env.LOGHORIZON_RULE_PATH_BIN = stub(
    "fail",
    'echo \'{"error":"DO_NOT_ECHO"}\'; exit 1',
  );
  data = run([wanted], domain, { mode: "manual" });
  assert.equal(data.status, "matched");
  assert.equal(data.success, false);
  assert.equal(data.connection.confirmed, false);
  console.log("Rule path flow tests passed");
} finally {
  fs.rmSync(dir, { recursive: true, force: true });
}
