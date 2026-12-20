"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const view = path.resolve(
  __dirname,
  "../luci-app-loghorizon/htdocs/luci-static/resources/view/loghorizon",
);
const load = (name, env = {}) =>
  Function(
    "baseclass",
    ...Object.keys(env),
    fs.readFileSync(path.join(view, name + ".js"), "utf8"),
  )({ extend: (x) => x }, ...Object.values(env));
const routes = load("quick_routes");
const section = (name, props = {}) => ({
  ".type": "section",
  ".name": name,
  enabled: "1",
  action: "connection",
  ...props,
});
const nl = section("nl", {
  label: "NL",
  selector_proxy_links: ["socks5://SECRET@example.net:1180"],
});
const direct = section("direct", { interfaces: ["wg0"] });
const rows = [
  nl,
  direct,
  section("no", { enabled: "0", interfaces: ["wg1"] }),
  section("sub", { label: "https://site.test/user/SECRET" }),
  { ".type": "subscription_url", section: "sub", url: "https://sub.test/path/SECRET" },
  { ".type": "urltest", section: "sub", name: "Best" },
  { ".type": "server", ".name": "inbound", server_uuid: "SECRET" },
  section("empty"),
];
const now = 1800000000;
const id = "qr_1800000000_ab12cd34";
const draft = {
  site: "https://Example.ORG:8443/path/SECRET?token=SECRET",
  target: "nl",
  sources: ["192.168.10.2", "192.168.10.2", "2001:db8::1"],
  api: "api.example.net",
  until: now + 900,
};
const plan = (args) => routes.build(rows, id, { ...draft, ...args }, now);
const quick = plan({});
assert.equal(quick.domain, "full:example.org full:api.example.net");
assert.deepEqual(quick.source_ip_cidr, ["192.168.10.2", "2001:db8::1"]);
assert.equal(quick.temporary_until, "1800000900");
assert.deepEqual(JSON.parse(quick.outbound_jsons[0]).outbounds, ["nl-out"]);
assert.equal(routes.linked(section(id, quick)), "nl");
assert.equal(routes.linked(section(id, plan({ target: "direct" }))), "direct");
assert.deepEqual(JSON.parse(plan({ target: "direct" }).outbound_jsons[0]).outbounds, [
  "direct-out-1",
]);
assert.equal(routes.domain("ПРИМЕР.рф."), "xn--e1afmkfd.xn--p1ai");
for (const value of [
  "https://user:pass@site.test",
  "file:///test",
  "bad host",
  "x..org",
  "*.org",
  "https://127.0.0.1/",
  "example.com\nsecond.org",
  "http://",
  "regex:a.org",
])
  assert.throws(() => routes.domain(value), value);
for (const value of ["no", "inbound", "empty", "missing"])
  assert.throws(() => plan({ target: value }), value);
assert.throws(() => plan({ until: now }));
assert.throws(() => plan({ until: 10000000000 }));
assert.throws(() => plan({ sources: ["192.168.0.1/33"] }));
assert.throws(() => plan({ sources: ["garbage"] }));
assert.throws(() => plan({ site: "x.org", api: "x.org" }));
const all = plan({ subdomains: true, target: "@direct", sources: [], until: 0, api: "" });
assert.equal(all.domain, "example.org");
assert.equal(all.action, "bypass");
assert.ok(!("source_ip_cidr" in all || "temporary_until" in all || "outbound_jsons" in all));
assert.equal(plan({ target: "@block" }).action, "block");
const owned = section(id, quick);
const inventory = routes.connections([...rows, owned], now);
assert.deepEqual(
  inventory.map((r) => r.id),
  ["nl", "direct", "sub"],
);
assert.ok(!JSON.stringify([inventory, quick]).includes("SECRET"));
assert.ok(routes.owned(owned));
assert.ok(!routes.owned({ ...owned, ports: ["123"] }));
assert.ok(
  !routes.owned({
    ...owned,
    outbound_jsons: [
      JSON.stringify({ type: "selector", tag: "other", outbounds: ["nl-out", "direct-out"] }),
    ],
  }),
);
assert.ok(!routes.owned({ ...owned, ".name": "nl" }));
assert.equal(routes.toggle([...rows, owned], id, now), "0");
const off = { ...owned, enabled: "0" };
assert.equal(routes.toggle([...rows, off], id, now), "1");
assert.throws(() => routes.toggle([off], id, now));
assert.throws(() => routes.toggle([...rows, off], id, now + 900));
assert.throws(() => routes.toggle([...rows, owned], "nl", now));
assert.throws(() =>
  routes.toggle([...rows, owned, { ".type": "server", routing_section: id }], id, now),
);

const earlier = [
  section("skip", { enabled: "0", domain: "example.org" }),
  section("wrong", { domain: "notexample.org example.org.uk" }),
  section("other", { domain: "example.org", source_ip_cidr: ["192.168.1.0/24"] }),
  section("exact", {
    action: "bypass",
    domain: "full:example.org",
    source_ip_cidr: ["192.168.10.0/24"],
  }),
  section("child", { domain_suffix: [".example.org"] }),
  section("all", { fully_routed_ips: ["2001:db8::/64"] }),
  section("unknown", { rule_set: ["https://test/SECRET"] }),
  section("dns", { action: "dns", domain: "example.org" }),
  section("old", { domain: "example.org", temporary_until: "1" }),
  section("ports", { domain: ["example.org"], ports: ["80"] }),
];
const hits = routes.conflicts(earlier, quick, now).filter((h) => h.host === "example.org");
assert.deepEqual(
  hits.map((hit) => hit.id),
  ["exact", "all", "unknown", "dns", "ports"],
);
assert.equal(hits[0].kind, "partial");
assert.equal(hits[2].kind, "unknown");
assert.equal(hits[3].kind, "dns");
assert.equal(hits[4].kind, "partial");
assert.ok(!JSON.stringify(hits).includes("SECRET"));
assert.ok(
  routes.conflicts(earlier, all, now).some((h) => h.id === "child" && h.kind === "partial"),
);
assert.equal(routes.conflicts([section("test", all)], all, now)[0].kind, "duplicate");
assert.equal(
  routes.conflicts([section("test", { domain: "example.org" })], quick, now)[0].kind,
  "shadow",
);
assert.equal(
  routes.conflicts(
    [section("test", { domain: "example.org" })],
    plan({ site: "sub.example.org", api: "" }),
    now,
  )[0].kind,
  "shadow",
);
assert.equal(
  routes.conflicts(
    [section("test", { domain: "full:example.org" })],
    plan({ site: "sub.example.org", api: "" }),
    now,
  ).length,
  0,
);
assert.equal(routes.conflicts([section("test", { domain: ".org" })], all, now)[0].kind, "shadow");
assert.equal(
  routes.conflicts([section("test", { domain: "full:example.org" })], all, now)[0].kind,
  "partial",
);
assert.deepEqual(
  routes.hosts({ domain: "exitlag.com" }).map((h) => h.name),
  ["exitlag.com", "exitlag.net"],
);
assert.equal(routes.overlap("192.168.1.1", "192.168.1.0/24"), true);
assert.equal(routes.overlap("2001:db8::1", "2001:db9::/64"), false);

if (process.argv[2] === "--fixture") {
  const service = section("nl", {
    outbound_jsons: [
      JSON.stringify({ tag: "local-test", type: "socks", server: "127.0.0.1", server_port: 1180 }),
    ],
  });
  process.stdout.write(
    JSON.stringify({
      settings: {
        ".name": "settings",
        ".type": "settings",
        dns_server: ["77.88.8.8"],
        bootstrap_dns_server: ["77.88.8.8"],
      },
      section: [
        service,
        section(id, plan({ until: 0 })),
        section("test_bypass", all),
        section("qr_1800000001_abcdef12", {
          ...all,
          domain: "timed.example",
          label: "timed.example",
          temporary_until: String(Math.floor(Date.now() / 1000) + 3600),
        }),
      ],
    }),
  );
} else console.log("Quick route model checks passed");
