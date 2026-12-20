"use strict";
"require baseclass";
"require view.loghorizon.quick_routes as routes";

// Look only at the configuration already loaded by the control center. Never
// send search terms or pasted URLs to rpcd, the browser history or storage.
function ruleLookup(ui, state) {
  const { h, t, button, field, select, note, now } = ui;
  const { rules, devices, openRule, diagnostic, go } = state;
  const host = h("input", {
    id: "lc-faq-host",
    type: "text",
    autocomplete: "off",
    autocapitalize: "none",
    spellcheck: "false",
    placeholder: "example.org",
    maxlength: "254",
  });
  const device = select("lc-faq-device", [
    ["", t("Любое устройство", "Any device")],
    ...Object.entries(devices).map(([ip, name]) => [ip, name + " · " + ip]),
  ]);
  const output = h("div", { id: "lc-faq-matches", role: "status", "aria-atomic": "true" });
  const clear = () => output.replaceChildren();
  host.addEventListener("input", clear);
  device.addEventListener("change", clear);
  function lookup(ev) {
    ev.preventDefault();
    let name;
    try {
      if (/[\s\\/:@?#%]/.test(host.value.trim())) throw new Error("domain");
      name = routes.domain(host.value);
    } catch {
      host.value = "";
      output.textContent = t(
        "Только домен, например example.org.",
        "Enter just a domain such as example.org.",
      );
      host.focus();
      return;
    }
    host.value = name;
    const source = device.value;
    const hits = routes.conflicts(
      rules,
      {
        domain: "full:" + name,
        source_ip_cidr: source ? [source] : [],
      },
      now(),
    );
    const matches = hits.filter((hit) => hit.kind !== "unknown");
    const unknown = hits.length - matches.length;
    output.replaceChildren(
      note(
        matches.length
          ? t("Возможных совпадений · ", "Possible matches · ") + matches.length
          : t("Явных совпадений нет.", "No explicit matches."),
      ),
    );
    for (const hit of matches.slice(0, 6)) {
      const row = rules[hit.index - 1];
      output.append(
        h(
          "div",
          { class: "lc-line" },
          button(t("Открыть правило №", "Open rule #") + hit.index, () => openRule(row)),
          hit.unconditional
            ? t("Весь трафик устройства", "All device traffic")
            : hit.kind === "dns"
              ? "DNS"
              : hit.kind === "partial"
                ? t("Есть дополнительные условия", "Conditional")
                : t("Домен", "Domain"),
          diagnostic.eligible.includes(row)
            ? button(t("Проверить маршрут №", "Check route #") + hit.index, () => {
                go("checks");
                diagnostic.choose(row, { host: name, source });
              })
            : null,
        ),
      );
    }
    if (matches.length > 6)
      output.append(
        note(t("Показаны первые 6 по приоритету.", "Showing the first 6 by priority.")),
      );
    if (unknown)
      output.append(
        note(
          t(
            "Списки и другие условия. Требуют проверки · ",
            "Lists and other conditions to check · ",
          ) + unknown,
        ),
      );
  }
  return {
    host,
    panel: h(
      "form",
      { id: "lc-faq-lookup", submit: lookup },
      h(
        "div",
        { class: "lc-grid" },
        field(t("Домен без пути и параметров", "Domain without a path or query"), host),
        field(t("Устройство", "Device"), device),
      ),
      h("button", { type: "submit", class: "lc-primary" }, t("Найти пересечения", "Find overlaps")),
      output,
    ),
  };
}

function render(ui, state) {
  const { h, t, button, field, note, stamp, now } = ui;
  const { api, writable, go } = state;
  const lookup = ruleLookup(ui, state);
  const items = [];
  const search = h("input", {
    id: "lc-faq-search",
    type: "search",
    autocomplete: "off",
    spellcheck: "false",
    placeholder: t("Например, DNS или вход", "Try DNS or login"),
  });
  const count = h("div", { id: "lc-faq-count", role: "status", "aria-atomic": "true" });
  const normalize = (value) => value.toLowerCase().replace(/ё/g, "е");
  function filter() {
    const terms = normalize(search.value).split(/\s+/).filter(Boolean);
    let shown = 0;
    for (const { node, index } of items) {
      node.hidden = !terms.every((word) => index.includes(word));
      if (!node.hidden) shown++;
    }
    count.textContent = shown
      ? t("Найдено · ", "Found · ") + shown + " / " + items.length
      : t("Ничего не найдено. Попробуйте другое слово.", "No matches. Try another word.");
  }
  function reset() {
    search.value = "";
    filter();
  }
  search.addEventListener("input", filter);
  function topic(id, title, keywords, steps, ...actions) {
    const node = h(
      "details",
      { id: "lc-faq-" + id },
      h("summary", {}, title),
      h("ol", {}, ...steps.map((step) => h("li", {}, step))),
      ...actions,
    );
    // Index only static help text, never device names or diagnostic results.
    items.push({ node, index: normalize([title, keywords, ...steps].join(" ")) });
    return node;
  }
  const line = (...nodes) => h("div", { class: "lc-line" }, ...nodes);
  const jump = (label, key, focusId) => button(label, () => go(key, focusId));
  const checks = () =>
    state.diagnostic.eligible.length
      ? jump(t("К проверке маршрута", "Open route check"), "checks", "lc-address")
      : jump(t("Найти правила", "Find rules"), "routing", "lc-search");
  const findRules = () =>
    button(t("Сверить домен с правилами", "Look up domain rules"), () => {
      reset();
      rulesTopic.open = true;
      lookup.host.focus();
    });
  const expert = new URL(window.location.href);
  expert.hash = "";
  expert.searchParams.set("expert", "1");
  const expertLink = () =>
    h("a", { class: "lc-mode", href: expert.href }, t("Экспертный режим", "Expert mode"));

  // Never render raw RPC errors, hostnames, job messages, logs or credentials.
  const data = async (request) => {
    const reply = await request;
    if (reply?.success !== true || !reply.data) throw new Error("unavailable");
    return reply.data;
  };
  function check(label, run) {
    const result = h("div", { role: "status", "aria-atomic": "true" });
    const action = button(label, async () => {
      if (action.getAttribute("aria-disabled") === "true") return;
      action.setAttribute("aria-disabled", "true");
      result.textContent = t("Проверяем…", "Checking…");
      try {
        const message = await run();
        result.textContent = stamp(now()) + " · " + message;
      } catch {
        result.textContent = t(
          "Проверка недоступна. Проверьте права LuCI и повторите.",
          "Check unavailable. Check your LuCI permissions and try again.",
        );
      } finally {
        action.removeAttribute("aria-disabled");
      }
    });
    return line(action, result);
  }

  async function fakeIP() {
    const { fakeip } = await data(api.checkFakeIP());
    if (typeof fakeip !== "boolean") throw new Error("fakeip");
    return fakeip
      ? t(
          "FakeIP работает на роутере. Проверьте DNS самого устройства.",
          "FakeIP works on the router. Check the device DNS settings.",
        )
      : t(
          "FakeIP не обнаружен. Проверьте sing-box и настройки DNS в диагностике.",
          "FakeIP not detected. Check sing-box and DNS in Diagnostics.",
        );
  }
  async function services() {
    const { service } = await data(api.getUiState());
    const status = (value) => {
      if ([1, "1", true].includes(value)) return t("работает", "running");
      if ([0, "0", false].includes(value)) return t("остановлен", "stopped");
      return t("нет данных", "unknown");
    };
    return (
      "logIn · " +
      status(service?.loghorizon?.running) +
      " / sing-box · " +
      status(service?.sing_box?.running)
    );
  }
  async function network() {
    const probe = await data(api.checkConnectivityPath());
    if (probe.summary === "diagnostic_tools_missing")
      return t("Для проверки нужны curl и dig.", "This check needs curl and dig.");
    if (![0, 1].includes(probe.available)) throw new Error("network");
    const {
      successful_servers: ok,
      server_count: total,
      skipped,
      degraded,
    } = probe.user_servers || {};
    const exits =
      !skipped &&
      Number.isInteger(total) &&
      total > 0 &&
      Number.isInteger(ok) &&
      ok >= 0 &&
      ok <= total
        ? ok + t(" из ", " of ") + total + (degraded ? t(" · есть сбои", " · degraded") : "")
        : t("не проверены", "not tested");
    const dns = [probe.ipv4?.dns_available, probe.ipv6?.dns_available];
    const resolved = dns.includes(1)
      ? t("есть ответ", "resolved")
      : dns.every((v) => v === 0)
        ? t("нет ответа", "no response")
        : t("нет данных", "unknown");
    return (
      (probe.available
        ? t("Контрольный сайт ответил", "Test site responded")
        : t("Нет ответа от контрольного сайта", "No response from test site")) +
      " / DNS · " +
      resolved +
      t(" / Ответили выходы · ", " / Responsive outbounds · ") +
      exits
    );
  }
  async function jobs() {
    const { actions } = await data(api.getUiState());
    const summary = (list) => {
      if (!Array.isArray(list)) return t("Нет данных", "No data");
      const running = list.filter((job) => job?.running === true).length;
      const finished = list.filter((job) => job?.running === false);
      const failed = finished.filter((job) => job.success === false).length;
      const succeeded = finished.filter((job) => job.success === true).length;
      if (!running && !failed && !succeeded) return t("Нет данных", "No data");
      return (
        t("Выполняется ", "Running ") +
        running +
        t(" · Ошибок ", " · Failed ") +
        failed +
        t(" · Успешно ", " · Succeeded ") +
        succeeded
      );
    };
    return (
      t("Компоненты · ", "Components · ") +
      summary(actions?.component) +
      t(" / Подписки · ", " / Subscriptions · ") +
      summary(actions?.subscription)
    );
  }
  async function logSummary() {
    const log = await data(api.checkLogs());
    if (typeof log !== "string" || !log.trim()) throw new Error("logs");
    const lines = log.split("\n").filter(Boolean);
    const errors = lines.filter((s) => /\b(err(or)?|fatal)\b/i.test(s)).length;
    const warnings = lines.filter((s) => /\bwarn(ing)?\b/i.test(s)).length;
    return (
      t("Строк · ", "Lines · ") +
      lines.length +
      " / ERR, ERROR, FATAL · " +
      errors +
      " / WARN, WARNING · " +
      warnings
    );
  }
  async function active() {
    const { connections } = await data(api.getClashApiConnections());
    if (!Array.isArray(connections)) throw new Error("connections");
    return t("Активных соединений · ", "Active connections · ") + connections.length;
  }

  topic(
    "dns",
    t("На одном устройстве не работает DNS или FakeIP", "DNS or FakeIP fails on one device"),
    "днс телефон телевизор wifi android doh private dns per-device",
    [
      t(
        "Сверьте IP устройства в LuCI с адресом в правиле. Проверьте, что устройство использует DNS роутера. Защищённый DNS в браузере или Private DNS может обходить его.",
        "Match the device IP in LuCI to the rule. Check that the device uses the router for DNS. Browser secure DNS or Private DNS can bypass it.",
      ),
      t(
        "Если в журнале есть require match_response, sing-box отклонил правило для устройства. Сверьте версию sing-box в «Компонентах» экспертного режима. С этой сборкой заново создайте конфигурацию в тестовой среде. На старой сборке верните совместимую версию ядра. Смена DNS-сервера эту ошибку не исправит.",
        "If the log says require match_response, sing-box rejected a device rule. Check the sing-box version under Components in expert mode. Regenerate the configuration with this build in a test environment, or restore a compatible core on an older build. Changing resolvers will not fix this error.",
      ),
      t(
        "Проверка ниже запрашивает тестовый домен у sing-box на роутере. Ответ FakeIP здесь ещё не подтверждает маршрут телефона или ПК.",
        "This test asks sing-box on the router for a test domain. A FakeIP response here does not verify the phone or PC route.",
      ),
      t(
        "Сравните правила для одного домена с разными IP. После исправления обновите DNS-кеш на устройстве и заново откройте сайт.",
        "Compare rules for the same domain with different device IPs. After a fix, refresh the device DNS cache and reopen the site.",
      ),
    ],
    check(t("Проверить FakeIP", "Check FakeIP"), fakeIP),
    line(jump(t("Посмотреть устройства", "View devices"), "devices"), findRules()),
  );

  topic(
    "vpn",
    t("VPN недоступен или пропал интернет", "VPN or internet is unavailable"),
    "впн не работает сервер прокси сеть обрыв proxy offline sing-box",
    [
      t(
        "Проверьте обе службы. Если одна остановлена, откройте «Диагностику» в экспертном режиме и посмотрите последние ошибки.",
        "Check both services. If either is stopped, open Diagnostics in expert mode and inspect recent errors.",
      ),
      t(
        "Если контрольный сайт отвечает, а выходы нет, сверьте выбранный сервер в «Подключениях» и источник подписки в «Секциях». Если ответов нет совсем, проверьте WAN и DNS роутера.",
        "If the test site responds but outbounds fail, review the selected server in Connections and the subscription in Sections. If neither responds, check router WAN and DNS.",
      ),
    ],
    check(t("Проверить службы", "Check services"), services),
    note(
      t(
        "Сетевой тест с роутера обращается к gstatic, DNS-серверам и настроенным выходам. Для повторной проверки может использоваться Cloudflare.",
        "The network test contacts gstatic, DNS servers and configured outbounds from the router. A retry may use Cloudflare.",
      ),
    ),
    check(t("Проверить сеть и выходы", "Test network and outbounds"), network),
    line(jump(t("Посмотреть подключения", "View connections"), "connections"), expertLink()),
  );

  topic(
    "site",
    t("Не открывается сайт, не работает вход или загрузка", "A site, login or download fails"),
    "авторизация файлы логин сайт не открывается auth sign in",
    [
      t(
        "Проверьте маршрут домена сайта. Если он совпал, выберите «Проверить соединение» для TCP. Запрос пойдёт с роутера без входа в аккаунт.",
        "Check the site domain route. If it matches, select Test connection for TCP. The router requests the home page without signing in.",
      ),
      t(
        "В «Мониторинге» найдите запросы устройства во время входа. У сайта, авторизации, API и загрузок могут быть разные домены.",
        "Use Monitoring to find the device requests during login. The site, sign-in page, API and downloads can use different domains.",
      ),
      t(
        "Сверьте маршруты с одним IP устройства. В новом правиле раскройте «Другие адреса сервиса». В поле «Вход» укажите только домен страницы входа. Выберите общий выход.",
        "Check each domain with the same device IP. In a new rule, expand Related domains. Enter only the login domain in the Login field. Select a shared outbound.",
      ),
      t(
        "Нажмите «Сравнить изменения». Если старое правило уже охватывает сайт, сначала проверьте его приоритет.",
        "Select Review changes. If an earlier rule already covers this site, check its priority first.",
      ),
    ],
    line(
      checks(),
      writable
        ? jump(
            t("Добавить сайт и домены входа", "Add site and login domains"),
            "routing",
            "lc-site",
          )
        : null,
    ),
  );

  const rulesTopic = topic(
    "rules",
    t("Какое ручное правило перекрывает маршрут?", "Which manual rule overlaps my route?"),
    "пересечения конфликт приоритет дубликат порядок маршрутизация priority conflict overlap",
    [
      t(
        "Сверьте домен со снимком правил LuCI на момент открытия страницы. Верхние правила проверяются первыми. Учитывайте подсети и правила для всего трафика.",
        "Compare a domain with the LuCI rules loaded when this page opened. Higher rules are checked first. Review subnets and rules covering all traffic.",
      ),
      t(
        "Сверка локальная. Для списков и сложных условий откройте проверку и нажмите «Показать маршрут». Расчёт использует действующую конфигурацию.",
        "This lookup is local. For lists or complex conditions, open the route check and select Show route to use the active configuration.",
      ),
      t(
        "Чтобы изменить приоритет, откройте «Секции» в экспертном режиме и переместите более узкое правило выше общего. Проверьте изменения перед применением.",
        "To adjust priority, open Sections in expert mode and drag the narrower rule above the broader rule. Review changes before applying.",
      ),
    ],
    lookup.panel,
    line(checks(), expertLink()),
  );

  topic(
    "recovery",
    t(
      "Как вернуть рабочую конфигурацию после изменений?",
      "How do I recover after changing settings?",
    ),
    "восстановление откат отменить разрыв история rollback restore recovery",
    [
      t(
        "Если связь пропала во время двухминутной пробы, дождитесь автоотката. Вернувшись в LuCI, обновите статус в «Проверке и откате».",
        "If disconnected during the two-minute trial, wait for automatic rollback. When LuCI is reachable, refresh Trial and rollback.",
      ),
      t(
        "Пока идёт проба, можно выбрать «Отменить сейчас». После неё проверьте историю и наличие рабочей копии. Восстановление переподключит VPN.",
        "During a trial you can select Roll back now. Afterwards check the history and look for a known good copy. Restoring reconnects the VPN.",
      ),
      t(
        "Если проблема только в новом быстром правиле, откройте его историю и проверьте, можно ли отключить только это правило.",
        "If only a new quick rule is at fault, check Quick rule history to see if you can disable that rule alone.",
      ),
    ],
    line(
      writable ? jump(t("Перейти к откату", "Open rollback"), "routing", "lc-recovery") : null,
      jump(t("История быстрых правил", "Quick rule history"), "routing", "lc-quick-history"),
    ),
  );

  topic(
    "update",
    t(
      "Обновление компонента или подписки завершилось ошибкой",
      "A component or subscription update failed",
    ),
    "ошибка обновления не обновляется сбой зависло компоненты подписка update failed stuck",
    [
      t(
        "Проверьте недавние задачи. Пока задача выполняется, не запускайте её повторно. Старые записи удаляются, поэтому отсутствие данных не подтверждает успех.",
        "Check recent jobs. Wait for a running job to finish before retrying. Old entries expire, so missing data does not confirm success.",
      ),
      t(
        "Проверьте доступ в интернет и свободное место. В экспертном режиме откройте «Компоненты» для пакета или «Секции» для источника подписки.",
        "Check internet access and free space. In expert mode open Components for a package or Sections for a subscription source.",
      ),
      t(
        "Сверьте время ошибки с журналом в «Диагностике». Повторите только нужную операцию после устранения причины.",
        "Match the error time to the log in Diagnostics. Retry only the affected operation after fixing the cause.",
      ),
    ],
    check(t("Проверить задачи", "Check jobs"), jobs),
    line(jump(t("Состояние сети", "Network status"), "overview"), expertLink()),
  );

  topic(
    "logs",
    t("Где посмотреть соединения и логи?", "Where can I see connections and logs?"),
    "мониторинг журнал ошибки отчёт диагностика monitoring logs diagnostics warn error fatal",
    [
      t(
        "Откройте сайт заново и проверьте число активных соединений. В экспертном режиме откройте «Мониторинг» и найдите устройство по IP.",
        "Reopen the site and count active connections. In expert mode open Monitoring and find the device by IP.",
      ),
      t(
        "Для журнала выберите «Диагностика» → «Посмотреть логи». Для обращения за помощью выполните проверку маршрута и скачайте обезличенный отчёт. Не отправляйте полный журнал.",
        "For logs, select Diagnostics → View logs. For support, run a route check and download the anonymous report. Do not send the full log.",
      ),
    ],
    check(t("Посчитать соединения", "Count connections"), active),
    note(
      t(
        "Сводка считает строки с маркерами ошибок и предупреждений в недавних записях. Текст журнала здесь не выводится.",
        "The summary counts recent lines with error and warning markers. Log text stays out of the results.",
      ),
    ),
    check(t("Сводка по журналу", "Summarize logs"), logSummary),
    line(expertLink(), checks()),
  );

  topic(
    "import",
    t("Как подключить существующего клиента 3x-ui?", "How do I import an existing 3x-ui client?"),
    "импорт подписка vless vmess trojan subscription 3xui shadowsocks сертификат",
    [
      t(
        "Если используется самоподписанный сертификат подписки, укажите ссылку вместе с #login-cert=. При ошибке сертификата проверьте дату и адрес сервера.",
        "If your subscription uses a self-signed certificate, include #login-cert= in the URL. If certificate verification fails, check the date and server address.",
      ),
      t(
        "Получите у администратора клиентскую ссылку или адрес подписки. Логин и пароль от панели в logIn не нужны.",
        "Ask the administrator for a client link or subscription URL. logIn does not need the panel username or password.",
      ),
      t(
        "В экспертном режиме откройте «Секции». Создайте или выберите секцию с действием Connection. В её настройках используйте «URL подключения» для ссылки клиента или «URL подписки» для подписки.",
        "Open Sections in expert mode. Create or choose a section with the Connection action. Use Connection URL for the client link or Subscription URL for the feed.",
      ),
      t(
        "Храните обе ссылки в тайне. После применения проверьте выход в «Подключениях».",
        "Keep both links private. After applying, check the outbound in Connections.",
      ),
    ],
    line(
      writable ? expertLink() : null,
      jump(t("Посмотреть подключения", "View connections"), "connections"),
    ),
  );

  filter();
  return h(
    "div",
    { class: "lc-card" },
    writable
      ? null
      : note(
          t(
            "Только чтение. Для изменений обратитесь к администратору.",
            "Read-only. Contact the administrator for changes.",
          ),
        ),
    h(
      "div",
      { class: "lc-faq-filter" },
      field(t("Поиск по вопросам и ответам", "Search questions and answers"), search),
      button(t("Очистить поиск", "Clear search"), () => {
        reset();
        search.focus();
      }),
    ),
    note(
      t(
        "Не вставляйте пароли, ключи, токены, ссылки подписок или журналы в поиск и проверки.",
        "Keep passwords, keys, tokens, subscription URLs and logs out of search and checks.",
      ),
    ),
    count,
    ...items.map(({ node }) => node),
  );
}

return baseclass.extend({ render });
