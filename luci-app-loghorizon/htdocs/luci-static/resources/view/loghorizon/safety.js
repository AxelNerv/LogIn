"use strict";
"require baseclass";
"require fs";
"require rpc";
"require uci";
"require view.loghorizon.main as main";

const pkg = main.LOGHORIZON_UCI_PACKAGE;
const english = /^en/i.test(document.documentElement.lang || "");
const t = (ru, en) => (english ? en : ru);
const field = (label, input) =>
  E("div", { class: "lc-field" }, [E("label", { for: input.id }, label), input]);
const line = (children) => E("div", { class: "lc-line" }, children);
const note = (text) => E("p", { class: "lc-note" }, text);
const text = (tag, value) => E(tag, {}, document.createTextNode(String(value)));
const stamp = (sec) => new Date(sec * 1000).toLocaleString(english ? "en" : "ru");
const commit = rpc.declare({ object: "uci", method: "commit", params: ["config"], reject: true });

async function invoke(path, args) {
  const result = await fs.exec("/usr/bin/" + path, args);
  const data = JSON.parse(result.stdout.trim().split("\n").pop());
  if (result.code || data.ok === false) throw new Error(data.error || "failed");
  return data;
}
const safe = (...args) => invoke("loghorizon-safe", args);
const smartDetectCmd = (verb, ...args) => invoke("loghorizon", ["smart_detect_" + verb, ...args]);
const dnsDoctorCmd = () => invoke("loghorizon", ["dns_doctor"]);
const restoreNativeInternetCmd = () => invoke("loghorizon", ["restore_native_internet"]);
const routeGuardCmd = () => invoke("loghorizon", ["route_guard"]);
const selfHealCmd = (verb) => invoke("loghorizon", ["self_heal_" + verb]);

async function restoreNativeInternet() {
  if (
    !window.confirm(
      t(
        "Остановить logIn, очистить правила маршрутизации и вернуть штатный DNS роутера? Настройки, подписки и правила logIn сохранятся.",
        "Stop logIn, flush routing rules and restore native router DNS? Your logIn settings, subscriptions and rules will be preserved.",
      ),
    )
  )
    return null;
  return restoreNativeInternetCmd();
}

async function trial() {
  // Committing global changes with LuCI's regular Apply would activate other
  // packages as well. Only commit this session's logIn delta, after arming.
  const changes = (await uci.changes())[pkg];
  if (!changes?.length) throw new Error("empty");
  if (
    !window.confirm(
      t(
        "Проверить все сохранённые изменения logIn на 120 секунд? VPN может кратко отключиться.",
        "Test all pending logIn changes for 120 seconds? VPN connections may drop.",
      ),
    )
  )
    return;
  const armed = await safe("arm");
  if (!armed.armed || !armed.id) throw new Error("unarmed");
  try {
    await commit(pkg);
    await safe("test", armed.id);
  } catch (error) {
    await safe("rollback", armed.id).catch(() => {});
    throw error;
  }
}

function button(label, fn, status, primary = false) {
  const b = E("button", { type: "button", class: primary ? "lc-primary" : "" }, label);
  b.addEventListener("click", async () => {
    b.disabled = true;
    status.textContent = t("Проверяем…", "Checking…");
    try {
      await fn();
      if (status.textContent === t("Проверяем…", "Checking…")) status.textContent = "";
    } catch (err) {
      status.textContent =
        {
          apply_timeout: t(
            "Время применения истекло. Проверьте статус отката.",
            "Apply timed out. Check rollback status.",
          ),
          empty: t("Сначала сохраните изменения в LuCI.", "Save pending changes in LuCI first."),
          busy: t("Уже выполняется другая операция.", "Another operation is in progress."),
          no_known_good: t("Нет последней рабочей копии.", "No known good copy is available."),
          invalid: t("Проверьте список, названия доменов и выбор выходов.", "Check hostnames and exits."),
          changed: t("Настройки изменились. Обновите страницу.", "Settings changed. Reload this page."),
          no_trial: t("Пробный период уже завершился. Обновите статус.", "Trial has already ended. Refresh status."),
          stale_id: t("Пробный период устарел. Обновите статус.", "Trial ID expired. Refresh status."),
        }[err.message] ||
        t(
          "Нет подтверждения. Обновите статус перед повтором.",
          "Unconfirmed. Refresh the status before retrying.",
        );
    } finally {
      b.disabled = false;
    }
  });
  return b;
}

function recovery() {
  const controls = E("div"),
    feedback = E("p", { role: "status" }),
    history = E("div");
  let timer;
  const reload = () => window.location.reload();
  const act = (label, fn, primary) => button(label, fn, feedback, primary);
  async function refresh() {
    const data = await safe("history");
    clearInterval(timer);
    const pending = data.pending || data.armed;
    const actions = [act(t("Обновить статус", "Refresh"), refresh)];
    const description = note("");
    if (pending) {
      const end = Date.now() + data.remaining * 1000;
      const count = () => {
        const sec = Math.max(0, Math.ceil((end - Date.now()) / 1000));
        description.textContent = sec
          ? t("Автооткат через ", "Rollback in ") + sec + t(" с", " s")
          : t("Время истекло. Обновляем статус…", "Time expired. Refreshing status…");
        if (!sec || !controls.isConnected) {
          clearInterval(timer);
          if (!sec && controls.isConnected) {
            window.setTimeout(() => {
              if (controls.isConnected) refresh().catch(() => {});
            }, 2500);
          }
        }
      };
      count();
      timer = setInterval(count, 1000);
      if (data.pending)
        actions.unshift(
          act(
            t("Оставить изменения", "Keep changes"),
            async () => {
              await safe("confirm", data.id);
              reload();
            },
            true,
          ),
        );
      actions.push(
        act(t("Отменить сейчас", "Roll back now"), async () => {
          await safe("rollback", data.id);
          reload();
        }),
      );
    } else {
      description.textContent = data.recovery_required
        ? t("Требуется восстановление.", "Recovery required.")
        : data.known_good
          ? t("Рабочая копия доступна.", "Known good configuration available.")
          : t("Пока нет рабочей копии.", "No known good copy yet.");
      if (!data.recovery_required)
        actions.unshift(
          act(
            t("Проверить изменения на 2 минуты", "Test changes for 2 minutes"),
            async () => {
              await trial();
              await refresh();
            },
            true,
          ),
        );
      if (data.known_good || data.recovery_required)
        actions.push(
          act(t("Восстановить рабочую копию", "Restore known good"), async () => {
            if (
              !window.confirm(
                t("Вернуть настройки logIn и переподключить VPN?", "Restore logIn and reconnect the VPN?"),
              )
            )
              return;
            await safe("restore");
            reload();
          }),
        );
    }
    controls.replaceChildren(description, line(actions));
    const versions = (data.history || []).filter((r) => ["applied", "confirmed"].includes(r.result));
    const rows = (data.history || []).map((r) =>
      text("li", stamp(r.ts) + " · " + r.action + " · " + r.result),
    );
    history.replaceChildren(E("ol", {}, rows));
    if (versions.length >= 2) {
      const picker = (id) =>
        E(
          "select",
          { id },
          versions.map((r) => E("option", { value: r.id }, stamp(r.ts) + " · " + r.action)),
        );
      const a = picker("lc-diff-from"),
        b = picker("lc-diff-to");
      a.selectedIndex = 1;
      history.prepend(
        line([
          field(t("Было", "From"), a),
          field(t("Стало", "To"), b),
          act(t("Сравнить поля", "Compare fields"), async () => {
            const { diff } = await safe("diff", a.value, b.value);
            feedback.textContent =
              t("Добавлено ", "Added ") +
              diff.added +
              t(", удалено ", ", removed ") +
              diff.removed +
              t(", изменено ", ", changed ") +
              diff.changed;
          }),
        ]),
      );
    }
  }
  refresh().catch(() => controls.replaceChildren(act(t("Загрузить историю", "Load history"), refresh)));
  const title = t("Проверка и откат", "Trial and rollback");
  const attrs = { class: "lc-card", id: "lc-recovery", tabindex: "-1", "aria-label": title };
  return E("section", attrs, [
    E("h3", {}, title),
    note(
      t(
        "Проба затрагивает все отложенные изменения logIn. Если связь пропадёт, дождитесь автоматического отката.",
        "Trial includes all pending logIn changes. If disconnected, wait for automatic rollback.",
      ),
    ),
    controls,
    line([
      act(t("Вернуть прямой интернет (без VPN)", "Restore native internet"), async () => {
        const res = await restoreNativeInternet();
        if (!res) return;
        feedback.textContent = res.dnsmasq_restored
          ? t(
              "Прямой интернет (WAN) и штатный DNS восстановлены. Настройки logIn сохранены.",
              "Native WAN internet and default DNS restored. logIn settings were preserved.",
            )
          : t(
              "logIn остановлен, но восстановление dnsmasq вернуло ошибку. Проверь настройки DHCP/DNS.",
              "logIn stopped, but dnsmasq restore returned an error. Check DHCP/DNS settings.",
            );
      }),
    ]),
    feedback,
    E("details", {}, [E("summary", {}, t("История применений", "Apply history")), history]),
  ]);
}

const sdMessages = {
  learned: t("Домен добавлен (горячая подгрузка без перезапуска)", "Domain added (hot-reloaded without restart)"),
  suggested: t("Домен добавлен в предложения", "Added to suggestions"),
  already_learned: t("Домен уже в списке Smart Detect", "Already in Smart Detect list"),
  already_in_target: t("Домен уже есть в целевой секции", "Already routed by target section"),
  protected_rule: t("Есть явное правило (bypass / block / DPI)", "Protected by explicit rule"),
  direct_ok: t("Сайт открывается напрямую без 16 КБ-залипания", "Direct connection works without 16 KB stall"),
  proxy_failed: t("Через выбранный выход сайт тоже не ответил", "Target outbound also failed"),
  wan_down: t("Нет доступа в интернет (WAN)", "WAN connectivity check failed"),
  no_target: t("Выберите целевой выход и примените настройки", "Select a target outbound and apply settings"),
  limit_reached: t("Достигнут лимит выученных доменов", "Learned domain limit reached"),
  rate_limited: t("Превышен часовой лимит, добавлено в предложения", "Hourly limit reached, added to suggestions"),
  removed: t("Домен удалён (горячая подгрузка)", "Domain removed (hot-reloaded)"),
  cleared: t("Список очищен (горячая подгрузка)", "List cleared (hot-reloaded)"),
  invalid: t("Введите корректное доменное имя", "Enter a valid domain name"),
  busy: t("Проверка уже выполняется", "Another check is running"),
};

function describeSmartDetect(item) {
  const host = item.domain || item.host || "";
  const msg = sdMessages[item.state] || t("Готово", "Done");
  return [host, msg].filter(Boolean).join(" · ");
}

function smartDetectCard() {
  const feedback = E("p", { role: "status" });
  const summary = note(t("Загрузка Smart Detect…", "Loading Smart Detect…"));
  const suggestionsBox = E("div");
  const entriesBox = E("div");
  const flag = E("input", { type: "checkbox", id: "lc-sd-enabled" });
  const modeSel = E("select", { id: "lc-sd-mode" }, [
    E("option", { value: "auto" }, t("Автодобавление", "Auto-add")),
    E("option", { value: "suggest" }, t("Только предлагать", "Suggest only")),
  ]);
  const targetSel = E("select", { id: "lc-sd-target" }, [
    E("option", { value: "" }, t("Автовыбор выхода", "Auto-select outbound")),
  ]);
  const probeInput = E("input", {
    type: "text",
    id: "lc-sd-host",
    autocomplete: "off",
    placeholder: "example.org",
  });
  const act = (label, fn, primary) => button(label, fn, feedback, primary);

  async function refresh() {
    const data = await smartDetectCmd("status");
    flag.checked = !!data.enabled;
    modeSel.value = data.mode === "suggest" ? "suggest" : "auto";
    targetSel.replaceChildren(
      E("option", { value: "" }, t("Автовыбор выхода", "Auto-select outbound")),
      ...(data.eligible_targets || []).map((s) =>
        E("option", { value: s.id }, document.createTextNode((s.label || s.id) + " · " + s.id)),
      ),
    );
    targetSel.value = data.target || "";
    const count = (data.entries || []).length;
    const sugCount = (data.suggestions || []).length;
    summary.textContent =
      (data.enabled ? t("Включён", "Enabled") : t("Выключен", "Disabled")) +
      " · " +
      (data.target ? t("выход ", "exit ") + data.target : t("выход не выбран", "no exit")) +
      " · " +
      t("доменов: ", "domains: ") +
      count +
      (sugCount ? " · " + t("предложений: ", "suggestions: ") + sugCount : "");

    suggestionsBox.replaceChildren(
      ...(data.suggestions || []).map((s) =>
        line([
          text("span", s.domain + " (" + (s.reason || "stall_16k") + ")"),
          act(t("Добавить", "Add"), async () => {
            feedback.textContent = describeSmartDetect(await smartDetectCmd("approve", s.domain));
            await refresh();
          }, true),
          act(t("Скрыть", "Dismiss"), async () => {
            feedback.textContent = describeSmartDetect(await smartDetectCmd("forget", s.domain));
            await refresh();
          }),
        ]),
      ),
    );

    entriesBox.replaceChildren(
      ...(data.entries || []).map((e) =>
        line([
          text(
            "span",
            e.domain +
              (e.exact ? t(" (точно)", " (exact)") : "") +
              " · " +
              (e.added_at ? stamp(e.added_at) : ""),
          ),
          act(t("Забыть", "Forget"), async () => {
            feedback.textContent = describeSmartDetect(await smartDetectCmd("forget", e.domain));
            await refresh();
          }),
        ]),
      ),
    );
  }

  const save = act(
    t("Сохранить для проверки", "Save for review"),
    async () => {
      await uci.load(pkg);
      uci.set(pkg, "settings", "smart_detect_enabled", flag.checked ? "1" : "0");
      uci.set(pkg, "settings", "smart_detect_mode", modeSel.value);
      if (targetSel.value) uci.set(pkg, "settings", "smart_detect_target", targetSel.value);
      else uci.unset(pkg, "settings", "smart_detect_target");
      await uci.save();
      feedback.textContent = t(
        "Сохранено в черновик. Примените изменения через «Проверить изменения на 2 минуты».",
        "Saved as pending. Apply via 'Test changes for 2 minutes'.",
      );
    },
    true,
  );

  const probeBtn = act(t("Проверить на 16 КБ", "Test 16 KB stall"), async () => {
    const host = probeInput.value.trim();
    if (!host || /[\s/?#:@]/.test(host)) throw new Error("invalid");
    feedback.textContent = describeSmartDetect(await smartDetectCmd("probe", host));
    await refresh();
  });

  probeInput.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter") {
      ev.preventDefault();
      probeBtn.click();
    }
  });

  const clearBtn = act(t("Очистить список", "Clear list"), async () => {
    if (!window.confirm(t("Очистить все выученные домены Smart Detect?", "Clear all learned Smart Detect domains?")))
      return;
    feedback.textContent = describeSmartDetect(await smartDetectCmd("clear"));
    await refresh();
  });

  refresh().catch(() => {
    summary.textContent = t("Smart Detect недоступен. Обновите страницу.", "Smart Detect unavailable.");
  });

  const title = t("Автодетектор 16 КБ (Smart Detect)", "16 KB Stall Auto-Detector (Smart Detect)");
  return E("section", { class: "lc-card", id: "lc-smart-detect", tabindex: "-1", "aria-label": title }, [
    E("h3", {}, title),
    summary,
    note(
      t(
        "Отслеживает зависания на 12–36 КБ (ТСПУ на Cloudflare/CloudFront), сверяет напрямую и через выход, и добавляет домен на лету без перезапуска служб.",
        "Detects 12–36 KB stalls (Cloudflare/CloudFront throttling), verifies direct vs proxy, and hot-reloads domains without restarting services.",
      ),
    ),
    E("label", { for: flag.id }, [flag, " " + t("Включить автодетектор 16 КБ", "Enable 16 KB auto-detector")]),
    E("div", { class: "lc-grid" }, [
      field(t("Режим", "Mode"), modeSel),
      field(t("Целевой выход", "Target outbound"), targetSel),
    ]),
    line([save, act(t("Обновить", "Refresh"), refresh), clearBtn]),
    line([field(t("Проверить домен вручную", "Probe domain manually"), probeInput), probeBtn]),
    feedback,
    suggestionsBox,
    E("details", {}, [E("summary", {}, t("Выученные домены", "Learned domains")), entriesBox]),
  ]);
}

function describeDnsDoctor(report) {
  if (!report || typeof report !== "object")
    return t("Нет ответа от DNS Path Doctor.", "No response from DNS Path Doctor.");
  const summary = (english ? report.summary_en : report.summary_ru) || report.verdict || "";
  const hint = (english ? report.hint_en : report.hint_ru) || "";
  return [summary, hint].filter(Boolean).join(" — ");
}

function dnsDoctorCard() {
  const feedback = E("p", { role: "status" });
  const detailsBox = E("div");
  const act = (label, fn, primary) => button(label, fn, feedback, primary);

  async function runCheck() {
    const report = await dnsDoctorCmd();
    feedback.textContent = describeDnsDoctor(report);
    const items = [];
    items.push(
      text(
        "li",
        "WAN: " + (report.wan_ok ? t("доступен", "reachable") : t("недоступен", "offline")),
      ),
    );
    items.push(
      text(
        "li",
        "sing-box DNS (127.0.0.42): " +
          (report.local_dns ? report.local_dns.classification : t("не запущен", "not running")),
      ),
    );
    if (report.dnsmasq_dns) {
      items.push(text("li", "dnsmasq (127.0.0.1:53): " + report.dnsmasq_dns.classification));
    }
    if (report.fakeip_collision) {
      items.push(text("li", t("Коллизия FakeIP: ", "FakeIP collision: ") + report.fakeip_collision));
    }
    for (const b of report.bootstrap_probes || []) {
      items.push(
        text(
          "li",
          "Bootstrap " + b.server + ": " + (b.reachable ? "OK" : "FAIL") + " (" + b.detail + ")",
        ),
      );
    }
    items.push(
      text(
        "li",
        t("Туннель / прокси: ", "Tunnel / proxy: ") +
          (report.proxy_fault ? t("сбой", "fault") : t("OK / не проверялся", "OK / skipped")),
      ),
    );
    detailsBox.replaceChildren(E("ul", {}, items));
  }

  const title = t("Диагностика DNS и VPN (DNS Path Doctor)", "DNS vs VPN Diagnostics (DNS Path Doctor)");
  return E("section", { class: "lc-card", id: "lc-dns-doctor", tabindex: "-1", "aria-label": title }, [
    E("h3", {}, title),
    note(
      t(
        "Разделяет сбой WAN, Bootstrap DNS, локального DNS, коллизии FakeIP и поломку VPN-туннеля — без изменения настроек.",
        "Isolates WAN, Bootstrap DNS, local DNS, FakeIP collisions and VPN tunnel faults without changing settings.",
      ),
    ),
    line([act(t("Проверить DNS vs VPN", "Run DNS vs VPN check"), runCheck, true)]),
    feedback,
    detailsBox,
  ]);
}

function describeRouteGuard(report) {
  if (!report || typeof report !== "object")
    return t("Нет ответа от Route Guard.", "No response from Route Guard.");
  const count = Number(report.count || 0);
  if (count === 0)
    return t(
      "Перекрытий и затенений правил не найдено.",
      "No rule shadowing or overlaps found.",
    );
  return (
    t("Найдено конфликтов: ", "Conflicts found: ") +
    count +
    " (" +
    t("ошибок: ", "errors: ") +
    Number(report.errors || 0) +
    ", " +
    t("предупреждений: ", "warnings: ") +
    Number(report.warnings || 0) +
    ")"
  );
}

function routeGuardCard() {
  const feedback = E("p", { role: "status" });
  const listBox = E("div");
  const act = (label, fn, primary) => button(label, fn, feedback, primary);

  async function runGuard() {
    const report = await routeGuardCmd();
    feedback.textContent = describeRouteGuard(report);
    const rows = (report.findings || []).map((f) =>
      text(
        "li",
        "[" +
          (f.severity || "warning").toUpperCase() +
          "] " +
          ((english ? f.message_en : f.message_ru) || f.code),
      ),
    );
    listBox.replaceChildren(rows.length ? E("ul", {}, rows) : note(t("Порядок правил чистый.", "Rule ordering is clean.")));
  }

  const title = t("Проверка затенения правил (Route Guard)", "Rule Shadowing Check (Route Guard)");
  return E("section", { class: "lc-card", id: "lc-route-guard", tabindex: "-1", "aria-label": title }, [
    E("h3", {}, title),
    note(
      t(
        "Находит перекрытые домены, подсети, дубли встроенных списков и catch-all правила, которые перехватывают трафик выше других секций.",
        "Detects shadowed domains, CIDRs, duplicate conflicting built-in lists, and catch-all rules above other sections.",
      ),
    ),
    line([act(t("Проверить правила", "Check rules"), runGuard, true)]),
    feedback,
    listBox,
  ]);
}

function selfHealCard() {
  const feedback = E("p", { role: "status" });
  const summary = note(t("Загрузка Self-Heal…", "Loading Self-Heal…"));
  const modeSel = E("select", { id: "lc-sh-mode" }, [
    E("option", { value: "observe" }, t("Только наблюдение", "Observe only")),
    E("option", { value: "safe_auto" }, t("Безопасное автолечение", "Safe auto-heal")),
  ]);
  const act = (label, fn, primary) => button(label, fn, feedback, primary);

  async function refresh() {
    const data = await selfHealCmd("status");
    modeSel.value = data.mode === "safe_auto" ? "safe_auto" : "observe";
    const backoffs = (data.active_backoffs || []).length;
    summary.textContent =
      (data.mode === "safe_auto" ? t("Автолечение активно", "Safe auto active") : t("Наблюдение", "Observe only")) +
      " · " +
      t("записей на флеш за час: ", "flash writes/h: ") +
      Number(data.flash_writes_1h || 0) +
      "/" +
      Number(data.max_flash_writes_1h || 2) +
      " · " +
      t("действий/10м: ", "actions/10m: ") +
      Number(data.actions_10m || 0) +
      "/" +
      Number(data.max_actions_10m || 8) +
      (backoffs ? " · backoff: " + backoffs : "");
  }

  const save = act(
    t("Сохранить режим", "Save mode"),
    async () => {
      await uci.load(pkg);
      uci.set(pkg, "settings", "self_heal_mode", modeSel.value);
      await uci.save();
      feedback.textContent = t(
        "Сохранено в черновик. Примените изменения через «Проверить изменения на 2 минуты».",
        "Saved as pending. Apply via 'Test changes for 2 minutes'.",
      );
    },
    true,
  );

  const resetBtn = act(t("Сбросить паузы (backoff)", "Reset backoffs"), async () => {
    await selfHealCmd("reset");
    feedback.textContent = t("Счётчики и паузы Self-Heal сброшены.", "Self-Heal backoffs reset.");
    await refresh();
  });

  refresh().catch(() => {
    summary.textContent = t("Self-Heal недоступен.", "Self-Heal unavailable.");
  });

  const title = t("Самолечение и защита флеш-памяти NAND (Self-Heal)", "Self-Heal & NAND Flash Protection");
  return E("section", { class: "lc-card", id: "lc-self-heal", tabindex: "-1", "aria-label": title }, [
    E("h3", {}, title),
    summary,
    note(
      t(
        "Автоматически восстанавливает упавший sing-box, nftables и защиту Flow Offloading с паузами backoff (30с→15м), подавлением при падении WAN и жёстким лимитом 2 записи/час на NAND.",
        "Automatically recovers crashed sing-box, nftables and Flow Offloading guard with backoff (30s→15m), WAN-down suppression, and a hard 2/hour NAND flash write cap.",
      ),
    ),
    field(t("Режим самолечения", "Self-Heal mode"), modeSel),
    line([save, act(t("Обновить", "Refresh"), refresh), resetBtn]),
    feedback,
  ]);
}

function render() {
  if (!L.hasViewPermission()) return E("div");
  return E("div", { class: "lc-safety-grid" }, [dnsDoctorCard(), routeGuardCard(), smartDetectCard(), selfHealCard(), recovery()]);
}
return baseclass.extend({ render, trial, describeSmartDetect, describeDnsDoctor, describeRouteGuard, restoreNativeInternet });
