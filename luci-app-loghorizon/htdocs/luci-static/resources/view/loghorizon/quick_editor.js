"use strict";
"require baseclass";
"require view.loghorizon.quick_routes as routes";

function render(ui, state) {
  const { h, t, button, field, select, note, card, now, stamp } = ui;
  const { rows, devices, servers, read, store, save, openRule } = state;
  const groups = {
    pc: t("ПК", "PC"),
    phone: t("Телефон", "Phone"),
    tv: t("Телевизор", "TV"),
    wifi: t("Сеть Wi-Fi", "Wi-Fi network"),
  };
  const names = Object.entries(groups);
  const scope = select("lc-scope", [
    ["all", t("Все устройства", "All devices")],
    ["selected", t("Выбрать устройства", "Select devices")],
    ...names,
  ]);
  const addressFields = Object.fromEntries(
    ["site", "auth", "api", "files"].map((role) => [
      role,
      h("input", {
        id: "lc-" + role,
        type: "text",
        autocomplete: "off",
        autocapitalize: "none",
        spellcheck: "false",
        placeholder: role === "site" ? "https://example.org" : role + ".example.org",
      }),
    ]),
  );
  const sub = h("input", { type: "checkbox", id: "lc-subdomains" });
  const target = select("lc-target", [
    ["", t("Выберите маршрут", "Select a route")],
    ...servers.map((s) => [s.id, s.label + " · " + s.id]),
    ["@direct", t("Напрямую", "Direct")],
    ["@block", t("Заблокировать", "Block")],
  ]);
  const duration = select("lc-duration", [
    ["0", t("Постоянно", "Permanent")],
    ["900", t("15 минут", "15 minutes")],
    ["3600", t("1 час", "1 hour")],
    ["custom", t("До даты и времени", "Until date and time")],
  ]);
  const custom = h("input", { type: "datetime-local", id: "lc-until" });
  const customField = field(t("Местное время браузера", "Browser local time"), custom);
  customField.hidden = true;
  duration.addEventListener("change", () => {
    customField.hidden = duration.value !== "custom";
  });
  const preview = h("div", {
    id: "lc-preview",
    role: "status",
    "aria-live": "polite",
    tabindex: "-1",
  });
  const choices = Object.entries(devices).map(([ip, name], index) => ({
    ip,
    name,
    box: h("input", { type: "checkbox", id: "lc-device-" + index }),
  }));
  const manual = h("input", {
    type: "text",
    id: "lc-manual-ip",
    autocomplete: "off",
    placeholder: "192.168.1.8, 192.168.2.0/24",
  });
  const groupStatus = h("p", { role: "status" });
  function addresses() {
    if (scope.value === "all") return [];
    const ips = [
      ...new Set([
        ...choices.filter((d) => d.box.checked).map((d) => d.ip),
        ...manual.value
          .trim()
          .split(/[\s,]+/)
          .filter(Boolean),
      ]),
    ];
    if (!ips.length || ips.some((ip) => !routes.network(ip))) throw new Error("source");
    return ips;
  }
  const saveGroup = button(t("Запомнить состав группы", "Remember group"), () => {
    try {
      if (!groups[scope.value]) return;
      store("group." + scope.value, addresses());
      groupStatus.textContent = t(
        "Сохранено в этом браузере. Действующие правила не изменены.",
        "Saved in this browser. Existing rules are unchanged.",
      );
    } catch {
      groupStatus.textContent = t(
        "Проверьте IP и доступ к хранилищу браузера.",
        "Check the IPs and browser storage access.",
      );
    }
  });
  const selected = h(
    "div",
    {},
    h(
      "div",
      { class: "lc-grid" },
      ...choices.map((d) => h("label", { class: "lc-choice" }, d.box, d.name + " · " + d.ip)),
    ),
    field(
      t("Другие IP или подсети через запятую", "Additional IPs or subnets, comma-separated"),
      manual,
    ),
    note(
      t(
        "Правило привязано к IP. При смене адреса DHCP проверьте назначение. Подсеть включает и проводные устройства в ней.",
        "Rules follow IPs. Check assignments after DHCP changes. A subnet includes wired devices on it.",
      ),
    ),
    saveGroup,
    groupStatus,
  );
  selected.hidden = true;
  function changeScope() {
    selected.hidden = scope.value === "all";
    saveGroup.hidden = !groups[scope.value];
    const saved = groups[scope.value]
      ? read("group." + scope.value).filter((ip) => routes.network(ip))
      : [];
    for (const d of choices) d.box.checked = saved.includes(d.ip);
    manual.value = saved.filter((ip) => !devices[ip]).join(", ");
    groupStatus.textContent = manual.value
      ? t(
          "Часть адресов группы отсутствует в списке устройств. Проверьте их.",
          "Some group addresses are missing from the device list. Verify them.",
        )
      : "";
    preview.replaceChildren();
  }
  scope.addEventListener("change", changeScope);

  const warnings = {
    partial: t(
      "Пересечение. Проверьте устройства, поддомены и порты.",
      "Overlap. Check devices, subdomains and ports.",
    ),
    shadow: t("Правило выше перехватит этот адрес.", "An earlier rule takes precedence here."),
    duplicate: t("Этот маршрут уже задан выше.", "This route is already configured above."),
    dns: t("Действует отдельное правило DNS.", "A separate DNS rule applies."),
    unknown: t(
      "Возможное совпадение по списку, IP или шаблону.",
      "Possible list, IP or pattern match.",
    ),
  };
  const errors = {
    target: t("Выберите доступный маршрут.", "Choose an available route."),
    expired: t("Укажите время в будущем.", "Choose a future time."),
    source: t(
      "Выберите хотя бы одно устройство или укажите правильный IP либо подсеть.",
      "Select a device or provide a valid IP or subnet.",
    ),
    duplicate: t(
      "Уберите повтор адреса или поддомен, уже включённый в сервис.",
      "Remove duplicate or already covered addresses.",
    ),
  };
  function review(ev) {
    ev.preventDefault();
    preview.replaceChildren();
    const start = now();
    const random = new Uint32Array(1);
    crypto.getRandomValues(random);
    const id = "qr_" + start + "_" + random[0].toString(16).padStart(8, "0");
    try {
      const until =
        duration.value === "custom"
          ? Math.floor(Date.parse(custom.value) / 1000)
          : Number(duration.value)
            ? start + Number(duration.value)
            : 0;
      if (!Number.isSafeInteger(until)) throw new Error("expired");
      const data = Object.fromEntries(
        Object.entries(addressFields).map(([key, input]) => [key, input.value]),
      );
      const options = routes.build(
        rows,
        id,
        { ...data, sources: addresses(), target: target.value, subdomains: sub.checked, until },
        start,
      );
      const candidate = { ".type": "section", ".name": id, ...options };
      const hits = routes.conflicts(rows, candidate, start);
      const matches = routes.hosts(candidate);
      const devicesText = routes
        .sources(candidate)
        .map((ip) => (devices[ip] ? devices[ip] + " · " + ip : ip))
        .join(", ");
      const output = state.destination(candidate);
      const before = h("div", {}, h("h4", {}, t("Было", "Before")));
      const after = h(
        "div",
        {},
        h("h4", {}, t("Станет", "After")),
        h("strong", {}, matches.map((m) => m.name).join(", ") + " → " + output),
        note(
          sub.checked
            ? t("Включая поддомены", "Includes subdomains")
            : t("Только точные домены", "Exact domains only"),
        ),
        h("p", {}, devicesText || t("Все устройства", "All devices")),
        until ? note(t("До ", "Until ") + stamp(until)) : null,
      );
      for (const host of matches) {
        const previous = hits.filter((hit) => hit.host === host.name);
        const first = previous[0];
        before.append(
          h(
            "p",
            {},
            host.name +
              " → " +
              (!first
                ? t("Нет явного совпадения", "No explicit match")
                : first.kind === "shadow" || first.kind === "duplicate"
                  ? state.destination(rows.find((r) => r[".name"] === first.id))
                  : t("Есть условия, нужна проверка", "Conditional match, check required")),
          ),
        );
      }
      if (hits.some((hit) => hit.kind === "shadow" || hit.kind === "duplicate"))
        after.append(
          h(
            "p",
            { class: "lc-warn" },
            t(
              "Для перекрытых адресов сохранится прежний маршрут. Измените приоритет вручную в экспертном режиме.",
              "Earlier rules keep their routes for shadowed addresses. Use expert mode to change priority manually.",
            ),
          ),
        );
      preview.append(h("div", { class: "lc-grid" }, before, after));
      for (const hit of hits) {
        const row = rows.find((r) => r[".name"] === hit.id);
        preview.append(
          h(
            "div",
            { class: "lc-line lc-warn" },
            button("№" + hit.index + " · " + routes.title(row), () => openRule(row)),
            hit.host +
              " · " +
              warnings[hit.kind] +
              (hit.unconditional ? t(" Весь трафик устройства.", " All device traffic.") : ""),
          ),
        );
      }
      if (matches.length > 1 || sub.checked)
        preview.append(
          note(
            t(
              "Общие адреса авторизации, API или загрузки могут повлиять на другие сервисы.",
              "Shared login, API or download domains may affect other services.",
            ),
          ),
        );
      if (devicesText && routes.sources(candidate).some((ip) => ip.includes("/")))
        preview.append(
          h(
            "p",
            { class: "lc-warn" },
            t(
              "Одна подсеть не разделит ПК и телефон. Для разделения выберите их IP.",
              "A shared subnet cannot separate a PC and phone. Select individual IPs.",
            ),
          ),
        );
      preview.append(
        note(
          t(
            "Новое правило в конце списка. Порядок прежний. После применения в LuCI возможны перезапуск службы и разрыв соединений.",
            "The rule is appended. Applying in LuCI may restart the service and interrupt connections.",
          ),
        ),
      );
      preview.append(
        note(
          t(
            "После сохранения можно пробно применить изменения на 2 минуты на этой странице.",
            "After saving, you can test changes for two minutes on this page.",
          ),
        ),
      );
      preview.append(
        button(t("Сохранить в LuCI", "Save to LuCI"), () => save(id, options), "lc-primary"),
      );
    } catch (error) {
      preview.append(
        h(
          "p",
          { class: "lc-warn" },
          errors[error.message] ||
            t(
              "Укажите домен или HTTP(S) адрес без логина и пароля.",
              "Enter a domain or HTTP(S) URL without credentials.",
            ),
        ),
      );
    }
    preview.focus();
  }
  const invalidate = () => preview.replaceChildren();
  const panel = card(
    t("Быстрый маршрут", "Quick route"),
    h(
      "form",
      { id: "lc-editor", submit: review, input: invalidate, change: invalidate },
      field(t("Сайт", "Website"), addressFields.site),
      note(
        t(
          "Сохраняется только домен. Путь, параметры и порт отбрасываются.",
          "Only the domain is saved. Paths, parameters and ports are discarded.",
        ),
      ),
      h("label", { class: "lc-choice" }, sub, t("Включая поддомены", "Include subdomains")),
      h(
        "details",
        {},
        h("summary", {}, t("Другие адреса сервиса", "Related domains")),
        h(
          "div",
          { class: "lc-grid" },
          field(t("Вход", "Login"), addressFields.auth),
          field("API", addressFields.api),
          field(t("Загрузка файлов", "File transfers"), addressFields.files),
        ),
      ),
      field(t("Устройства или группа", "Devices or group"), scope),
      selected,
      h(
        "div",
        { class: "lc-grid" },
        field(t("Маршрут", "Route"), target),
        field(t("Срок действия", "Duration"), duration),
        customField,
      ),
      note(
        t(
          "Для подключения сохраняется выбор существующей секции, включая её правила резерва. Переключение узла в секции затронет и этот сайт.",
          "Connections follow the existing section and its fallback policy. Changing its node affects this site too.",
        ),
      ),
      h(
        "button",
        { type: "submit", class: "lc-primary" },
        t("Сравнить изменения", "Review changes"),
      ),
    ),
    preview,
  );
  function choose(ip, group) {
    scope.value = group || "selected";
    changeScope();
    if (ip) for (const item of choices) item.box.checked = item.ip === ip;
    scope.focus();
  }
  return { panel, choose, names };
}
return baseclass.extend({ render });
