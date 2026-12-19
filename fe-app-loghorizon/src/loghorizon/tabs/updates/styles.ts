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
    grid-template-columns: repeat(auto-fit, minmax(min(300px, 100%), 1fr));
    align-items: start;
    gap: 12px;
    width: 100%;
    min-width: 0;
}

.lgh_updates-page__components-column {
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-width: 0;
}

.lgh_updates-page__component {
    border: 2px var(--background-color-low, var(--lh-border, rgba(135, 154, 158, 0.45))) solid;
    border-radius: 4px;
    padding: 10px;
    display: flex;
    flex-direction: column;
    gap: 10px;
    min-width: 0;
}

.lgh_updates-page__component__header {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
    border-bottom: 1px var(--background-color-low, var(--lh-border, rgba(135, 154, 158, 0.45))) solid;
    padding-bottom: 8px;
    margin-bottom: 2px;
}

.lgh_updates-page__component__title {
    color: var(--text-color-high, var(--lh-ink, inherit));
    font-size: 16px;
    font-weight: bold;
    line-height: 1.2;
}

.lgh_updates-page__component__header-version {
    color: var(--text-color-medium, var(--lh-muted, #9fb0b4));
    font-size: 13px;
    font-weight: normal;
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
`;
