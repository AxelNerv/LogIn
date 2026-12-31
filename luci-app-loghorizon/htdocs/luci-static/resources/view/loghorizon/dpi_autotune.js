"use strict";
"require baseclass";
"require form";
"require fs";

const en = /^en/i.test(document.documentElement.lang || "");
const t = (ru, english) => (en ? english : ru);
const labels = {
  discord_full: t(
    "Discord · FullAuto (голос, видео, экран, украшения)",
    "Discord · FullAuto (voice, video, screen, decorations)",
  ),
  youtube: t("YouTube · 443 (видео и CDN)", "YouTube · 443 (video & CDN)"),
  telegram: t(
    "Telegram · Web, CDN и MTProto",
    "Telegram · Web, CDN & MTProto",
  ),
  all_auto: t(
    "Все DPI-секции с автоподбором",
    "All DPI sections with auto-tune",
  ),
  rtc: t("Discord RTC · авто", "Discord RTC · auto"),
  rtc2096: "Discord RTC · 2096",
  rtc2053: "Discord RTC · 2053",
  rtc2083: "Discord RTC · 2083",
  rtc2087: "Discord RTC · 2087",
  rtc8443: "Discord RTC · 8443",
  gateway: "Discord Gateway · 443",
};
const primaryTargetIds = ["discord_full", "youtube", "telegram", "all_auto"];
const manualTargetIds = ["rtc", "rtc2096", "rtc2053", "rtc2083", "rtc2087", "rtc8443", "gateway"];
const modes = {
  auto: t("Авто · подбор и применение", "Auto · tune and apply"),
  once: t("Одна серия", "One round"),
  hour: t("Час · 4 серии", "One hour · 4 rounds"),
  watch: t("В фоне · каждые 30 минут", "Background · every 30 minutes"),
};
const messages = {
  switch_guard: t(
    "Не удалось безопасно выделить новые подключения. Автопереключение остановлено.",
    "Could not safely isolate new connections. Automatic switching stopped.",
  ),
  ports_busy: t(
    "Порты для тестов заняты. Повтори позже.",
    "Test ports busy. Try again later.",
  ),
  busy: t("Уже идёт сравнение.", "A comparison is running."),
  no_rtc: t(
    "На этом порту сейчас нет активного шлюза Discord. Выбери Discord FullAuto, порт текущего звонка или Gateway.",
    "No active Discord gateway on this port. Choose Discord FullAuto, the active call port or Gateway.",
  ),
  no_host: t(
    "В секции не найдено активных доменов для проверки. Открой сайт из этой секции или укажи домен.",
    "No active or configured hosts found for this section.",
  ),
  no_auto_sections: t(
    "Нет включённых секций Zapret для автоподбора.",
    "No enabled Zapret sections available for auto-tune.",
  ),
  unsupported: t(
    "Сохранённый профиль отсутствует или не прошёл проверку nfqws.",
    "Saved policy is missing or failed nfqws dry-run.",
  ),
  storage: t(
    "Не удалось записать результат в память роутера.",
    "Could not write to router memory.",
  ),
  isolation: t(
    "Изоляция тестовых соединений не подтверждена. Сравнение остановлено.",
    "Could not verify isolation. Comparison stopped.",
  ),
  queue: t(
    "Не удалось запустить отдельную очередь.",
    "Could not start a dedicated queue.",
  ),
  dns: t(
    "Нет публичного IPv4-адреса от DNS logIn.",
    "No public IPv4 address from logIn DNS.",
  ),
  changed: t(
    "Профиль изменился. Начни новую серию.",
    "Profile changed. Start another comparison.",
  ),
  missing_runtime: t(
    "Нужны Lua, nixio и luci.jsonc.",
    "Requires Lua, nixio and luci.jsonc.",
  ),
  interrupted: t(
    "Фоновый процесс завершился раньше времени.",
    "Worker exited early.",
  ),
  cleanup: t(
    "Проверь удаление тестовой таблицы на роутере.",
    "Check test table cleanup on the router.",
  ),
  deadline: t("Серия остановлена по таймеру.", "Round timed out."),
  rate_limited: t(
    "Сервер ограничил частоту запросов. Проверка остановлена.",
    "Server rate limit reached. Test stopped.",
  ),
  curl_format: t(
    "Версия curl не поддерживает проверку соединения.",
    "This curl version cannot verify connection reuse.",
  ),
  invalid: t("Некорректные параметры проверки.", "Invalid test parameters."),
  pipe: t(
    "Не удалось открыть канал процесса проверки.",
    "Could not open worker pipe.",
  ),
  udp_only: t(
    "Секция работает только с UDP (например, голос Discord) — TCP-автоподбор не требуется.",
    "UDP-only section (e.g. Discord voice) — TCP auto-tune does not apply.",
  ),
  no_strategy: t(
    "Нет новой рекомендованной стратегии для применения.",
    "No recommended strategy available to apply.",
  ),
  no_backup: t(
    "Нет сохранённой предыдущей стратегии для отката.",
    "No previous strategy backup available for rollback.",
  ),
  nfqws_dry_run_failed: t(
    "Стратегия не прошла проверку nfqws --dry-run.",
    "Strategy failed nfqws --dry-run check.",
  ),
  invalid_strategy: t(
    "Валидатор отклонил стратегию.",
    "Strategy rejected by validator.",
  ),
  restart_rule_failed: t(
    "Не удалось перезапустить nfqws для секции — выполнен автоматический откат.",
    "Failed to hot-restart section nfqws — automatically rolled back.",
  ),
  uci_commit_failed: t(
    "Не удалось сохранить изменения в UCI.",
    "Failed to commit UCI changes.",
  ),
  invalid_section: t("Некорректное имя секции.", "Invalid section name."),
  not_zapret: t(
    "Применение поддерживается только для секций Zapret.",
    "Applying strategies is only supported for Zapret sections.",
  ),
};
function isWritable() {
  return (
    typeof L === "undefined" ||
    typeof L.hasViewPermission !== "function" ||
    !!L.hasViewPermission()
  );
}
const sampleReasons = {
  held: t("готово", "passed"),
  timeout: t("тайм-аут", "timeout"),
  tls: t("ошибка TLS", "TLS error"),
  bind: t("порт занят", "port busy"),
  connect: t("нет подключения", "connect failed"),
  closed: t("разрыв соединения", "connection closed"),
  transfer: t("ошибка передачи", "transfer error"),
  identity: t("нарушение изоляции сокета", "socket identity mismatch"),
  rate_limited: t("лимит запросов", "rate limited"),
  endpoint: t("ошибка узла", "endpoint error"),
  reconnect: t("переподключение", "reconnected"),
  status_changed: t("изменился HTTP-статус", "HTTP status changed"),
  incomplete: t("тест не завершён", "incomplete"),
  unobserved: t("сокет не подтверждён", "socket unobserved"),
  retransmit: t("повторы TCP (RTO)", "TCP retransmits (RTO)"),
  curl_format: t("ошибка формата curl", "curl format error"),
  upgrade: t("нет ответа WebSocket", "WebSocket upgrade failed"),
  frame: t("нет кадра HELLO", "missing HELLO frame"),
  dns: t("ошибка DNS", "DNS error"),
  http: t("ошибка HTTP", "HTTP error"),
  stall_16k: t("залипание 16 КБ (ТСПУ)", "16 KB stall"),
  slow: t("падение скорости", "speed drop"),
};
const formatSampleReason = (reason, running) => {
  if (!reason) return running ? t("идёт", "running") : "—";
  if (sampleReasons[reason]) return sampleReasons[reason];
  if (reason.startsWith("hello_")) {
    const rest = reason.slice(6);
    return "HELLO: " + (sampleReasons[rest] || rest);
  }
  return reason;
};
const phases = {
  idle: t("Готов к запуску", "Ready"),
  starting: t("Запуск", "Starting"),
  preparing: t("Сканирование и изоляция", "Scanning & isolation"),
  testing: t("Сравнение профилей", "Comparing profiles"),
  waiting: t("До следующей серии", "Waiting for next round"),
  waiting_rtc: t(
    "Ждём активный шлюз на выбранном порту",
    "Waiting for an active gateway on this port",
  ),
  complete: t("Сравнение завершено", "Complete"),
  cancelled: t("Остановлено", "Stopped"),
  error: t("Проверка прервана", "Check interrupted"),
};
const style = `
#cbi-loghorizon-dpi_autotune > h3 {display:none}
#cbi-loghorizon-dpi_autotune-_mount_node {display:block!important;width:100%!important;padding:0!important;margin:0!important}
.lh-auto {padding:clamp(14px,2vw,22px);width:100%;min-width:0;box-sizing:border-box;font-variant-numeric:tabular-nums;line-height:1.5}
.lh-auto * {box-sizing:border-box;min-width:0}
.lh-auto .la-tools,.lh-auto .la-top,.lh-auto .la-chips,.lh-auto .la-actions {display:flex;gap:10px;flex-wrap:wrap;align-items:end}
.lh-auto .la-top {align-items:center;justify-content:space-between;margin-bottom:12px}
.lh-auto .la-title {font-size:19px;font-weight:600;color:var(--lh-ink,#e3e3e3);letter-spacing:-0.015em}
.lh-auto .la-note {color:var(--lh-muted,#c4c7c5);font-size:13px;overflow-wrap:anywhere}
.lh-auto .la-tools {margin:16px 0}
.lh-auto .la-tools label {flex:1 1 210px;font-size:13px;color:var(--lh-muted,#c4c7c5)}
.lh-auto .la-tools select {display:block;width:100%!important;max-width:100%!important;margin-top:6px;height:40px;border-radius:12px}
.lh-auto .la-tools button {margin:0;min-height:40px;border-radius:999px;padding:0 18px}
.lh-auto .la-report {display:grid;gap:14px}
.lh-auto .la-status {font-weight:600;color:var(--lh-ink,#e3e3e3);overflow-wrap:anywhere}
.lh-auto .la-chips {align-items:center;gap:8px}
.lh-auto .la-chip {display:inline-flex;align-items:center;gap:6px;padding:5px 12px;border-radius:999px;border:1px solid var(--lh-border,rgba(255,255,255,.1));background:var(--lh-surface-raised,#282a2c);color:var(--lh-ink,#e3e3e3);font-size:12px}
.lh-auto .la-chip--ok {border-color:rgba(129,201,149,.35);background:rgba(129,201,149,.12);color:var(--lh-ok,#81c995)}
.lh-auto .la-chip--warn {border-color:rgba(253,214,99,.35);background:rgba(253,214,99,.12);color:var(--lh-warning,#fdd663)}
.lh-auto .la-cards {display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(min(220px,100%),1fr))}
.lh-auto .la-card {padding:16px;border:1px solid var(--lh-border,rgba(255,255,255,.08));border-radius:var(--lh-radius-lg,18px);background:var(--lh-surface-raised,#282a2c);overflow-wrap:anywhere;transition:border-color 140ms ease}
.lh-auto .la-best {border-color:var(--lh-ok,#81c995);background:rgba(129,201,149,.07)}
.lh-auto .la-num {display:block;font-size:22px;font-weight:600;color:var(--lh-ink,#e3e3e3);margin:10px 0 4px}
.lh-auto .la-tag {display:inline-flex;font-size:11px;font-weight:600;color:var(--lh-muted,#c4c7c5);margin-bottom:4px}
.lh-auto .la-result {border:1px solid rgba(129,201,149,.35);border-radius:var(--lh-radius-md,14px);padding:12px 16px;background:rgba(129,201,149,.1);color:var(--lh-ink,#e3e3e3);overflow-wrap:anywhere}
.lh-auto .la-error {border:1px solid rgba(253,214,99,.38);border-radius:var(--lh-radius-md,14px);padding:12px 16px;background:rgba(253,214,99,.1);color:var(--lh-warning,#fdd663)}
.lh-auto .la-sections {margin-top:18px;padding-top:16px;border-top:1px solid var(--lh-border,rgba(255,255,255,.08));display:grid;gap:12px}
.lh-auto .la-sec-grid {display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(min(260px,100%),1fr))}
.lh-auto progress {width:100%;height:6px;accent-color:var(--lh-primary,#a8c7fa);border-radius:999px}
.lh-auto .la-copy {display:block;white-space:pre-wrap;overflow-wrap:anywhere;user-select:all;line-height:1.6;margin-top:10px;font-family:var(--lh-font-mono,ui-monospace,monospace);font-size:12px}
.lh-auto details {padding:10px 0}
.lh-auto summary {cursor:pointer;font-weight:600;color:var(--lh-ink,#e3e3e3)}
`;
const line = (cls, text) =>
  E("div", { class: cls }, [document.createTextNode(String(text))]);
const chip = (text, tone) =>
  E("span", { class: "la-chip" + (tone ? " la-chip--" + tone : "") }, [
    document.createTextNode(String(text)),
  ]);
const stamp = (sec) =>
  new Date(sec * 1000).toLocaleTimeString([], {
    hour: "2-digit",
    minute: "2-digit",
  });
const subsystemLabel = (sub) => {
  if (sub.name === "gateway_media")
    return t("Чат, аватары и украшения · TCP 443", "Chat, avatars & decorations · TCP 443");
  if (sub.name === "youtube_443")
    return t("YouTube Web + видео CDN · TCP 443", "YouTube Web + video CDN · TCP 443");
  if (sub.name === "telegram_443")
    return t("Telegram Web + CDN · TCP 443 (MTProto сохранён)", "Telegram Web + CDN · TCP 443 (MTProto preserved)");
  if (sub.name && sub.name.startsWith("stall_"))
    return t("Автовосстановление · ", "Real-time recovery · ") + sub.name.slice(6) + " · TCP " + (sub.port || 443);
  if (sub.name && sub.name.startsWith("rtc_"))
    return t("Голос / видео / экран · TCP ", "Voice / video / screen · TCP ") + sub.port;
  if (sub.section) return sub.section + " · TCP " + (sub.port || 443);
  return (sub.name || "TCP") + " · " + (sub.port || 443);
};

function renderScanned(scanned) {
  if (!scanned || typeof scanned !== "object") return null;
  const items = [];
  if (scanned.gateway) items.push(chip(t("Чат: ", "Chat: ") + scanned.gateway, "ok"));
  if (scanned.media) items.push(chip(t("Украшения/CDN: ", "Decorations/CDN: ") + scanned.media, "ok"));
  if (Array.isArray(scanned.rtc_ports)) {
    items.push(
      chip(
        scanned.rtc_ports.length
          ? t("Видео/экран RTC: TCP ", "Video/screen RTC: TCP ") + scanned.rtc_ports.join(", ")
          : t("Видео/экран RTC: нет активного звонка", "Video/screen RTC: no active call"),
        scanned.rtc_ports.length ? "ok" : "",
      ),
    );
  }
  if (typeof scanned.voice_udp_ok === "boolean") {
    items.push(
      chip(
        t("Голос UDP: ", "Voice UDP: ") +
          (scanned.voice_udp_ok ? t("защищён", "protected") : t("добавить STUN", "needs STUN")) +
          (scanned.voice_udp_flows ? " (" + scanned.voice_udp_flows + ")" : ""),
        scanned.voice_udp_ok ? "ok" : "warn",
      ),
    );
  }
  if (scanned.web) items.push(chip("Web: " + scanned.web, "ok"));
  if (scanned.cdn) items.push(chip("CDN: " + scanned.cdn, "ok"));
  if (scanned.host) items.push(chip(t("Хост: ", "Host: ") + scanned.host, "ok"));
  return items.length ? E("div", { class: "la-chips" }, items) : null;
}

function renderReport(s, handlers) {
  const view = [];
  if (s.error)
    return [
      line(
        "la-error",
        messages[s.error] ||
          t("Не удалось выполнить проверку.", "Check failed."),
      ),
    ];
  const targetTitle =
    labels[s.target] ||
    (s.target && s.target.startsWith("section:")
      ? t("Секция: ", "Section: ") + s.target.slice(8)
      : s.target);
  const title = [targetTitle, phases[s.phase] || phases.idle];
  if (s.target === "rtc" && s.port && s.phase !== "waiting_rtc")
    title.splice(1, 0, "TCP " + s.port);
  if (s.running && s.cycles !== 1 && s.phase !== "waiting_rtc")
    title.push(
      t("Серия ", "Round ") + s.cycle + (s.cycles ? "/" + s.cycles : ""),
    );
  if (s.running && s.next_run) title.push(stamp(s.next_run));
  else if (s.updated) title.push(stamp(s.updated));
  view.push(line("la-status", title.filter(Boolean).join("  ·  ")));

  const scannedEl = renderScanned(s.scanned);
  if (scannedEl) view.push(scannedEl);
  if (s.realtime_recovery || s.stall_host) {
    view.push(
      E("div", { class: "la-chips" }, [
        chip(
          t("Восстановление в реальном времени: ", "Real-time recovery: ") +
            (s.stall_host || s.section || ""),
          "warn",
        ),
      ]),
    );
  }

  if (s.applied) {
    view.push(
      line(
        "la-result",
        t("Стратегия автоматически применена в секцию ", "Strategy automatically applied to section ") +
          (s.section || "discord") +
          t(" (без рестарта sing-box).", " (without restarting sing-box)."),
      ),
    );
  } else if (s.apply_pending) {
    view.push(
      line(
        "la-note",
        t(
          "Найдена лучшая стратегия — ждём окончания звонка Discord, чтобы применить без разрыва.",
          "Better strategy found — waiting for Discord call idle before applying.",
        ),
      ),
    );
  }

  if (s.automatic && s.running) {
    const live = s.switched;
    if (live) {
      const parts = [
        t("Для новых подключений", "For new connections"),
        live.id,
        "TCP " + live.port,
        t("до ", "until ") + stamp(live.expires),
      ];
      if (live.restore_pending)
        parts.push(
          t("ждёт паузу в звонке для возврата", "waiting for call idle to restore"),
        );
      view.push(line("la-result", parts.join(" · ")));
    } else if (!s.applied) {
      view.push(
        line(
          "la-note",
          s.confirming
            ? t(
                "Кандидат выиграл первую серию. Ждём подтверждения.",
                "First win. Waiting for confirmation.",
              )
            : t(
                "Для новых подключений действует сохранённый профиль.",
                "New connections use the saved profile.",
              ),
        ),
      );
    }
  }
  if (Array.isArray(s.quarantine) && s.quarantine.length) {
    const qList = s.quarantine.map((q) => {
      const mins = Math.max(1, Math.ceil((q.remaining || 0) / 60));
      return q.id + " (" + mins + t("м, ур.", "m, L") + (q.strikes || 1) + ")";
    });
    view.push(
      line(
        "la-note",
        t("Карантин стратегий: ", "Strategy quarantine: ") + qList.join(", "),
      ),
    );
  }
  if (s.phase === "testing") {
    view.push(
      E("progress", {
        value: String(s.done || 0),
        max: String(s.total || 15),
        "aria-label": t("Ход проверки", "Progress"),
      }),
    );
  }
  if (s.section_enabled === false)
    view.push(
      line(
        "la-error",
        t(
          "Секция выключена. Проверяется только сохранённый профиль.",
          "Section disabled. Testing saved settings only.",
        ),
      ),
    );

  if (Array.isArray(s.subsystems) && s.subsystems.length > 1) {
    const subCards = s.subsystems.map((sub) => {
      const best = sub.decision === "candidate";
      return E("div", { class: "la-card" + (best ? " la-best" : "") }, [
        line("la-tag", subsystemLabel(sub)),
        line("la-status", sub.winner || "—"),
        line("la-note", (sub.hosts || []).join(", ")),
        line(
          "la-note",
          sub.decision === "candidate"
            ? t("Найден более быстрый/стабильный профиль", "Faster/more stable profile found")
            : sub.decision === "keep"
              ? t("Текущий профиль работает стабильно", "Current profile is healthy")
              : t("Нет однозначного победителя", "Inconclusive"),
        ),
      ]);
    });
    view.push(E("div", { class: "la-cards" }, subCards));
  }

  if (s.rows && s.rows.length) {
    const cards = s.rows.map((r, i) => {
      const best = r.id === s.winner;
      const tags = [
        i === 0 ? t("Сохранён", "Saved") : t("Кандидат", "Candidate"),
      ];
      if (best) tags.push(t("Выбран", "Selected"));
      if (r.slow) tags.push(t("Медленно", "Slow"));
      const details =
        r.median != null
          ? t("Медиана ", "Median ") + r.median + t(" мс", " ms")
          : t("Успешные ответы", "Successful replies");
      const errors = Object.entries(r.failures || {}).map(
        ([key, count]) => (sampleReasons[key] || key) + " × " + count,
      );
      return E("div", { class: "la-card" + (best ? " la-best" : "") }, [
        line("la-tag", tags.join(" · ")),
        line("la-status", r.id),
        line("la-num", r.n ? r.ok + " / " + r.n : "—"),
        line("la-note", details),
        line("la-note", errors.join(" · ")),
      ]);
    });
    view.push(E("div", { class: "la-cards" }, cards));
  }
  const action = {
    keep: t("Оставить сохранённый профиль", "Keep saved profile"),
    candidate: t("Рекомендуемый профиль", "Recommended profile"),
    inconclusive: t(
      "Нет профиля без ошибок. Сохранённые настройки не менялись.",
      "No error-free profile. Settings unchanged.",
    ),
  }[s.decision];
  if (action)
    view.push(
      line("la-result", [action, s.winner].filter(Boolean).join(" · ")),
    );

  if (
    handlers &&
    !s.running &&
    !s.applied &&
    (s.merged_strategy || s.profile) &&
    s.decision === "candidate"
  ) {
    const applyBtn = E(
      "button",
      {
        type: "button",
        class: "cbi-button cbi-button-save",
        click: () => handlers.apply(s.section || ""),
      },
      [
        t("Применить стратегию в секцию", "Apply strategy to section") +
          (s.section ? " (" + s.section + ")" : ""),
      ],
    );
    view.push(E("div", { class: "la-actions" }, [applyBtn]));
  }

  if (s.history && s.history.length > 1) {
    view.push(
      line(
        "la-note",
        t("Результат по последним сериям", "Latest rounds combined") +
          " · " +
          s.history
            .map((h) => stamp(h.at) + " " + (h.winner || "—"))
            .join("  /  "),
      ),
    );
  }
  if (s.merged_strategy || s.profile)
    view.push(
      E("details", {}, [
        E("summary", {}, [
          t("Параметры выбранного профиля", "Selected profile parameters"),
        ]),
        line(
          "la-note",
          s.merged_strategy
            ? t(
                "Полная собранная стратегия секции (включая сохранённые UDP/HTTP блоки).",
                "Complete merged section strategy (preserving UDP/HTTP blocks).",
              )
            : t(
                "Только блок для указанного порта. Остальные блоки стратегии нужно сохранить.",
                "For this port only. Keep the other profile blocks.",
              ),
        ),
        line("la-copy", s.merged_strategy || s.profile),
      ]),
    );
  return view;
}
function makeEndurance(onApplyStrategy) {
  const title = t(
    "Стабильность Discord · Автопоиск портов",
    "Discord stability · Auto port discovery",
  );
  const longTargets = {
    auto: t(
      "Автопоиск всех портов (2096, 2053, 2083, 2087, 8443, 443)",
      "Auto-discover all ports (2096, 2053, 2083, 2087, 8443, 443)",
    ),
    rtc: t("Только активные звонки RTC (авто)", "Active RTC calls only (auto)"),
    rtc2096: "Discord RTC · TCP 2096",
    rtc2053: "Discord RTC · TCP 2053",
    rtc2083: "Discord RTC · TCP 2083",
    rtc2087: "Discord RTC · TCP 2087",
    rtc8443: "Discord RTC · TCP 8443",
    gateway: "Discord Gateway · TCP 443",
  };
  const portTarget = E(
    "select",
    {},
    Object.keys(longTargets).map((id) =>
      E("option", { value: id }, [longTargets[id]]),
    ),
  );
  const duration = E("select", {}, [
    E("option", { value: "300" }, [t("5 минут (только проверка)", "5 minutes (check only)")]),
    E("option", { value: "600" }, [t("10 минут (только проверка)", "10 minutes (check only)")]),
    E("option", { value: "300:auto" }, [t("5 минут · применить лучший", "5 minutes · auto-apply best")]),
    E("option", { value: "600:auto" }, [t("10 минут · применить лучший", "10 minutes · auto-apply best")]),
  ]);
  const run = E(
    "button",
    { type: "button", class: "cbi-button cbi-button-action" },
    [t("Найти порты и проверить стабильность", "Scan ports & check stability")],
  );
  const stop = E(
    "button",
    { type: "button", class: "cbi-button cbi-button-reset" },
    [t("Завершить тест", "Stop test")],
  );
  const report = E("div", { class: "la-report", "aria-live": "polite" });
  const panel = E("details", { class: "la-endurance" }, [
    E("summary", {}, [title + t(" · длительный тест", " · long test")]),
    line(
      "la-note",
      t(
        "Автоматически сканирует живые соединения Discord по всем портам (2096, 2053, 2083, 2087, 8443, 443; без звонка проверяет Gateway 443), тестирует удержание TLS без повторов TCP (RTO) и выбирает самую стабильную стратегию.",
        "Automatically scans live Discord connections across all ports (2096, 2053, 2083, 2087, 8443, 443; falls back to Gateway 443 when idle), tests long TLS continuity with zero TCP RTOs, and selects the most stable strategy.",
      ),
    ),
    E("div", { class: "la-tools" }, [
      E("label", {}, [t("Поиск соединений / порт", "Connection discovery / port"), portTarget]),
      E("label", {}, [t("Длительность и применение", "Duration & apply"), duration]),
      run,
      stop,
    ]),
    report,
  ]);
  const verdicts = {
    candidate: t(
      "Найдена более стабильная стратегия",
      "More stable strategy found",
    ),
    keep: t(
      "Сохранённый профиль выдержал тест лучше всех",
      "Saved profile is the most stable",
    ),
    inconclusive: t(
      "Надёжного кандидата определить не удалось",
      "No conclusive result",
    ),
  };
  let timer,
    pending = false,
    running = false,
    panelVisible = true;
  function controls() {
    const canWrite = isWritable();
    portTarget.disabled = duration.disabled = pending || running || !canWrite;
    run.disabled = pending || running || !canWrite;
    stop.disabled = pending || !running || !canWrite;
    run.hidden = !canWrite;
    stop.hidden = !canWrite;
  }
  function draw(s) {
    const view = [line("la-status", phases[s.phase] || phases.idle)];
    if (s.error) view.push(line("la-error", messages[s.error] || s.error));
    const chips = [];
    if (s.host && s.port) {
      chips.push(chip(t("Тестируется: ", "Testing: ") + s.host + ":" + s.port, "ok"));
    }
    if (Array.isArray(s.discovered_ports) && s.discovered_ports.length) {
      chips.push(
        chip(
          t("Найденные порты: TCP ", "Discovered ports: TCP ") +
            s.discovered_ports.join(", "),
          "ok",
        ),
      );
    }
    if (chips.length) view.push(E("div", { class: "la-chips" }, chips));
    if (s.applied) {
      view.push(
        line(
          "la-result",
          t(
            "Самая стабильная стратегия автоматически применена в секцию ",
            "Most stable strategy automatically applied to section ",
          ) + (s.section || "discord"),
        ),
      );
    }
    if (s.duration && s.phase !== "starting") {
      const elapsed = Math.min(s.elapsed || 0, s.duration);
      view.push(
        line("la-note", elapsed + " / " + s.duration + t(" секунд", " seconds")),
      );
      if (s.running)
        view.push(
          E("progress", {
            value: String(elapsed),
            max: String(s.duration),
            "aria-label": title,
          }),
        );
    }
    if (s.rows && s.rows.length) {
      const cards = s.rows.map((r, i) => {
        const name = i ? r.id : r.id + t(" · сохранён", " · saved");
        const totalRto = (r.samples || []).reduce(
          (sum, sample) => sum + (Number(sample.rto) || 0),
          0,
        );
        const info = [
          line("la-status", name),
          line(
            "la-tag",
            "HELLO " +
              r.hello +
              "/" +
              s.addresses +
              t(" · выдержали ", " · held ") +
              r.ok +
              "/" +
              s.addresses +
              " · RTO " +
              totalRto,
          ),
        ];
        for (const [j, sample] of (r.samples || []).entries()) {
          const label = formatSampleReason(sample.reason, s.running);
          const text = [
            t("Адрес ", "Endpoint ") + (j + 1),
            label,
            t("ответов ", "replies ") + sample.replies,
            "RTO " + sample.rto,
          ];
          if (sample.http) text.push("HTTP " + sample.http);
          info.push(line("la-note", text.join(" · ")));
        }
        return E(
          "div",
          { class: "la-card" + (r.id === s.winner ? " la-best" : "") },
          info,
        );
      });
      view.push(E("div", { class: "la-cards" }, cards));
      view.push(
        line(
          "la-note",
          t(
            "HTTP 403 показывает, что узел ответил на запрос без авторизации. RTO — тайм-ауты повторной передачи TCP. Чем меньше RTO и больше удержаний — тем стабильнее стратегия.",
            "HTTP 403 shows a response to an unauthenticated request. RTO indicates TCP retransmission timeouts. Fewer RTOs and more held connections mean higher stability.",
          ),
        ),
      );
    }
    if (s.decision)
      view.push(
        line(
          "la-result",
          [verdicts[s.decision], s.winner].filter(Boolean).join(" · "),
        ),
      );
    if (
      typeof onApplyStrategy === "function" &&
      isWritable() &&
      !s.running &&
      !s.applied &&
      s.decision === "candidate" &&
      (s.merged_strategy || s.profile)
    ) {
      view.push(
        E("div", { class: "la-actions" }, [
          E(
            "button",
            {
              type: "button",
              class: "cbi-button cbi-button-save",
              click: () => onApplyStrategy(s.section || "discord"),
            },
            [
              t("Применить самую стабильную стратегию", "Apply most stable strategy") +
                (s.section ? " (" + s.section + ")" : ""),
            ],
          ),
        ]),
      );
    }
    report.replaceChildren(...view);
  }
  async function request(cmd, args = []) {
    if (pending) return;
    clearTimeout(timer);
    pending = true;
    controls();
    let refresh = 0;
    try {
      const res = await fs.exec("/usr/bin/loghorizon", [cmd, ...args]);
      if (res.code !== 0) throw new Error();
      const s = JSON.parse(res.stdout);
      if (!s.phase && !s.error) throw new Error();
      running = !!s.running || s.error === "busy";
      if (s.target && longTargets[s.target] && running) portTarget.value = s.target;
      if (s.duration && running) {
        duration.value = String(s.duration) + (s.automatic ? ":auto" : "");
      }
      draw(s);
      if (running) refresh = cmd === "dpi_long_stop" ? 1000 : 5000;
    } catch (e) {
      report.replaceChildren(
        line("la-error", t("Статус теста недоступен.", "Test status unavailable.")),
      );
      refresh = 10000;
    } finally {
      pending = false;
      controls();
      if (refresh && panelVisible && panel.isConnected && panel.open)
        timer = setTimeout(() => request("dpi_long_status"), refresh);
    }
  }
  run.onclick = () => request("dpi_long_start", [portTarget.value, duration.value]);
  stop.onclick = () => request("dpi_long_stop");
  panel.ontoggle = () => {
    if (panel.open && panelVisible) request("dpi_long_status");
    else clearTimeout(timer);
  };
  if (typeof IntersectionObserver === "function") {
    const obs = new IntersectionObserver((entries) => {
      panelVisible = entries.some((e) => e.isIntersecting);
      if (!panelVisible) clearTimeout(timer);
      else if (panel.open) request("dpi_long_status");
    });
    obs.observe(panel);
  }
  controls();
  return panel;
}
function makePanel() {
  const options = (obj) =>
    Object.keys(obj).map((id) => E("option", { value: id }, [obj[id]]));
  const target = E("select", {}, [
    ...primaryTargetIds.map((id) => E("option", { value: id }, [labels[id]])),
    E(
      "optgroup",
      { label: t("Ручной выбор портов Discord", "Manual Discord ports") },
      manualTargetIds.map((id) => E("option", { value: id }, [labels[id]])),
    ),
  ]);
  const mode = E("select", {}, options(modes));
  const run = E(
    "button",
    { type: "button", class: "cbi-button cbi-button-save" },
    [t("Подобрать", "Compare")],
  );
  const stop = E(
    "button",
    { type: "button", class: "cbi-button cbi-button-reset" },
    [t("Остановить", "Stop")],
  );
  const note = line("la-note", "");
  const report = E("div", { class: "la-report", "aria-live": "polite" });
  const notice = line("la-error", "");
  notice.hidden = true;
  const sectionsBox = E("div", { class: "la-sections" });
  const panel = E("div", { class: "lh-auto" }, [
    E("style", {}, [style]),
    E("div", { class: "la-top" }, [
      line("la-title", t("Автоподбор DPI", "DPI comparison")),
      line("la-note", t("Без перезапуска sing-box", "No sing-box restart")),
    ]),
    line(
      "la-note",
      t(
        "Изолированное сравнение стратегий без разрыва активных звонков и VPN.",
        "Isolated strategy comparison without dropping active calls or VPN.",
      ),
    ),
    E("div", { class: "la-tools" }, [
      E("label", {}, [t("Цель", "Target"), target]),
      E("label", {}, [t("Режим", "Schedule"), mode]),
      run,
      stop,
    ]),
    note,
    E("hr"),
    notice,
    report,
    sectionsBox,
    makeEndurance((secName) => void applyStrategy(secName)),
  ]);
  let visible = false,
    pending = false,
    running = false,
    busyAction = false,
    queuedCmd = null,
    timer,
    first = true;

  function showNotice(text, isError) {
    notice.className = isError ? "la-error" : "la-result";
    notice.textContent = text;
    notice.hidden = !text;
  }

  function syncActionButtons() {
    const canWrite = isWritable();
    const locked = pending || running || busyAction || !canWrite;
    if (typeof sectionsBox.querySelectorAll === "function") {
      sectionsBox.querySelectorAll("button").forEach((btn) => {
        btn.disabled = locked;
        btn.hidden = !canWrite;
      });
    }
    if (typeof report.querySelectorAll === "function") {
      report.querySelectorAll("button").forEach((btn) => {
        btn.disabled = locked;
        btn.hidden = !canWrite;
      });
    }
  }

  async function applyStrategy(sectionName) {
    if (!isWritable() || busyAction || running) return;
    busyAction = true;
    controls();
    try {
      const res = await fs.exec("/usr/bin/loghorizon", [
        "dpi_auto_apply",
        sectionName || "",
      ]);
      const data = JSON.parse(res.stdout || "{}");
      if (res.code === 0 && data && data.ok) {
        showNotice(
          t(
            "Стратегия применена в секцию без перезапуска sing-box.",
            "Strategy applied to section without restarting sing-box.",
          ),
          false,
        );
        await request("dpi_auto_status");
        void loadSectionsOverview();
      } else {
        const errCode = (data && data.error) || "error";
        showNotice(
          t("Не удалось применить стратегию: ", "Failed to apply strategy: ") +
            (messages[errCode] || errCode),
          true,
        );
      }
    } catch {
      showNotice(
        t("Ошибка применения стратегии.", "Strategy apply error."),
        true,
      );
    } finally {
      busyAction = false;
      controls();
    }
  }

  async function rollbackStrategy(sectionName) {
    if (!isWritable() || busyAction || running) return;
    busyAction = true;
    controls();
    try {
      const res = await fs.exec("/usr/bin/loghorizon", [
        "dpi_auto_rollback",
        sectionName,
      ]);
      const data = JSON.parse(res.stdout || "{}");
      if (res.code === 0 && data && data.ok) {
        showNotice(
          t(
            "Предыдущая стратегия секции восстановлена.",
            "Previous section strategy restored.",
          ),
          false,
        );
        void loadSectionsOverview();
      } else {
        const errCode = (data && data.error) || "error";
        showNotice(
          t("Не удалось откатить стратегию: ", "Failed to rollback strategy: ") +
            (messages[errCode] || errCode),
          true,
        );
      }
    } catch {
      showNotice(t("Ошибка отката стратегии.", "Rollback error."), true);
    } finally {
      busyAction = false;
      controls();
    }
  }

  async function loadSectionsOverview() {
    try {
      const res = await fs.exec("/usr/bin/loghorizon", ["dpi_auto_sections"]);
      if (res.code !== 0) return;
      const data = JSON.parse(res.stdout || "{}");
      if (!data || !Array.isArray(data.sections) || data.sections.length === 0) {
        sectionsBox.replaceChildren();
        return;
      }
      const canWrite = isWritable();
      const cards = data.sections.map((sec) => {
        const auto = sec.auto || {};
        const secTarget =
          sec.id === "discord"
            ? "discord_full"
            : sec.id === "youtube"
              ? "youtube"
              : sec.id === "telegram"
                ? "telegram"
                : "section:" + sec.id;
        const buttons = [];
        if (canWrite) {
          buttons.push(
            E(
              "button",
              {
                type: "button",
                class: "cbi-button cbi-button-action",
                click: () => request("dpi_auto_start", [secTarget, "auto"]),
              },
              [t("Подобрать", "Auto-tune")],
            ),
          );
          if (auto.recommended_strategy && !auto.applied) {
            buttons.push(
              E(
                "button",
                {
                  type: "button",
                  class: "cbi-button cbi-button-save",
                  click: () => void applyStrategy(sec.id),
                },
                [t("Применить", "Apply")],
              ),
            );
          }
          if (auto.previous_strategy) {
            buttons.push(
              E(
                "button",
                {
                  type: "button",
                  class: "cbi-button cbi-button-reset",
                  click: () => void rollbackStrategy(sec.id),
                },
                [t("Откатить", "Rollback")],
              ),
            );
          }
        }
        return E("div", { class: "la-card" + (sec.dpi_autotune ? " la-best" : "") }, [
          line(
            "la-tag",
            (sec.dpi_autotune
              ? t("Автоподбор ВКЛ", "Auto-tune ON")
              : t("Ручной режим", "Manual")) +
              (sec.enabled ? "" : t(" · выключена", " · disabled")),
          ),
          line("la-status", sec.label || sec.id),
          line(
            "la-note",
            auto.winner
              ? (auto.applied ? t("Активна: ", "Applied: ") : t("Кандидат: ", "Candidate: ")) +
                  auto.winner +
                  (auto.updated_at ? " · " + stamp(auto.updated_at) : "")
              : auto.rolled_back
                ? t("Откачена на предыдущую", "Rolled back to previous")
                : t("Ещё не проверялась", "Not checked yet"),
          ),
          ...(buttons.length ? [E("div", { class: "la-actions" }, buttons)] : []),
        ]);
      });
      sectionsBox.replaceChildren(
        line("la-status", t("DPI-секции роутера", "Router DPI sections")),
        E("div", { class: "la-sec-grid" }, cards),
      );
      syncActionButtons();
    } catch {
      // Optional overview; ignore if unavailable.
    }
  }

  function describe() {
    const text =
      target.value === "discord_full"
        ? t(
            "Сканирует живые соединения Discord (чат Gateway, украшения/аватары CDN, активные порты видео/демонстрации экрана RTC и голос UDP), тестирует каждую подсистему и обновляет секцию без разрыва звонка.",
            "Scans live Discord connections (Chat Gateway, CDN decorations/avatars, active voice/video/screen RTC TCP ports, and voice UDP), benchmarks each subsystem, and updates the section without dropping active calls.",
          )
        : target.value === "youtube"
          ? t(
              "Проверяет www.youtube.com и CDN (googlevideo.com / ytimg.com) на залипание 16 КБ и скорость.",
              "Checks www.youtube.com and CDN (googlevideo.com / ytimg.com) for 16 KB stalls and speed.",
            )
          : target.value === "telegram"
            ? t(
                "Проверяет Telegram Web/CDN (TCP 443), сохраняя блок MTProto (--filter-l7=unknown) и голос UDP.",
                "Checks Telegram Web/CDN (TCP 443) while preserving MTProto (--filter-l7=unknown) and voice UDP.",
              )
          : target.value === "all_auto"
            ? t(
                "По очереди проверяет все включённые секции Zapret с опцией «Автоподбор DPI» (Discord, YouTube и др.) и применяет рабочие стратегии.",
                "Iterates through all enabled Zapret sections with DPI Auto-tune enabled (Discord, YouTube, and others) and applies verified winners.",
              )
            : target.value === "gateway"
              ? t(
                  "Проверяется первый ответ шлюза чатов Discord.",
                  "Checks chat gateway HELLO.",
                )
              : target.value === "rtc"
                ? t(
                    "Выбор из активных шлюзов по приоритету 2096, 2053, 2083, 2087, 8443, 443. Измеряется первый ответ HELLO.",
                    "Active gateway priority 2096, 2053, 2083, 2087, 8443, 443. Measures initial HELLO.",
                  )
                : t(
                    "Нужен активный шлюз Discord на выбранном порту. Проверяется первый ответ HELLO.",
                    "Requires an active Discord gateway on this port. Measures initial HELLO.",
                  );
    if (mode.value === "auto") {
      note.textContent =
        text +
        " " +
        t(
          "Повторная проверка каждые 30 минут. Обновление секции перезапускает только её процесс nfqws (sing-box и VPN не прерываются).",
          "Rechecks every 30 minutes. Applying updates only restarts that section's nfqws process (sing-box and VPN stay uninterrupted).",
        );
      return;
    }
    note.textContent =
      t("Только рекомендации. ", "Recommendations only. ") +
      text +
      " " +
      (mode.value === "watch"
        ? t(
            "Работает до остановки или перезагрузки.",
            "Runs until stopped or rebooted.",
          )
        : mode.value === "hour"
          ? t("Интервал 15 минут.", "15 minutes apart.")
          : "");
  }
  function ensureTargetOption(targetId) {
    if (!targetId) return;
    if (labels[targetId]) {
      target.value = targetId;
      return;
    }
    if (String(targetId).startsWith("section:")) {
      const secName = String(targetId).slice(8);
      let existing =
        typeof target.querySelector === "function"
          ? target.querySelector(`option[value="${targetId}"]`)
          : null;
      if (!existing) {
        existing = E("option", { value: targetId }, [
          t("Секция: ", "Section: ") + secName,
        ]);
        target.appendChild(existing);
      }
      target.value = targetId;
    }
  }
  function controls() {
    const canWrite = isWritable();
    target.disabled = mode.disabled = pending || running || busyAction || !canWrite;
    run.disabled = pending || running || busyAction || !canWrite;
    stop.disabled = pending || !running || busyAction || !canWrite;
    run.hidden = !canWrite;
    stop.hidden = !canWrite;
    syncActionButtons();
  }
  async function request(cmd, args = []) {
    if (pending) {
      if (cmd !== "dpi_auto_status") {
        queuedCmd = { cmd, args };
      }
      return;
    }
    clearTimeout(timer);
    pending = true;
    controls();
    const wasRunning = running;
    let delay = 15000;
    try {
      const res = await fs.exec("/usr/bin/loghorizon", [cmd, ...args]);
      if (res.code !== 0) throw new Error();
      const s = JSON.parse(res.stdout);
      if (!s.phase && !s.error) throw new Error();
      if (s.error === "busy") {
        running = true;
        delay = 500;
      } else {
        running = !!s.running;
        if ((first || running) && s.target) {
          ensureTargetOption(s.target);
          mode.value = s.automatic
            ? "auto"
            : s.cycles === 0
              ? "watch"
              : s.cycles === 4
                ? "hour"
                : "once";
          describe();
        }
        first = false;
        if (cmd === "dpi_auto_stop") delay = 1000;
        else if (running) delay = s.next_run ? 10000 : 1800;
        else delay = 0;
      }
      if (cmd !== "dpi_auto_status") notice.hidden = true;
      report.replaceChildren(
        ...renderReport(s, {
          apply: isWritable() ? applyStrategy : null,
          rollback: isWritable() ? rollbackStrategy : null,
        }),
      );
      if (wasRunning && !running) {
        void loadSectionsOverview();
      }
    } catch (e) {
      showNotice(
        t(
          "Нет ответа от модуля. Повторим запрос статуса.",
          "No response. Retrying status.",
        ),
        true,
      );
    } finally {
      pending = false;
      controls();
      if (queuedCmd) {
        const next = queuedCmd;
        queuedCmd = null;
        void request(next.cmd, next.args);
      } else if (delay && visible && panel.isConnected) {
        timer = setTimeout(() => request("dpi_auto_status"), delay);
      }
    }
  }
  target.onchange = mode.onchange = describe;
  run.onclick = () => request("dpi_auto_start", [target.value, mode.value]);
  stop.onclick = () => request("dpi_auto_stop");
  describe();
  controls();
  const observer = new IntersectionObserver((entries) => {
    visible = entries.some((e) => e.isIntersecting);
    if (!visible) clearTimeout(timer);
    else {
      request("dpi_auto_status");
      void loadSectionsOverview();
    }
  });
  observer.observe(panel);
  return panel;
}
return baseclass.extend({
  createContent(section) {
    const option = section.option(form.DummyValue, "_mount_node");
    option.rawhtml = true;
    option.cfgvalue = makePanel;
  },
});
