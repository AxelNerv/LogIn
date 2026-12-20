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
          : t("Время истекло. Обновите статус.", "Time expired. Refresh the status.");
        if (!sec || !controls.isConnected) clearInterval(timer);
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
    feedback,
    E("details", {}, [E("summary", {}, t("История применений", "Apply history")), history]),
  ]);
}

function render() {
  if (!L.hasViewPermission()) return E("div");
  return E("div", {}, [recovery()]);
}
return baseclass.extend({ render, trial });
