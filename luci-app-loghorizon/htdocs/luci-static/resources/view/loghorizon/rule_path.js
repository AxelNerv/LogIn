"use strict";
"require baseclass";
"require fs";
"require ui";
"require uci";
"require view.loghorizon.local_devices as localDevices";
"require view.loghorizon.main as main";

const en = /^en/i.test(document.documentElement.lang || "");
const t = (ru, english) => (en ? english : ru);
const text = (value) => document.createTextNode(String(value));
const description = () =>
  t(
    "Номера правил взяты из конфигурации sing-box. Расчёт не учитывает несохранённые изменения.",
    "Rule numbers follow the generated sing-box configuration. Unsaved changes are excluded.",
  );

function sectionLabel(id) {
  return uci.get(main.LOGHORIZON_UCI_PACKAGE, id, "label") || id;
}

// Never send a URL path, credentials or query string to rpcd. Leave port,
// address-family and CIDR validation to the same parser used by the CLI.
function cleanTarget(raw) {
  const match = String(raw || "")
    .trim()
    .match(/^(https?:\/\/)?([^/?#]*)/i);
  const scheme = match[1] || "";
  const authority = scheme ? match[2].split("@").pop() : match[2];
  if (!authority || !/^[a-z0-9.:[\]-]+$/i.test(authority)) return "";
  return (scheme + authority).toLowerCase();
}

async function execute(args) {
  let response;
  try {
    response = await fs.exec("/usr/bin/loghorizon", args);
  } catch (error) {
    response = error;
  }
  // The CLI also returns JSON on a different winning rule (exit code 2).
  return JSON.parse(response?.stdout || "null");
}

async function check(sectionId, raw, options = {}) {
  const target = cleanTarget(raw);
  if (!target) return { status: "invalid", error: "target" };
  const flow = { ...options, mode: options.mode || "simulate" };
  return execute(["check_rule_path", sectionId, target, JSON.stringify(flow)]);
}

function actionLabel(rule) {
  if (rule.action === "reject") return t("блокировка", "blocked");
  if (rule.action === "hijack-dns") return t("перехват DNS", "DNS handler");
  return rule.section ? sectionLabel(rule.section) : rule.outbound;
}

function conditionHint(key) {
  const hints = {
    shared_outbound: t(
      "Несколько правил используют общий выход в обход прокси.",
      "Several rules share the bypass outbound.",
    ),
    source_ip_cidr: t("Укажите IP устройства.", "Enter the source device IP."),
    ip_cidr: t(
      "Нужен IP назначения. Выберите соединение из мониторинга.",
      "A destination IP is needed. Pick a monitored connection.",
    ),
    rule_set: t(
      "Не удалось проверить список правила.",
      "Could not inspect the rule set.",
    ),
    protocol: t(
      "Уточните протокол приложения.",
      "Choose an application protocol.",
    ),
  };
  return (
    hints[key] ||
    t(
      "Условие этого правила не удалось проверить.",
      "This condition could not be evaluated.",
    )
  );
}

function matchLabel(matcher) {
  const labels = {
    domain: t("точный домен", "exact domain"),
    domain_suffix: t("суффикс домена", "domain suffix"),
    domain_keyword: t("часть домена", "domain keyword"),
    domain_regex: t("регулярное выражение", "regular expression"),
    ip_cidr: t("IP назначения или подсеть", "destination IP or subnet"),
    source_ip_cidr: t("IP устройства или подсеть", "source IP or subnet"),
    flow: t("параметры соединения", "flow conditions"),
  };
  if (matcher?.startsWith("rule_set:"))
    return t("список ", "rule set ") + matcher.slice(9);
  return labels[matcher] || "";
}

function resultRows(result, openSection, devices) {
  const line = (value) => E("p", {}, text(value));
  if (!result?.status)
    return [
      line(
        t("Ответ диагностики недоступен.", "Diagnostic result unavailable."),
      ),
    ];
  if (result.status === "invalid") {
    const error = {
      source_ip: t(
        "Укажите IP устройства без маски сети.",
        "Enter a device IP without a subnet mask.",
      ),
      destination_ip: t(
        "Проверьте IP назначения.",
        "Check the destination IP.",
      ),
      ip_version: t(
        "Семейства IP устройства и назначения должны совпадать.",
        "Source and destination IP families must agree.",
      ),
      port: t("Укажите порт от 1 до 65535.", "Enter a port from 1 to 65535."),
      protocol: t(
        "Проверьте сочетание транспорта и протокола.",
        "Check the transport and application protocol.",
      ),
    };
    return [
      line(
        error[result.error] ||
          t("Проверьте адрес и порт.", "Check the address and port."),
      ),
    ];
  }

  const title = {
    matched: t("Маршрут совпал", "Route matched"),
    not_matched: t("Маршрут не совпал", "Route did not match"),
    indeterminate: t("Недостаточно данных", "Insufficient information"),
    confirmed: t(
      "Соединение через выход подтверждено",
      "Outbound connection confirmed",
    ),
  };
  const rows = [E("strong", {}, text(title[result.status] || "—"))];
  const ctx = result.flow_context;
  const route = result.route;
  if (ctx) {
    const source =
      devices[ctx.source_ip] ||
      ctx.source_ip ||
      t("Устройство не указано", "No device selected");
    const transport = [ctx.network, ctx.protocol].join(" / ").toUpperCase();
    rows.push(
      line(
        [
          source,
          result.domain,
          t("порт ", "port ") + ctx.port,
          transport,
          "IPv" + ctx.ip_version,
        ].join(" → "),
      ),
    );
  }
  if (result.error === "config") {
    rows.push(
      line(
        t(
          "Конфигурация sing-box недоступна.",
          "The sing-box configuration is unavailable.",
        ),
      ),
    );
  } else if (route?.indeterminate) {
    const outbound = route.outbound ? " → " + route.outbound : "";
    rows.push(
      line(
        t("Правило №", "Rule #") +
          route.number +
          outbound +
          ". " +
          conditionHint(route.condition),
      ),
    );
  } else if (route?.action === "final") {
    rows.push(
      line(
        t(
          "Ни одно правило не подошло. Выход по умолчанию — ",
          "No rule matched. Default outbound is ",
        ) + (route.outbound || "—"),
      ),
    );
  } else if (route) {
    rows.push(
      line(
        t("Правило №", "Rule #") + route.number + " → " + actionLabel(route),
      ),
    );
    const reason = matchLabel(route.matcher);
    if (reason)
      rows.push(line(t("Условие совпадения — ", "Matched by ") + reason + "."));
    if (openSection && route.section)
      rows.push(
        E(
          "button",
          {
            type: "button",
            class: "btn",
            click: () => openSection(route.section),
          },
          t("Перейти к правилу", "Open rule"),
        ),
      );
  }
  for (const other of result.overlaps || []) {
    const reason = route.indeterminate
      ? t("ниже, приоритет пока не определён", "lower priority, winner unknown")
      : t("ниже по списку и не применяется", "lower priority, not applied");
    rows.push(
      line(
        t("Правило №", "Rule #") +
          other.number +
          " (" +
          actionLabel(other) +
          ") " +
          reason +
          ".",
      ),
    );
  }
  if (result.uncertain?.length)
    rows.push(
      line(
        t(
          "Есть непроверенные правила ниже по списку.",
          "Some later rules could not be checked.",
        ),
      ),
    );

  const failed = (name) =>
    result.steps?.some((step) => step.name === name && !step.success);
  if (failed("section"))
    rows.push(
      line(
        t(
          "Секция отключена или ещё не сохранена.",
          "Section disabled or not saved.",
        ),
      ),
    );
  else if (failed("outbound"))
    rows.push(
      line(
        t(
          "У выбранной секции нет выхода.",
          "The requested outbound is missing.",
        ),
      ),
    );
  const probe = result.connection;
  if (probe?.attempted) {
    if (failed("dns"))
      rows.push(
        line(
          t("Проверка DNS с роутера не прошла.", "Router DNS check failed."),
        ),
      );
    rows.push(
      line(
        probe.confirmed
          ? t("Ответ через выход за ", "Outbound responded in ") +
              probe.delay +
              t(" мс.", " ms.")
          : t(
              "Через выбранный выход ответ не получен.",
              "No response through the requested outbound.",
            ),
      ),
    );
    rows.push(
      line(
        t(
          "Проверен корень сайта с роутера. Устройство не тестировалось.",
          "Tested the site root from the router. The device was not tested.",
        ),
      ),
    );
    if (!probe.family_forced)
      rows.push(
        line(
          t(
            "Семейство IP для HTTP-запроса выбирает выход.",
            "The outbound selects the HTTP address family.",
          ),
        ),
      );
  } else if (result.mode === "manual") {
    rows.push(
      line(t("Сетевой запрос не отправлен.", "No network probe was sent.")),
    );
  } else {
    rows.push(
      line(
        t(
          "Расчёт по правилам без сетевого запроса.",
          "Simulated from rules without a network probe.",
        ),
      ),
    );
  }
  rows.push(
    E("details", {}, [
      E("summary", {}, _("Technical details")),
      E(
        "pre",
        { style: "white-space:pre-wrap;overflow:auto;max-height:35vh" },
        text(JSON.stringify(result, null, 2)),
      ),
    ]),
  );
  return rows;
}

// Only keep endpoint data needed to reproduce a flow, never a connection's
// process path, chain, IDs, counters or arbitrary metadata.
async function loadConnections() {
  const payload = await execute(["clash_api", "get_connections"]);
  const flows = [];
  for (const { metadata: m } of payload?.connections || []) {
    const host = cleanTarget(m?.host || m?.destinationIP);
    const network = String(m?.network || "").toLowerCase();
    const port = Number(m?.destinationPort);
    if (
      !host ||
      !["tcp", "udp"].includes(network) ||
      !Number.isInteger(port) ||
      port < 1 ||
      port > 65535
    )
      continue;
    if (!/^[\da-f:.]+$/i.test(m.sourceIP || "")) continue;
    const destination = /^[\da-f:.]+$/i.test(m.destinationIP || "")
      ? m.destinationIP
      : "";
    const detected = String(m.protocol || "").toLowerCase();
    const protocol = ["dns", "stun", "http", "tls", "quic", "dtls"].includes(
      detected,
    )
      ? detected
      : "unknown";
    flows.push({
      host,
      network,
      port,
      source: m.sourceIP,
      destination,
      protocol,
    });
  }
  return flows;
}

function show(sectionId, openSection) {
  let closed = false;
  let busy = false;
  let loading = false;
  let devices = {};
  let connections = [];
  const output = E("div", { "aria-live": "polite", style: "margin-top:1rem" });
  const button = (label, click, style = "") =>
    E("button", { class: "btn " + style, type: "button", click }, label);
  const control = (name) => ({
    id: "rule-path-" + name,
    style: "width:100%;min-width:0",
  });
  const field = (name, label, element) =>
    E("div", { style: "margin:.6rem 0" }, [
      E("label", { for: control(name).id }, label),
      element,
    ]);
  const option = (value, label) => E("option", { value }, text(label));
  const select = (name, options, change) =>
    E(
      "select",
      { ...control(name), class: "cbi-input-select", change },
      options.map(([value, label]) => option(value, label)),
    );
  const input = (name, attrs = {}) =>
    E("input", {
      ...control(name),
      class: "cbi-input-text",
      type: "text",
      autocomplete: "off",
      spellcheck: "false",
      input: reset,
      keydown: (event) => {
        if (event.key === "Enter" && !event.isComposing) {
          event.preventDefault();
          run("simulate");
        }
      },
      ...attrs,
    });
  const target = input("target", {
    placeholder: "https://example.net:8443",
    input: () => {
      destination.value = "";
      reset();
    },
  });
  const choices = E("datalist", { id: "rule-path-devices" });
  const source = input("source", {
    list: "rule-path-devices",
    placeholder: "192.168.1.10",
  });
  const destination = input("destination", { placeholder: "203.0.113.1" });
  const port = input("port", {
    inputmode: "numeric",
    placeholder: t("Из адреса", "From address"),
  });
  const auto = ["", t("Авто", "Auto")];
  const network = select(
    "network",
    [
      ["tcp", "TCP"],
      ["udp", "UDP"],
    ],
    () => {
      protocol.value = "";
      reset();
    },
  );
  const family = select("family", [auto, ["4", "IPv4"], ["6", "IPv6"]], reset);
  const protocol = select(
    "protocol",
    [
      auto,
      ["tls", "TLS / HTTPS"],
      ["http", "HTTP"],
      ["quic", "QUIC"],
      ["stun", "STUN"],
      ["dns", "DNS"],
      ["dtls", "DTLS"],
      ["unknown", t("Неизвестен", "Unknown")],
    ],
    () => {
      if (["quic", "dtls"].includes(protocol.value)) network.value = "udp";
      if (["tls", "http"].includes(protocol.value)) network.value = "tcp";
      reset();
    },
  );
  const monitor = select(
    "connections",
    [["", t("Выберите соединение", "Select a connection")]],
    () => {
      if (monitor.value === "") return;
      const item = connections[Number(monitor.value)];
      target.value = item.host;
      source.value = item.source;
      port.value = String(item.port);
      destination.value = item.destination;
      network.value = item.network;
      family.value = "";
      // Clash exposes TCP/UDP but does not reliably identify the application.
      protocol.value = item.protocol;
      advanced.open = true;
      reset();
    },
  );
  const monitorField = field(
    "connections",
    t("Активное соединение", "Active connection"),
    monitor,
  );
  monitorField.hidden = true;
  const load = button(t("Из мониторинга", "From monitoring"), async () => {
    if (loading || busy) return;
    loading = true;
    updateButtons();
    output.replaceChildren(
      text(t("Загружаем соединения…", "Loading connections…")),
    );
    try {
      connections = await loadConnections();
      if (closed) return;
      monitor.replaceChildren(
        option("", t("Выберите соединение", "Select a connection")),
      );
      connections.forEach((item, i) => {
        const label = [
          item.source,
          "→",
          item.host,
          item.port,
          item.network.toUpperCase(),
        ].join(" ");
        monitor.appendChild(option(String(i), label));
      });
      monitorField.hidden = !connections.length;
      output.replaceChildren(
        text(
          connections.length
            ? ""
            : t("Нет активных соединений.", "No active connections."),
        ),
      );
    } catch (error) {
      monitorField.hidden = true;
      output.replaceChildren(
        text(t("Мониторинг недоступен.", "Monitoring unavailable.")),
      );
    } finally {
      loading = false;
      updateButtons();
    }
  });
  const advanced = E("details", {}, [
    E("summary", {}, t("Параметры соединения", "Connection settings")),
    E(
      "div",
      {
        style:
          "display:grid;grid-template-columns:repeat(auto-fit,minmax(9rem,1fr));gap:0 .7rem",
      },
      [
        field("network", t("Транспорт", "Transport"), network),
        field("family", t("Версия IP", "IP family"), family),
        field("port", t("Порт", "Port"), port),
        field("protocol", t("Протокол", "Application protocol"), protocol),
      ],
    ),
    field(
      "destination",
      t("IP назначения, если известен", "Destination IP, if known"),
      destination,
    ),
  ]);
  const simulate = button(
    t("Показать маршрут", "Show route"),
    () => run("simulate"),
    "cbi-button-positive",
  );
  const manual = button(t("Проверить соединение", "Test connection"), () =>
    run("manual"),
  );
  const cancel = button(t("Отмена", "Cancel"), () => {
    closed = true;
    ui.hideModal();
  });

  function updateButtons() {
    load.disabled = simulate.disabled = busy || loading;
    manual.disabled =
      busy ||
      loading ||
      network.value !== "tcp" ||
      !["", "tls", "http"].includes(protocol.value);
  }

  function reset() {
    output.replaceChildren();
    updateButtons();
  }

  async function run(mode) {
    if (busy || loading || closed) return;
    const params = { mode, network: network.value };
    for (const [key, element] of Object.entries({
      source_ip: source,
      destination_ip: destination,
      port,
      ip_version: family,
      protocol,
    })) {
      const value = element.value.trim();
      if (value) params[key] = value;
    }
    const fields = [
      target,
      source,
      destination,
      port,
      family,
      network,
      protocol,
      monitor,
    ];
    busy = true;
    for (const element of fields) element.disabled = true;
    updateButtons();
    const pending =
      mode === "manual"
        ? t(
            "Проверяем… Закрытие окна не прервёт уже отправленный запрос.",
            "Checking… Closing this window will not stop a request already sent.",
          )
        : t("Проверяем…", "Checking…");
    output.replaceChildren(text(pending));
    try {
      const origin = cleanTarget(target.value);
      if (origin) target.value = origin;
      const result = await check(sectionId, origin, params);
      if (!closed)
        output.replaceChildren(...resultRows(result, openSection, devices));
    } catch (error) {
      if (!closed)
        output.replaceChildren(
          text(
            t(
              "Не удалось получить результат проверки.",
              "Could not read the diagnostic result.",
            ),
          ),
        );
    } finally {
      busy = false;
      for (const element of fields) element.disabled = false;
      updateButtons();
    }
  }

  ui.showModal(_("Check rule path"), [
    E("strong", {}, text(sectionLabel(sectionId))),
    E("p", {}, description()),
    field(
      "target",
      t("Адрес сайта, домен или IP", "URL, domain or IP address"),
      target,
    ),
    field(
      "source",
      t("Устройство или IP источника", "Device or source IP"),
      source,
    ),
    choices,
    load,
    monitorField,
    advanced,
    E(
      "p",
      {},
      t(
        "Enter покажет маршрут без сетевого запроса. Ручная проверка откроет только корень сайта по HTTP или HTTPS через выбранный выход. Для UDP доступен только расчёт.",
        "Enter simulates the route offline. The manual test requests only the HTTP or HTTPS site root via the selected outbound. UDP supports simulation only.",
      ),
    ),
    E(
      "div",
      {
        style: "display:flex;flex-wrap:wrap;gap:.5rem;justify-content:flex-end",
      },
      [cancel, manual, simulate],
    ),
    output,
  ]);
  updateButtons();
  window.setTimeout(() => {
    if (!closed) target.focus();
  }, 0);
  localDevices
    .loadLocalDeviceChoices()
    .then((items) => {
      if (closed) return;
      devices = items;
      for (const [ip, name] of Object.entries(items))
        choices.appendChild(option(ip, name));
    })
    .catch(() => {
      /* Manual IP entry still works without host hints. */
    });
}

return baseclass.extend({ show, check, description });
