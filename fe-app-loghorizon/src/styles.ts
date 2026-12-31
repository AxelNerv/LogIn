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
    padding: 12px 18px;
    border-radius: 16px;
    border: 1px solid rgba(255, 255, 255, 0.12);
    background-color: #282a2c;
    color: #e3e3e3;
    font-size: 13px;
    font-weight: 500;
    box-shadow: 0 8px 28px rgba(0, 0, 0, 0.48);
    width: 100%;
    min-width: 0;
    box-sizing: border-box;
    flex: 0 0 auto;
    overflow-wrap: anywhere;
    pointer-events: auto;
    text-align: center;
}

.lgh-toast-success {
    border-color: rgba(129, 201, 149, 0.42);
    background-color: #18291f;
    color: #ceead6;
}

.lgh-toast-error {
    border-color: rgba(242, 139, 130, 0.42);
    background-color: #2d1b1c;
    color: #fad2cf;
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
    --lh-canvas: #131314;
    --lh-surface: #1e1f20;
    --lh-surface-hover: #282a2c;
    --lh-surface-raised: #282a2c;
    --lh-elevated: #333537;
    --lh-active-pill: #004a77;
    --lh-active-ink: #c2e7ff;
    --lh-border: rgba(255, 255, 255, 0.08);
    --lh-border-strong: rgba(255, 255, 255, 0.15);
    --lh-ink: #e3e3e3;
    --lh-muted: #c4c7c5;
    --lh-faint: #8e918f;
    --lh-primary: #a8c7fa;
    --lh-primary-fill: #0b57d0;
    --lh-primary-hover: #1b6ef3;
    --lh-primary-ink: #ffffff;
    --lh-ok: #81c995;
    --lh-warning: #fdd663;
    --lh-danger: #f28b82;
    --lh-radius-sm: 10px;
    --lh-radius-md: 14px;
    --lh-radius-lg: 20px;
    --lh-radius-pill: 999px;
    --lh-font-sans: "Google Sans", "Product Sans", "Segoe UI Variable", "Segoe UI", -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
    --lh-font-mono: "JetBrains Mono", "Cascadia Code", "SF Mono", ui-monospace, Consolas, monospace;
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
    --link-color: var(--lh-primary);
    --link-color-dark: var(--lh-primary-hover);
    color-scheme: dark;
    position: relative;
    box-sizing: border-box;
    width: 100%;
    min-width: 0;
    padding: 16px 24px 26px;
    border: 1px solid var(--lh-border);
    border-radius: 24px;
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
    background: var(--lh-surface);
    box-shadow: none;
    color: inherit;
    overflow: visible;
    display: grid;
    grid-template-columns: auto minmax(0, 1fr);
    align-items: center;
    gap: 12px 20px;
    margin: 0 0 18px;
    padding: 12px 224px 12px 18px;
    border: 1px solid var(--lh-border);
    border-radius: var(--lh-radius-lg);
}

.lh-shell > .lc-mode {
    position: absolute;
    top: 26px;
    right: 40px;
    z-index: 2;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-height: 36px;
    margin: 0;
    padding: 0 16px;
    border: 1px solid var(--lh-border-strong);
    border-radius: var(--lh-radius-pill);
    background: var(--lh-surface-raised);
    color: var(--lh-ink);
    font-size: 13px;
    font-weight: 500;
    text-decoration: none;
    white-space: nowrap;
    transition: background-color 140ms ease, border-color 140ms ease, color 140ms ease;
}

.lh-shell > .lc-mode:hover {
    background: var(--lh-active-pill);
    border-color: rgba(194, 231, 255, 0.28);
    color: var(--lh-active-ink);
    text-decoration: none;
}

@media (max-width: 900px) {
    .lh-brand-header {
        grid-template-columns: 1fr;
        align-items: start;
        padding: 12px 16px;
    }

    .lh-shell > .lc-mode {
        position: static;
        margin: -6px 0 14px;
    }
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
    align-items: center;
    gap: 10px;
    min-width: 0;
}

.lh-brand-header__spark {
    width: 22px;
    height: 22px;
    flex: 0 0 auto;
    display: block;
}

.lh-brand-header__actions {
    display: flex;
    align-items: center;
    justify-content: flex-end;
    gap: 8px;
}

.lh-wordmark {
    color: var(--lh-ink);
    font-size: clamp(22px, 2.4vw, 28px);
    font-weight: 600;
    letter-spacing: -0.04em;
    line-height: 1;
}

.lh-wordmark__in {
    background: linear-gradient(135deg, #669df6 0%, #a8c7fa 55%, #c58af9 100%);
    -webkit-background-clip: text;
    background-clip: text;
    color: var(--lh-primary);
    -webkit-text-fill-color: transparent;
}

.lh-brand-header__edition {
    display: inline-flex;
    align-items: center;
    padding: 3px 10px;
    border-radius: 999px;
    border: 1px solid var(--lh-border);
    background: var(--lh-surface-raised);
    color: var(--lh-muted);
    font-family: var(--lh-font-mono);
    font-size: 11px;
    font-weight: 500;
    letter-spacing: 0.04em;
    text-transform: uppercase;
}

.lh-brand-header__description {
    margin: 0;
    color: var(--lh-muted);
    font-size: 13px;
    line-height: 1.4;
    text-align: left;
    text-wrap: pretty;
}

.lh-shell .lc-mode {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-height: 36px;
    padding: 0 16px;
    border: 1px solid var(--lh-border-strong);
    border-radius: var(--lh-radius-pill);
    background: var(--lh-surface-raised);
    color: var(--lh-ink);
    font-size: 13px;
    font-weight: 500;
    text-decoration: none;
    white-space: nowrap;
    transition: background-color 140ms ease, border-color 140ms ease;
}

.lh-shell .lc-mode:hover {
    background: var(--lh-elevated);
    border-color: var(--lh-primary);
    color: var(--lh-ink);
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
    margin: 0 0 16px;
    padding: 6px;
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
    border-radius: var(--lh-radius-pill);
    background: transparent;
    overflow: visible;
    line-height: 1;
}

.lh-shell .cbi-tabmenu li.cbi-tab-disabled > a,
.lh-shell .cbi-tabmenu li a,
.lh-shell .cbi-tabmenu > li > a {
    height: auto;
    min-height: 36px;
    overflow: visible;
    line-height: 1.25;
    box-sizing: border-box;
    display: inline-flex;
    align-items: center;
    padding: 8px 15px;
    border-radius: var(--lh-radius-pill);
    color: var(--lh-muted) !important;
    background: transparent !important;
    font-size: 13px;
    font-weight: 500;
    text-decoration: none;
    transition: background-color 140ms ease, color 140ms ease;
}

.lh-shell .cbi-tabmenu li a:hover,
.lh-shell .cbi-tabmenu li a:focus-visible {
    color: var(--lh-ink) !important;
    background: var(--lh-surface-hover) !important;
    outline: 0;
}

.lh-shell .cbi-tabmenu li.cbi-tab a,
.lh-shell .cbi-tabmenu li.cbi-tab a:hover {
    color: var(--lh-active-ink) !important;
    background: var(--lh-active-pill) !important;
    font-weight: 600;
    outline: 0;
}

@media (min-width: 1180px) {
    .lh-shell .lh-tachyon-grid {
        display: grid !important;
        grid-template-columns: 224px minmax(0, 1fr);
        column-gap: 18px;
        align-items: start;
        width: 100%;
    }

    .lh-shell .lh-tachyon-grid > .cbi-tabmenu {
        grid-column: 1;
        grid-row: 1 / -1;
        flex-direction: column;
        align-items: stretch;
        position: sticky;
        top: 14px;
        margin: 0;
        padding: 10px;
        gap: 3px;
    }

    .lh-shell .lh-tachyon-grid > .cbi-tabmenu > li {
        width: 100%;
    }

    .lh-shell .lh-tachyon-grid > .cbi-tabmenu > li > a {
        width: 100%;
        justify-content: flex-start;
        padding: 10px 16px;
    }

    .lh-shell .lh-tachyon-grid > .cbi-section,
    .lh-shell .lh-tachyon-grid > [data-tab] {
        grid-column: 2;
        min-width: 0;
    }
}

.lh-shell .cbi-section,
.lh-shell .cbi-section-node {
    border: 1px solid var(--lh-border);
    border-radius: var(--lh-radius-lg);
    background: var(--lh-surface);
}

.lh-action-cell {
    display: inline-flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
}

.lh-dpi-auto-badge {
    display: inline-flex;
    align-items: center;
    padding: 2px 9px;
    border-radius: 999px;
    border: 1px solid rgba(168, 199, 250, 0.35);
    background: rgba(0, 74, 119, 0.65);
    color: var(--lh-active-ink, #c2e7ff);
    font-size: 11px;
    font-weight: 600;
    line-height: 1.4;
    white-space: nowrap;
}

.lh-dpi-auto-box {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding: 12px 14px;
    border-radius: 14px;
    border: 1px solid rgba(255, 255, 255, 0.12);
    background: #282a2c;
    color: #e3e3e3;
}

.lh-dpi-auto-note {
    font-size: 13px;
    color: #c4c7c5;
}

.lh-dpi-auto-note strong {
    color: #e3e3e3;
}

.lh-dpi-auto-actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
}

.lh-shell table,
.lh-shell .table {
    color: var(--lh-ink);
    background: transparent;
}

.lh-shell .cbi-rowstyle-1 {
    background: transparent !important;
    color: var(--lh-ink) !important;
}

.lh-shell .cbi-rowstyle-2 {
    background: rgba(255, 255, 255, 0.025) !important;
    color: var(--lh-ink) !important;
}

.lh-shell .cbi-section-table .tr:not(.table-titles):hover,
.lh-shell .table .tr:not(.table-titles):hover {
    background: rgba(255, 255, 255, 0.05) !important;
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
    background: transparent !important;
    box-shadow: none !important;
}

.lh-shell .table .td:first-child,
.lh-shell .table .th:first-child,
.lh-shell .cbi-section-table .td:first-child,
.lh-shell .cbi-section-table .th:first-child {
    background: transparent !important;
    box-shadow: none !important;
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
    border: 1px solid var(--lh-border-strong) !important;
    border-radius: var(--lh-radius-sm);
    color: var(--lh-ink) !important;
    background: var(--lh-canvas) !important;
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
    border-radius: var(--lh-radius-pill);
    color: var(--lh-ink);
    background: var(--lh-surface-raised);
    font-weight: 500;
    transition: border-color 140ms ease, background-color 140ms ease, color 140ms ease;
}

.lh-shell .btn:hover:not(:disabled),
.lh-shell .cbi-button:hover:not(:disabled) {
    background: var(--lh-elevated);
    border-color: var(--lh-primary);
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
    border-color: var(--lh-primary-fill) !important;
    color: var(--lh-primary-ink) !important;
    background: var(--lh-primary-fill) !important;
}

.lh-shell .cbi-button-positive:hover:not(:disabled),
.lh-shell .cbi-button-add:hover:not(:disabled),
.lh-shell .cbi-button-apply:hover:not(:disabled),
.lh-shell .cbi-button-save:hover:not(:disabled) {
    border-color: var(--lh-primary-hover) !important;
    background: var(--lh-primary-hover) !important;
    color: var(--lh-primary-ink) !important;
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
    background: rgba(242, 139, 130, 0.14) !important;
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
    background: #1e1f20 !important;
    color: #e3e3e3;
    border: 1px solid rgba(242, 139, 130, 0.42);
    border-radius: 16px;
}

.alert-message.lgh-component-update-notification {
    border-color: rgba(253, 214, 99, 0.42);
}

.alert-message.lgh-log-error-notification *,
.alert-message.lgh-component-update-notification *,
.alert-message.lgh-capability-error-notification * {
    color: inherit;
}

.alert-message.lgh-log-error-notification h4,
.alert-message.lgh-capability-error-notification h4 {
    background: none;
    color: #f28b82;
}

.alert-message.lgh-component-update-notification h4 {
    background: none;
    color: #fdd663;
}

.alert-message.lgh-log-error-notification .btn,
.alert-message.lgh-component-update-notification .btn,
.alert-message.lgh-capability-error-notification .btn {
    color: #e3e3e3;
    background: rgba(255, 255, 255, 0.08);
    border: 1px solid rgba(255, 255, 255, 0.16);
    border-radius: 999px;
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
    background: #1e1f20 !important;
    color: #e3e3e3 !important;
    border: 1px solid rgba(255, 255, 255, 0.12) !important;
    border-radius: 20px !important;
    box-shadow: 0 24px 64px rgba(0, 0, 0, 0.56) !important;
}

body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-title,
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal .cbi-value-description {
    color: #c4c7c5 !important;
}

body.modal-overlay-active > #modal_overlay > .modal.cbi-modal input:not([type="checkbox"]):not([type="radio"]),
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal select,
body.modal-overlay-active > #modal_overlay > .modal.cbi-modal textarea {
    background: #131314 !important;
    color: #e3e3e3 !important;
    border: 1px solid rgba(255, 255, 255, 0.16) !important;
    border-radius: 10px;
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
        padding: 12px 14px;
    }

    .lh-shell > .lc-mode {
        position: static;
        margin: -6px 0 12px;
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

.lh-compact-note {
    margin: 2px 0;
    border: 1px solid var(--lh-border, rgba(255, 255, 255, 0.1));
    border-radius: 10px;
    padding: 4px 10px;
    background: var(--lh-surface-raised, rgba(255, 255, 255, 0.03));
    font-size: 12.5px;
    color: var(--lh-muted, #c4c7c5);
}

.lh-compact-note > summary {
    cursor: pointer;
    font-weight: 500;
    color: var(--lh-ink, #e3e3e3);
    padding: 4px 0;
}

.lh-compact-note__body {
    padding: 4px 0 6px;
    line-height: 1.45;
    color: var(--lh-muted, #c4c7c5);
}
`;
