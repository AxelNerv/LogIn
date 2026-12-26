"use strict";
"require baseclass";
"require fs";
"require uci";
"require view.loghorizon.main as main";
"require view.loghorizon.local_devices as localDevices";
"require view.loghorizon.quick_routes as routes";
"require view.loghorizon.quick_editor as editor";
"require view.loghorizon.quick_checks as checks";
"require view.loghorizon.faq as faq";

const pkg = main.LOGHORIZON_UCI_PACKAGE;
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

function overview(serverNames) {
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
  const modeLabels = {
    rule: t("Обычный (правила)", "Normal (rules)"),
    global: t("Всё через VPN", "All via VPN"),
    direct: t("Напрямую (без VPN)", "Direct (bypass VPN)"),
  };
  const modeStatus = note("");
  const modeButtons = ["rule", "global", "direct"].map((modeKey) => {
    const btn = button(modeLabels[modeKey], async () => {
      modeButtons.forEach((b) => (b.disabled = true));
      modeStatus.textContent = t("Переключаем профиль…", "Switching profile…");
      try {
        const res = await fs.exec("/usr/bin/loghorizon", ["clash_mode", modeKey]);
        const data = JSON.parse((res.stdout || "").trim().split("\n").pop() || "{}");
        if (res.code || !data.ok) throw new Error("failed");
        clashMode = data.mode || modeKey;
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
        modeButtons.forEach((b) => (b.disabled = false));
      }
    });
    btn.setAttribute("data-mode", modeKey);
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
    const active = live.value?.data?.connections;
    count = live.value?.success && Array.isArray(active) ? active.length : null;
    const proxies = selectors.value?.success ? selectors.value.data?.proxies : null;
    for (const [id, node] of serverNames) {
      const selector = proxies?.[routes.outboundTag(id)];
      const current = routes.safeLabel(selector?.now, empty);
      node.textContent =
        t("Выбрано · ", "Selected · ") +
        current +
        (Array.isArray(selector?.all)
          ? t(" / Вариантов · ", " / Options · ") + selector.all.length
          : "");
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
    h("div", { class: "lc-field" }, h("label", {}, t("Мгновенный профиль (0 мс, без рестарта)", "Instant profile (0 ms, no restart)")), line(...modeButtons)),
    modeStatus,
    note(
      t(
        "Ручная проверка обращается к gstatic, DNS и настроенным серверам с роутера.",
        "A manual check contacts gstatic, DNS and configured servers from the router.",
      ),
    ),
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
  const status = overview(serverNames);
  const favorites = new Set(read("favorites"));
  let saving = false;
  function warn(text) {
    notice.textContent = text;
    notice.focus();
  }
  // This view has no LuCI form.Map. Write only after a fresh comparison and
  // leave the session changes for LuCI's normal review, apply and rollback.
  async function save(id, values) {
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

  const pages = {
    overview: t("Обзор", "Overview"),
    routing: t("Маршрутизация", "Routing"),
    connections: t("Подключения", "Connections"),
    devices: t("Устройства", "Devices"),
    checks: t("Проверки", "Checks"),
    faq: t("Помощь и FAQ", "Help & FAQ"),
  };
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
        click: (ev) => {
          ev.preventDefault();
          go(key);
        },
      },
      label,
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
  function go(key, focusId) {
    window.location.hash = key;
    show(key, !focusId);
    if (focusId) (panels[key].querySelector("#" + focusId) || headings[key]).focus();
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
  const statusNote = h("div", { role: "status" });
  if (changes == null)
    statusNote.textContent = t("Статус применения неизвестен.", "Apply status unavailable.");
  else if (changes[pkg]?.length)
    statusNote.textContent = t(
      "Есть неприменённые изменения. Проверьте их в LuCI и подтвердите применение. Диагностика использует действующую конфигурацию.",
      "Pending changes. Review and apply them in LuCI. Diagnostics uses the active configuration.",
    );
  const homeActions = line(
    button(t("Добавить сайт", "Add site"), () => go("routing"), "lc-primary"),
    button(t("Проверить маршрут", "Check a route"), () => go("checks")),
  );
  panels.overview.append(
    status.panel,
    writable ? homeActions : note(t("Только чтение", "Read-only")),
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
    cards.append(
      card(
        server.label,
        note(server.types.map((type) => types[type]).join(" · ")),
        serverNames.get(server.id),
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
  const root = h(
    "div",
    { class: "lc-center" },
    h("style", {}, css),
    nav,
    notice,
    statusNote,
    ...Object.values(panels),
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
.lh-shell .lc-mode, .lc-center nav a, .lc-center button {
  display:inline-flex; align-items:center; justify-content:center; min-height:40px;
  padding:8px 14px; border:1px solid var(--lh-border-strong); border-radius:var(--lh-radius-sm);
  background:var(--lh-surface-raised); color:var(--lh-ink); font:inherit; font-size:13px; font-weight:500;
  line-height:1.35; white-space:normal; text-align:center; text-decoration:none; cursor:pointer;
  box-sizing:border-box; transition:background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}
.lh-shell .lc-mode {margin-bottom:4px}
.lh-shell .lc-mode:hover {background:var(--lh-elevated); border-color:var(--lh-border-strong)}
.lc-center {font-size:14px; line-height:1.5; overflow-wrap:anywhere; color:var(--lh-ink)}
.lc-center [hidden] {display:none!important}
.lc-center nav {
  display:flex; gap:4px; flex-wrap:wrap; margin-block:14px 20px; padding:4px;
  border:1px solid var(--lh-border); border-radius:var(--lh-radius-lg); background:var(--lh-surface);
}
.lc-center nav a {flex:1 1 auto; min-height:38px; background:transparent; color:var(--lh-muted); border-color:transparent; border-radius:var(--lh-radius-md)}
.lc-center nav a:hover {color:var(--lh-ink); background:var(--lh-surface-hover); border-color:transparent}
.lc-center nav a[aria-current] {background:var(--lh-elevated); color:var(--lh-ink); border-color:var(--lh-border-strong); font-weight:600}
.lc-center button:hover:not(:disabled) {background:var(--lh-elevated); border-color:var(--lh-border-strong)}
.lc-center button.lc-primary {color:var(--lh-primary-ink); background:var(--lh-primary); border-color:var(--lh-primary); font-weight:600}
.lc-center button.lc-primary:hover:not(:disabled) {background:var(--lh-primary-hover); border-color:var(--lh-primary-hover)}
.lc-center button:disabled {opacity:.5; cursor:wait}
.lc-center :focus-visible, .lh-shell .lc-mode:focus-visible {outline:2px solid var(--lh-primary)!important; outline-offset:2px}
.lc-center h2,.lc-center h3,.lc-center h4 {color:var(--lh-ink); background:none; padding:0; border:0; margin:0 0 12px; line-height:1.3; letter-spacing:-0.01em}
.lc-center h2 {font-size:1.35em; font-weight:650}
.lc-center h3 {font-size:1.08em; font-weight:600}
.lc-center h4 {font-size:.95em; font-weight:600; color:var(--lh-muted)}
.lc-center p {margin:6px 0 10px}
.lc-center .lc-note {color:var(--lh-muted); font-size:13px; line-height:1.45}
.lc-center .lc-vps-link {display:inline-flex; align-items:center; min-height:44px; font-weight:600; text-decoration:underline; text-underline-offset:3px}
.lc-center .lc-vps-link:focus-visible {outline:2px solid currentColor; outline-offset:3px}
.lc-center .lc-card {
  border:1px solid var(--lh-border); border-radius:var(--lh-radius-lg); background:var(--lh-surface);
  padding:20px; margin-bottom:16px; min-width:0; transition:border-color 140ms ease;
}
.lc-center .lc-card:hover {border-color:var(--lh-border-strong)}
.lc-center .lc-safety-grid {
  display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,420px),1fr));
  gap:16px; align-items:start; margin-bottom:16px;
}
.lc-center .lc-safety-grid > .lc-card {margin-bottom:0; height:100%; box-sizing:border-box}
.lc-center .lc-line {display:flex; flex-wrap:wrap; align-items:center; gap:8px 10px; margin-block:10px}
.lc-center .lc-grid {display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,320px),1fr)); gap:16px}
.lc-center .lc-grid > .lc-card {margin-bottom:0}
.lc-center .lc-stats {
  display:grid; grid-template-columns:repeat(auto-fit,minmax(min(100%,170px),1fr));
  gap:12px; margin-block:16px;
}
.lc-center .lc-stats > div {
  border:1px solid var(--lh-border); border-radius:10px; background:var(--lh-surface-raised);
  padding:14px 16px; min-width:0;
}
.lc-center .lc-stats span {display:block; color:var(--lh-muted); font-size:12px; margin-bottom:6px}
.lc-center .lc-stats strong {font-variant-numeric:tabular-nums; font-size:15px; font-weight:600; color:var(--lh-ink)}
.lc-center .lc-item, .lc-center #lc-preview:not(:empty) {border-top:1px solid var(--lh-border); padding-top:14px; margin-top:14px}
.lc-center .lc-field {margin-block:10px; min-width:0}
.lc-center .lc-field label {display:block; margin-bottom:6px; color:var(--lh-muted); font-size:13px; font-weight:500}
.lc-center .lc-field input,.lc-center .lc-field select,.lc-center .lc-field textarea {
  display:block; width:100%!important; max-width:100%; min-width:0; box-sizing:border-box;
  min-height:42px; border:1px solid var(--lh-border-strong); border-radius:var(--lh-radius-sm);
  padding:8px 12px; color:var(--lh-ink); background:var(--lh-canvas); font-size:14px;
}
.lc-center .lc-choice {display:flex; gap:10px; align-items:center; min-height:44px; cursor:pointer}
.lc-center .lc-choice input {width:18px; height:18px; margin:0; accent-color:var(--lh-primary); flex-shrink:0}
.lc-center summary {cursor:pointer; color:var(--lh-primary-hover); padding-block:12px}
.lc-center .lc-warn,.lc-center [role=status]:not(:empty) {color:var(--lh-warning); margin-block:10px; font-size:13px}
.lc-center #lc-faq details {border-top:1px solid var(--lh-border); padding:0; margin:0}
.lc-center #lc-faq summary {color:var(--lh-ink); padding:15px 2px; font-weight:600; line-height:1.45}
.lc-center #lc-faq summary:hover,.lc-center #lc-faq details[open] summary {color:var(--lh-primary-hover)}
.lc-center #lc-faq ol {max-width:80ch; padding-inline-start:1.55em; margin:0 0 16px; list-style:decimal}
.lc-center #lc-faq li {margin-bottom:8px; padding-inline-start:4px}
.lc-center #lc-faq .lc-note {max-width:85ch}
.lc-center #lc-faq [role=status] {color:var(--lh-ink)}
.lc-center #lc-faq .lc-line > [role=status] {min-width:0; flex:1 1 240px; margin:0}
.lc-center #lc-faq button[aria-disabled=true] {opacity:.6; cursor:wait}
.lc-center .lc-faq-filter {display:flex; align-items:end; flex-wrap:wrap; gap:8px 12px; margin-bottom:12px}
.lc-center .lc-faq-filter .lc-field {flex:1 1 240px; margin:0}
.lc-center .lc-faq-filter button {min-height:42px}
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
