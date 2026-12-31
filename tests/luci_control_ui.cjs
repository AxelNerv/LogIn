"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const dir = path.resolve(
  __dirname,
  "../luci-app-loghorizon/htdocs/luci-static/resources/view/loghorizon",
);
const read = (name) => fs.readFileSync(path.join(dir, name + ".js"), "utf8");
const load = (name, env = {}) =>
  Function(
    "baseclass",
    ...Object.keys(env),
    read(name),
  )({ extend: (x) => x }, ...Object.values(env));
const routes = load("quick_routes");

class Element {
  constructor(tag) {
    this.tag = tag;
    this.attrs = {};
    this.child = [];
    this.events = {};
    this.value = "";
  }
  setAttribute(k, v) {
    this.attrs[k] = String(v);
    if (k === "value") this.value = String(v);
  }
  getAttribute(k) {
    return this.attrs[k] ?? null;
  }
  removeAttribute(k) {
    delete this.attrs[k];
  }
  addEventListener(type, handler) {
    this.events[type] = handler;
  }
  append(...nodes) {
    this.child.push(...nodes);
    if (this.tag === "select" && !this.value) this.value = this.child[0]?.value || "";
  }
  replaceChildren(...nodes) {
    this.child = [];
    this.append(...nodes);
  }
  set textContent(value) {
    this.replaceChildren(String(value));
  }
  get textContent() {
    return this.child.map((c) => (c instanceof Element ? c.textContent : String(c))).join("");
  }
  all() {
    return [this, ...this.child.flatMap((n) => (n instanceof Element ? n.all() : []))];
  }
  click() {}
  focus() {
    env.document.activeElement = this;
  }
  querySelector(selector) {
    return this.all().find((node) => "#" + node.attrs.id === selector) || null;
  }
  scrollIntoView() {}
  async fire(type) {
    assert.ok(this.events[type], this.tag + " " + type);
    await this.events[type]({ preventDefault() {}, target: this });
  }
}
const byId = (root, id) => {
  const match = root.all().find((n) => n.attrs.id === id);
  assert.ok(match, id);
  return match;
};
const button = (root, label) => {
  const match = root.all().find((n) => n.tag === "button" && n.textContent === label);
  assert.ok(match, label);
  return match;
};
let tick, report;
const table = new Map(),
  writes = [],
  calls = [];
const env = {
  routes,
  crypto: require("node:crypto").webcrypto,
  URL: class extends URL {
    static createObjectURL(blob) {
      report = blob;
      return "blob:test";
    }
  },
  document: { createElement: (t) => new Element(t), documentElement: { lang: "ru" } },
  window: {
    location: {
      hash: "",
      href: "http://lab/luci",
      reload() {
        calls.push("reload");
      },
    },
    confirm: () => true,
    localStorage: { getItem: (k) => table.get(k), setItem: (k, v) => table.set(k, v) },
    addEventListener() {},
    setTimeout() {},
    setInterval(fn) {
      tick = fn;
    },
    clearInterval() {},
  },
  L: { hasViewPermission: () => true },
  localDevices: {
    loadLocalDeviceChoices: async () => ({ "192.168.3.8": "phone", "192.168.3.9": "TV" }),
  },
  main: {
    LOGHORIZON_UCI_PACKAGE: "loghorizon",
    LogHorizonShellMethods: {
      getUiState: async () => ({
        success: true,
        data: { service: { loghorizon: { running: 1 }, sing_box: { running: 1 } } },
      }),
      getClashApiProxies: async () => ({
        success: true,
        data: {
          proxies: {
            "nl-out": { now: "Netherlands", all: ["Netherlands", "backup"] },
            Netherlands: { type: "Socks5", name: "Netherlands" },
            backup: { name: "https://site.test/path/SECRET" },
          },
        },
      }),
      getClashApiConnections: async () => ({ success: true, data: { connections: [{}] } }),
      checkConnectivityPath: async () => {
        calls.push("probe");
        return { success: true, data: { available: 1, ipv4: { dns_available: 1 } } };
      },
    },
  },
  fs: {
    read: async () => "1700000000",
    exec: async (_, args) => {
      calls.push(args);
      if (args[0] === "devices_list") {
        return {
          code: 0,
          stdout: JSON.stringify({
            ok: true,
            wireless_available: true,
            ap_count: 1,
            devices: [
              {
                mac: "aa:bb:cc:dd:ee:02",
                ip: "192.168.3.8",
                name: "phone",
                online: true,
                medium: "wifi",
                ssid: "Sunrise",
                band: "5 ГГц",
                signal: -65,
                rx_bytes: 1048576,
                tx_bytes: 2097152,
                wifi_blocked: false,
              },
            ],
          }),
        };
      }
      if (args[0] === "device_wifi_block") {
        return {
          code: 0,
          stdout: JSON.stringify({
            ok: true,
            mac: args[1],
            wifi_blocked: true,
          }),
        };
      }
      if (args[0] === "select_section_outbound") {
        return {
          code: 0,
          stdout: JSON.stringify({
            ok: true,
            section: args[1],
            selected: args[2],
          }),
        };
      }
      return {
        stdout: JSON.stringify({
          status: "confirmed",
          success: true,
          connection: { confirmed: true },
          route: { number: 4, section: "nl" },
          private: "SECRET",
        }),
      };
    },
  },
};
const nl = {
  ".name": "nl",
  ".type": "section",
  label: "NL",
  action: "connection",
  selector_proxy_links: ["socks://SECRET"],
  domain: "news.example",
};
let rows;
env.uci = {
  load: async () => {},
  unload() {},
  sections: () => structuredClone(rows),
  changes: async () => ({}),
  add: (pkg, type, id) => {
    writes.push({ pkg, type, id });
    return id;
  },
  set: (pkg, id, name, value) => writes.push({ pkg, id, name, value }),
  save: async () => writes.push("save"),
};
env.editor = load("quick_editor", env);
env.rulePath = load("rule_path", env);
env.checks = load("quick_checks", env);
env.faq = load("faq", env);
const center = load("control_center", env);
async function mount() {
  const safety = new Element("div");
  safety.textContent = "Safety panel";
  return center.render(safety);
}
async function preview(root) {
  byId(root, "lc-site").value = "https://EXAMPLE.org/SECRET?token=SECRET";
  byId(root, "lc-target").value = "nl";
  byId(root, "lc-subdomains").checked = true;
  byId(root, "lc-duration").value = "900";
  byId(root, "lc-scope").value = "selected";
  await byId(root, "lc-scope").fire("change");
  byId(root, "lc-device-0").checked = true;
  await byId(root, "lc-editor").fire("submit");
  assert.doesNotMatch(root.textContent, /SECRET/);
  assert.match(byId(root, "lc-preview").textContent, /example.org/);
  assert.match(byId(root, "lc-preview").textContent, /192\.168\.3\.8/);
}
async function test() {
  rows = [nl];
  let root = await mount();
  assert.equal(
    root
      .all()
      .filter((n) => n.tag === "nav")[0]
      .all()
      .filter((n) => n.tag === "a").length,
    6,
  );
  assert.ok(byId(root, "lc-routing").textContent.includes("Safety panel"));
  const ids = root
    .all()
    .map((n) => n.attrs.id)
    .filter(Boolean);
  assert.equal(ids.length, new Set(ids).size);
  assert.deepEqual(calls, []);
  assert.match(byId(root, "lc-connections").textContent, /Netherlands/);
  assert.doesNotMatch(root.textContent, /SECRET/);
  await button(root, "Проверить интернет и DNS").fire("click");
  assert.deepEqual(calls.splice(0), ["probe"]);
  assert.match(byId(root, "lc-overview").textContent, /Есть ответ/);
  await button(root, "Проверить").fire("click");
  byId(root, "lc-address").value = "https://news.example:8443/path/SECRET?secret=SECRET";
  byId(root, "lc-check-device").value = "192.168.3.8";
  await button(root, "Проверить соединение").fire("click");
  assert.equal(calls[0][1], "nl");
  assert.equal(calls[0][2], "https://news.example:8443");
  assert.equal(JSON.parse(calls.shift()[3]).source_ip, "192.168.3.8");
  assert.match(byId(root, "lc-checks").textContent, /Соединение подтверждено/);
  assert.doesNotMatch(root.textContent, /SECRET/);
  const batchChoice = byId(root, "lc-checks")
    .all()
    .find((n) => n.attrs.type === "checkbox");
  batchChoice.checked = true;
  await button(root, "Проверить выбранные сайты").fire("click");
  assert.equal(JSON.parse(calls.shift()[3]).mode, "manual");
  await button(root, "Скачать обезличенный отчёт").fire("click");
  assert.deepEqual(JSON.parse(await report.text()), {
    results: [{ index: 1, mode: "manual", status: "confirmed", confirmed: true }],
  });
  byId(root, "lc-scope").value = "phone";
  await byId(root, "lc-scope").fire("change");
  byId(root, "lc-device-0").checked = true;
  await button(root, "Запомнить состав группы").fire("click");
  await byId(root, "lc-scope").fire("change");
  assert.equal(byId(root, "lc-device-0").checked, true);
  assert.deepEqual(writes, []);
  await button(root, "В избранное").fire("click");
  assert.match(byId(root, "lc-overview").textContent, /news\.example/);
  assert.doesNotMatch(JSON.stringify([...table]), /SECRET/);
  await preview(root);
  await byId(root, "lc-editor").fire("input");
  assert.equal(byId(root, "lc-preview").textContent, "");
  await preview(root);
  assert.equal(writes.length, 0);
  rows.push({ ...nl, ".name": "new" });
  await button(root, "Сохранить в LuCI").fire("click");
  assert.equal(writes.length, 0, "stale preview saved");
  rows = [nl];
  root = await mount();
  await preview(root);
  await button(root, "Сохранить в LuCI").fire("click");
  assert.equal(writes.at(-1), "save");
  assert.equal(writes[0].type, "section");
  assert.ok(writes.slice(0, -1).every((w) => w.pkg === "loghorizon" && w.id === writes[0].id));
  const options = Object.fromEntries(writes.slice(1, -1).map((w) => [w.name, w.value]));
  assert.deepEqual(options.source_ip_cidr, ["192.168.3.8"]);
  assert.equal(options.domain, "example.org");
  assert.ok(Math.abs(+options.temporary_until - Date.now() / 1000 - 900) < 3);
  assert.doesNotMatch(JSON.stringify(writes), /SECRET/);
  rows.push({ ...options, ".name": writes[0].id, ".type": "section" });
  root = await mount();
  writes.length = 0;
  await button(root, "Отключить правило").fire("click");
  assert.deepEqual(writes, [
    { pkg: "loghorizon", id: rows[1][".name"], name: "enabled", value: "0" },
    "save",
  ]);
  rows[1].enabled = "0";
  root = await mount();
  writes.length = 0;
  await button(root, "Вернуть правило").fire("click");
  assert.deepEqual(writes, [
    { pkg: "loghorizon", id: rows[1][".name"], name: "enabled", value: "1" },
    "save",
  ]);
  rows[1].enabled = "1";
  rows[1].temporary_until = String(Math.floor(Date.now() / 1000) + 2);
  root = await mount();
  root.isConnected = true;
  const time = Date.now;
  try {
    Date.now = () => time() + 5000;
    tick();
    assert.match(root.textContent, /Срок истёк/);
    assert.ok(!root.all().some((n) => n.tag === "button" && n.textContent === "Отключить правило"));
  } finally {
    Date.now = time;
  }
  rows = [
    { ...nl, domain: Array.from({ length: 2000 }, (_, i) => "host" + i + ".example").join(" ") },
  ];
  root = await mount();
  assert.ok(root.all().length < 500, "large lists must not create one checkbox per domain");
  const search = byId(root, "lc-search");
  search.value = "host1989.example";
  await search.fire("input");
  assert.match(byId(root, "lc-routing").textContent, /host1989.example/);
  rows = [nl];
  env.L.hasViewPermission = () => false;
  root = await mount();
  assert.ok(!root.all().some((n) => n.tag === "button" && n.textContent === "Отключить правило"));
  assert.equal(calls.filter((c) => c !== "reload").length, 0, "automatic network probe");
  const entryEnv = {
    ...env,
    view: { extend: (x) => x },
    center,
    main: {
      ...env.main,
      injectGlobalStyles() {},
      mountNotifications() {},
      LOGIN_BRAND: { wordmark: {} },
    },
    safety: { render: () => new Element("aside") },
    _: (x) => x,
    E: (tag, attrs, children) => ({ tag, attrs, children }),
    document: { ...env.document, getElementById: () => null },
    MutationObserver: class {
      observe() {}
    },
  };
  const entry = load("loghorizon", entryEnv);
  assert.equal(entry.handleSave, null);
  const shell = await entry.render();
  assert.match(shell.children[1].attrs.href, /expert=1/);
  assert.ok(
    byId(shell.children[2], "lc-routing")
      .all()
      .some((el) => el.tag === "aside"),
  );
  env.window.location.href += "?expert=1";
  assert.ok(!Object.hasOwn(load("loghorizon", entryEnv), "handleSave"));
  env.L.hasViewPermission = () => true;
  rows = [nl];
  root = await mount();
  calls.length = 0;
  // Subscription location selector in Simple Mode
  const locPicker = byId(root, "lc-loc-nl");
  locPicker.value = "backup";
  await button(root, "Выбрать локацию").fire("click");
  assert.deepEqual(calls.shift(), ["select_section_outbound", "nl", "backup"]);
  // Connected devices & Wi-Fi block in Simple Mode
  await button(root, "Обновить список устройств").fire("click");
  assert.deepEqual(calls.shift(), ["devices_list"]);
  assert.match(byId(root, "lc-devices").textContent, /Wi-Fi · 5 ГГц · -65 dBm · Онлайн/);
  await button(root, "Заблокировать Wi-Fi").fire("click");
  assert.deepEqual(calls.shift(), ["device_wifi_block", "aa:bb:cc:dd:ee:02"]);
  assert.deepEqual(calls.shift(), ["devices_list"]);
  // Quick create Discord FullAuto writes UCI list array for ports (not comma string)
  rows = [
    nl,
    {
      ".name": "discord_voice",
      ".type": "section",
      enabled: "1",
      action: "zapret",
      domain_ip_lists: ["/etc/loghorizon/lists/discord-subnets.txt"],
      ports: ["19294-19344", "50000-65535"],
      nfqws_opt: "--filter-udp=19294-19344,50000-65535 --dpi-desync=fake",
    },
  ];
  root = await mount();
  writes.length = 0;
  await button(root, "Создать секцию Discord FullAuto").fire("click");
  const discordPortsWrite = writes.find((w) => w && w.id === "discord" && w.name === "ports");
  assert.deepEqual(discordPortsWrite.value, ["443", "2053", "2083", "2087", "2096", "8443"]);
  // Simple Mode Apply changes bar + quick Telegram DPI preset
  root = await mount();
  assert.ok(byId(root, "lc-apply-bar"));
  assert.ok(button(root, "Применить изменения"));
  writes.length = 0;
  await button(root, "Создать секцию Telegram DPI").fire("click");
  const tgAutoWrite = writes.find((w) => w && w.id === "telegram" && w.name === "dpi_autotune");
  const tgPreferWrite = writes.find((w) => w && w.id === "telegram" && w.name === "dpi_prefer_over_vpn");
  const tgListsWrite = writes.find((w) => w && w.id === "telegram" && w.name === "community_lists");
  const tgOptWrite = writes.find((w) => w && w.id === "telegram" && w.name === "nfqws_opt");
  assert.equal(tgAutoWrite.value, "1");
  assert.equal(tgPreferWrite.value, "1");
  assert.deepEqual(tgListsWrite.value, ["telegram"]);
  assert.match(tgOptWrite.value, /--filter-l7=unknown/);
  console.log("LuCI control center DOM and save checks passed");
}
module.exports = {
  env,
  load,
  Element,
  byId,
  button,
  calls,
  writes,
  table,
  nl,
  setRows(value) {
    rows = value;
  },
};

if (require.main === module) {
  test().catch((error) => {
    console.error(error);
    process.exitCode = 1;
  });
}
