// language=CSS
import { LOGHORIZON_UCI_PACKAGE as LOGHORIZON_CBI_PREFIX } from '../../../constants';

export const styles = `
#cbi-${LOGHORIZON_CBI_PREFIX}-updates-_mount_node > div {
    width: 100%;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-updates > h3 {
    display: none;
}

.lgh_updates-page {
    width: 100%;
    min-width: 0;
    box-sizing: border-box;
}

/* Grid tracks of 1fr always fill the row, whatever the theme wraps this in.
   The previous flex row sized its columns from their content, so a theme that
   laid the surrounding CBI row out differently left the cards huddled against
   the left edge with most of the width unused. auto-fit drops to a single
   column on a narrow screen without a breakpoint of its own. */
.lgh_updates-page__components {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(320px, 100%), 1fr));
    align-items: start;
    gap: 16px;
    width: 100%;
    min-width: 0;
}

.lgh_updates-page__components-column {
    display: flex;
    flex-direction: column;
    gap: 16px;
    min-width: 0;
}

.lgh_updates-page__component {
    border: 1px solid var(--lh-border, var(--background-color-low, rgba(255, 255, 255, 0.09)));
    border-radius: var(--lh-radius-lg, 12px);
    padding: 16px;
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-width: 0;
}

.lgh_updates-page__component__header {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    flex-wrap: wrap;
    gap: 8px;
    border-bottom: 1px solid var(--lh-border, var(--background-color-low, rgba(255, 255, 255, 0.09)));
    padding-bottom: 10px;
    margin-bottom: 0;
}

.lgh_updates-page__component__title {
    color: var(--text-color-high, var(--lh-ink, inherit));
    font-size: 15px;
    font-weight: 600;
    line-height: 1.3;
}

.lgh_updates-page__component__header-version {
    color: var(--text-color-medium, var(--lh-muted, #a1a1a6));
    font-family: var(--lh-font-mono, ui-monospace, monospace);
    font-variant-numeric: tabular-nums;
    font-size: 12px;
    font-weight: 500;
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_updates-page__component__details {
    display: flex;
    flex-direction: column;
    gap: 6px;
}

.lgh_updates-page__component__info-row {
    display: flex;
    justify-content: flex-start;
    align-items: center;
    min-height: 24px;
    gap: 8px;
    flex-wrap: wrap;
    min-width: 0;
    white-space: normal;
}

.lgh_updates-page__component__info-label {
    color: var(--text-color-medium, var(--lh-muted, #9fb0b4));
    font-size: 12px;
}

.lgh_updates-page__component__info-value {
    color: var(--text-color-high, var(--lh-ink, inherit));
    font-weight: 500;
    font-size: 13px;
    text-align: left;
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_updates-page__component__info-value--latest {
    flex-wrap: wrap;
    justify-content: flex-start;
}

.lgh_updates-page__component__release-version-link {
    color: var(--link-color, #3498db) !important;
    text-decoration: underline;
    font-weight: bold;
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_updates-page__component__release-version-link:hover {
    color: var(--link-color-dark, #2980b9) !important;
}

.lgh_updates-page__component__actions {
    display: flex;
    flex-direction: column;
    gap: 10px;
    margin-top: auto;
}

.lgh_updates-page__component__actions--with-details {
    border-top: 1px var(--background-color-low, var(--lh-border, rgba(135, 154, 158, 0.45))) solid;
    padding-top: 10px;
}

.lgh_updates-page__component__actions-main {
    display: flex;
    justify-content: flex-start;
    align-items: center;
    flex-wrap: wrap;
    min-width: 0;
    gap: 6px;
}

.lgh_updates-page__component__variants {
    display: flex;
    flex-direction: column;
    gap: 6px;
    margin-top: 4px;
}

.lgh_updates-page__component__variants-title {
    font-size: 11px;
    font-weight: bold;
    color: var(--text-color-medium, var(--lh-muted, #9fb0b4));
}

.lgh_updates-page__component__variants-buttons {
    display: flex;
    flex-wrap: wrap;
    min-width: 0;
    gap: 6px;
}

.lgh_updates-page__component__actions-main > .btn,
.lgh_updates-page__component__variants-buttons > .btn {
    max-width: 100%;
    min-width: 0;
    white-space: normal;
    overflow-wrap: anywhere;
}

.lgh_updates-page__component__versions-toggle--open {
    border-color: var(--lh-primary, #a8c7fa) !important;
    background: var(--lh-active-pill, #004a77) !important;
    color: var(--lh-active-ink, #c2e7ff) !important;
}

.lgh_updates-page__component__versions {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding-top: 12px;
    border-top: 1px solid var(--lh-border, rgba(255, 255, 255, 0.08));
    min-width: 0;
}

.lgh_updates-page__component__version-variants {
    display: inline-flex;
    flex-wrap: wrap;
    gap: 4px;
    padding: 4px;
    border-radius: 999px;
    border: 1px solid var(--lh-border, rgba(255, 255, 255, 0.08));
    background: var(--lh-canvas, #131314);
    width: fit-content;
    max-width: 100%;
}

.lgh_updates-page__component__version-pill {
    appearance: none;
    border: 1px solid transparent;
    border-radius: 999px;
    background: transparent;
    color: var(--lh-muted, #c4c7c5);
    font-size: 12px;
    font-weight: 500;
    padding: 5px 12px;
    cursor: pointer;
    transition: background-color 140ms ease, color 140ms ease;
}

.lgh_updates-page__component__version-pill:hover:not(:disabled) {
    color: var(--lh-ink, #e3e3e3);
    background: var(--lh-surface-hover, #282a2c);
}

.lgh_updates-page__component__version-pill--active {
    background: var(--lh-active-pill, #004a77);
    border-color: transparent;
    color: var(--lh-active-ink, #c2e7ff);
    font-weight: 600;
}

.lgh_updates-page__component__version-controls {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    min-width: 0;
}

.lgh_updates-page__component__version-select {
    flex: 1 1 200px;
    min-width: 0;
    max-width: 100%;
    min-height: 38px;
    padding: 6px 12px;
    border-radius: 12px;
    border: 1px solid var(--lh-border-strong, rgba(255, 255, 255, 0.15));
    background: var(--lh-canvas, #131314);
    color: var(--lh-ink, #e3e3e3);
    font-family: var(--lh-font-mono, ui-monospace, monospace);
    font-variant-numeric: tabular-nums;
    font-size: 12px;
    box-sizing: border-box;
}

.lgh_updates-page__component__version-rollback {
    border-color: var(--lh-warning, #fdd663) !important;
    color: var(--lh-warning, #fdd663) !important;
    background: rgba(253, 214, 99, 0.1) !important;
}

.lgh_updates-page__component__version-rollback:hover:not(:disabled) {
    background: rgba(253, 214, 99, 0.18) !important;
}

.lgh_updates-page__component__version-refresh {
    min-width: 36px;
    padding-left: 8px !important;
    padding-right: 8px !important;
}

.lgh_updates-page__component__version-meta {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px 12px;
    font-size: 12px;
    min-width: 0;
}

.lgh_updates-page__component__version-note {
    color: var(--lh-muted, #a1a1a6);
    font-size: 12px;
}

.lgh_updates-page__component__version-warn {
    color: var(--lh-warning, #ff9f0a);
    font-size: 12px;
}

.lgh_updates-page__component__version-error {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    color: var(--lh-danger, #ff453a);
    font-size: 12px;
}
`;
