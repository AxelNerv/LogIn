"use strict";
"require baseclass";
"require form";
"require fs";

const en = /^en/i.test(document.documentElement.lang || "");
const t = (ru, english) => (en ? english : ru);
const labels = {
  rtc: t("Discord RTC · авто", "Discord RTC · auto"),
  rtc2096: "Discord RTC · 2096",
  rtc2053: "Discord RTC · 2053",
  rtc2083: "Discord RTC · 2083",
  rtc2087: "Discord RTC · 2087",
  rtc8443: "Discord RTC · 8443",
  gateway: "Discord Gateway · 443",
  youtube: "YouTube · 443",
};
const modes = {
  once: t("Одна серия", "One round"),
  hour: t("Час · 4 серии", "One hour · 4 rounds"),
  watch: t("В фоне · каждые 30 минут", "Background · every 30 minutes"),
  auto: t("Авто · только новые TCP", "Auto · new TCP only"),
};
const messages = {
  switch_guard: t(
    "Не удалось безопасно выделить новые подключения Discord. Автопереключение остановлено.",
    "Could not safely isolate new Discord connections. Automatic switching stopped.",
  ),
  ports_busy: t(
    "Порты для тестов заняты. Повтори позже.",
    "Test ports busy. Try again later.",
  ),
  busy: t("Уже идёт сравнение.", "A comparison is running."),
  no_rtc: t(
    "На этом порту сейчас нет активного шлюза Discord. Выбери порт текущего звонка или Gateway.",
    "No active Discord gateway on this port. Choose the current call port or Gateway.",
  ),
  unsupported: t(
    "Сохранённый профиль отсутствует или не входит в проверенный каталог.",
    "Saved policy is missing or not in the supported catalog.",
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
  rate_limited: t("Сервер ограничил частоту запросов. Проверка остановлена.", "Server rate limit reached. Test stopped."),
  curl_format: t("Версия curl не поддерживает проверку соединения.", "This curl version cannot verify connection reuse."),
  invalid: t("Некорректные параметры проверки.", "Invalid test parameters."),
  pipe: t("Не удалось открыть канал процесса проверки.", "Could not open worker pipe."),
};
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
  preparing: t("Проверка изоляции", "Checking isolation"),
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
.lh-auto {padding:clamp(12px,2vw,20px);width:100%;min-width:0;box-sizing:border-box;font-variant-numeric:tabular-nums;line-height:1.5}
.lh-auto * {box-sizing:border-box;min-width:0}
.lh-auto .la-tools,.lh-auto .la-top {display:flex;gap:12px;flex-wrap:wrap;align-items:end}
.lh-auto .la-top {align-items:center;justify-content:space-between;margin-bottom:12px}
.lh-auto .la-title {font-size:18px;font-weight:650;color:var(--lh-ink,#f5f5f7);letter-spacing:-0.01em}
.lh-auto .la-note {color:var(--lh-muted,#a1a1a6);font-size:13px;overflow-wrap:anywhere}
.lh-auto .la-tools {margin:18px 0}
.lh-auto .la-tools label {flex:1 1 190px;font-size:13px;color:var(--lh-muted,#a1a1a6)}
.lh-auto .la-tools select {display:block;width:100%!important;max-width:100%!important;margin-top:6px;height:40px}
.lh-auto .la-tools button {margin:0;min-height:40px}
.lh-auto .la-report {display:grid;gap:12px}
.lh-auto .la-status {font-weight:600;color:var(--lh-ink,#f5f5f7);overflow-wrap:anywhere}
.lh-auto .la-cards {display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(min(220px,100%),1fr))}
.lh-auto .la-card {padding:16px;border:1px solid var(--lh-border,rgba(255,255,255,.09));border-radius:var(--lh-radius-lg,12px);background:var(--lh-surface-raised,#1c1c1f);overflow-wrap:anywhere;transition:border-color 140ms ease}
.lh-auto .la-best {border-color:var(--lh-ok,#30d158);background:rgba(48,209,88,.06)}
.lh-auto .la-num {display:block;font-size:22px;font-weight:650;color:var(--lh-ink,#f5f5f7);margin:10px 0 4px}
.lh-auto .la-tag {display:inline-flex;font-size:11px;font-weight:600;color:var(--lh-muted,#a1a1a6);margin-bottom:4px}
.lh-auto .la-result {border:1px solid rgba(48,209,88,.35);border-radius:var(--lh-radius-md,8px);padding:10px 14px;background:rgba(48,209,88,.1);color:var(--lh-ink,#f5f5f7);overflow-wrap:anywhere}
.lh-auto .la-error {border:1px solid rgba(255,159,10,.38);border-radius:var(--lh-radius-md,8px);padding:10px 14px;background:rgba(255,159,10,.1);color:var(--lh-warning,#ff9f0a)}
.lh-auto progress {width:100%;height:6px;accent-color:var(--lh-primary,#0a84ff)}
.lh-auto .la-copy {display:block;white-space:pre-wrap;overflow-wrap:anywhere;user-select:all;line-height:1.6;margin-top:10px;font-family:var(--lh-font-mono,ui-monospace,monospace);font-size:12px}
.lh-auto details {padding:10px 0}
.lh-auto summary {cursor:pointer;font-weight:600;color:var(--lh-ink,#f5f5f7)}
`;
const line = (cls, text) =>
  E("div", { class: cls }, [document.createTextNode(String(text))]);
const stamp = (sec) =>
  new Date(sec * 1000).toLocaleTimeString([], {
    hour: "2-digit",
    minute: "2-digit",
  });
function renderReport(s) {
  const view = [];
  if (s.error)
    return [
      line(
        "la-error",
        messages[s.error] ||
          t("Не удалось выполнить проверку.", "Check failed."),
      ),
    ];
  const title = [labels[s.target], phases[s.phase] || phases.idle];
  if (s.target === "rtc" && s.port && s.phase !== "waiting_rtc")
    title.splice(1, 0, "TCP " + s.port);
  if (s.running && s.cycles !== 1 && s.phase !== "waiting_rtc")
    title.push(
      t("Серия ", "Round ") + s.cycle + (s.cycles ? "/" + s.cycles : ""),
    );
  if (s.running && s.next_run) title.push(stamp(s.next_run));
  else if (s.updated) title.push(stamp(s.updated));
  view.push(line("la-status", title.filter(Boolean).join("  ·  ")));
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
        parts.push(t("ждёт паузу в звонке для возврата", "waiting for call idle to restore"));
      view.push(line("la-result", parts.join(" · ")));
    } else {
      view.push(
        line("la-note", s.confirming
          ? t("Кандидат выиграл первую серию. Ждём подтверждения.", "First win. Waiting for confirmation.")
          : t("Для новых подключений действует сохранённый профиль.", "New connections use the saved profile.")),
      );
    }
  }
  if (Array.isArray(s.quarantine) && s.quarantine.length) {
    const qList = s.quarantine.map((q) => {
      const mins = Math.max(1, Math.ceil((q.remaining || 0) / 60));
      return q.id + " (" + mins + t("м, ур.", "m, L") + (q.strikes || 1) + ")";
    });
    view.push(line("la-note", t("Карантин стратегий: ", "Strategy quarantine: ") + qList.join(", ")));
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
  if (s.profile)
    view.push(
      E("details", {}, [
        E("summary", {}, [
          t("Параметры выбранного профиля", "Selected profile parameters"),
        ]),
        line(
          "la-note",
          t(
            "Только блок для указанного порта. Остальные блоки стратегии нужно сохранить.",
            "For this port only. Keep the other profile blocks.",
          ),
        ),
        line("la-copy", s.profile),
      ]),
    );
  return view;
}
function makeEndurance() {
  const title = t("Демонстрация Discord · TCP 2053", "Discord streaming · TCP 2053");
  const duration = E("select", {}, [
    E("option", { value: "300" }, [t("5 минут", "5 minutes")]),
    E("option", { value: "600" }, [t("10 минут", "10 minutes")]),
  ]);
  const run = E("button", { type: "button", class: "cbi-button cbi-button-action" },
    [t("Проверить стабильность", "Check stability")]);
  const stop = E("button", { type: "button", class: "cbi-button cbi-button-reset" },
    [t("Завершить тест", "Stop test")]);
  const report = E("div", { class: "la-report", "aria-live": "polite" });
  const panel = E("details", { class: "la-endurance" }, [
    E("summary", {}, [title + t(" · длительный тест", " · long test")]),
    line("la-note", t(
      "Запускается отдельно от автопереключения. Сначала проверяется HELLO, затем непрерывность TLS на двух адресах. Нужна активная демонстрация на 2053. Тест не меняет профиль и не проверяет картинку у зрителя.",
      "Runs independently. Checks HELLO, then TLS continuity on two addresses. Requires a stream on port 2053. Leaves profiles unchanged and cannot verify viewer playback.",
    )),
    E("div", { class: "la-tools" }, [
      E("label", {}, [t("Длительность", "Duration"), duration]), run, stop,
    ]),
    report,
  ]);
  const verdicts = {
    candidate: t("Кандидат для проверки в реальном звонке", "Candidate for a live call"),
    keep: t("Сохранённый профиль выдержал тест", "Saved profile passed the test"),
    inconclusive: t("Надёжного кандидата определить не удалось", "No conclusive result"),
  };
  let timer, pending = false, running = false;
  function controls() {
    duration.disabled = run.disabled = pending || running;
    stop.disabled = pending || !running;
  }
  function draw(s) {
    const view = [line("la-status", phases[s.phase] || phases.idle)];
    if (s.error) view.push(line("la-error", messages[s.error] || s.error));
    if (s.duration && s.phase !== "starting") {
      const elapsed = Math.min(s.elapsed || 0, s.duration);
      view.push(line("la-note", elapsed + " / " + s.duration + t(" секунд", " seconds")));
      if (s.running) view.push(E("progress", {
        value: String(elapsed), max: String(s.duration), "aria-label": title,
      }));
    }
    if (s.rows && s.rows.length) {
      const cards = s.rows.map((r, i) => {
        const name = i ? r.id : r.id + t(" · сохранён", " · saved");
        const info = [line("la-status", name),
          line("la-tag", "HELLO " + r.hello + "/" + s.addresses +
            t(" · выдержали ", " · held ") + r.ok + "/" + s.addresses)];
        for (const [j, sample] of (r.samples || []).entries()) {
          const label = formatSampleReason(sample.reason, s.running);
          const text = [t("Адрес ", "Endpoint ") + (j + 1), label,
            t("ответов ", "replies ") + sample.replies, "RTO " + sample.rto];
          if (sample.http) text.push("HTTP " + sample.http);
          info.push(line("la-note", text.join(" · ")));
        }
        return E("div", { class: "la-card" + (r.id === s.winner ? " la-best" : "") }, info);
      });
      view.push(E("div", { class: "la-cards" }, cards));
      view.push(line("la-note", t(
        "HTTP 403 показывает, что узел ответил на запрос без авторизации. RTO — тайм-ауты повторной передачи TCP. Доступ к видео оценивается отдельно.",
        "HTTP 403 shows a response to an unauthenticated request. RTO indicates a TCP retransmission timeout. Playback needs a separate check.",
      )));
    }
    if (s.decision) view.push(line("la-result", [verdicts[s.decision], s.winner].filter(Boolean).join(" · ")));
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
      if (s.duration && running) duration.value = String(s.duration);
      draw(s);
      if (running) refresh = cmd === "dpi_long_stop" ? 1000 : 5000;
    } catch (e) {
      report.replaceChildren(line("la-error", t("Статус теста недоступен.", "Test status unavailable.")));
      refresh = 10000;
    } finally {
      pending = false;
      controls();
      if (refresh && panel.isConnected && panel.open)
        timer = setTimeout(() => request("dpi_long_status"), refresh);
    }
  }
  run.onclick = () => request("dpi_long_start", ["rtc2053", duration.value]);
  stop.onclick = () => request("dpi_long_stop");
  panel.ontoggle = () => {
    if (panel.open) request("dpi_long_status");
    else clearTimeout(timer);
  };
  controls();
  return panel;
}
function makePanel() {
  const options = (obj) =>
    Object.keys(obj).map((id) => E("option", { value: id }, [obj[id]]));
  const target = E("select", {}, options(labels));
  const mode = E("select", {}, options(modes));
  const run = E(
    "button",
    { type: "button", class: "cbi-button cbi-button-action" },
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
  const panel = E("div", { class: "lh-auto" }, [
    E("style", {}, [style]),
    E("div", { class: "la-top" }, [
      line("la-title", t("Автоподбор DPI", "DPI comparison")),
      line("la-note", t("Без перезапуска служб", "No service restart")),
    ]),
    line(
      "la-note",
      t(
        "Три профиля по пять попыток. Роутер создаёт отдельные соединения. Открытые сеансы сохраняют свой профиль.",
        "Five attempts per profile using separate connections. Open sessions keep their profile.",
      ),
    ),
    E("div", { class: "la-tools" }, [
      E("label", {}, [t("Цель", "Target"), target]),
      E("label", {}, [t("Период", "Schedule"), mode]),
      run,
      stop,
    ]),
    note,
    E("hr"),
    notice,
    report,
    makeEndurance(),
  ]);
  let visible = false,
    pending = false,
    running = false,
    timer,
    first = true;
  function describe() {
    const autoOption = Array.from(mode.children).find((o) => o.value === "auto");
    autoOption.disabled = target.value === "youtube";
    if (autoOption.disabled && mode.value === "auto") mode.value = "watch";
    const text =
      target.value === "youtube"
        ? t(
            "Проверяется начало HTML-страницы. Воспроизведение видео оценивается отдельно.",
            "Checks initial page HTML only. Playback needs a separate test.",
          )
        : target.value === "gateway"
          ? t(
              "Проверяется первый ответ шлюза чатов Discord.",
              "Checks chat gateway HELLO.",
            )
          : t(
              "Нужен активный шлюз Discord на выбранном порту. Проверяется первый ответ HELLO. Звук и видео оцениваются отдельно.",
              "Requires an active Discord gateway on this port. Measures HELLO only, not media quality.",
            );
    const hint =
      target.value === "rtc"
        ? t(
            "Выбор из активных шлюзов по приоритету 2096, 2053, 2083, 2087, 8443, 443. Измеряется первый ответ HELLO.",
            "Active gateway priority 2096, 2053, 2083, 2087, 8443, 443. Measures initial HELLO.",
          )
        : text;
    if (mode.value === "auto") {
      note.textContent = hint + " " + t(
        "После двух побед подряд профиль включится только для новых TCP-соединений Discord к проверенным адресам на этом порту. Повторная проверка каждые 30 минут. «Остановить» вернёт новым соединениям сохранённый профиль. UDP не меняется.",
        "After two consecutive wins, only new Discord TCP connections to tested addresses on this port switch. Rechecks every 30 minutes. Stop restores the saved profile for new connections. UDP stays unchanged.",
      );
      return;
    }
    note.textContent =
      t("Только рекомендации. ", "Recommendations only. ") +
      hint +
      " " +
      (mode.value === "watch"
        ? t(
            "Работает до остановки или перезагрузки. В памяти хранятся четыре последние серии.",
            "Runs until stopped or rebooted. Keeps four recent rounds in RAM.",
          )
        : mode.value === "hour"
          ? t("Интервал 15 минут.", "15 minutes apart.")
          : "");
  }
  function controls() {
    target.disabled = mode.disabled = run.disabled = pending || running;
    stop.disabled = pending || !running;
  }
  async function request(cmd, args = []) {
    if (pending) return;
    clearTimeout(timer);
    pending = true;
    controls();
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
        if ((first || running) && labels[s.target]) {
          target.value = s.target;
          mode.value =
            s.automatic ? "auto" : s.cycles === 0 ? "watch" : s.cycles === 4 ? "hour" : "once";
          describe();
        }
        first = false;
        if (cmd === "dpi_auto_stop") delay = 1000;
        else if (running) delay = s.next_run ? 10000 : 1800;
        else delay = 0;
      }
      notice.hidden = true;
      report.replaceChildren(...renderReport(s));
    } catch (e) {
      notice.textContent = t(
        "Нет ответа от модуля. Повторим запрос статуса.",
        "No response. Retrying status.",
      );
      notice.hidden = false;
    } finally {
      pending = false;
      controls();
      if (delay && visible && panel.isConnected)
        timer = setTimeout(() => request("dpi_auto_status"), delay);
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
    else request("dpi_auto_status");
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
