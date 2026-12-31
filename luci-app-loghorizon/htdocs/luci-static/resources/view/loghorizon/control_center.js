"use strict";
"require baseclass";
"require fs";
"require rpc";
"require uci";
"require view.loghorizon.main as main";
"require view.loghorizon.local_devices as localDevices";
"require view.loghorizon.quick_routes as routes";
"require view.loghorizon.quick_editor as editor";
"require view.loghorizon.quick_checks as checks";
"require view.loghorizon.faq as faq";

const pkg = main.LOGHORIZON_UCI_PACKAGE;
const uciCommit =
  typeof rpc !== "undefined" && typeof rpc.declare === "function"
    ? rpc.declare({ object: "uci", method: "commit", params: ["config"], reject: true })
    : null;
const english = /^en/i.test(document.documentElement.lang || "");
const t = (ru, en) => (english ? en : ru);
const now = () => Math.floor(Date.now() / 1000);
const stamp = (seconds) => new Date(seconds * 1000).toLocaleString(english ? "en" : "ru");
const empty = t("Нет данных", "No data");
const allDevices = t("Все устройства", "All devices");

// Use text nodes for every value received from the router or the browser.
function h(tag, attrs, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (typeof value === "function") node.addEventListener(key, value);
    else if (value != null) node.setAttribute(key, value);
  }
  node.append(...children.filter((c) => c != null));
  return node;
}
const button = (label, click, cls = "") =>
  h("button", { type: "button", class: cls, click }, label);
const field = (label, el) =>
  h("div", { class: "lc-field" }, h("label", { for: el.getAttribute("id") }, label), el);
const select = (id, values) =>
  h("select", { id }, ...values.map(([value, name]) => h("option", { value }, name)));
const note = (text) => h("p", { class: "lc-note" }, text);
const card = (title, ...nodes) => h("section", { class: "lc-card" }, h("h3", {}, title), ...nodes);
const line = (...nodes) => h("div", { class: "lc-line" }, ...nodes);
const helpers = { h, t, button, field, select, note, card, now, stamp };
const store = (key, items) =>
  window.localStorage.setItem("login.center." + key, JSON.stringify(items));
function read(key) {
  try {
    const value = JSON.parse(window.localStorage.getItem("login.center." + key));
    return Array.isArray(value) ? value.filter((v) => typeof v === "string") : [];
  } catch {
    return [];
  }
}

function overview(serverNames, serverPickers, writable) {
  const api = main.LogHorizonShellMethods;
  const stats = h("div", { class: "lc-stats" });
  const updated = note("");
  const message = h("p", { role: "status" });
  let sampled = 0,
    checked = 0,
    service,
    count,
    lastUpdate,
    probe,
    clashMode = "rule";
  try {
    const savedMode = window.sessionStorage?.getItem("login.center.clash_mode");
    if (savedMode === "rule" || savedMode === "global" || savedMode === "direct") {
      clashMode = savedMode;
    }
  } catch {}
  const modeLabels = {
    rule: t("Обычный (правила)", "Normal (rules)"),
    global: t("Всё через VPN", "All via VPN"),
    direct: t("Напрямую (без VPN)", "Direct (bypass VPN)"),
  };
  const modeStatus = note("");
  const modeButtons = ["rule", "global", "direct"].map((modeKey) => {
    const btn = button(modeLabels[modeKey], async () => {
      if (!writable) return;
      modeButtons.forEach((b) => (b.disabled = true));
      modeStatus.textContent = t("Переключаем профиль…", "Switching profile…");
      try {
        const res = await fs.exec("/usr/bin/loghorizon", ["clash_mode", modeKey]);
        const data = JSON.parse((res.stdout || "").trim().split("\n").pop() || "{}");
        if (res.code || !data.ok) throw new Error("failed");
        clashMode = data.mode || modeKey;
        try {
          window.sessionStorage?.setItem("login.center.clash_mode", clashMode);
        } catch {}
        updateModeButtons();
        modeStatus.textContent =
          t("Активный профиль (0 мс): ", "Active profile (0 ms): ") +
          (modeLabels[clashMode] || clashMode);
      } catch {
        modeStatus.textContent = t(
          "Не удалось переключить режим (проверь Clash API / sing-box).",
          "Could not switch mode (check Clash API / sing-box).",
        );
      } finally {
        modeButtons.forEach((b) => (b.disabled = !writable));
      }
    });
    btn.setAttribute("data-mode", modeKey);
    if (!writable) btn.disabled = true;
    return btn;
  });
  function updateModeButtons() {
    modeButtons.forEach((b) => {
      const active = b.getAttribute("data-mode") === clashMode;
      b.setAttribute("class", active ? "lc-primary" : "");
      b.setAttribute("aria-pressed", active ? "true" : "false");
    });
    if (clashMode && modeLabels[clashMode]) {
      modeStatus.textContent =
        t("Активный профиль (0 мс): ", "Active profile (0 ms): ") + modeLabels[clashMode];
    }
  }
  const status = (value) =>
    value == null
      ? empty
      : Number(value) === 1
        ? t("Работает", "Running")
        : t("Остановлен", "Stopped");
  const metric = (label, value) => h("div", {}, h("span", {}, label), h("strong", {}, value));
  function display() {
    const dns = [probe?.ipv4?.dns_available, probe?.ipv6?.dns_available].filter((v) => v != null);
    const unknown = t("Не проверялось", "Not checked");
    stats.replaceChildren(
      metric("logIn", status(service?.loghorizon?.running)),
      metric("sing-box", status(service?.sing_box?.running)),
      metric(
        t("Интернет", "Internet"),
        probe?.available == null
          ? unknown
          : Number(probe.available) === 1
            ? t("Есть ответ", "Reachable")
            : t("Нет ответа", "No response"),
      ),
      metric(
        "DNS",
        dns.length
          ? dns.some((v) => Number(v) === 1)
            ? t("Есть ответ", "Resolved")
            : t("Нет ответа", "No response")
          : Number(service?.loghorizon?.dns_configured) === 1
            ? t("Настроен · без теста", "Configured · untested")
            : unknown,
      ),
      metric(t("Активных соединений", "Active connections"), count == null ? empty : String(count)),
      metric(t("Списки обновлены", "Lists updated"), lastUpdate > 0 ? stamp(lastUpdate) : empty),
    );
    age();
  }
  function age() {
    const when = (time) => stamp(time) + (now() - time >= 300 ? t(" · устарело", " · stale") : "");
    updated.textContent =
      (sampled ? t("Снимок состояния · ", "Status snapshot · ") + when(sampled) : "") +
      (checked ? t(" / Сеть · ", " / Network · ") + when(checked) : "");
  }
  async function refresh() {
    reload.disabled = true;
    const [state, live, time, selectors] = await Promise.allSettled([
      api.getUiState(),
      api.getClashApiConnections(),
      fs.read("/var/run/loghorizon/list-update.timestamp"),
      api.getClashApiProxies(),
    ]);
    service = state.value?.success ? state.value.data?.service : null;
    const reportedMode = service?.sing_box?.clash_mode || state.value?.data?.clash_mode;
    if (reportedMode === "rule" || reportedMode === "global" || reportedMode === "direct") {
      clashMode = reportedMode;
      updateModeButtons();
    }
    const active = live.value?.data?.connections;
    count = live.value?.success && Array.isArray(active) ? active.length : null;
    const proxies = selectors.value?.success ? selectors.value.data?.proxies : null;
    for (const [id, node] of serverNames) {
      const selector = proxies?.[routes.outboundTag(id)];
      const current = routes.safeLabel(selector?.now, empty);
      const nestedNow =
        selector?.now && proxies?.[selector.now]?.now
          ? routes.safeLabel(proxies[selector.now].now, "")
          : "";
      const seen = new Set();
      const options = [];
      if (Array.isArray(selector?.all)) {
        for (const tag of selector.all) {
          if (tag && !seen.has(tag)) {
            seen.add(tag);
            options.push(tag);
          }
          const sub = proxies?.[tag];
          if (
            sub &&
            (sub.type === "URLTest" || sub.type === "Fallback") &&
            Array.isArray(sub.all)
          ) {
            for (const member of sub.all) {
              if (member && !seen.has(member)) {
                seen.add(member);
                options.push(member);
              }
            }
          }
        }
      }
      node.textContent =
        t("Выбрано · ", "Selected · ") +
        current +
        (nestedNow && nestedNow !== current ? " → " + nestedNow : "") +
        (options.length
          ? t(" / Локаций · ", " / Locations · ") + options.length
          : "");
      const updatePicker = serverPickers.get(id);
      if (typeof updatePicker === "function") {
        updatePicker(selector?.now || "", options);
      }
    }
    lastUpdate = Number(time.value);
    sampled = now();
    display();
    reload.disabled = false;
  }
  async function test() {
    testButton.disabled = true;
    message.textContent = t("Проверяем…", "Checking…");
    try {
      const result = await api.checkConnectivityPath();
      if (!result.success || !result.data?.ipv4) throw new Error("unavailable");
      probe = result.data;
      checked = now();
      message.textContent = t("Проверка завершена.", "Check completed.");
    } catch {
      checked = 0;
      probe = null;
      message.textContent = t(
        "Проверка недоступна. Проверьте диагностические инструменты.",
        "Check unavailable. Verify diagnostic tools.",
      );
    } finally {
      display();
      testButton.disabled = false;
    }
  }
  const reload = button(t("Обновить состояние", "Refresh status"), refresh);
  const testButton = button(t("Проверить интернет и DNS", "Test internet and DNS"), test);
  const panel = card(
    t("Состояние сети", "Network status"),
    stats,
    updated,
    line(reload, testButton),
    h("div", { class: "lc-field" }, h("label", {}, t("Профиль (0 мс)", "Profile (0 ms)")), line(...modeButtons)),
    modeStatus,
    message,
  );
  display();
  updateModeButtons();
  return { panel, refresh, age };
}

async function render(safetyPanel) {
  const writable = !!L.hasViewPermission();
  const notice = h("div", { role: "alert", class: "lc-warn", tabindex: "-1" });
  let rows, devices, changes;
  try {
    await uci.load(pkg);
    rows = uci.sections(pkg);
  } catch {
    return h(
      "div",
      { role: "alert" },
      t(
        "Не удалось прочитать конфигурацию LuCI. Обновите страницу.",
        "Cannot read the LuCI configuration. Reload this page.",
      ),
      safetyPanel,
    );
  }
  [devices, changes] = await Promise.all([
    localDevices.loadLocalDeviceChoices().catch(() => ({})),
    uci.changes().catch(() => null),
  ]);
  devices = Object.fromEntries(
    Object.entries(devices)
      .filter(([ip]) => routes.network(ip))
      .map(([ip, name]) => [ip, routes.safeLabel(name, ip)]),
  );
  const signature = JSON.stringify(rows);
  const rules = routes.rules(rows);
  const servers = routes.connections(rows, now());
  const serverNames = new Map();
  const serverPickers = new Map();
  const status = overview(serverNames, serverPickers, writable);
  const favorites = new Set(read("favorites"));
  let saving = false;
  function warn(text) {
    notice.textContent = text;
    notice.focus();
  }
  // This view has no LuCI form.Map. Write only after a fresh comparison and
  // leave the session changes for LuCI's normal review, apply and rollback.
  async function save(id, values, moveBeforeVpn = false) {
    if (!writable || saving) return;
    saving = true;
    notice.textContent = t("Сохранение…", "Saving…");
    try {
      uci.unload(pkg);
      await uci.load(pkg);
      const current = uci.sections(pkg);
      if (JSON.stringify(current) !== signature) {
        warn(
          t(
            "Конфигурация изменилась. Обновите страницу и повторите сравнение.",
            "Configuration changed. Reload the page and review again.",
          ),
        );
        return;
      }
      if (values) {
        if (routes.expired(values, now())) throw new Error("expired");
        if (uci.add(pkg, "section", id) !== id) throw new Error("id");
        for (const [key, value] of Object.entries(values)) uci.set(pkg, id, key, value);
        if (moveBeforeVpn && typeof uci.move === "function") {
          const firstVpn = current.find(
            (s) =>
              s[".type"] === "section" &&
              ["connection", "proxy", "outbound", "vpn"].includes(s.action),
          );
          if (firstVpn?.[".name"]) uci.move(pkg, id, firstVpn[".name"], false);
        }
      } else {
        uci.set(pkg, id, "enabled", routes.toggle(current, id, now()));
      }
      await uci.save();
      window.location.reload();
    } catch {
      uci.unload(pkg);
      warn(
        t(
          "Сохранение не подтверждено. Обновите страницу и проверьте изменения LuCI.",
          "Save unconfirmed. Reload the page and review pending LuCI changes.",
        ),
      );
      saving = false;
    }
  }

  async function saveOption(id, optionName, value) {
    if (!writable || saving) return;
    saving = true;
    notice.textContent = t("Сохранение…", "Saving…");
    try {
      uci.unload(pkg);
      await uci.load(pkg);
      const current = uci.sections(pkg);
      if (JSON.stringify(current) !== signature) {
        warn(
          t(
            "Конфигурация изменилась. Обновите страницу и повторите действие.",
            "Configuration changed. Reload the page and try again.",
          ),
        );
        saving = false;
        return;
      }
      uci.set(pkg, id, optionName, value);
      await uci.save();
      window.location.reload();
    } catch {
      uci.unload(pkg);
      warn(
        t(
          "Сохранение не подтверждено. Обновите страницу и проверьте изменения LuCI.",
          "Save unconfirmed. Reload the page and review pending LuCI changes.",
        ),
      );
      saving = false;
    }
  }

  const pages = {
    overview: t("Обзор", "Overview"),
    routing: t("Маршрутизация", "Routing"),
    connections: t("Подключения", "Connections"),
    devices: t("Устройства", "Devices"),
    checks: t("Проверки", "Checks"),
    faq: t("Помощь и FAQ", "Help & FAQ"),
  };
  const navIcons = {
    overview: "M3 13h8V3H3v10zm0 8h8v-6H3v6zm10 0h8V11h-8v10zm0-18v6h8V3h-8z",
    routing: "M12 2L4.5 20.29l.71.71L12 18l6.79 3 .71-.71z",
    connections: "M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm-1 17.93c-3.95-.49-7-3.85-7-7.93 0-.62.08-1.21.21-1.79L9 15v1c0 1.1.9 2 2 2v1.93zm6.9-2.54c-.26-.81-1-1.39-1.9-1.39h-1v-3c0-.55-.45-1-1-1H8v-2h2c.55 0 1-.45 1-1V7h2c1.1 0 2-.9 2-2v-.41c2.93 1.19 5 4.06 5 7.41 0 2.08-.8 3.97-2.1 5.39z",
    devices: "M4 6h18V4H4c-1.1 0-2 .9-2 2v11H0v3h14v-3H4V6zm19 2h-6c-.55 0-1 .45-1 1v10c0 .55.45 1 1 1h6c.55 0 1-.45 1-1V9c0-.55-.45-1-1-1zm-1 9h-4v-7h4v7z",
    checks: "M12 1L3 5v6c0 5.55 3.84 10.74 9 12 5.16-1.26 9-6.45 9-12V5l-9-4zm-2 16l-4-4 1.41-1.41L10 14.17l6.59-6.59L18 9l-8 8z",
    faq: "M11 18h2v-2h-2v2zm1-16C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm0 18c-4.41 0-8-3.59-8-8s3.59-8 8-8 8 3.59 8 8-3.59 8-8 8zm0-14c-2.21 0-4 1.79-4 4h2c0-1.1.9-2 2-2s2 .9 2 2c0 2-3 1.75-3 5h2c0-2.25 3-2.5 3-5 0-2.21-1.79-4-4-4z",
  };
  function navIconSvg(d) {
    if (typeof document.createElementNS !== "function") return null;
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("class", "lc-nav-icon");
    svg.setAttribute("aria-hidden", "true");
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    path.setAttribute("d", d);
    path.setAttribute("fill", "currentColor");
    svg.appendChild(path);
    return svg;
  }
  const nav = h("nav", { "aria-label": t("Разделы logIn", "logIn pages") });
  const panels = {},
    links = {},
    headings = {};
  for (const [key, label] of Object.entries(pages)) {
    links[key] = h(
      "a",
      {
        href: "#" + key,
        "aria-controls": "lc-" + key,
        title: label,
        click: (ev) => {
          ev.preventDefault();
          go(key);
        },
      },
      navIconSvg(navIcons[key]),
      h("span", { class: "lc-nav-label" }, label),
    );
    nav.append(links[key]);
    headings[key] = h("h2", { tabindex: "-1" }, label);
    panels[key] = h("section", { id: "lc-" + key, "aria-label": label }, headings[key]);
  }
  function show(key, focus = true) {
    if (!Object.hasOwn(pages, key)) key = "overview";
    for (const name of Object.keys(pages)) {
      panels[name].hidden = name !== key;
      if (name === key) links[name].setAttribute("aria-current", "page");
      else links[name].removeAttribute("aria-current");
    }
    if (focus) headings[key].focus();
  }
  let onTabActivated = null;
  function go(key, focusId) {
    window.location.hash = key;
    show(key, !focusId);
    if (typeof onTabActivated === "function") onTabActivated(key);
    if (focusId) {
      const targetEl = panels[key].querySelector("#" + focusId);
      if (targetEl) {
        let cur = targetEl.parentElement;
        while (cur && cur !== panels[key]) {
          if (String(cur.tagName || "").toUpperCase() === "DETAILS") cur.open = true;
          cur = cur.parentElement;
        }
        targetEl.focus();
      } else {
        headings[key].focus();
      }
    }
  }
  // Browser Back should return to the action in the open answer. A normal
  // navigation click already focused its heading or the requested field.
  let faqFocus;
  panels.faq.addEventListener("focusin", (event) => {
    faqFocus = event.target;
  });
  window.addEventListener("hashchange", () => {
    const key = window.location.hash.slice(1);
    const returning = key === "faq" && panels.faq.hidden;
    show(key, false);
    if (returning) (faqFocus || headings.faq).focus();
  });
  const search = h("input", { id: "lc-search", type: "search", autocomplete: "off" });
  const list = h("div", {}),
    pinned = h("div", {}),
    history = h("div", {
      id: "lc-quick-history",
      tabindex: "-1",
      role: "group",
      "aria-label": t("История быстрых правил", "Quick rule history"),
    });
  const timers = [];
  function destination(row) {
    const linked = routes.linked(row);
    if (linked)
      return (
        servers.find((s) => s.id === linked)?.label || t("Выход недоступен", "Unavailable outbound")
      );
    if (routes.connection(row)) return routes.title(row);
    return (
      {
        bypass: t("Напрямую", "Direct"),
        block: t("Блокировка", "Blocked"),
        dns: "DNS",
        byedpi: "ByeDPI",
        zapret: "Zapret",
        zapret2: "Zapret2",
      }[row.action] || empty
    );
  }
  function openRule(row) {
    go("routing");
    search.value = row[".name"];
    renderRules();
    search.focus();
  }
  const diagnostic = checks.render(helpers, rules, devices, openRule);
  const quick = writable
    ? editor.render(helpers, { rows, devices, servers, read, store, save, openRule, destination })
    : null;
  const checkButton = (row) =>
    !routes.expired(row, now()) && diagnostic.eligible.includes(row)
      ? button(t("Проверить", "Check"), () => {
          go("checks");
          diagnostic.choose(row);
        })
      : null;
  function favorite(row) {
    const id = row[".name"];
    const active = favorites.has(id);
    const action = button(
      active ? t("Убрать из избранного", "Unpin") : t("В избранное", "Pin"),
      () => {
        const next = new Set(favorites);
        if (active) next.delete(id);
        else next.add(id);
        try {
          store("favorites", [...next]);
        } catch {
          warn(
            t("Избранное недоступно в этом браузере.", "Favorites unavailable in this browser."),
          );
          return;
        }
        if (active) favorites.delete(id);
        else favorites.add(id);
        renderRules();
        renderPinned();
      },
    );
    action.setAttribute("aria-pressed", String(active));
    return action;
  }
  const roleNames = {
    site: t("Сайт", "Site"),
    auth: t("Вход", "Login"),
    api: "API",
    files: t("Файлы", "Files"),
  };
  // Index once. Large manual lists remain searchable without rendering
  // thousands of controls or repeating normalization for each keystroke.
  const summaries = new Map();
  function summary(row) {
    if (summaries.has(row)) return summaries.get(row);
    const roles = routes.words(row.quick_roles);
    const hosts = routes
      .hosts(row)
      .map(
        (host, i) =>
          (roleNames[roles[i]] ? roleNames[roles[i]] + " · " : "") +
          (host.childrenOnly ? "*." : "") +
          host.name +
          (!host.full && !host.childrenOnly ? t(" и поддомены", " and subdomains") : ""),
      );
    const ips = routes.sources(row);
    const all = routes.words(row.fully_routed_ips);
    const ipName = (ip) => (devices[ip] ? devices[ip] + " (" + ip + ")" : ip);
    const targets = [
      ...hosts,
      ...routes.words(row.ip_cidr || row.ip_cidr_text).filter((ip) => routes.network(ip)),
    ];
    if (row.community_lists || row.rule_set || row.rule_set_with_subnets || row.domain_ip_lists) {
      const known = routes
        .words(row.community_lists)
        .filter((key) => /^[a-z0-9_-]{1,48}$/i.test(key));
      targets.push(known.length ? known.join(", ") : t("Списки", "Lists"));
    }
    if (row.domain_regex || row.domain_keyword || /(?:regex|keyword):/i.test(row.domain))
      targets.push(t("Шаблоны", "Patterns"));
    const parts = [];
    if (targets.length)
      parts.push(
        targets.join(", ") + " · " + (ips.length ? ips.map(ipName).join(", ") : allDevices),
      );
    if (all.length) parts.push(t("Весь трафик · ", "All traffic · ") + all.map(ipName).join(", "));
    const text = parts.join(" / ") || t("Нет явного адреса", "No explicit destination");
    summaries.set(row, text);
    return text;
  }
  function excerpt(text, term = "") {
    if (text.length <= 480) return text;
    const start = Math.max(0, text.toLowerCase().indexOf(term) - 60);
    return (
      (start ? "… " : "") + text.slice(start, start + 480) + (start + 480 < text.length ? " …" : "")
    );
  }
  function renderPinned() {
    const items = rules.filter((row) => favorites.has(row[".name"]));
    pinned.replaceChildren(
      ...items.map((row) =>
        h(
          "div",
          { class: "lc-item" },
          line(
            button(routes.title(row), () => openRule(row)),
            destination(row),
            routes.enabled(row) && !routes.expired(row, now())
              ? checkButton(row)
              : t("Отключено", "Disabled"),
            favorite(row),
          ),
          note(excerpt(summary(row))),
        ),
      ),
    );
    if (!items.length)
      pinned.append(
        note(
          t(
            "Добавляйте сервисы в избранное на странице маршрутизации.",
            "Pin services on the Routing page.",
          ),
        ),
      );
  }
  function timeRemaining(row) {
    const left = Number(row.temporary_until) - now();
    if (left <= 0) return t("Срок истёк", "Expired");
    return (
      stamp(row.temporary_until) +
      t(" · осталось ", " · remaining ") +
      Math.floor(left / 60) +
      ":" +
      String(left % 60).padStart(2, "0")
    );
  }
  function renderRules() {
    const term = search.value.trim().toLowerCase();
    timers.length = 0;
    list.replaceChildren();
    let found = 0;
    rules.forEach((row, i) => {
      const name = routes.title(row),
        info = summary(row),
        id = row[".name"];
      const target = destination(row);
      if (
        term &&
        ![name, id, info, target, routes.linked(row) || ""].join(" ").toLowerCase().includes(term)
      )
        return;
      const title = "№" + (i + 1) + " · " + name + " → " + target;
      const item = h(
        "article",
        { class: "lc-item" },
        h("strong", {}, title),
        note(excerpt(info, term)),
      );
      if (!routes.enabled(row)) item.append(note(t("Отключено", "Disabled")));
      if (row.temporary_until) {
        const node = note(timeRemaining(row));
        timers.push({ node, row });
        item.append(node);
      }
      item.append(line(favorite(row), checkButton(row)));
      list.append(item);
      found++;
    });
    if (!found) list.append(note(t("Подходящих правил нет.", "No matching rules.")));
  }
  search.addEventListener("input", renderRules);
  function historyItem(row) {
    const id = row[".name"],
      active = routes.enabled(row);
    const before = active ? t("Включено", "Enabled") : t("Отключено", "Disabled");
    const after = active ? t("Отключено", "Disabled") : t("Включено", "Enabled");
    const label = routes.title(row) + " → " + destination(row);
    const details = summary(row);
    const item = h(
      "article",
      { class: "lc-item" },
      h("strong", {}, label),
      note(
        stamp(+id.split("_")[1]) +
          " · " +
          (routes.expired(row, now()) ? t("Срок истёк", "Expired") : before),
      ),
      note(details),
    );
    if (writable && !routes.expired(row, now())) {
      try {
        routes.toggle(rows, id, now());
        item.append(
          button(
            active ? t("Отключить правило", "Disable rule") : t("Вернуть правило", "Restore rule"),
            () => {
              if (
                window.confirm(
                  [
                    label,
                    details,
                    before + " → " + after,
                    t(
                      "Сохранить в LuCI? При применении возможен разрыв соединений.",
                      "Save in LuCI? Applying may interrupt connections.",
                    ),
                  ].join("\n"),
                )
              )
                return save(id);
            },
          ),
        );
      } catch {
        item.append(
          note(
            t(
              "Проверьте связанные правила и доступность выхода в экспертном режиме.",
              "Check dependencies and outbound availability in expert mode.",
            ),
          ),
        );
      }
    }
    return item;
  }
  const created = rules.filter(routes.owned).sort((a, b) => b[".name"].localeCompare(a[".name"]));
  const expiries = created
    .map((row) => Number(row.temporary_until))
    .filter((time) => time > now())
    .sort((a, b) => a - b);
  function renderHistory() {
    history.replaceChildren(...created.map(historyItem));
    if (!created.length) history.append(note(t("Быстрых правил пока нет.", "No quick rules yet.")));
  }
  renderHistory();
  renderRules();
  renderPinned();
  const pendingCount = changes?.[pkg]?.length || 0;
  const applyStatusText = h(
    "span",
    { class: "lc-apply-label" },
    changes == null
      ? t("Статус применения неизвестен", "Apply status unavailable")
      : pendingCount > 0
        ? t("Изменений в черновике: ", "Pending changes: ") + pendingCount
        : t("Все настройки применены", "All changes applied"),
  );
  const applyFeedback = h("span", { role: "status", class: "lc-note" });
  const applyBar = writable
    ? h(
        "div",
        {
          id: "lc-apply-bar",
          class: "lc-apply-bar" + (pendingCount > 0 ? " lc-apply-bar--dirty" : ""),
        },
        h(
          "div",
          { class: "lc-apply-meta" },
          h("span", {
            class: "lc-dot " + (pendingCount > 0 ? "lc-dot--warn" : "lc-dot--ok"),
            "aria-hidden": "true",
          }),
          applyStatusText,
          applyFeedback,
        ),
        h(
          "div",
          { class: "lc-apply-actions" },
          pendingCount > 0
            ? button(t("Сбросить черновик", "Discard"), async () => {
                if (
                  !window.confirm(
                    t("Сбросить неприменённые изменения logIn?", "Discard pending logIn changes?"),
                  )
                )
                  return;
                try {
                  if (typeof uci.revert === "function") await uci.revert(pkg);
                  else await fs.exec("/sbin/uci", ["revert", pkg]);
                  window.location.reload();
                } catch {
                  applyFeedback.textContent = t("Не удалось сбросить черновик.", "Discard failed.");
                }
              })
            : null,
          button(
            t("Применить изменения", "Apply changes"),
            async () => {
              if (saving) return;
              if (
                pendingCount > 0 &&
                !window.confirm(
                  t(
                    "Применить изменения logIn? Активные соединения могут кратко прерваться.",
                    "Apply logIn changes? Active connections may briefly reconnect.",
                  ),
                )
              )
                return;
              saving = true;
              applyFeedback.textContent = t("Применяем…", "Applying…");
              try {
                if (pendingCount > 0) {
                  if (uciCommit) await uciCommit(pkg);
                  else if (typeof uci.apply === "function") await uci.apply();
                  else {
                    const rc = await fs.exec("/sbin/uci", ["commit", pkg]);
                    if (rc.code) throw new Error("commit_failed");
                  }
                }
                const rel = await fs.exec("/usr/bin/loghorizon", ["service_action_async", "reload"]);
                if (rel.code) throw new Error("reload_failed");
                applyFeedback.textContent = t("Применено. Обновляем…", "Applied. Reloading…");
                window.setTimeout(() => window.location.reload(), 1200);
              } catch {
                applyFeedback.textContent = t(
                  "Не удалось применить. Проверь статус в разделе «Проверка и откат».",
                  "Apply failed. Check status in Trial & rollback.",
                );
                saving = false;
              }
            },
            "lc-primary",
          ),
        ),
      )
    : h("div", { role: "status", class: "lc-note" }, applyStatusText.textContent);
  const homeActions = line(
    button(t("Добавить сайт", "Add site"), () => go("routing"), "lc-primary"),
    button(t("Проверить маршрут", "Check a route"), () => go("checks")),
    button(t("Подключённые устройства", "Connected devices"), () => go("devices")),
  );

  function buildQuickSetupCard() {
    const dpiStatus = h("div", { class: "lc-note", role: "status" });
    const dpiActionsOut = h("div", {});
    const sectionItems = [];

    const isUdpOnlyRow = (row) =>
      row[".name"] === "discord_voice" ||
      (row.action === "zapret" &&
        String(row.nfqws_opt || "").includes("--filter-udp") &&
        !String(row.nfqws_opt || "").includes("--filter-tcp"));

    function modeBadge(row) {
      if (row.action === "zapret") {
        if (isUdpOnlyRow(row)) return "Zapret · UDP";
        let label = row.dpi_autotune === "1" ? t("Zapret · Авто", "Zapret · Auto") : "Zapret";
        if (row.dpi_prefer_over_vpn === "1") {
          label += row.dpi_fallback_to_vpn === "1" ? " · → VPN" : " · DPI > VPN";
        }
        return label;
      }
      return destination(row);
    }

    const visibleRules = rules.slice(0, 24);
    for (const row of visibleRules) {
      const id = row[".name"];
      const active = routes.enabled(row);
      const isZapret = row.action === "zapret";
      const udpOnly = isUdpOnlyRow(row);
      const autoOn = row.dpi_autotune === "1";
      const btns = [];
      if (writable && !routes.expired(row, now())) {
        if (isZapret && !udpOnly) {
          btns.push(
            button(
              autoOn ? t("Авто: ВКЛ", "Auto: ON") : t("Авто: ВЫКЛ", "Auto: OFF"),
              () => void saveOption(id, "dpi_autotune", autoOn ? "0" : "1"),
              autoOn ? "lc-primary lc-btn-sm" : "lc-btn-sm",
            ),
          );
        }
        btns.push(
          button(
            active ? t("Выкл", "Off") : t("Вкл", "On"),
            () => {
              if (
                window.confirm(
                  [
                    routes.title(row),
                    active
                      ? t("Отключить секцию в LuCI?", "Disable section in LuCI?")
                      : t("Включить секцию в LuCI?", "Enable section in LuCI?"),
                  ].join("\n"),
                )
              ) {
                void saveOption(id, "enabled", active ? "0" : "1");
              }
            },
            "lc-btn-sm",
          ),
        );
      }
      sectionItems.push(
        h(
          "div",
          { class: "lc-sec-row" },
          h(
            "div",
            { class: "lc-sec-info" },
            h("span", {
              class: "lc-dot " + (active ? "lc-dot--ok" : "lc-dot--off"),
              "aria-hidden": "true",
            }),
            h("strong", {}, routes.title(row)),
            h("span", { class: "lc-badge" }, modeBadge(row)),
          ),
          h("div", { class: "lc-sec-actions" }, ...btns),
        ),
      );
    }
    if (rules.length > visibleRules.length) {
      sectionItems.push(
        note(
          t("Показаны первые ", "Showing first ") +
            visibleRules.length +
            t(" из ", " of ") +
            rules.length +
            t(" секций. Полный список — во вкладке «Маршрутизация».", " sections. See Routing tab for all."),
        ),
      );
    }

    const hints = [];
    const hasBroadDiscordUdp = rules.some(
      (r) =>
        routes.enabled(r) &&
        r.action === "zapret" &&
        String(r.domain_ip_lists || "").includes("discord-subnets") &&
        String(r.ports || "").includes("50000-65535"),
    );
    const hasDiscordUdp = rules.some(
      (r) =>
        routes.enabled(r) &&
        r.action === "zapret" &&
        (String(r[".name"] || "").includes("discord") ||
          String(r.domain_ip_lists || "").includes("discord-subnets")) &&
        String(r.nfqws_opt || "").includes("--filter-udp") &&
        !String(r.nfqws_opt || "").includes("--filter-tcp"),
    );
    const hasDiscordTcp = rules.some(
      (r) =>
        routes.enabled(r) &&
        ["zapret", "zapret2", "byedpi"].includes(r.action) &&
        (String(r[".name"] || "").toLowerCase().includes("discord") ||
          routes.words(r.community_lists).includes("discord")) &&
        (String(r.nfqws_opt || "").includes("--filter-tcp") ||
          r.action !== "zapret"),
    );
    if (hasBroadDiscordUdp) {
      hints.push(
        note(
          t(
            "Совет по пингу: секция с discord-subnets.txt и портами 50000-65535 перехватывает UDP Cloudflare (104.16.0.0/12) — это может повышать пинг и потери пакетов в играх.",
            "Ping tip: a section combining discord-subnets.txt and ports 50000-65535 intercepts Cloudflare UDP (104.16.0.0/12), which can raise ping and packet loss in games.",
          ),
        ),
      );
    }
    if (hasDiscordUdp && !hasDiscordTcp) {
      const createBtn = writable
        ? button(
            t("Создать секцию Discord FullAuto", "Create Discord FullAuto section"),
            () => {
              if (
                window.confirm(
                  t(
                    "Создать секцию «Discord DPI» (Zapret + Автоподбор, выше VPN) для TCP 443, 2053, 2083, 2087, 2096, 8443?",
                    "Create 'Discord DPI' section (Zapret + Auto-tune, above VPN) for TCP 443, 2053, 2083, 2087, 2096, 8443?",
                  ),
                )
              ) {
                void save(
                  "discord",
                  {
                    label: "Discord DPI",
                    enabled: "1",
                    action: "zapret",
                    dpi_autotune: "1",
                    dpi_prefer_over_vpn: "1",
                    community_lists: ["discord"],
                    ports: ["443", "2053", "2083", "2087", "2096", "8443"],
                    nfqws_opt:
                      "--filter-tcp=443,2053,2083,2087,2096,8443 --dpi-desync=fake,multisplit --dpi-desync-split-pos=1,midsld --dpi-desync-split-seqovl=681 --dpi-desync-fooling=badseq --dpi-desync-repeats=6",
                  },
                  true,
                );
              }
            },
            "lc-primary",
          )
        : null;
      hints.push(
        h(
          "div",
          { class: "lc-item" },
          note(
            t(
              "Для Discord активен только голос (UDP), а TCP (чаты/видео/экран) идёт без DPI.",
              "Only Discord voice (UDP) is active; TCP (chat/video/screen share) has no DPI.",
            ),
          ),
          createBtn ? line(createBtn) : null,
        ),
      );
    }

    const hasTelegramDpi = rules.some(
      (r) =>
        routes.enabled(r) &&
        ["zapret", "zapret2", "byedpi"].includes(r.action) &&
        (String(r[".name"] || "").toLowerCase().includes("telegram") ||
          routes.words(r.community_lists).includes("telegram")),
    );
    if (!hasTelegramDpi && writable) {
      const createTgBtn = button(
        t("Создать секцию Telegram DPI", "Create Telegram DPI section"),
        () => {
          if (
            window.confirm(
              t(
                "Создать секцию «Telegram DPI» (Zapret + Автоподбор + MTProto, приоритет выше VPN)?",
                "Create 'Telegram DPI' section (Zapret + Auto-tune + MTProto, priority above VPN)?",
              ),
            )
          ) {
            void save(
              "telegram",
              {
                label: "Telegram DPI",
                enabled: "1",
                action: "zapret",
                dpi_autotune: "1",
                dpi_prefer_over_vpn: "1",
                community_lists: ["telegram"],
                nfqws_opt:
                  "--filter-tcp=80 --filter-l7=http --dpi-desync=fake,multisplit --dpi-desync-split-pos=method+2 --dpi-desync-fooling=badseq --new --filter-tcp=443 --filter-l7=tls --dpi-desync=fake,multisplit --dpi-desync-split-pos=1,midsld --dpi-desync-split-seqovl=681 --dpi-desync-fooling=badseq --dpi-desync-repeats=6 --new --filter-tcp=80,443,5222 --filter-l7=unknown --dpi-desync=fake,multisplit --dpi-desync-split-pos=2 --dpi-desync-fooling=badseq --dpi-desync-repeats=4 --dpi-desync-any-protocol=1 --dpi-desync-cutoff=d3 --new --filter-udp=596-599,1400,3478,50000-65535 --dpi-desync=fake --dpi-desync-any-protocol=1 --dpi-desync-repeats=2 --dpi-desync-cutoff=d6 --dpi-desync-fake-unknown-udp=/opt/zapret/files/fake/stun.bin",
              },
              true,
            );
          }
        },
        "lc-primary",
      );
      hints.push(
        h(
          "div",
          { class: "lc-item" },
          line(
            note(t("Telegram пока без отдельной DPI-секции.", "Telegram has no DPI section yet.")),
            createTgBtn,
          ),
        ),
      );
    }

    async function runDpiCmd(cmd, args, label) {
      dpiStatus.textContent = label + "…";
      try {
        const res = await fs.exec("/usr/bin/loghorizon", [cmd, ...args]);
        const data = JSON.parse((res.stdout || "").trim().split("\n").pop() || "{}");
        if (res.code || data.error) {
          dpiStatus.textContent =
            t("Ошибка DPI: ", "DPI error: ") + (data.error || "failed");
          return;
        }
        if (cmd === "dpi_auto_status") {
          const stateText = data.running
            ? t("Выполняется: ", "Running: ") + (data.target || "") + " (" + (data.phase || "") + ")"
            : data.winner
              ? t("Последний победитель: ", "Latest winner: ") +
                data.winner +
                (data.section ? " (" + data.section + ")" : "") +
                (data.applied ? t(" · применён", " · applied") : "")
              : t("Автоподбор DPI в режиме ожидания.", "DPI auto-tune is idle.");
          dpiStatus.textContent = stateText;
          dpiActionsOut.replaceChildren();
          if (writable && !data.running && !data.applied && (data.merged_strategy || data.profile) && data.decision === "candidate") {
            dpiActionsOut.append(
              line(
                button(
                  t("Применить стратегию DPI", "Apply DPI strategy"),
                  () => void runDpiCmd("dpi_auto_apply", [data.section || ""], t("Применяем стратегию", "Applying strategy")),
                  "lc-primary",
                ),
              ),
            );
          }
          return;
        }
        if (cmd === "dpi_auto_apply") {
          dpiStatus.textContent = t(
            "Стратегия DPI применена без перезапуска sing-box.",
            "DPI strategy applied without restarting sing-box.",
          );
          dpiActionsOut.replaceChildren();
          return;
        }
        dpiStatus.textContent =
          t("Запущен автоподбор DPI: ", "Started DPI auto-tune: ") +
          (data.target || args[0] || "") +
          t(" (без разрыва соединений).", " (without dropping connections).");
      } catch {
        dpiStatus.textContent = t(
          "Не удалось обратиться к модулю автоподбора DPI.",
          "Could not reach DPI auto-tune module.",
        );
      }
    }

    const dpiControls = writable
      ? line(
          button(
            t("Автоподбор Discord", "Discord Auto-tune"),
            () =>
              void runDpiCmd(
                "dpi_auto_start",
                ["discord_full", "auto"],
                t("Запускаем Discord FullAuto", "Starting Discord FullAuto"),
              ),
          ),
          button(
            t("Автоподбор YouTube", "YouTube Auto-tune"),
            () =>
              void runDpiCmd(
                "dpi_auto_start",
                ["youtube", "auto"],
                t("Запускаем автоподбор YouTube", "Starting YouTube auto-tune"),
              ),
          ),
          button(
            t("Автоподбор Telegram", "Telegram Auto-tune"),
            () =>
              void runDpiCmd(
                "dpi_auto_start",
                ["telegram", "auto"],
                t("Запускаем автоподбор Telegram", "Starting Telegram auto-tune"),
              ),
          ),
          button(
            t("Автоподбор всех DPI", "Auto-tune all DPI"),
            () =>
              void runDpiCmd(
                "dpi_auto_start",
                ["all_auto", "auto"],
                t("Запускаем автоподбор всех секций", "Starting all DPI auto-tune"),
              ),
          ),
          button(
            t("Статус DPI", "DPI status"),
            () =>
              void runDpiCmd(
                "dpi_auto_status",
                [],
                t("Проверяем статус DPI", "Checking DPI status"),
              ),
          ),
        )
      : note(t("Только чтение", "Read-only"));

    return card(
      t("Секции и автоподбор DPI", "Sections & DPI auto-tune"),
      dpiControls,
      dpiStatus,
      dpiActionsOut,
      ...hints,
      ...(sectionItems.length
        ? sectionItems
        : [note(t("Секции ещё не созданы.", "No sections configured yet."))]),
    );
  }

  panels.overview.append(
    status.panel,
    writable ? homeActions : note(t("Только чтение", "Read-only")),
    buildQuickSetupCard(),
    card(t("Избранное", "Favorites"), pinned),
  );
  panels.routing.append(
    ...(quick ? [quick.panel] : []),
    safetyPanel,
    card(
      t("Правила по приоритету", "Rules by priority"),
      field(
        t(
          "Поиск по домену, IP, устройству или подключению",
          "Search domains, IPs, devices or connections",
        ),
        search,
      ),
      note(
        t(
          "Первым проверяется верхнее правило. Маршрут по умолчанию — напрямую.",
          "Top rule first. Default route is direct.",
        ),
      ),
      list,
    ),
    card(
      t("История быстрых правил", "Quick rule history"),
      note(
        t(
          "Время создания и текущие настройки. Отключение сохраняет правило и его место в списке.",
          "Creation time and current settings. Disabling preserves the rule and its position.",
        ),
      ),
      history,
    ),
  );
  const types = {
    manual: t("Ручная настройка", "Manual"),
    subscription: t("Подписка", "Subscription"),
    interface: t("Интерфейс", "Interface"),
    import: t("Импорт JSON", "JSON import"),
    group: t("Группа", "Group"),
  };
  const cards = h("div", { class: "lc-grid" });
  for (const server of servers) {
    const refs = rules.filter(
      (r) =>
        r[".name"] === server.id ||
        routes.linked(r) === server.id ||
        r.outbound_detour_section === server.id ||
        r.dns_detour_section === server.id,
    );
    const groups = rows.filter(
      (r) => r.section === server.id && ["urltest", "priority_group"].includes(r[".type"]),
    );
    serverNames.set(server.id, note(empty));
    const locSelect = h("select", { id: "lc-loc-" + server.id });
    const locStatus = h("p", { class: "lc-note", role: "status" });
    const locBtn = button(
      t("Выбрать локацию", "Select location"),
      async () => {
        const chosen = locSelect.value;
        if (!writable || !chosen) return;
        locBtn.disabled = true;
        locStatus.textContent =
          t("Переключаем на ", "Switching to ") + routes.safeLabel(chosen, chosen) + "…";
        try {
          const res = await fs.exec("/usr/bin/loghorizon", [
            "select_section_outbound",
            server.id,
            chosen,
          ]);
          const data = JSON.parse((res.stdout || "").trim().split("\n").pop() || "{}");
          if (res.code || !data.ok) {
            locStatus.textContent =
              t("Не удалось выбрать локацию: ", "Location switch failed: ") +
              (data.error || "error");
          } else {
            locStatus.textContent =
              t("Выбрана локация: ", "Selected location: ") +
              routes.safeLabel(data.selected || chosen, chosen);
            await status.refresh();
          }
        } catch {
          locStatus.textContent = t("Ошибка выбора локации.", "Location switch error.");
        } finally {
          locBtn.disabled = !writable || !locSelect.value;
        }
      },
      "lc-primary",
    );
    locBtn.disabled = true;
    serverPickers.set(server.id, (currentNow, options) => {
      locSelect.replaceChildren(
        ...options.map((tag) => {
          const opt = h("option", { value: tag }, routes.safeLabel(tag, tag));
          if (tag === currentNow) opt.setAttribute("selected", "selected");
          return opt;
        }),
      );
      if (currentNow && options.includes(currentNow)) locSelect.value = currentNow;
      locBtn.disabled = !writable || options.length === 0;
    });
    cards.append(
      card(
        server.label,
        note(server.types.map((type) => types[type]).join(" · ")),
        serverNames.get(server.id),
        ...(writable
          ? [
              field(t("Локация / сервер подписки", "Subscription location / server"), locSelect),
              line(locBtn),
              locStatus,
            ]
          : []),
        ...groups.map((g) =>
          note(
            (g[".type"] === "priority_group"
              ? t("Резерв · ", "Failover · ")
              : t("Автовыбор · ", "Auto-select · ")) + routes.safeLabel(g.name, g[".name"]),
          ),
        ),
        h("h4", {}, t("Связанные правила", "Related rules")),
        line(...refs.map((r) => button(routes.title(r), () => openRule(r)))),
      ),
    );
  }
  panels.connections.append(
    note(
      t(
        "Доступные в конфигурации выходы. Состояние соединений — в обзоре.",
        "Configured outbounds. See Overview for active connections.",
      ),
    ),
    cards,
  );
  if (!servers.length)
    cards.append(
      note(
        t(
          "Нет включённых подключений. Добавьте выход в экспертном режиме.",
          "No enabled connections. Add an outbound in expert mode.",
        ),
      ),
    );
  function buildLiveDevicesCard() {
    const devStats = h("div", { class: "lc-stats" });
    const devStatus = h("p", { class: "lc-note", role: "status" });
    const devList = h("div", { id: "lc-live-devices" });
    const devFilter = select("lc-dev-filter", [
      ["all", t("Все устройства", "All devices")],
      ["online", t("Только онлайн", "Online only")],
      ["wifi", t("Только Wi-Fi", "Wi-Fi only")],
      ["blocked", t("Заблокированные Wi-Fi", "Wi-Fi blocked")],
    ]);
    let loadedOnce = false;
    let loading = false;
    let items = [];
    let wirelessAvailable = true;

    function formatBytes(n) {
      const val = Number(n) || 0;
      if (val >= 1073741824) return (val / 1073741824).toFixed(1) + t(" ГБ", " GB");
      if (val >= 1048576) return (val / 1048576).toFixed(1) + t(" МБ", " MB");
      if (val >= 1024) return Math.round(val / 1024) + t(" КБ", " KB");
      return val + t(" Б", " B");
    }

    function renderLiveDevices() {
      const wifiOnline = items.filter((d) => d.online && d.medium === "wifi").length;
      const lanOnline = items.filter((d) => d.online && d.medium === "lan").length;
      const blockedCount = items.filter((d) => d.wifi_blocked).length;
      devStats.replaceChildren(
        h("div", {}, h("span", {}, t("Онлайн Wi-Fi", "Wi-Fi online")), h("strong", {}, String(wifiOnline))),
        h("div", {}, h("span", {}, t("Онлайн LAN", "LAN online")), h("strong", {}, String(lanOnline))),
        h("div", {}, h("span", {}, t("Заблокировано Wi-Fi", "Wi-Fi blocked")), h("strong", {}, String(blockedCount))),
      );

      const mode = devFilter.value || "all";
      const filtered = items.filter((d) => {
        if (mode === "online") return !!d.online;
        if (mode === "wifi") return d.medium === "wifi";
        if (mode === "blocked") return !!d.wifi_blocked;
        return true;
      });

      if (!loadedOnce) {
        devList.replaceChildren(
          note(
            t(
              "Нажми «Обновить список устройств», чтобы загрузить подключённые Wi-Fi / LAN клиенты и статус блокировки.",
              "Click Refresh devices to load connected Wi-Fi / LAN clients and Wi-Fi block status.",
            ),
          ),
        );
        return;
      }

      if (!filtered.length) {
        devList.replaceChildren(
          note(t("Устройств по выбранному фильтру не найдено.", "No devices match the selected filter.")),
        );
        return;
      }

      const nodes = filtered.map((d) => {
        const displayName = routes.safeLabel(d.name, d.ip || d.mac);
        const badges = [];
        if (d.wifi_blocked) {
          badges.push(h("span", { class: "lc-badge lc-badge--danger" }, t("Wi-Fi заблокирован", "Wi-Fi blocked")));
        }
        if (d.online && d.medium === "wifi") {
          const parts = [t("Wi-Fi", "Wi-Fi")];
          if (d.band) parts.push(d.band);
          if (d.signal != null) parts.push(d.signal + " dBm");
          parts.push(t("Онлайн", "Online"));
          badges.push(h("span", { class: "lc-badge lc-badge--ok" }, parts.join(" · ")));
        } else if (d.online && d.medium === "lan") {
          badges.push(h("span", { class: "lc-badge lc-badge--ok" }, t("Кабель LAN · Онлайн", "Wired LAN · Online")));
        } else if (!d.wifi_blocked) {
          badges.push(h("span", { class: "lc-badge lc-badge--muted" }, t("Офлайн", "Offline")));
        }

        const metaParts = [];
        if (d.ip) metaParts.push("IP: " + d.ip);
        if (d.mac) metaParts.push("MAC: " + d.mac);
        if (d.ssid) metaParts.push("SSID: " + d.ssid);
        if (d.medium === "wifi" && (d.rx_bytes || d.tx_bytes)) {
          metaParts.push("↓ " + formatBytes(d.rx_bytes) + " / ↑ " + formatBytes(d.tx_bytes));
        }

        const actionButtons = [];
        if (writable && d.mac && wirelessAvailable) {
          if (d.wifi_blocked) {
            actionButtons.push(
              button(
                t("Разблокировать Wi-Fi", "Unblock Wi-Fi"),
                () => void toggleWifiBlock(d, false),
                "lc-primary",
              ),
            );
          } else {
            actionButtons.push(
              button(
                t("Заблокировать Wi-Fi", "Block Wi-Fi"),
                () => void toggleWifiBlock(d, true),
                "lc-danger",
              ),
            );
          }
        }
        if (quick && d.ip && routes.network(d.ip)) {
          actionButtons.push(
            button(t("Добавить маршрут", "Add route"), () => {
              go("routing");
              quick.choose(d.ip);
            }),
          );
        }

        return h(
          "div",
          { class: "lc-item" },
          line(h("strong", {}, displayName), ...badges),
          note(metaParts.join("  ·  ")),
          actionButtons.length ? line(...actionButtons) : null,
        );
      });
      devList.replaceChildren(...nodes);
    }

    async function toggleWifiBlock(dev, block) {
      if (!writable || loading) return;
      const label = routes.safeLabel(dev.name, dev.ip || dev.mac);
      if (block) {
        const ok = window.confirm(
          [
            label + " (" + dev.mac + ")",
            t(
              "Заблокировать это устройство в Wi-Fi? Оно будет немедленно отключено от Wi-Fi, остальные устройства не затронутся. Убедись, что не блокируешь текущее устройство.",
              "Block this device from Wi-Fi? It will be disconnected immediately without affecting other clients. Make sure you are not blocking your current device.",
            ),
          ].join("\n"),
        );
        if (!ok) return;
      }
      loading = true;
      refreshBtn.disabled = true;
      devStatus.textContent = block
        ? t("Блокируем доступ к Wi-Fi…", "Blocking Wi-Fi access…")
        : t("Разблокируем доступ к Wi-Fi…", "Unblocking Wi-Fi access…");
      try {
        const cmd = block ? "device_wifi_block" : "device_wifi_unblock";
        const res = await fs.exec("/usr/bin/loghorizon", [cmd, dev.mac]);
        const data = JSON.parse((res.stdout || "").trim().split("\n").pop() || "{}");
        if (res.code || !data.ok) {
          devStatus.textContent =
            t("Не удалось изменить доступ Wi-Fi: ", "Failed to update Wi-Fi access: ") +
            (data.error || "error");
        } else {
          devStatus.textContent = block
            ? t("Устройство отключено и заблокировано в Wi-Fi: ", "Device disconnected and blocked from Wi-Fi: ") + label
            : t("Доступ к Wi-Fi восстановлен: ", "Wi-Fi access restored: ") + label;
        }
      } catch {
        devStatus.textContent = t("Ошибка управления Wi-Fi доступом.", "Wi-Fi access control error.");
      } finally {
        loading = false;
        refreshBtn.disabled = false;
      }
      await refreshLiveDevices();
    }

    async function refreshLiveDevices() {
      if (loading) return;
      loading = true;
      refreshBtn.disabled = true;
      devStatus.textContent = t("Загружаем подключённые устройства…", "Loading connected devices…");
      try {
        const res = await fs.exec("/usr/bin/loghorizon", ["devices_list"]);
        const data = JSON.parse((res.stdout || "").trim().split("\n").pop() || "{}");
        if (res.code || !data.ok || !Array.isArray(data.devices)) {
          throw new Error(data.error || "unavailable");
        }
        items = data.devices;
        wirelessAvailable = data.wireless_available !== false;
        loadedOnce = true;
        devStatus.textContent =
          t("Обновлено · устройств: ", "Updated · devices: ") +
          items.length +
          (wirelessAvailable ? "" : t(" (Wi-Fi интерфейс не найден)", " (Wi-Fi AP not found)"));
      } catch {
        devStatus.textContent = t(
          "Не удалось получить живой список устройств с роутера.",
          "Could not fetch live device list from router.",
        );
      } finally {
        loading = false;
        refreshBtn.disabled = false;
        renderLiveDevices();
      }
    }

    devFilter.addEventListener("change", renderLiveDevices);
    const refreshBtn = button(
      t("Обновить список устройств", "Refresh devices"),
      () => void refreshLiveDevices(),
      "lc-primary",
    );
    renderLiveDevices();

    return {
      panel: card(
        t("Подключённые устройства и доступ к Wi-Fi", "Connected devices & Wi-Fi access"),
        note(
          t(
            "Показывает живые подключения по Wi-Fi (сигнал, диапазон, трафик) и кабелю LAN. Блокировка отключает устройство от Wi-Fi мгновенно без разрыва остальных клиентов и VPN.",
            "Shows live Wi-Fi (signal, band, traffic) and wired LAN clients. Blocking kicks the device off Wi-Fi immediately without disrupting other clients or VPN.",
          ),
        ),
        devStats,
        line(refreshBtn),
        field(t("Фильтр устройств", "Filter devices"), devFilter),
        devStatus,
        devList,
      ),
      refreshIfNeeded() {
        if (!loadedOnce && !loading) void refreshLiveDevices();
      },
    };
  }

  const liveDevicesCard = buildLiveDevicesCard();
  onTabActivated = (tabKey) => {
    if (tabKey === "devices") liveDevicesCard.refreshIfNeeded();
  };
  panels.devices.append(liveDevicesCard.panel);

  if (quick)
    panels.devices.append(
      card(
        t("Группы устройств", "Device groups"),
        note(
          t(
            "Задайте состав группы вручную. Он хранится в браузере. Правило запоминает выбранные IP.",
            "Set members manually in this browser. Each rule stores its selected IPs.",
          ),
        ),
        line(
          ...quick.names.map(([key, label]) =>
            button(label, () => {
              go("routing");
              quick.choose(null, key);
            }),
          ),
        ),
      ),
    );
  const hosts = card(
    t("Устройства в локальной сети", "Local devices"),
    note(
      t(
        "Имена и адреса из LuCI на момент открытия страницы.",
        "Names and addresses reported by LuCI when this page opened.",
      ),
    ),
  );
  for (const [ip, name] of Object.entries(devices)) {
    const affected = rules.filter((r) =>
      [...routes.sources(r), ...routes.words(r.fully_routed_ips)].some((c) =>
        routes.overlap(ip, c),
      ),
    );
    hosts.append(
      h(
        "div",
        { class: "lc-item" },
        h("strong", {}, name + " · " + ip),
        line(
          quick
            ? button(t("Добавить маршрут", "Add route"), () => {
                go("routing");
                quick.choose(ip);
              })
            : null,
          ...affected.map((row) => button(routes.title(row), () => openRule(row))),
        ),
      ),
    );
  }
  if (!Object.keys(devices).length)
    hosts.append(
      note(
        t(
          "Устройства не найдены. Можно ввести IP вручную.",
          "No devices found. You can enter IPs manually.",
        ),
      ),
    );
  panels.devices.append(hosts);
  panels.checks.append(diagnostic.panel);
  panels.faq.append(
    faq.render(helpers, {
      api: main.LogHorizonShellMethods,
      writable,
      rules,
      devices,
      go,
      openRule,
      diagnostic,
    }),
  );
  let collapsed = false;
  try {
    collapsed = window.localStorage.getItem("login.center.sidebar_collapsed") === "1";
  } catch {}
  function syncCollapseButton() {
    const label = collapsed
      ? t("Развернуть меню", "Expand menu")
      : t("Свернуть меню", "Collapse menu");
    collapseBtn.textContent = collapsed ? "»" : t("Свернуть меню", "Collapse");
    collapseBtn.setAttribute("aria-label", label);
    collapseBtn.setAttribute("title", label);
    collapseBtn.setAttribute("aria-expanded", collapsed ? "false" : "true");
  }
  const collapseBtn = button(
    "",
    () => {
      collapsed = !collapsed;
      try {
        window.localStorage.setItem("login.center.sidebar_collapsed", collapsed ? "1" : "0");
      } catch {}
      root.setAttribute("class", collapsed ? "lc-center lc-collapsed" : "lc-center");
      syncCollapseButton();
    },
    "lc-collapse-btn",
  );
  syncCollapseButton();
  const sidebar = h("aside", { class: "lc-sidebar" }, nav, h("div", { class: "lc-sidebar-foot" }, collapseBtn));
  const mainCol = h("div", { class: "lc-main" }, notice, applyBar, ...Object.values(panels));
  const root = h(
    "div",
    { class: collapsed ? "lc-center lc-collapsed" : "lc-center" },
    h("style", {}, css),
    sidebar,
    mainCol,
  );
  show(window.location.hash.slice(1), false);
  status.refresh().catch(() => warn(t("Не удалось обновить состояние.", "Status refresh failed.")));
  const clock = window.setInterval(() => {
    if (!root.isConnected) {
      window.clearInterval(clock);
      return;
    }
    if (document.hidden) return;
    status.age();
    if (expiries[0] <= now()) {
      while (expiries[0] <= now()) expiries.shift();
      renderHistory();
      renderPinned();
      renderRules();
    }
    for (const timer of timers) timer.node.textContent = timeRemaining(timer.row);
  }, 1000);
  return root;
}

const css = `
.lc-center nav a, .lc-center button {
  display:inline-flex; align-items:center; justify-content:center; gap:10px; min-height:40px;
  padding:8px 16px; border:1px solid var(--lh-border-strong); border-radius:var(--lh-radius-pill,999px);
  background:var(--lh-surface-raised); color:var(--lh-ink); font:inherit; font-size:13.5px; font-weight:500;
  line-height:1.35; white-space:normal; text-align:center; text-decoration:none; cursor:pointer;
  box-sizing:border-box; transition:background-color 140ms ease, border-color 140ms ease, color 140ms ease;
}
.lc-center {
  display:grid; grid-template-columns:232px minmax(0,1fr); gap:18px; align-items:start;
  font-size:14px; line-height:1.5; overflow-wrap:anywhere; color:var(--lh-ink);
}
.lc-center.lc-collapsed {grid-template-columns:72px minmax(0,1fr)}
.lc-center.lc-collapsed .lc-nav-label {display:none}
.lc-center.lc-collapsed nav a {justify-content:center; padding:10px}
.lc-center [hidden] {display:none!important}
.lc-center .lc-sidebar {
  position:sticky; top:14px; display:flex; flex-direction:column; gap:10px;
  padding:12px 10px; border:1px solid var(--lh-border); border-radius:var(--lh-radius-lg,20px);
  background:var(--lh-surface); min-width:0;
}
.lc-center .lc-sidebar-foot {padding-top:10px; border-top:1px solid var(--lh-border)}
.lc-center .lc-collapse-btn {width:100%; background:transparent; border-color:transparent; color:var(--lh-muted); min-height:36px; font-size:12.5px}
.lc-center .lc-collapse-btn:hover {background:var(--lh-surface-hover); color:var(--lh-ink); border-color:transparent}
.lc-center .lc-main {min-width:0}
.lc-center nav {display:flex; flex-direction:column; gap:4px; margin:0; padding:0; background:none; border:0}
.lc-center nav a {
  width:100%; justify-content:flex-start; text-align:left; min-height:40px; padding:9px 14px;
  background:transparent; color:var(--lh-muted); border-color:transparent; border-radius:999px;
}
.lc-center .lc-nav-icon {width:18px; height:18px; flex:0 0 auto; opacity:.85}
.lc-center nav a:hover {color:var(--lh-ink); background:var(--lh-surface-hover); border-color:transparent}
.lc-center nav a[aria-current] {background:var(--lh-active-pill,#004a77); color:var(--lh-active-ink,#c2e7ff); border-color:transparent; font-weight:600}
.lc-center nav a[aria-current] .lc-nav-icon {opacity:1}
.lc-center button:hover:not(:disabled) {background:var(--lh-elevated); border-color:var(--lh-primary)}
.lc-center button.lc-primary {color:var(--lh-primary-ink,#fff); background:var(--lh-primary-fill,#0b57d0); border-color:var(--lh-primary-fill,#0b57d0); font-weight:600}
.lc-center button.lc-primary:hover:not(:disabled) {background:var(--lh-primary-hover,#1b6ef3); border-color:var(--lh-primary-hover,#1b6ef3)}
.lc-center button.lc-danger {color:var(--lh-danger,#f28b82); background:transparent; border-color:rgba(242,139,130,.55)}
.lc-center button.lc-danger:hover:not(:disabled) {background:rgba(242,139,130,.14); border-color:var(--lh-danger,#f28b82)}
.lc-center .lc-badge {display:inline-flex; align-items:center; padding:3px 10px; border-radius:999px; font-size:12px; font-weight:500; border:1px solid var(--lh-border); background:var(--lh-surface-raised); color:var(--lh-ink)}
.lc-center .lc-badge--ok {border-color:rgba(129,201,149,.4); background:rgba(129,201,149,.12); color:var(--lh-ok,#81c995)}
.lc-center .lc-badge--danger {border-color:rgba(242,139,130,.45); background:rgba(242,139,130,.14); color:var(--lh-danger,#f28b82)}
.lc-center .lc-badge--muted {color:var(--lh-muted); opacity:.8}
.lc-center .lc-btn-sm {min-height:32px; padding:4px 12px; font-size:12.5px}
.lc-center .lc-dot {display:inline-block; width:8px; height:8px; border-radius:999px; flex:0 0 auto; background:var(--lh-muted)}
.lc-center .lc-dot--ok {background:var(--lh-ok,#81c995); box-shadow:0 0 0 3px rgba(129,201,149,.16)}
.lc-center .lc-dot--warn {background:var(--lh-warning,#fdd663); box-shadow:0 0 0 3px rgba(253,214,99,.18)}
.lc-center .lc-dot--off {background:var(--lh-muted); opacity:.5}
.lc-center .lc-apply-bar {
  display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:10px 14px;
  padding:12px 18px; margin-bottom:16px; border:1px solid var(--lh-border);
  border-radius:var(--lh-radius-lg,20px); background:var(--lh-surface);
}
.lc-center .lc-apply-bar--dirty {border-color:rgba(253,214,99,.5); background:rgba(253,214,99,.06)}
.lc-center .lc-apply-meta {display:flex; flex-wrap:wrap; align-items:center; gap:8px 10px; min-width:0}
.lc-center .lc-apply-label {font-size:13.5px; font-weight:600; color:var(--lh-ink)}
.lc-center .lc-apply-actions {display:flex; flex-wrap:wrap; align-items:center; gap:8px}
.lc-center .lc-sec-row {
  display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:8px 12px;
  padding:10px 0; border-top:1px solid var(--lh-border);
}
.lc-center .lc-sec-info {display:flex; flex-wrap:wrap; align-items:center; gap:8px 10px; min-width:0}
.lc-center .lc-sec-actions {display:flex; flex-wrap:wrap; align-items:center; gap:6px}
.lc-center .lc-advanced-drawer {
  border:1px solid var(--lh-border); border-radius:var(--lh-radius-lg,20px);
  background:var(--lh-surface); padding:4px 18px 16px; margin-bottom:16px;
}
.lc-center .lc-advanced-drawer > summary {
  color:var(--lh-ink); font-weight:600; font-size:14px; padding:12px 0; list-style:revert;
}
.lc-center .lc-advanced-drawer > .lc-safety-grid {margin-top:8px; margin-bottom:0}
.lc-center button:disabled {opacity:.5; cursor:wait}
.lc-center :focus-visible, .lh-shell .lc-mode:focus-visible {outline:2px solid var(--lh-primary)!important; outline-offset:2px}
.lc-center h2,.lc-center h3,.lc-center h4 {color:var(--lh-ink); background:none; padding:0; border:0; margin:0 0 12px; line-height:1.3; letter-spacing:-0.015em}
.lc-center h2 {font-size:1.4em; font-weight:600}
.lc-center h3 {font-size:1.1em; font-weight:600}
.lc-center h4 {font-size:.95em; font-weight:600; color:var(--lh-muted)}
.lc-center p {margin:6px 0 10px}
.lc-center .lc-note {color:var(--lh-muted); font-size:13px; line-height:1.5}
.lc-center .lc-vps-link {display:inline-flex; align-items:center; min-height:44px; font-weight:600; text-decoration:underline; text-underline-offset:3px}
.lc-center .lc-vps-link:focus-visible {outline:2px solid currentColor; outline-offset:3px}
.lc-center .lc-card {
  border:1px solid var(--lh-border); border-radius:var(--lh-radius-lg,20px); background:var(--lh-surface);
  padding:22px; margin-bottom:16px; min-width:0; transition:border-color 140ms ease;
}
.lc-center .lc-card:hover {border-color:var(--lh-border-strong)}
.lc-center .lc-safety-grid {
  display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,390px),1fr));
  gap:16px; align-items:start; margin-bottom:16px;
}
.lc-center .lc-safety-grid > .lc-card {margin-bottom:0; height:100%; box-sizing:border-box}
.lc-center .lc-line {display:flex; flex-wrap:wrap; align-items:center; gap:8px 10px; margin-block:10px}
.lc-center .lc-grid {display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,300px),1fr)); gap:16px}
.lc-center .lc-grid > .lc-card {margin-bottom:0}
.lc-center .lc-stats {
  display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,165px),1fr));
  gap:12px; margin-block:16px;
}
.lc-center .lc-stats > div {
  border:1px solid var(--lh-border); border-radius:16px; background:var(--lh-surface-raised);
  padding:14px 16px; min-width:0;
}
.lc-center .lc-stats span {display:block; color:var(--lh-muted); font-size:12px; margin-bottom:6px}
.lc-center .lc-stats strong {font-variant-numeric:tabular-nums; font-size:15px; font-weight:600; color:var(--lh-ink)}
.lc-center .lc-item, .lc-center #lc-preview:not(:empty) {border-top:1px solid var(--lh-border); padding-top:14px; margin-top:14px}
.lc-center .lc-field {margin-block:10px; min-width:0}
.lc-center .lc-field label {display:block; margin-bottom:6px; color:var(--lh-muted); font-size:13px; font-weight:500}
.lc-center .lc-field input,.lc-center .lc-field select,.lc-center .lc-field textarea {
  display:block; width:100%!important; max-width:100%; min-width:0; box-sizing:border-box;
  min-height:42px; border:1px solid var(--lh-border-strong); border-radius:12px;
  padding:8px 14px; color:var(--lh-ink); background:var(--lh-canvas); font-size:14px;
}
.lc-center .lc-choice {display:flex; gap:10px; align-items:center; min-height:44px; cursor:pointer}
.lc-center .lc-choice input {width:18px; height:18px; margin:0; accent-color:var(--lh-primary); flex-shrink:0}
.lc-center summary {cursor:pointer; color:var(--lh-primary); padding-block:12px}
.lc-center .lc-warn,.lc-center [role=status]:not(:empty) {color:var(--lh-warning); margin-block:10px; font-size:13px}
.lc-center #lc-faq details {border-top:1px solid var(--lh-border); padding:0; margin:0}
.lc-center #lc-faq summary {color:var(--lh-ink); padding:15px 2px; font-weight:600; line-height:1.45}
.lc-center #lc-faq summary:hover,.lc-center #lc-faq details[open] summary {color:var(--lh-primary)}
.lc-center #lc-faq ol {max-width:80ch; padding-inline-start:1.55em; margin:0 0 16px; list-style:decimal}
.lc-center #lc-faq li {margin-bottom:8px; padding-inline-start:4px}
.lc-center #lc-faq .lc-note {max-width:85ch}
.lc-center #lc-faq [role=status] {color:var(--lh-ink)}
.lc-center #lc-faq .lc-line > [role=status] {min-width:0; flex:1 1 240px; margin:0}
.lc-center #lc-faq button[aria-disabled=true] {opacity:.6; cursor:wait}
.lc-center .lc-faq-filter {display:flex; align-items:end; flex-wrap:wrap; gap:8px 12px; margin-bottom:12px}
.lc-center .lc-faq-filter .lc-field {flex:1 1 240px; margin:0}
.lc-center .lc-faq-filter button {min-height:42px}
@media (max-width:860px) {
  .lc-center, .lc-center.lc-collapsed {grid-template-columns:minmax(0,1fr)}
  .lc-center .lc-sidebar {position:static; padding:8px}
  .lc-center .lc-sidebar-foot {display:none}
  .lc-center.lc-collapsed .lc-nav-label {display:inline}
  .lc-center nav {flex-direction:row; flex-wrap:wrap}
  .lc-center nav a {flex:1 1 auto; width:auto; justify-content:center}
}
@media (max-width:680px) {
  .lc-center #lc-faq .lc-mode,.lc-center .lc-faq-filter button {width:100%; min-height:44px}
  .lc-center .lc-card {padding:16px}
  .lc-center nav a {flex:1 1 43%; padding:8px 6px; min-height:44px}
  .lc-center .lc-line button, .lc-center button.lc-primary {flex:1 1 100%; width:100%; min-height:44px}
  .lc-center .lc-grid, .lc-center .lc-safety-grid {grid-template-columns:minmax(0,1fr)}
  .lc-center .lc-field input,.lc-center .lc-field select,.lc-center .lc-field textarea {font-size:16px; min-height:44px}
}
`;
return baseclass.extend({ render });
