const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const base = path.join(
  __dirname,
  "../luci-app-loghorizon/htdocs/luci-static/resources/view/loghorizon",
);
const source = fs.readFileSync(path.join(base, "dpi_autotune.js"), "utf8");
const entry = fs.readFileSync(path.join(base, "loghorizon.js"), "utf8");
assert.match(entry, /require view\.loghorizon\.dpi_autotune as dpiAuto/);
assert.match(entry, /dpiAuto\.createContent\(autoSection\)/);
new vm.Script("(function(){\n" + entry + "\n})");
function E(tag, attrs = {}, children = []) {
  return {
    tag,
    ...attrs,
    children,
    isConnected: true,
    value: attrs.value ?? children[0]?.value,
    replaceChildren(...items) {
      this.children = items;
    },
  };
}
function nodes(node) {
  return [node].concat((node.children || []).flatMap(nodes));
}
const calls = [];
let visible,
  state = { phase: "idle", running: false };
const mocks = {
  document: {
    documentElement: { lang: "ru" },
    createTextNode: (text) => ({ text }),
  },
  E,
  form: {},
  baseclass: { extend: (x) => x },
  setTimeout: () => 0,
  clearTimeout: () => {},
  fs: {
    exec: async (bin, args) => {
      assert.equal(bin, "/usr/bin/loghorizon");
      calls.push([...args]);
      return { code: 0, stdout: JSON.stringify(state) };
    },
  },
  IntersectionObserver: class {
    constructor(cb) {
      visible = cb;
    }
    observe() {}
  },
};
const moduleUI = vm.runInNewContext(
  "(function(){\n" + source + "\n})()",
  mocks,
);
const option = {};
moduleUI.createContent({ option: () => option });
const panel = option.cfgvalue();
const [start, stop] = nodes(panel).filter((n) => n.tag === "button");
const [target, mode] = nodes(panel).filter((n) => n.tag === "select");
assert.equal(calls.length, 0);
// Discord FullAuto, YouTube and Telegram are primary options; manual RTC ports sit inside optgroup
assert.equal(target.children[0].value, "discord_full");
assert.ok(target.children.some((c) => c.value === "telegram"));
const manualGroup = target.children.find((c) => c.tag === "optgroup");
assert.ok(manualGroup && manualGroup.children.some((c) => c.value === "rtc2096"));
target.value = "youtube";
mode.value = "auto";
target.onchange();
assert.equal(mode.value, "auto");
assert.equal(start.type, "button");
assert.equal(stop.type, "button");
(async () => {
  visible([{ isIntersecting: true }]);
  await new Promise((resolve) => setImmediate(resolve));
  target.value = "rtc2096";
  mode.value = "watch";
  state = {
    running: true,
    phase: "starting",
    target: "rtc2096",
    cycles: 0,
    cycle: 1,
  };
  await start.onclick();
  assert.ok(start.disabled && !stop.disabled);
  state = { running: false, phase: "cancelled" };
  await stop.onclick();
  assert.ok(!start.disabled && stop.disabled);
  state = {
    phase: "complete",
    running: false,
    decision: "keep",
    target: "rtc2096",
    winner: "overlap681",
    profile: "--filter-tcp=2096",
    rows: [{ id: "overlap681", ok: 5, n: 5, median: 170 }],
  };
  visible([{ isIntersecting: true }]);
  await new Promise((resolve) => setImmediate(resolve));
  const rendered = nodes(panel)
    .map((n) => n.text)
    .join(" ");
  assert.match(rendered, /5 \/ 5/);
  assert.match(rendered, /170 мс/);
  assert.match(rendered, /Оставить сохранённый/);
  assert.deepEqual(calls.filter((c) => c[0] !== "dpi_auto_sections"), [
    ["dpi_auto_status"],
    ["dpi_auto_start", "rtc2096", "watch"],
    ["dpi_auto_stop"],
    ["dpi_auto_status"],
  ]);
  state = {
    running: true, phase: "waiting", target: "discord_full", section: "discord", automatic: true, cycles: 0,
    cycle: 2,
    scanned: { gateway: "gateway.discord.gg", media: "cdn.discordapp.com", rtc_ports: [2096, 2053], voice_udp_ok: true, voice_udp_flows: 1 },
    switched: {id: "overlap768", port: 2096, expires: 1797600000, restore_pending: true},
    quarantine: [{id: "short", strikes: 2, remaining: 840, until_at: 1797600840}],
    rows: [{id: "overlap681", ok: 3, n: 5, slow: true, failures: {stall_16k: 2}}],
  };
  target.value = "discord_full";
  target.onchange();
  mode.value = "auto";
  mode.onchange();
  await start.onclick();
  assert.deepEqual(calls.filter((c) => c[0] !== "dpi_auto_sections").at(-1), ["dpi_auto_start", "discord_full", "auto"]);
  assert.equal(mode.value, "auto");
  const autoText = nodes(panel).map((n) => n.text).join(" ");
  assert.match(autoText, /Украшения\/CDN: cdn\.discordapp\.com/);
  assert.match(autoText, /Видео\/экран RTC: TCP 2096, 2053/);
  assert.match(autoText, /Голос UDP: защищён/);
  assert.match(autoText, /Для новых подключений.*overlap768.*2096.*ждёт паузу в звонке/);
  assert.match(autoText, /Карантин стратегий:.*short \(14м, ур\.2\)/);
  assert.match(autoText, /залипание 16 КБ \(ТСПУ\) × 2/);
  assert.match(autoText, /Медленно/);
  assert.match(source, /#cbi-loghorizon-dpi_autotune > h3 \{display:none\}/);
  const endurance = nodes(panel).find((n) => n.tag === "details" && n.class === "la-endurance");
  assert.ok(endurance);
  state = {
    phase: "complete",
    running: false,
    target: "auto",
    host: "c-arn02.discord.media",
    port: 2096,
    section: "discord",
    discovered_ports: [2096, 2053],
    duration: 300,
    elapsed: 300,
    addresses: 2,
    decision: "candidate",
    winner: "overlap768",
    merged_strategy: "--filter-tcp=2096 --dpi-desync=multisplit",
    rows: [
      {
        id: "overlap681",
        hello: 2,
        ok: 2,
        samples: [
          { reason: "held", replies: 21, rto: 0, http: 403 },
          { reason: "retransmit", replies: 21, rto: 1, http: 403 },
        ],
      },
      {
        id: "overlap768",
        hello: 1,
        ok: 0,
        samples: [
          { reason: "hello_timeout", replies: 0, rto: 0 },
          { reason: "closed", replies: 3, rto: 0, http: 403 },
        ],
      },
    ],
  };
  endurance.open = true;
  endurance.ontoggle();
  await new Promise((resolve) => setImmediate(resolve));
  const enduranceText = nodes(endurance)
    .map((n) => (typeof n === "string" ? n : n.text))
    .join(" ");
  assert.match(enduranceText, /c-arn02\.discord\.media:2096/);
  assert.match(enduranceText, /TCP 2096, 2053/);
  assert.match(enduranceText, /готово/);
  assert.match(enduranceText, /повторы TCP \(RTO\)/);
  assert.match(enduranceText, /HELLO: тайм-аут/);
  assert.match(enduranceText, /разрыв соединения/);
  assert.match(enduranceText, /Применить самую стабильную стратегию/);
  // Real-time stall recovery chip renders when state includes realtime_recovery/stall_host
  state = {
    phase: "complete",
    running: false,
    decision: "candidate",
    target: "stall:telegram:web.telegram.org:443",
    section: "telegram",
    realtime_recovery: true,
    stall_host: "web.telegram.org",
    winner: "hostfakesplit",
    rows: [{ id: "hostfakesplit", ok: 2, n: 2, median: 180 }],
  };
  visible([{ isIntersecting: true }]);
  await new Promise((resolve) => setImmediate(resolve));
  const recoveryText = nodes(panel)
    .map((n) => n.text || "")
    .join(" ");
  assert.match(recoveryText, /Восстановление в реальном времени: web\.telegram\.org/);
  console.log("DPI autotune LuCI checks passed");
})().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
