"use strict";
"require baseclass";
"require view.loghorizon.rule_path as rulePath";
"require view.loghorizon.quick_routes as routes";

// Only a normalized origin goes to the CLI. Keep query strings, credentials,
// fragments and path components out of arguments and the support report.
function origin(raw) {
  const value = raw.trim();
  if (!value || /[\s\\]/.test(value)) throw new Error("target");
  if (value.includes(":") && routes.network(value) && !value.includes("/"))
    return "[" + value + "]";
  const explicit = /^https?:\/\//i.test(value);
  const url = new URL(explicit ? value : "https://" + value);
  if (url.port === "0" || url.username || url.password || (!explicit && value.includes("://")))
    throw new Error("target");
  const name = url.hostname.replace(/^\[|\]$/g, "");
  if (!routes.network(name)) routes.domain(url.hostname);
  return explicit ? url.origin : url.host;
}

function render(ui, rules, devices, openRule) {
  const { h, t, button, field, select, note, card } = ui;
  const labels = {
    confirmed: t("Соединение подтверждено", "Connection confirmed"),
    matched: t("Маршрут совпал", "Route matched"),
    not_matched: t("Маршрут не совпал", "Route did not match"),
    indeterminate: t("Недостаточно данных", "Insufficient data"),
    invalid: t("Проверьте адрес и параметры", "Check the address and options"),
    failed: t("Нет ответа диагностики", "Diagnostics unavailable"),
  };
  const eligible = rules.filter(
    (row) =>
      routes.enabled(row) &&
      !routes.expired(row, Date.now() / 1000) &&
      !["dns", "block"].includes(row.action),
  );
  const options = eligible.map((row) => [row[".name"], routes.title(row) + " · " + row[".name"]]);
  const section = select("lc-expected", options);
  const address = h("input", {
    id: "lc-address",
    type: "text",
    autocomplete: "off",
    placeholder: "https://example.org:8443",
  });
  const source = select("lc-check-device", [
    ["", t("Не задано", "Unspecified")],
    ...Object.entries(devices).map(([ip, name]) => [ip, name + " · " + ip]),
  ]);
  const network = select("lc-protocol", [
    ["tcp", "TCP"],
    ["udp", "UDP"],
  ]);
  const version = select("lc-family", [
    ["", t("Авто", "Auto")],
    ["4", "IPv4"],
    ["6", "IPv6"],
  ]);
  const output = h("div", { role: "status", "aria-live": "polite" });
  const progress = h("p", { role: "status" });
  const candidates = eligible.flatMap((row) =>
    routes
      .hosts(row)
      .filter((host) => !host.childrenOnly)
      .slice(0, 4)
      .map((host) => ({ row, host: host.name, box: h("input", { type: "checkbox" }) })),
  );
  const report = [];
  let running = false,
    stopped = false;
  const cancel = button(t("Остановить после текущей проверки", "Stop after current check"), () => {
    stopped = true;
    cancel.disabled = true;
  });
  const download = button(t("Скачать обезличенный отчёт", "Download anonymous report"), () => {
    const blob = new Blob([JSON.stringify({ results: report }, null, 2)], {
      type: "application/json",
    });
    const href = URL.createObjectURL(blob);
    h("a", { href, download: "login-checks.json" }).click();
    window.setTimeout(() => URL.revokeObjectURL(href), 1000);
  });
  cancel.hidden = download.hidden = true;

  async function run(items, mode) {
    if (running) return;
    if (
      items.some(
        (item) =>
          !eligible.some(
            (row) => row[".name"] === item.id && !routes.expired(row, Date.now() / 1000),
          ),
      )
    ) {
      progress.textContent = t(
        "Срок правила истёк. Обновите страницу.",
        "A rule expired. Reload the page.",
      );
      return;
    }
    if (!items.length) {
      progress.textContent = t("Выберите сайты для проверки.", "Select sites first.");
      return;
    }
    const context = { mode, network: network.value };
    if (source.value) context.source_ip = source.value;
    if (version.value) context.ip_version = Number(version.value);
    running = true;
    stopped = false;
    report.length = 0;
    output.replaceChildren();
    download.hidden = true;
    cancel.hidden = items.length < 2;
    cancel.disabled = false;
    actions.forEach((el) => (el.disabled = true));
    try {
      for (const [i, item] of items.entries()) {
        if (stopped) break;
        progress.textContent = t("Проверяем… ", "Checking… ") + (i + 1) + " / " + items.length;
        let result;
        try {
          result = await rulePath.check(item.id, item.host, context);
        } catch {
          result = null;
        }
        const status = Object.prototype.hasOwnProperty.call(labels, result?.status)
          ? result.status
          : "failed";
        const confirmed = status === "confirmed" && result?.connection?.confirmed === true;
        report.push({ index: i + 1, mode, status, confirmed });
        const winner = rules.find((r) => r[".name"] === result?.route?.section);
        const number = result?.route?.number;
        const parts = [h("strong", {}, item.host + " · " + labels[status])];
        if (mode === "manual" && status === "matched" && !confirmed)
          parts.push(note(t("Соединение не подтверждено.", "Connection unconfirmed.")));
        if (Number.isInteger(number)) parts.push(note(t("Правило №", "Rule #") + number));
        if (winner) parts.push(button(routes.title(winner), () => openRule(winner)));
        output.append(h("div", { class: "lc-item" }, ...parts));
      }
    } finally {
      running = false;
      actions.forEach((el) => (el.disabled = false));
      network.onchange();
      cancel.hidden = true;
      download.hidden = !report.length;
      progress.textContent =
        (stopped ? t("Остановлено · ", "Stopped · ") : t("Готово · ", "Done · ")) +
        report.length +
        " / " +
        items.length;
    }
  }

  function single(mode) {
    let host;
    try {
      host = origin(address.value);
    } catch {
      progress.textContent = labels.invalid;
      address.focus();
      return;
    }
    address.value = host;
    return run([{ id: section.value, host }], mode);
  }
  const simulate = h(
    "button",
    { type: "submit", class: "lc-primary" },
    t("Показать маршрут", "Show route"),
  );
  const manual = button(t("Проверить соединение", "Test connection"), () => single("manual"));
  const batch = button(t("Проверить выбранные сайты", "Test selected sites"), () =>
    run(
      candidates.filter((c) => c.box.checked).map((c) => ({ id: c.row[".name"], host: c.host })),
      "manual",
    ),
  );
  const actions = [simulate, manual, batch];
  network.onchange = () => {
    manual.disabled = batch.disabled = running || network.value === "udp";
  };
  const form = h(
    "form",
    {
      submit: (ev) => {
        ev.preventDefault();
        return single("simulate");
      },
    },
    h(
      "div",
      { class: "lc-grid" },
      field(t("Адрес сайта, домен или IP", "URL, domain or IP"), address),
      field(t("Ожидаемое правило", "Expected rule"), section),
      field(t("Устройство", "Device"), source),
      field(t("Протокол", "Protocol"), network),
      field(t("Семейство адресов", "Address family"), version),
    ),
    note(
      t(
        "Расчёт использует активную конфигурацию. Ручной тест запрашивает корень сайта с роутера через выбранный выход. Для UDP доступен только расчёт.",
        "Simulation uses the active config. Manual tests request the site root from the router through the selected outbound. UDP supports simulation only.",
      ),
    ),
    h("div", { class: "lc-line" }, simulate, manual),
  );
  const panel = card(
    t("Проверка маршрута", "Route check"),
    eligible.length
      ? form
      : note(t("Нет доступных выходов для проверки.", "No eligible routes to check.")),
    candidates.length
      ? h(
          "details",
          {},
          h("summary", {}, t("Несколько сайтов", "Multiple sites")),
          note(
            t(
              "Показаны первые четыре адреса каждого правила. Выбранные устройство и семейство адресов общие.",
              "First four addresses per rule. Tests use the device and address family above.",
            ),
          ),
          ...candidates.map((c) =>
            h("label", { class: "lc-choice" }, c.box, c.host + " · " + routes.title(c.row)),
          ),
          batch,
        )
      : null,
    progress,
    output,
    h("div", { class: "lc-line" }, cancel, download),
  );
  function choose(row, lookup) {
    if (!eligible.includes(row)) return;
    section.value = row[".name"];
    if (lookup) {
      address.value = lookup.host;
      source.value = lookup.source;
      version.value = "";
      network.value = "tcp";
      network.onchange();
    } else {
      address.value = routes.hosts(row).find((h) => !h.childrenOnly)?.name || "";
      source.value = routes.sources(row).find((ip) => devices[ip]) || "";
    }
    address.focus();
  }
  return { panel, choose, eligible };
}

return baseclass.extend({ render, origin });
