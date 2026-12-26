// language=CSS
import { DashboardTab } from './loghorizon/tabs/dashboard';
import { DiagnosticTab } from './loghorizon/tabs/diagnostic';
import { MonitoringTab } from './loghorizon/tabs/monitoring';
import { UpdatesTab } from './loghorizon/tabs/updates';
import { PartialStyles } from './partials';
import { LOGHORIZON_UCI_PACKAGE as LOGHORIZON_CBI_PREFIX } from './constants';

export const GlobalStyles = `
${DashboardTab.styles}
${DiagnosticTab.styles}
${MonitoringTab.styles}
${UpdatesTab.styles}
${PartialStyles}


/* Hide extra H3 for settings tab */
#cbi-${LOGHORIZON_CBI_PREFIX}-settings > h3 {
    display: none;
}

/* Hide extra H3 for rules tab */
#cbi-${LOGHORIZON_CBI_PREFIX}-section > h3:nth-child(1) {
    display: none;
}

/* Vertical align for remove rule action button */
#cbi-${LOGHORIZON_CBI_PREFIX}-section > .cbi-section-remove {
    margin-bottom: -32px;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-actions > div {
    display: inline-flex;
    align-items: center;
    gap: 4px;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-actions {
    text-align: right;
}

/* Rule reorder visuals */
#cbi-${LOGHORIZON_CBI_PREFIX}-section {
    position: relative;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row {
    position: relative;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row.placeholder {
    opacity: 1;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row.placeholder em {
    font-style: italic;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row.drag-over-above::after,
#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row.drag-over-below::after {
    content: '';
    position: absolute;
    left: 10px;
    right: 10px;
    height: 2px;
    border-radius: 2px;
    background: var(--primary-color-high, #1976d2);
    pointer-events: none;
    z-index: 2;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row.drag-over-above::after {
    top: -1px;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-section .cbi-section-table-row.drag-over-below::after {
    bottom: -1px;
}

/* Centered class helper */
.centered {
    display: flex;
    align-items: center;
    justify-content: center;
}

/* Rotate class helper */
.rotate {
    animation: spin 1s linear infinite;
}

@keyframes spin {
    from { transform: rotate(0deg); }
    to { transform: rotate(360deg); }
}

/* Skeleton styles*/
.skeleton {
    background-color: var(--background-color-low, #e0e0e0);
    border-radius: 4px;
    position: relative;
    overflow: hidden;
}

.skeleton::after {
    content: '';
    position: absolute;
    top: 0;
    left: -150%;
    width: 150%;
    height: 100%;
    background: linear-gradient(
            90deg,
            transparent,
            rgba(255, 255, 255, 0.4),
            transparent
    );
    animation: skeleton-shimmer 1.6s infinite;
}

@keyframes skeleton-shimmer {
    100% {
        left: 150%;
    }
}
/* Keep LuCI notifications and short toasts out of the form's layout. */
#lgh-notifications.lgh-notification-stack {
    position: fixed;
    top: max(48px, env(safe-area-inset-top, 0px));
    right: max(16px, env(safe-area-inset-right, 0px));
    left: auto;
    bottom: auto;
    width: min(400px, calc(100vw - 32px));
    max-height: calc(100vh - 80px);
    max-height: calc(100dvh - 80px);
    transform: none;
    display: flex;
    flex-direction: column;
    align-items: stretch;
    gap: 12px;
    z-index: 10001;
    overflow-y: auto;
    overscroll-behavior: contain;
    pointer-events: none;
    box-sizing: border-box;
    font-family: system-ui, sans-serif;
}

#lgh-notifications > .alert-message {
    position: relative !important;
    inset: auto !important;
    transform: none !important;
    width: 100% !important;
    min-width: 0 !important;
    max-width: 100% !important;
    margin: 0 !important;
    box-sizing: border-box;
    flex: 0 0 auto;
    gap: 12px;
    overflow-wrap: anywhere;
    pointer-events: auto;
}

#lgh-notifications > .alert-message > div:first-child {
    min-width: 0;
}

.lgh-toast {
    opacity: 0;
    transform: translateY(10px);
    transition: opacity 0.25s ease, transform 0.25s ease;
    padding: 11px 16px;
    border-radius: 10px;
    border: 1px solid rgba(255, 255, 255, 0.14);
    background-color: #1c1c1f;
    color: #f5f5f7;
    font-size: 13px;
    font-weight: 500;
    box-shadow: 0 8px 24px rgba(0, 0, 0, 0.45);
    width: 100%;
    min-width: 0;
    box-sizing: border-box;
    flex: 0 0 auto;
    overflow-wrap: anywhere;
    pointer-events: auto;
    text-align: center;
}

.lgh-toast-success {
    border-color: rgba(48, 209, 88, 0.45);
    background-color: #132219;
    color: #d7fbe1;
}

.lgh-toast-error {
    border-color: rgba(255, 69, 58, 0.45);
    background-color: #251516;
    color: #ffd9d6;
}

.lgh-toast.visible {
    opacity: 1;
    transform: translateY(0);
}

/* logIn / LogHorizon foundation shell
 * Type: 12 / 14 / 16 / 20 / 28
 * Space: 4 / 8 / 12 / 16 / 24 / 32
 * Surfaces: canvas + two elevations; green is reserved for actions/status.
 *
 * Operator Calm is a dark-only system. The shell therefore defines every
 * colour itself instead of leaning on LuCI theme variables: bootstrap does
 * not declare --border-color-low / --background-color-high, so relying on
 * fallbacks produced dark borders on a light page. Inside .lh-shell the
 * palette is ours regardless of the theme the router runs.
 */
/* Only the actual page container owns the gutter and readable-width cap.
 * Its ancestors must fill the theme's content column: auto cross-axis margins
 * on Argon's column flex item otherwise make #maincontent shrink to its tab. */
#maincontent > .lh-page-container,
.lh-page-container {
    width: calc(100% - 32px) !important;
    max-width: min(1720px, calc(100vw - 32px)) !important;
    min-width: 0 !important;
    flex-basis: auto !important;
    margin-left: auto !important;
    margin-right: auto !important;
    box-sizing: border-box !important;
}

#maincontent.lh-page-maincontent {
    --lh-page-gutter: 32px;
    min-width: 0 !important;
    box-sizing: border-box !important;
}

#maincontent.lh-page-maincontent:not(.lh-page-container),
.lh-page-wrapper {
    width: 100% !important;
    max-width: none !important;
    min-width: 0 !important;
    margin: 0 !important;
    align-self: stretch;
    box-sizing: border-box !important;
}

.main-right.lh-page-host {
    flex: 1 1 auto !important;
    min-width: 0 !important;
    align-items: stretch !important;
    box-sizing: border-box !important;
}

#view.lh-page-view,
#view.lh-page-view > .lh-shell {
    width: 100% !important;
    max-width: 100% !important;
    min-width: 0 !important;
    align-self: stretch;
    box-sizing: border-box;
}

.lh-shell {
    --lh-canvas: #0b0b0c;
    --lh-surface: #141416;
    --lh-surface-hover: #1c1c1f;
    --lh-surface-raised: #1c1c1f;
    --lh-elevated: #26262b;
    --lh-border: rgba(255, 255, 255, 0.09);
    --lh-border-strong: rgba(255, 255, 255, 0.16);
    --lh-ink: #f5f5f7;
    --lh-muted: #a1a1a6;
    --lh-faint: #7f7f84;
    --lh-primary: #0a84ff;
    --lh-primary-hover: #409cff;
    --lh-primary-ink: #ffffff;
    --lh-ok: #30d158;
    --lh-warning: #ff9f0a;
    --lh-danger: #ff453a;
    --lh-radius-sm: 6px;
    --lh-radius-md: 8px;
    --lh-radius-lg: 12px;
    --lh-font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", "Inter", system-ui, sans-serif;
    --lh-font-mono: "SF Mono", ui-monospace, "Cascadia Code", "JetBrains Mono", Consolas, monospace;
    --background-color-high: var(--lh-surface);
    --background-color-medium: var(--lh-surface-raised);
    --background-color-low: var(--lh-border);
    --border-color-high: var(--lh-border-strong);
    --border-color-medium: var(--lh-border);
    --text-color-high: var(--lh-ink);
    --text-color-medium: var(--lh-muted);
    --text-color-low: var(--lh-faint);
    --primary-color-high: var(--lh-primary);
    --primary-color-medium: var(--lh-primary);
    --success-color-medium: var(--lh-ok);
    --warn-color-medium: var(--lh-warning);
    --error-color-medium: var(--lh-danger);
    --link-color: var(--lh-primary-hover);
    --link-color-dark: var(--lh-primary);
    color-scheme: dark;
    box-sizing: border-box;
    width: 100%;
    min-width: 0;
    padding: 8px 28px 24px;
    border: 1px solid var(--lh-border);
    border-radius: var(--lh-radius-lg);
    color: var(--lh-ink);
    background: var(--lh-canvas);
    font-family: var(--lh-font-sans);
    -webkit-font-smoothing: antialiased;
}

/* Only the parts that must be allowed to shrink. A blanket rule here let row
 * buttons collapse narrower than their own labels. */
.lh-shell .lh-brand-header,
.lh-shell .lh-brand-header > *,
.lh-shell .cbi-tabmenu {
    min-width: 0;
}

/* The theme styles the bare <header> element, because that is its own top
 * navigation bar: a grey gradient, a drop shadow, sticky positioning and
 * padding that pins content to a 940px column. Our brand header is a plain
 * element that happens to use the same tag, and inheriting that skin is what
 * made it look like a cut-off box sitting inside the panel. */
.lh-brand-header {
    position: static;
    z-index: auto;
    background: none;
    box-shadow: none;
    color: inherit;
    overflow: visible;
    display: grid;
    grid-template-columns: auto minmax(0, 1fr);
    align-items: end;
    gap: 12px 24px;
    margin: 0 0 20px;
    padding: 16px 0 14px;
    border-bottom: 1px solid var(--lh-border);
}

/* Argon paints a bar over every <header> with a pseudo-element, absolutely
   positioned and given its background with !important:

     header::after { content: ""; position: absolute; height: 2rem;
                     width: 100%; background-color: var(--primary) !important }

   On our brand header that lands squarely on top of the wordmark, which is
   why the name was a barely visible smudge under that theme while the stock
   one showed it fine. The background cannot be overridden, so the pseudo
   element is removed outright. */
.lh-shell .lh-brand-header::before,
.lh-shell .lh-brand-header::after {
    content: none;
}

.lh-brand-header__identity {
    display: flex;
    align-items: baseline;
    gap: 12px;
    min-width: 0;
}

.lh-wordmark {
    color: var(--lh-ink);
    font-size: clamp(28px, 4vw, 42px);
    font-weight: 650;
    letter-spacing: -0.055em;
    line-height: 0.95;
}

.lh-wordmark__in {
    color: var(--lh-primary);
}

.lh-brand-header__edition {
    display: inline-flex;
    align-items: center;
    padding: 3px 9px;
    border-radius: 999px;
    border: 1px solid var(--lh-border);
    background: var(--lh-elevated);
    color: var(--lh-muted);
    font-family: var(--lh-font-mono);
    font-size: 11px;
    font-weight: 600;
    letter-spacing: 0.06em;
    text-transform: uppercase;
}

.lh-brand-header__description {
    margin: 0;
    color: var(--lh-muted);
    font-size: 13px;
    line-height: 1.4;
    text-align: right;
    text-wrap: pretty;
}

/* The map title and description are empty by construction; the rule stays as
 * a guard in case a future LuCI version renders the nodes anyway. */
.lh-shell > .cbi-map > h2,
.lh-shell > .cbi-map > .cbi-map-descr {
    display: none;
}

.lh-shell > .cbi-map,
.lh-shell > .cbi-map > [data-tab-group],
.lh-shell > .cbi-map .cbi-section[data-tab] {
    width: 100%;
    min-width: 0;
    box-sizing: border-box;
}

/* These are application panels, not two-column LuCI label/field rows. */
.lh-shell #cbi-${LOGHORIZON_CBI_PREFIX}-dashboard-_mount_node,
.lh-shell #cbi-${LOGHORIZON_CBI_PREFIX}-monitoring-_mount_node,
.lh-shell #cbi-${LOGHORIZON_CBI_PREFIX}-diagnostic-_mount_node,
.lh-shell #cbi-${LOGHORIZON_CBI_PREFIX}-updates-_mount_node {
    display: block !important;
    width: 100% !important;
    min-width: 0 !important;
    margin: 0 !important;
    padding: 0 !important;
    box-sizing: border-box;
}

.lh-shell [id$="-_mount_node"] > .cbi-value-title {
    display: none !important;
}

.lh-shell [id$="-_mount_node"] > .cbi-value-field {
    display: block !important;
    float: none !important;
    width: 100% !important;
    min-width: 0 !important;
    max-width: 100% !important;
    margin: 0 !important;
    padding: 0 !important;
    box-sizing: border-box;
}

.lh-shell h2,
.lh-shell h3,
.lh-shell h4,
.lh-shell legend,
.lh-shell label,
.lh-shell strong {
    color: var(--lh-ink);
}

.lh-shell .cbi-section-descr,
.lh-shell .cbi-value-description,
.lh-shell .cbi-value-title {
    color: var(--lh-muted);
}

.lh-shell a:not(.btn):not(.cbi-button) {
    color: var(--lh-primary);
}

.lh-shell .cbi-tabmenu {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 4px;
    margin: 12px 0 16px;
    padding: 4px;
    border: 1px solid var(--lh-border);
    border-radius: var(--lh-radius-lg);
    background: var(--lh-surface);
    /* Wrapping instead of scrolling: overflow-x also produced a vertical
     * scrollbar whenever the row was a pixel taller than its box. The theme
     * paints a gradient rule under the tabs, which our own border replaces. */
    background-image: none;
    overflow: visible;
}

/* The theme pins tab items to height 25px, caps them at 48% width and paints
 * a gradient rule at 28px. Our taller tabs did not fit that box, which is what
 * produced the scrollbar, so the whole geometry is replaced rather than nudged. */
.lh-shell .cbi-tabmenu li,
.lh-shell .cbi-tabmenu > li {
    flex: 0 0 auto;
    height: auto;
    max-width: none;
    margin: 0;
    padding: 0;
    border: 0;
    border-radius: var(--lh-radius-md);
    background: transparent;
    overflow: visible;
    line-height: 1;
}

.lh-shell .cbi-tabmenu li a,
.lh-shell .cbi-tabmenu > li > a {
    height: auto;
    min-height: 34px;
    overflow: visible;
    line-height: 1.2;
    box-sizing: border-box;
    display: inline-flex;
    align-items: center;
    padding: 8px 13px;
    border-radius: var(--lh-radius-md);
    color: var(--lh-muted);
    font-size: 13px;
    font-weight: 500;
    text-decoration: none;
    transition: background-color 120ms ease, color 120ms ease;
}

.lh-shell .cbi-tabmenu li a:hover,
.lh-shell .cbi-tabmenu li a:focus-visible {
    color: var(--lh-ink);
    background: var(--lh-surface-hover);
    outline: 0;
}

.lh-shell .cbi-tabmenu li.cbi-tab a,
.lh-shell .cbi-tabmenu li.cbi-tab a:hover {
    color: var(--lh-primary-ink);
    background: var(--lh-primary);
    font-weight: 600;
    outline: 0;
}

.lh-shell .cbi-section,
.lh-shell .cbi-section-node {
    border: 1px solid var(--lh-border);
    border-radius: var(--lh-radius-lg);
    background: var(--lh-surface);
}

.lh-shell table,
.lh-shell .table {
    color: var(--lh-ink);
    background: transparent;
}

.lh-shell th,
.lh-shell td,
.lh-shell .tr,
.lh-shell .th,
.lh-shell .td {
    border-color: var(--lh-border);
}

/* The section list is the main working surface, and its rows were tight
 * enough to be awkward to hit. */
.lh-shell .cbi-section-table .tr,
.lh-shell .table .tr {
    min-height: 44px;
}

.lh-shell .cbi-section-table .td,
.lh-shell .cbi-section-table .th,
.lh-shell .table .td,
.lh-shell .table .th {
    padding: 10px 12px;
    vertical-align: middle;
}

.lh-shell .cbi-section-table .th,
.lh-shell .table .th {
    color: var(--lh-muted);
    font-size: 12px;
    letter-spacing: 0.04em;
    text-transform: uppercase;
}

/* Row actions keep their natural width; the label must never be clipped by a
 * neighbouring button. */
.lh-shell .cbi-section-table .td .btn,
.lh-shell .table .td .btn,
.lh-shell .cbi-section-table .td .cbi-button,
.lh-shell .table .td .cbi-button {
    min-height: 32px;
    flex: 0 0 auto;
    width: auto;
    min-width: max-content;
    margin: 0;
    white-space: nowrap;
}

.lh-shell .cbi-section-table .td.cbi-section-actions,
.lh-shell .table .td.cbi-section-actions {
    flex: 0 0 auto;
    width: auto;
    white-space: nowrap;
    text-align: right;
}

/* One row of actions, never a column: the buttons must stay side by side
 * and keep their labels. */
.lh-shell .cbi-section-actions > * {
    display: flex;
    flex-wrap: nowrap;
    gap: 6px;
    justify-content: flex-end;
    align-items: center;
}

.lh-shell input,
.lh-shell select,
.lh-shell textarea {
    border: 1px solid var(--lh-border-strong);
    border-radius: var(--lh-radius-sm);
    color: var(--lh-ink);
    background: var(--lh-canvas);
}

.lh-shell input::placeholder,
.lh-shell textarea::placeholder {
    color: var(--lh-faint);
}

.lh-shell .lgh_dashboard-page__widgets-section,
.lh-shell .lgh_dashboard-page__outbound-grid {
    gap: 12px;
}

/* The cards sit inside .cbi-section, which already uses --lh-surface. Giving
 * a card the same background makes it disappear, so cards go one step up. */
.lh-shell .lgh_dashboard-page__widgets-section__item,
.lh-shell .lgh_dashboard-page__outbound-section,
.lh-shell .lgh_dashboard-page__subscription-meta,
.lh-shell .lgh_dashboard-page__outbound-grid__item,
.lh-shell .lgh_updates-page__component,
.lh-shell .lgh_diagnostic_alert,
.lh-shell .lgh_diagnostic-page__right-bar__wiki,
.lh-shell .lgh_diagnostic-page__right-bar__actions,
.lh-shell .lgh_diagnostic-page__right-bar__system-info {
    border-width: 1px;
    border-color: var(--lh-border);
    border-radius: var(--lh-radius-lg);
    background: var(--lh-surface-raised);
}

.lh-shell .lgh_updates-page__component {
    padding: 16px;
    transition: border-color 140ms ease;
}

.lh-shell .lgh_updates-page__component:hover {
    border-color: var(--lh-border-strong);
}

.lh-shell .lgh_dashboard-page__widgets-section__item {
    min-height: 92px;
    padding: 16px;
}

.lh-shell .lgh_dashboard-page__widgets-section__item__title,
.lh-shell .lgh_dashboard-page__outbound-section__title-section__title {
    letter-spacing: -0.01em;
}

.lh-shell .lgh_dashboard-page__widgets-section__item__row {
    display: flex;
    justify-content: space-between;
    gap: 12px;
    margin-top: 7px;
}

.lh-shell .lgh_dashboard-page__widgets-section__item__row__key {
    color: var(--lh-muted);
}

.lh-shell .lgh_dashboard-page__widgets-section__item__row__value {
    color: var(--lh-ink);
}

.lh-shell .lgh_dashboard-page__outbound-grid__item__latency--green,
.lh-shell .lgh_dashboard-page__outbound-grid__item--active {
    color: var(--lh-ok);
}

.lh-shell .lgh_dashboard-page__outbound-grid__item--active {
    border-color: var(--lh-ok);
}

.lh-shell .lgh_dashboard-page__outbound-grid__item--selectable:hover {
    border-color: var(--lh-primary);
}

.lh-shell .lgh_dashboard-page__outbound-grid__item__type,
.lh-shell .lgh_dashboard-page__outbound-grid__item__latency--green,
.lh-shell .lgh_dashboard-page__outbound-grid__item__latency--yellow,
.lh-shell .lgh_dashboard-page__outbound-grid__item__latency--red,
.lh-shell .lgh_dashboard-page__subscription-meta__fact-value {
    font-family: var(--lh-font-mono);
    font-size: 12px;
}

.lh-shell .btn,
.lh-shell .cbi-button {
    border: 1px solid var(--lh-border-strong);
    border-radius: var(--lh-radius-sm);
    color: var(--lh-ink);
    background: var(--lh-surface-raised);
    font-weight: 500;
    transition: border-color 120ms ease, background-color 120ms ease, color 120ms ease;
}

.lh-shell .btn:hover:not(:disabled),
.lh-shell .cbi-button:hover:not(:disabled) {
    background: var(--lh-elevated);
    border-color: var(--lh-border-strong);
}

.lh-shell .btn:focus-visible,
.lh-shell .cbi-button:focus-visible,
.lh-shell input:focus-visible,
.lh-shell select:focus-visible,
.lh-shell textarea:focus-visible {
    outline: 2px solid var(--lh-primary);
    outline-offset: 2px;
}

.lh-shell .cbi-button-positive,
.lh-shell .cbi-button-add,
.lh-shell .cbi-button-apply,
.lh-shell .cbi-button-save {
    border-color: var(--lh-primary);
    color: var(--lh-primary-ink);
    background: var(--lh-primary);
}

.lh-shell .cbi-button-positive:hover:not(:disabled),
.lh-shell .cbi-button-add:hover:not(:disabled),
.lh-shell .cbi-button-apply:hover:not(:disabled),
.lh-shell .cbi-button-save:hover:not(:disabled) {
    border-color: var(--lh-primary-hover);
    background: var(--lh-primary-hover);
    color: var(--lh-primary-ink);
}

/* A theme may claim the danger buttons with !important, as Argon does:

     .cbi-button-remove { background-color: darkorange !important }

   Our colour is the more specific selector and won, its background did not,
   and the result was red lettering on orange that could not be read at all.
   An override that only half lands is worse than none, so all three
   declarations carry the same weight. */
.lh-shell .cbi-button-negative,
.lh-shell .cbi-button-remove,
.lh-shell .cbi-button-reset {
    border: 1px solid var(--lh-danger) !important;
    color: var(--lh-danger) !important;
    background: transparent !important;
}

.lh-shell .cbi-button-negative:hover:not(:disabled),
.lh-shell .cbi-button-remove:hover:not(:disabled),
.lh-shell .cbi-button-reset:hover:not(:disabled) {
    background: rgba(255, 69, 58, 0.12) !important;
}

/* Notifications render outside the shell, so these rules are unscoped and
   matched by the classes our own calls pass to ui.addNotification.

   Argon's dark theme gives an error notification a brown background but never
   sets a text colour for the body, so the message came out dark on dark and
   could not be read at all - on the one kind of message that most needs
   reading. Rather than guess what each theme defines, both halves are set
   here. The background carries !important because the theme sets its own the
   same way. */
.alert-message.lgh-log-error-notification,
.alert-message.lgh-component-update-notification,
.alert-message.lgh-capability-error-notification {
    background: #18181b !important;
    color: #f5f5f7;
    border: 1px solid rgba(255, 69, 58, 0.45);
    border-radius: 10px;
}

.alert-message.lgh-component-update-notification {
    border-color: rgba(255, 159, 10, 0.45);
}

.alert-message.lgh-log-error-notification *,
.alert-message.lgh-component-update-notification *,
.alert-message.lgh-capability-error-notification * {
    color: inherit;
}

.alert-message.lgh-log-error-notification h4,
.alert-message.lgh-capability-error-notification h4 {
    background: none;
    color: #ff6961;
}

.alert-message.lgh-component-update-notification h4 {
    background: none;
    color: #ff9f0a;
}

.alert-message.lgh-log-error-notification .btn,
.alert-message.lgh-component-update-notification .btn,
.alert-message.lgh-capability-error-notification .btn {
    color: #f5f5f7;
    background: rgba(255, 255, 255, 0.08);
    border: 1px solid rgba(255, 255, 255, 0.18);
    border-radius: 6px;
}

@media (prefers-reduced-motion: reduce) {
    .lh-shell *,
    .lh-shell *::before,
    .lh-shell *::after {
        transition-duration: 0.01ms !important;
        animation-duration: 0.01ms !important;
    }
}

/* A control whose combination cannot work stays visible but inert, so the
   reason sits next to it instead of the option quietly disappearing. Modals
   render outside the shell, so these rules are deliberately unscoped. */
.lgh-conflict-blocked {
    opacity: 0.45;
    filter: grayscale(1);
    pointer-events: none;
}

.lgh-conflict-note {
    margin-top: 4px;
    font-size: 12px;
    line-height: 1.45;
    color: #ff8f8f;
}

/* LuCI renders GridSection editors outside .lh-shell. Vendor themes commonly
 * leave the label column narrow while stretching the modal to the viewport,
 * producing a cramped form beside a large empty area. Give rule editors a
 * stable readable measure and make every field consume the available column. */
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal {
    width: min(1180px, calc(100vw - 32px)) !important;
    max-width: min(1180px, calc(100vw - 32px)) !important;
    box-sizing: border-box !important;
}

body.modal-overlay-active > #modal_overlay > .modal.cbi-modal > h4 {
    display: block !important;
    visibility: visible !important;
    min-height: 1.5em;
    margin: 0 0 12px !important;
    color: var(--lh-ink, inherit) !important;
    opacity: 1 !important;
    overflow: visible !important;
    white-space: normal !important;
}

body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value:not(.hidden) {
    display: grid !important;
    grid-template-columns: minmax(180px, 240px) minmax(0, 1fr);
    align-items: start;
    column-gap: 20px;
    box-sizing: border-box;
}

body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-title,
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-field {
    float: none !important;
    width: auto !important;
    max-width: none !important;
    box-sizing: border-box !important;
}

body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-field input:not([type="checkbox"]):not([type="radio"]),
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-field select,
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-field textarea {
    max-width: 100%;
    box-sizing: border-box;
}

@media (max-width: 700px) {
    #maincontent.lh-page-maincontent {
        --lh-page-gutter: 16px;
    }

    #maincontent > .lh-page-container,
    .lh-page-container {
        width: calc(100% - 16px) !important;
        max-width: min(1720px, calc(100vw - 16px)) !important;
    }

    .lh-shell {
        padding: 4px 12px 16px;
    }

    .lh-brand-header {
        grid-template-columns: 1fr;
        align-items: start;
    }

    .lh-brand-header__description {
        text-align: left;
    }

    .lh-shell .cbi-tabmenu li a {
        min-height: 44px;
    }

    .lh-shell .cbi-section {
        overflow-x: auto;
        -webkit-overflow-scrolling: touch;
    }

    .lh-shell .cbi-section-table .td.cbi-section-actions,
    .lh-shell .table .td.cbi-section-actions {
        white-space: normal;
    }

    .lh-shell .cbi-section-actions > * {
        flex-wrap: wrap;
    }

    body.modal-overlay-active > #modal_overlay > .modal.cbi-modal {
        width: calc(100vw - 12px) !important;
        max-width: calc(100vw - 12px) !important;
        margin: 6px !important;
        padding: 12px !important;
    }

    body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value:not(.hidden) {
        display: grid !important;
        grid-template-columns: minmax(0, 1fr);
        row-gap: 6px;
        padding: 10px 0 !important;
    }

    body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-title {
        display: block !important;
        visibility: visible !important;
        min-height: 1.3em;
        color: var(--lh-ink, inherit) !important;
        opacity: 1 !important;
        text-align: left !important;
        white-space: normal !important;
    }

    body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-field,
    body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-field > * {
        min-width: 0;
        max-width: 100%;
    }
}
`;
