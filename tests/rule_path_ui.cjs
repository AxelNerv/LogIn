"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const base = path.join(
  __dirname,
  "../luci-app-loghorizon/htdocs/luci-static/resources/view/loghorizon",
);
const read = (name) => fs.readFileSync(path.join(base, name), "utf8");
const section = read("section.js");
assert.match(section, /require view\.loghorizon\.rule_path as rulePath/);
assert.match(section, /rulePath\.show\(sectionId/);
new vm.Script("(function(){\n" + section + "\n})");

function E(tag, attrs = {}, children = []) {
  return {
    tag,
    ...attrs,
    value: attrs.value ?? (tag === "select" ? children[0]?.value : "") ?? "",
    children: Array.isArray(children) ? children : [children],
    isConnected: true,
    appendChild(n) {
      this.children.push(n);
    },
    replaceChildren(...items) {
      this.children = items;
    },
    focus() {},
  };
}
const nodes = (item) => [item, ...(item?.children || []).flatMap(nodes)];
const text = (item) =>
  nodes(item)
    .map((n) => (typeof n === "string" ? n : n?.textContent || ""))
    .join(" ");
let dialog, reply, jumped;
const calls = [];
const context = {
  E,
  _: (s) => s,
  URL,
  document: {
    documentElement: { lang: "ru" },
    createTextNode: (textContent) => ({ textContent }),
  },
  window: { setTimeout: (fn) => fn() },
  ui: {
    showModal: (_title, children) => {
      dialog = E("dialog", {}, children);
    },
    hideModal: () => {
      dialog = null;
    },
  },
  localDevices: {
    loadLocalDeviceChoices: async () => ({ "192.0.2.3": "Телефон" }),
  },
  uci: { get: (_package, id) => ({ wanted: "Дом", other: "Нидерланды" })[id] },
  main: { LOGHORIZON_UCI_PACKAGE: "loghorizon" },
  baseclass: { extend: (x) => x },
  fs: {
    async exec(bin, args) {
      assert.equal(bin, "/usr/bin/loghorizon");
      calls.push([...args]);
      if (args[0] === "clash_api")
        return {
          stdout: JSON.stringify({
            connections: [
              {
                metadata: {
                  sourceIP: "192.0.2.3",
                  destinationIP: "203.0.113.1",
                  host: "call.example.net",
                  network: "udp",
                  destinationPort: "3478",
                  protocol: "STUN",
                  processPath: "PRIVATE",
                },
              },
            ],
          }),
        };
      return { code: 2, stdout: JSON.stringify(await reply) };
    },
  },
};
const mod = vm.runInNewContext(
  "(function(){\n" + read("rule_path.js") + "\n})()",
  context,
);
const field = (id) => nodes(dialog).find((n) => n.id === "rule-path-" + id);
const button = (name) =>
  nodes(dialog).find((n) => n.tag === "button" && text(n).includes(name));
const tick = () => new Promise((resolve) => setImmediate(resolve));

(async () => {
  mod.show("wanted", (id) => {
    jumped = id;
  });
  await tick();
  assert.equal(calls.length, 0);
  assert.match(text(dialog), /Телефон/);
  assert.ok(
    nodes(dialog).some(
      (n) => n.tag === "label" && n.for === "rule-path-target",
    ),
  );
  const target = field("target");
  target.value = " HTTPS://user:PRIVATE@Sub.Example.NET:8443/path?PRIVATE#x ";
  field("source").value = "192.0.2.3";
  let resolve;
  reply = new Promise((done) => {
    resolve = done;
  });
  target.keydown({ key: "Enter", preventDefault() {} });
  await tick();
  assert.ok(button("Показать маршрут").disabled);
  assert.match(text(dialog), /Проверяем/);
  assert.deepEqual(calls[0].slice(0, 3), [
    "check_rule_path",
    "wanted",
    "https://sub.example.net:8443",
  ]);
  assert.equal(JSON.parse(calls[0][3]).mode, "simulate");
  assert.equal(JSON.parse(calls[0][3]).source_ip, "192.0.2.3");
  resolve({
    success: false,
    status: "not_matched",
    mode: "simulate",
    domain: "sub.example.net",
    flow_context: {
      network: "tcp",
      port: 8443,
      ip_version: 4,
      protocol: "tls",
      source_ip: "192.0.2.3",
    },
    route: {
      number: 4,
      action: "route",
      outbound: "other-out",
      section: "other",
      matcher: "domain_suffix",
    },
    overlaps: [
      { number: 8, action: "route", outbound: "wanted-out", section: "wanted" },
    ],
    connection: { attempted: false },
  });
  await tick();
  assert.match(text(dialog), /№4.*Нидерланды.*№8/);
  assert.match(text(dialog), /суффикс домена/i);
  assert.doesNotMatch(target.value, /PRIVATE/);
  assert.ok(
    nodes(dialog).some(
      (n) => n.tag === "details" && nodes(n).some((el) => el.tag === "pre"),
    ),
  );
  assert.doesNotMatch(JSON.stringify(calls), /PRIVATE/);
  assert.equal(button("Показать маршрут").disabled, false);
  button("Перейти к правилу").click();
  assert.equal(jumped, "other");

  mod.show("wanted", () => {});
  field("target").value = "example.net";
  reply = {
    status: "indeterminate",
    route: { number: 1, condition: "source_ip_cidr", indeterminate: true },
    flow_context: { network: "tcp", protocol: "tls", port: 443, ip_version: 4 },
    domain: "example.net",
  };
  await button("Проверить соединение").click();
  assert.equal(JSON.parse(calls.at(-1)[3]).mode, "manual");
  assert.match(text(dialog), /Недостаточно данных/);
  await button("Из мониторинга").click();
  assert.deepEqual(calls.at(-1), ["clash_api", "get_connections"]);
  const monitor = field("connections");
  monitor.value = monitor.children[1].value;
  monitor.change();
  assert.equal(field("network").value, "udp");
  assert.equal(field("port").value, "3478");
  assert.equal(field("protocol").value, "stun");
  assert.equal(field("source").value, "192.0.2.3");
  assert.ok(button("Проверить соединение").disabled);
  await button("Показать маршрут").click();
  assert.equal(JSON.parse(calls.at(-1)[3]).destination_ip, "203.0.113.1");
  assert.doesNotMatch(text(dialog), /PRIVATE/);
  reply = new Promise((done) => {
    resolve = done;
  });
  button("Показать маршрут").click();
  button("Отмена").click();
  resolve({ status: "confirmed" });
  await tick();
  assert.equal(dialog, null, "late result reopened a cancelled check");
  console.log("Rule path UI tests passed");
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
