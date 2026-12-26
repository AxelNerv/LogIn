"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const dir = path.join(__dirname, "../luci-app-loghorizon/htdocs/luci-static/resources/view/loghorizon");
const load = (name, env = {}) =>
  Function(
    "baseclass",
    ...Object.keys(env),
    fs.readFileSync(path.join(dir, name + ".js"), "utf8"),
  )({ extend: (v) => v }, ...Object.values(env));
const events = [];
let failure;
const send = (op) => {
  events.push(op);
  if (failure === op) throw new Error("failed");
};
const env = {
  routes: load("quick_routes"),
  uci: { changes: async () => ({ loghorizon: [["set"]], dhcp: [["set"]] }) },
  window: { confirm: () => true },
  document: { documentElement: { lang: "ru" } },
  rpc: {
    declare:
      ({ method }) =>
      async (pkg) =>
        send(method + " " + pkg),
  },
  main: { LOGHORIZON_UCI_PACKAGE: "loghorizon" },
  fs: {
    exec: async (bin, args) => {
      if (bin === "/usr/bin/loghorizon" && args[0] === "restore_native_internet") {
        send("restore_native_internet");
        return { code: 0, stdout: '{"ok":true,"restored":true,"config_preserved":true,"dnsmasq_restored":true}' };
      }
      assert.equal(bin, "/usr/bin/loghorizon-safe");
      send(args.join(" "));
      return { code: 0, stdout: '{"ok":true,"id":"42","armed":true}' };
    },
  },
};
const { trial, describeSmartDetect, describeDnsDoctor, describeRouteGuard, restoreNativeInternet } = load("safety", env);
const test = async () => {
  assert.match(describeSmartDetect({ state: "learned", domain: "yoyo.market" }), /yoyo\.market/);
  assert.match(describeSmartDetect({ state: "direct_ok", host: "ok.example" }), /ok\.example/);
  assert.match(
    describeDnsDoctor({ verdict: "proxy_only_fault", summary_ru: "DNS работает — сломан VPN", hint_ru: "Переключи сервер" }),
    /DNS работает.*Переключи сервер/,
  );
  assert.match(describeRouteGuard({ count: 0 }), /не найдено/);
  assert.match(describeRouteGuard({ count: 2, errors: 1, warnings: 1 }), /2.*1.*1/);
  const rescue = await restoreNativeInternet();
  assert.equal(rescue.ok, true);
  assert.equal(rescue.config_preserved, true);
  events.length = 0;
  await trial();
  assert.deepEqual(events, ["arm", "commit loghorizon", "test 42"]);
  for (const step of ["arm", "commit loghorizon", "test 42"]) {
    events.length = 0;
    failure = step;
    await assert.rejects(trial);
    if (step === "arm") assert.deepEqual(events, ["arm"]);
    else assert.equal(events.at(-1), "rollback 42");
  }

  // Load the split modules together, including the original expert form.
  const klass = { extend: () => klass };
  Object.assign(env, {
    ui: { DynamicList: klass },
    form: { DynamicList: klass },
    localDevices: {},
    rulePath: {},
    _: (v) => v,
    window: { addEventListener() {} },
    network: {},
  });
  env.listImport = load("list_import", env);
  env.ruleEditor = load("rule_editor", env);
  env.advancedValidation = load("advanced_validation", env);
  assert.equal(typeof load("section", env).configureSectionSection, "function");
  console.log("Trial barrier, rollback and expert editor modules OK");
};
test().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
