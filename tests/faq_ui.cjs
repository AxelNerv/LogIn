"use strict";
const assert = require("node:assert/strict");
const {
  env,
  load,
  Element,
  byId,
  button,
  calls,
  writes,
  table,
  nl,
  setRows,
} = require("./luci_control_ui.cjs");

// Render the real safety panel. Only its normal read operations are allowed.
const reads = [];
const events = {};
env.window.addEventListener = (name, handler) => {
  events[name] = handler;
};
env.document.createTextNode = String;
env.E = (tag, attrs = {}, children = []) => {
  const node = new Element(tag);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
  node.append(...[children].flat());
  return node;
};
env.rpc = { declare: () => () => writes.push("commit") };
env.uci.get = () => ({});
env.fs.exec = async (path, args) => {
  reads.push([path, ...args]);
  return { code: 0, stdout: JSON.stringify({ ok: true, entries: [], state: "disabled" }) };
};
env.window.confirm = () => writes.push("confirm");
const api = env.main.LogHorizonShellMethods;
const id = (el) => el.attrs.id;
const focused = () => id(env.document.activeElement);
const visible = (el) =>
  el
    .all()
    .filter((n) => n.tag === "details" && !n.hidden)
    .map(id);
const click = (el, label) => button(el, label).fire("click");
const enter = async (el, value) => {
  el.value = value;
  await el.fire("input");
};

async function mount(lang, writable) {
  env.document.documentElement.lang = lang;
  env.L.hasViewPermission = () => writable;
  env.window.location.href = "http://lab/luci#faq";
  env.window.location.hash = "#faq";
  const safety = load("safety", env);
  const center = load("control_center", env);
  const root = await center.render(safety.render());
  await new Promise((resolve) => setImmediate(resolve));
  return root;
}

async function test() {
  setRows([
    { ...nl, ".name": "skip", enabled: "0" },
    { ...nl, ".name": "dns", action: "dns", domain: "example", source_ip_cidr: ["192.168.3.8"] },
    nl,
    { ...nl, ".name": "other", source_ip_cidr: ["192.168.3.9"] },
    { ...nl, ".name": "old", temporary_until: "1" },
    { ...nl, ".name": "list", domain: "", rule_set: "https://private/SECRET" },
  ]);
  api.checkLogs = async () => {
    calls.push("logs");
    return {
      success: true,
      data: "daemon.err loghorizon SECRET\nWARNING SECRET\nINFO SECRET\n[FATAL] SECRET",
    };
  };
  let resolveProbe;
  api.checkFakeIP = () => {
    calls.push("fakeip");
    return new Promise((done) => {
      resolveProbe = done;
    });
  };
  const root = await mount("ru-RU", true);
  const faq = byId(root, "lc-faq");
  const topic = (key) => byId(faq, "lc-faq-" + key);
  assert.equal(faq.hidden, false);
  assert.equal(root.all().find((el) => el.attrs.href === "#faq").attrs["aria-current"], "page");
  assert.equal(visible(faq).length, 8);
  for (const key of [
    "dns",
    "vpn",
    "site",
    "rules",
    "recovery",
    "update",
    "logs",
    "import",
  ]) {
    assert.equal(topic(key).child[0].tag, "summary");
    assert.ok(
      topic(key)
        .all()
        .some((el) => ["button", "a"].includes(el.tag)),
    );
  }
  assert.match(faq.textContent, /парол/i);
  assert.match(faq.textContent, /3x-ui/i);
  assert.doesNotMatch(faq.textContent, /SECRET|1\.14|undefined/);
  assert.ok(!faq.all().some((el) => el.attrs.type === "password"));
  assert.deepEqual(reads.map((r) => r[1]).sort(), ["history", "self_heal_status", "smart_detect_status"]);
  assert.deepEqual(calls, []);

  const search = topic("search");
  assert.ok(faq.all().some((n) => n.tag === "label" && n.attrs.for === id(search)));
  await enter(search, "  fAkEiP  dns ");
  assert.deepEqual(visible(faq), ["lc-faq-dns"]);
  await enter(search, "VPN не работает");
  assert.ok(!topic("vpn").hidden);
  await enter(search, "match_response");
  assert.deepEqual(visible(faq), ["lc-faq-dns"]);
  await enter(search, "ошибка обновления");
  assert.ok(!topic("update").hidden);
  await enter(search, "отчет");
  assert.ok(!topic("logs").hidden);
  await enter(search, "NOT-FOUND/SECRET");
  assert.deepEqual(visible(faq), []);
  assert.match(topic("count").textContent, /ничего/i);
  assert.equal(topic("count").attrs.role, "status");
  assert.doesNotMatch(faq.textContent, /SECRET/);
  await click(faq, "Очистить поиск");
  assert.equal(focused(), id(search));
  assert.equal(visible(faq).length, 8);
  assert.deepEqual(calls, []);

  const probe = button(topic("dns"), "Проверить FakeIP");
  const pending = probe.fire("click");
  await probe.fire("click");
  assert.deepEqual(calls.splice(0), ["fakeip"]);
  assert.match(topic("dns").textContent, /Проверяем/);
  assert.equal(probe.attrs["aria-disabled"], "true");
  resolveProbe({ success: true, data: { fakeip: false, IP: "SECRET" } });
  await pending;
  assert.match(topic("dns").textContent, /FakeIP не обнаружен/);
  assert.notEqual(probe.attrs["aria-disabled"], "true");
  api.checkFakeIP = async () => ({ success: true, data: { fakeip: true } });
  await probe.fire("click");
  assert.match(topic("dns").textContent, /FakeIP работает/);
  for (const bad of [
    { success: false, error: "SECRET" },
    { success: true, data: {} },
  ]) {
    api.checkFakeIP = async () => bad;
    await probe.fire("click");
    assert.match(topic("dns").textContent, /Проверка недоступна/);
    assert.doesNotMatch(topic("dns").textContent, /FakeIP работает|SECRET/);
  }
  api.getUiState = async () => ({
    success: true,
    data: {
      service: { loghorizon: { running: 1 }, sing_box: { running: 0 } },
      actions: {
        component: [{ running: true }, { running: false, success: false, message: "SECRET" }],
        subscription: [],
      },
    },
  });
  await click(topic("vpn"), "Проверить службы");
  assert.match(topic("vpn").textContent, /sing-box · остановлен/);
  await click(topic("update"), "Проверить задачи");
  assert.match(topic("update").textContent, /Выполняется 1.*Ошибок 1/);
  assert.match(topic("update").textContent, /Нет данных/);
  api.checkConnectivityPath = async () => ({
    success: true,
    data: {
      available: 1,
      ipv4: { dns_available: 1 },
      user_servers: { server_count: 2, successful_servers: 1, servers: [{ name: "SECRET" }] },
    },
  });
  await click(topic("vpn"), "Проверить сеть и выходы");
  assert.match(topic("vpn").textContent, /1 из 2/);
  assert.match(topic("vpn").textContent, /DNS · есть ответ/);
  api.checkConnectivityPath = async () => ({
    success: true,
    data: {
      available: 0,
      ipv4: { dns_available: 0 },
      ipv6: { dns_available: 0 },
      user_servers: { skipped: 1, reason: "SECRET" },
    },
  });
  await click(topic("vpn"), "Проверить сеть и выходы");
  assert.match(topic("vpn").textContent, /DNS · нет ответа.*не проверены/);
  api.checkConnectivityPath = async () => ({
    success: true,
    data: { summary: "diagnostic_tools_missing" },
  });
  await click(topic("vpn"), "Проверить сеть и выходы");
  assert.match(topic("vpn").textContent, /curl.*dig/);
  assert.doesNotMatch(topic("vpn").textContent, /1 из 2/);
  api.getUiState = async () => ({
    success: true,
    data: {
      actions: {
        component: [{ running: false, message: "SECRET" }],
        subscription: [{ running: false, success: true }],
      },
    },
  });
  await click(topic("update"), "Проверить задачи");
  assert.match(topic("update").textContent, /Компоненты · Нет данных.*Успешно 1/);
  await click(topic("logs"), "Сводка по журналу");
  assert.deepEqual(calls.splice(0), ["logs"]);
  assert.match(topic("logs").textContent, /Строк · 4.*ERR.*2.*WARN.*1/);
  api.checkLogs = async () => ({ success: false, data: "SECRET" });
  await click(topic("logs"), "Сводка по журналу");
  assert.doesNotMatch(topic("logs").textContent, /Строк · 4|SECRET/);
  api.getClashApiConnections = async () => ({
    success: true,
    data: { connections: [{ host: "SECRET" }] },
  });
  await click(topic("logs"), "Посчитать соединения");
  assert.match(topic("logs").textContent, /Активных соединений · 1/);
  api.getClashApiConnections = async () => {
    throw new Error("SECRET");
  };
  await click(topic("logs"), "Посчитать соединения");
  assert.match(topic("logs").textContent, /Проверка недоступна/);
  assert.doesNotMatch(faq.textContent, /SECRET/);

  await enter(search, "fakeip");
  await click(topic("dns"), "Сверить домен с правилами");
  const host = topic("host");
  const device = topic("device");
  const results = topic("matches");
  assert.equal(topic("rules").open, true);
  assert.equal(topic("rules").hidden, false);
  assert.equal(focused(), id(host));
  assert.equal(search.value, "");
  for (const bad of [
    "user:SECRET@news.example",
    "https://news.example/SECRET",
    "site.test?key=SECRET",
    "127.0.0.1",
  ]) {
    host.value = bad;
    await topic("lookup").fire("submit");
    assert.match(results.textContent, /Только домен/);
    assert.doesNotMatch(results.textContent, /SECRET/);
  }
  host.value = "CDN.News.Example";
  device.value = "192.168.3.8";
  await topic("lookup").fire("submit");
  assert.match(results.textContent, /№2.*DNS.*№3/);
  assert.doesNotMatch(results.textContent, /№[145]|SECRET/);
  assert.match(results.textContent, /Требуют проверки · 1/);
  device.value = "192.168.3.9";
  await device.fire("change");
  assert.equal(results.textContent, "");
  await topic("lookup").fire("submit");
  assert.match(results.textContent, /№3.*№4/);
  assert.doesNotMatch(results.textContent, /№2/);
  await click(results, "Открыть правило №3");
  assert.equal(env.window.location.hash, "routing");
  assert.equal(focused(), "lc-search");
  assert.equal(byId(root, "lc-search").value, "nl");
  const back = () =>
    root
      .all()
      .find((n) => n.attrs.href === "#faq")
      .fire("click");
  await back();
  const shortcut = button(results, "Проверить маршрут №3");
  shortcut.focus();
  faq.events.focusin({ target: shortcut });
  await shortcut.fire("click");
  assert.equal(focused(), "lc-address");
  assert.equal(byId(root, "lc-expected").value, "nl");
  assert.equal(byId(root, "lc-address").value, "cdn.news.example");
  assert.equal(byId(root, "lc-check-device").value, device.value);
  env.window.location.hash = "#faq";
  events.hashchange();
  assert.equal(env.document.activeElement, shortcut);
  assert.equal(topic("rules").open, true);
  await enter(host, "other.test");
  assert.equal(results.textContent, "");
  for (const [key, label, target] of [
    ["recovery", "Перейти к откату", "lc-recovery"],
    ["site", "Добавить сайт и домены входа", "lc-site"],
  ]) {
    await click(topic(key), label);
    assert.equal(focused(), target);
    assert.equal(byId(root, "lc-routing").hidden, false);
    await back();
    assert.equal(env.document.activeElement.tag, "h2");
  }
  const link = topic("import")
    .all()
    .find((n) => n.tag === "a");
  assert.equal(link.attrs.href, "http://lab/luci?expert=1");
  assert.deepEqual(writes, []);
  assert.equal(table.size, 0);
  assert.deepEqual(reads.map((r) => r[1]).sort(), ["history", "self_heal_status", "smart_detect_status"]);
  assert.deepEqual(calls, []);

  setRows([]);
  const limited = await mount("en-US", false);
  const en = byId(limited, "lc-faq");
  assert.match(en.textContent, /Read-only/);
  assert.ok(!en.all().some((n) => n.tag === "button" && n.textContent === "Open route check"));
  await click(en, "Find rules");
  assert.equal(focused(), "lc-search");
  assert.doesNotMatch(en.textContent, /[а-яё]|SECRET|1\.14/i);
  assert.ok(
    !en
      .all()
      .some((n) => n.tag === "button" && /rollback|403 settings|add site/i.test(n.textContent)),
  );
  await enter(byId(en, "lc-faq-search"), "subscription 3x-ui");
  assert.deepEqual(visible(en), ["lc-faq-import"]);
  await click(en, "Clear search");
  await click(en, "Check FakeIP");
  assert.match(en.textContent, /Check unavailable/);
  assert.deepEqual(writes, []);
  assert.equal(reads.length, 3);
  console.log("FAQ navigation, local rule lookup, diagnostics, privacy and permissions passed");
}

test().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
