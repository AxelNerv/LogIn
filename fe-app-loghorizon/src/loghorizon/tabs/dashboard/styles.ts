// language=CSS
import { LOGHORIZON_UCI_PACKAGE as LOGHORIZON_CBI_PREFIX } from '../../../constants';

export const styles = `
@font-face {
    font-family: "Twemoji Country Flags";
    src: url("/luci-static/resources/view/loghorizon/fonts/TwemojiCountryFlags.woff2") format("woff2");
    font-display: swap;
    font-style: normal;
    font-weight: normal;
    unicode-range: U+1F1E6-1F1FF, U+1F3F4, U+E0062-E0063, U+E0065, U+E0067, U+E006C, U+E006E, U+E0073-E0074, U+E0077, U+E007F;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-dashboard-_mount_node > .cbi-value-title {
    display: none;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-dashboard-_mount_node > .cbi-value-field {
    margin-left: 0;
    width: 100%;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-dashboard-_mount_node > div {
    width: 100%;
}

#cbi-${LOGHORIZON_CBI_PREFIX}-dashboard > h3 {
    display: none;
}

.lgh_dashboard-page {
    width: 100%;
    min-width: 0;
    box-sizing: border-box;
    --dashboard-grid-columns: 4;
}

.lgh_dashboard-page__content,
.lgh_dashboard-page__widgets-section,
.lgh_dashboard-page__outbound-section,
.lgh_dashboard-page__outbound-grid,
.lgh_dashboard-page__subscription-meta {
    min-width: 0;
    box-sizing: border-box;
}

.lgh_dashboard-page__service-stopped {
    display: none;
    width: 100%;
    min-height: 180px;
    margin-top: 10px;
    align-items: center;
    justify-content: center;
    padding: 20px;
    box-sizing: border-box;
    border: 1px dashed var(--border-color-high, #555);
    border-radius: 6px;
    color: var(--text-color-medium, #888);
    background: transparent;
    font-family: inherit;
    font-size: inherit;
    font-weight: inherit;
    line-height: inherit;
    font-style: italic;
    text-align: center;
}

.lgh_dashboard-page--service-stopped {
    display: grid;
    grid-template-columns: repeat(var(--dashboard-grid-columns), minmax(0, 1fr));
    gap: 10px;
}

.lgh_dashboard-page--service-stopped .lgh_dashboard-page__service-stopped {
    display: flex;
    grid-column: 1 / -1;
}

.lgh_dashboard-page--service-stopped .lgh_dashboard-page__content {
    display: none;
}

@media (max-width: 900px) {
    .lgh_dashboard-page {
        --dashboard-grid-columns: 2;
    }
}

@media (max-width: 560px) {
    .lgh_dashboard-page {
        --dashboard-grid-columns: 1;
    }
}

.lgh_dashboard-page__widgets-section {
    margin-top: 10px;
    display: grid;
    grid-template-columns: repeat(var(--dashboard-grid-columns), minmax(0, 1fr));
    grid-gap: 10px;
}

.lgh_dashboard-page__widgets-section__item {
    border: 1px solid var(--lh-border, var(--background-color-low, rgba(255, 255, 255, 0.09)));
    border-radius: var(--lh-radius-lg, 20px);
    padding: 16px;
    min-width: 0;
}


#dashboard-trends {
    margin-top: 12px;
}
#dashboard-trends > small {
    color: var(--text-color-medium, inherit);
}
.lgh-trend {
    min-width: 0;
    padding: 6px 10px 8px;
    border-bottom: 1px solid var(--background-color-low, lightgray);
}
.lgh-trend > div {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    align-items: baseline;
    gap: 2px 6px;
    font-variant-numeric: tabular-nums;
    font-size: 13px;
}
.lgh-trend svg {
    display: block;
    margin-top: 6px;
    width: 100%;
    height: 32px;
    color: var(--primary-color-high, #3089ce);
}
.lgh-trend--up svg { color: var(--success-color-medium, #25957b); }
.lgh-trend--latency svg { color: var(--warn-color-medium, #bf862e); }
.lgh-trend--failures svg { color: var(--error-color-medium, #c55b55); }


.lgh_dashboard-page__widgets-section__item__row {
    min-width: 0;
}

.lgh_dashboard-page__widgets-section__item__row--success .lgh_dashboard-page__widgets-section__item__row__value {
    color: var(--success-color-medium, green);
}

.lgh_dashboard-page__widgets-section__item__row--error .lgh_dashboard-page__widgets-section__item__row__value {
    color: var(--error-color-medium, red);
}

.lgh_dashboard-page__widgets-section__item__row__key,
.lgh_dashboard-page__widgets-section__item__row__value {
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__widgets-section__item__row__value,
.lgh_dashboard-page__subscription-meta__fact-value,
.lgh_dashboard-page__outbound-grid__item__footer > div,
.lgh_dashboard-page__urltest-details__row-meta {
    font-variant-numeric: tabular-nums;
}

.lgh_dashboard-page__outbound-section {
    margin-top: 12px;
    border: 1px solid var(--lh-border, var(--background-color-low, rgba(255, 255, 255, 0.09)));
    border-radius: var(--lh-radius-lg, 20px);
    padding: 16px;
}

.lgh_dashboard-page__outbound-section__title-section {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px 10px;
    min-width: 0;
}

.lgh_dashboard-page__outbound-section__title-section__title {
    color: var(--text-color-high);
    font-weight: 700;
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__outbound-section__title-section__actions {
    display: flex;
    align-items: center;
    justify-content: flex-end;
    gap: 6px;
    flex: 0 0 auto;
}

.lgh_dashboard-page .btn.lgh_dashboard-page__outbound-section__subscription-update {
    min-width: 130px;
    min-height: 28px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
}

.lgh_dashboard-page__outbound-section__subscription-update svg {
    width: 15px;
    height: 15px;
    display: block;
    flex: 0 0 auto;
}

.lgh_dashboard-page__outbound-section__subscription-update[disabled] {
    cursor: not-allowed;
    opacity: 0.65;
}

.lgh_dashboard-page .btn.dashboard-sections-grid-item-test-latency {
    min-width: 99px;
    min-height: 28px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
}

.lgh_dashboard-page .btn.dashboard-sections-grid-item-test-latency svg {
    width: 15px;
    height: 15px;
    display: block;
    flex: 0 0 auto;
}

.lgh_dashboard-page .btn.dashboard-sections-grid-item-test-latency[disabled] {
    cursor: not-allowed;
    opacity: 0.65;
}

.lgh_dashboard-page__outbound-grid {
    margin-top: 5px;
    display: grid;
    grid-template-columns: repeat(var(--dashboard-grid-columns), minmax(0, 1fr));
    grid-gap: 10px;
}

.lgh_dashboard-page__subscription-meta {
    --subscription-meta-action-size: 28px;
    --subscription-meta-action-gap: 6px;
    grid-column: 1 / -1;
    border: 1px solid var(--lh-border, var(--background-color-low, rgba(255, 255, 255, 0.09)));
    border-radius: var(--lh-radius-md, 8px);
    padding: 10px 12px;
    background: var(--background-color-high, transparent);
}

.lgh_dashboard-page__subscription-meta__main {
    display: flex;
    align-items: center;
    gap: 6px 10px;
    min-width: 0;
}

.lgh_dashboard-page__subscription-meta__heading {
    flex: 0 0 auto;
    color: var(--text-color-high);
    font-weight: 700;
    line-height: 1.25;
    white-space: nowrap;
}

.lgh_dashboard-page__subscription-meta__title {
    flex: 0 1 auto;
    width: max-content;
    max-width: min(28ch, 30%);
    min-width: 0;
    color: var(--text-color-high);
    font-weight: 700;
    line-height: 1.25;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__subscription-meta__facts {
    flex: 1 1 auto;
    min-width: 0;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 5px 12px;
}

.lgh_dashboard-page__subscription-meta__fact {
    display: flex;
    align-items: baseline;
    gap: 4px;
    min-width: 0;
    line-height: 1.25;
}

.lgh_dashboard-page__subscription-meta__fact-key {
    color: var(--text-color-medium);
    font-size: 12px;
    white-space: nowrap;
}

.lgh_dashboard-page__subscription-meta__fact-value {
    color: var(--text-color-high);
    font-weight: 600;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__subscription-meta__actions {
    flex: 0 0 auto;
    margin-left: auto;
    display: flex;
    justify-content: flex-end;
    gap: var(--subscription-meta-action-gap);
}

.lgh_dashboard-page .btn.lgh_dashboard-page__subscription-meta__action {
    width: var(--subscription-meta-action-size);
    height: var(--subscription-meta-action-size);
    min-width: var(--subscription-meta-action-size);
    min-height: var(--subscription-meta-action-size);
    padding: 2px;
    box-sizing: border-box;
    display: flex;
    align-items: center;
    justify-content: center;
    flex: 0 0 auto;
    line-height: 1;
    margin: 0;
}

.lgh_dashboard-page__subscription-meta__action svg {
    width: 15px;
    height: 15px;
    display: block;
    flex: 0 0 auto;
}

.lgh_dashboard-page__subscription-meta__announce {
    margin: 8px 0 0;
    border: 1px solid var(--lh-border, rgba(255, 255, 255, 0.09));
    border-radius: var(--lh-radius-sm, 12px);
    padding: 6px 10px;
    background: var(--lh-primary-soft, rgba(168, 199, 250, 0.14));
    color: var(--text-color-medium);
    line-height: 1.35;
    overflow-wrap: anywhere;
}

@media (max-width: 700px) {
    .lgh_dashboard-page__subscription-meta__main {
        align-items: flex-start;
        flex-wrap: wrap;
    }

    .lgh_dashboard-page__subscription-meta__heading,
    .lgh_dashboard-page__subscription-meta__title {
        order: 1;
    }

    .lgh_dashboard-page__subscription-meta__actions {
        order: 2;
    }

    .lgh_dashboard-page__subscription-meta__facts {
        order: 3;
        flex-basis: 100%;
    }

    .lgh_dashboard-page__subscription-meta__title {
        max-width: calc(100% - 42px);
    }
}

.lgh_dashboard-page__outbound-grid__item {
    border: 1px solid var(--lh-border, var(--background-color-low, rgba(255, 255, 255, 0.09)));
    border-radius: var(--lh-radius-md, 16px);
    padding: 12px;
    transition: border-color 140ms ease, background-color 140ms ease;
    min-width: 0;
    position: relative;
}

.lgh_dashboard-page__outbound-grid__item--selectable {
    cursor: pointer;
}

.lgh_dashboard-page__outbound-grid__item--selectable:hover {
    border-color: var(--primary-color-high, dodgerblue);
}

.lgh_dashboard-page__outbound-grid__item--active {
    border-color: var(--success-color-medium, green);
}

.lgh_dashboard-page__outbound-grid__item--disabled {
    cursor: default;
}

.lgh_dashboard-page__outbound-grid__item--switching {
    border-color: transparent !important;
    overflow: hidden;
    cursor: wait;
}

.lgh_dashboard-page__outbound-grid__item__snake {
    position: absolute;
    top: 0;
    left: 0;
    width: 100%;
    height: 100%;
    pointer-events: none;
    z-index: 9999;
    box-sizing: border-box;
}

.lgh_dashboard-page__outbound-grid__item__snake rect {
    stroke: var(--primary-color-high, dodgerblue);
    stroke-width: 4;
    animation: lgh-dashboard-selector-snake-svg 1.2s linear infinite;
}

@keyframes lgh-dashboard-selector-snake-svg {
    0% {
        stroke-dasharray: 30 70;
        stroke-dashoffset: 100;
    }
    100% {
        stroke-dasharray: 30 70;
        stroke-dashoffset: 0;
    }
}

.lgh_dashboard-page__outbound-grid__item__header {
    display: flex;
    align-items: flex-start;
    justify-content: space-between;
    gap: 8px;
}

.lgh_dashboard-page__outbound-grid__item__header b {
    min-width: 0;
    line-height: 1.25;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page .btn.lgh_dashboard-page__outbound-grid__item__copy-button {
    width: 22px;
    height: 22px;
    min-width: 22px;
    min-height: 22px;
    padding: 1px;
    box-sizing: border-box;
    display: flex;
    align-items: center;
    justify-content: center;
    flex: 0 0 auto;
    line-height: 1;
}

.lgh_dashboard-page__outbound-grid__item__copy-button svg {
    width: 13px;
    height: 13px;
    display: block;
    flex: 0 0 auto;
}

.lgh_dashboard-page__outbound-grid__item__footer {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    margin-top: 10px;
}

.lgh_dashboard-page__outbound-grid__item__type {
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__outbound-grid__item__footer > div {
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__outbound-grid__item__latency--empty {
    color: var(--primary-color-low, lightgray);
}

.lgh_dashboard-page__outbound-grid__item__latency--green {
    color: var(--success-color-medium, green);
}

.lgh_dashboard-page__outbound-grid__item__latency--yellow {
    color: var(--warn-color-medium, orange);
}

.lgh_dashboard-page__outbound-grid__item__latency--red {
    color: var(--error-color-medium, red);
}

.lgh_dashboard-page__urltest-details {
    box-sizing: border-box;
    width: min(760px, calc(100vw - 56px));
    max-width: 100%;
    padding-top: 10px;
}

.lgh_dashboard-page__urltest-details__params {
    display: grid;
    grid-template-columns: minmax(120px, max-content) minmax(0, 1fr);
    gap: 8px 16px;
    margin: 0 0 18px;
}

.lgh_dashboard-page__urltest-details__param {
    display: contents;
}

.lgh_dashboard-page__urltest-details__param dt {
    color: var(--text-color-medium, #666);
    line-height: 1.35;
}

.lgh_dashboard-page__urltest-details__param dd {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
    margin: 0;
}

.lgh_dashboard-page__urltest-details__param dd span {
    min-width: 0;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__urltest-details__url {
    min-width: 0;
    color: var(--primary-color-high, #337ab7);
    text-decoration: none;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__urltest-details__url:hover {
    text-decoration: underline;
}

.lgh_dashboard-page__urltest-details__selected-value {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
    max-width: 100%;
    padding: 0;
    border: 0;
    color: inherit;
    background: transparent;
    box-sizing: border-box;
    line-height: 1.3;
}

.lgh_dashboard-page__urltest-details__selected-name {
    min-width: 0;
    font-weight: 600;
    overflow-wrap: anywhere;
}

.lgh_dashboard-page__urltest-details__selected-type {
    color: var(--text-color-medium, #666);
}

.lgh_dashboard-page__urltest-details__outbounds-title {
    margin-bottom: 8px;
    font-weight: 600;
}

.lgh_dashboard-page__urltest-details__table {
    display: grid;
    gap: 6px;
    width: calc(100% + 14px);
    box-sizing: border-box;
    max-height: min(46vh, 460px);
    overflow-x: hidden;
    overflow-y: auto;
    padding-right: 14px;
    scrollbar-gutter: auto;
}

.lgh_dashboard-page__urltest-details__row {
    display: grid;
    grid-template-columns: minmax(0, 1fr) minmax(54px, max-content) auto;
    align-items: center;
    gap: 8px;
    width: 100%;
    min-width: 0;
    padding: 7px 8px;
    box-sizing: border-box;
    border: 1px solid transparent;
    border-bottom: 1px solid var(--border-color-low, #eee);
    border-radius: 4px;
}

.lgh_dashboard-page__urltest-details__row-actions {
    display: inline-flex;
    align-items: center;
    justify-content: flex-end;
    gap: 6px;
}

.lgh_dashboard-page__urltest-details__select-button {
    min-height: 24px;
    padding: 2px 10px;
    font-size: 12px;
    line-height: 1.3;
    border-radius: 999px;
}

.lgh_dashboard-page__urltest-details__row--active {
    border-color: var(--success-color-low, #2d7d46);
    background: transparent;
}

.lgh_dashboard-page__urltest-details__row-name,
.lgh_dashboard-page__urltest-details__row-meta {
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
    line-height: 1.3;
}

.lgh_dashboard-page__urltest-details__row-name {
    flex-wrap: wrap;
}

.lgh_dashboard-page__urltest-details__row-name b {
    min-width: 0;
    overflow-wrap: anywhere;
    line-height: 1.3;
}

.lgh_dashboard-page__urltest-details__priority-name {
    display: inline-flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 2px 0;
}

.lgh_dashboard-page__urltest-details__priority-number {
    margin-right: 6px;
    color: var(--text-color-medium, #aaa);
    font-family: monospace;
    font-size: 13px;
    font-weight: 600;
}

.lgh_dashboard-page__urltest-details__priority-level {
    margin-right: 8px;
    padding: 2px 6px;
    border-radius: 4px;
    color: var(--text-color-medium, #aaa);
    background: rgba(128, 128, 128, 0.15);
    font-size: 11px;
    font-weight: 400;
}

.lgh_dashboard-page__urltest-details__country-badge {
    display: inline-flex;
    align-items: center;
    user-select: none;
    margin-right: 6px;
    padding: 2px 4px;
    border: 1px solid rgba(128, 128, 128, 0.25);
    border-radius: 4px;
    background: rgba(128, 128, 128, 0.15);
    line-height: 1;
}

.lgh_dashboard-page__flag-emoji,
.lgh_dashboard-page__urltest-details__country-badge {
    font-family: "Twemoji Country Flags";
    font-style: normal;
    font-weight: normal;
}

.lgh_dashboard-page__urltest-details__priority-node {
    color: var(--text-color-high, #fff);
    font-weight: 600;
}

.lgh_dashboard-page__urltest-details__row-type,
.lgh_dashboard-page__urltest-details__row-meta {
    color: var(--text-color-medium, #666);
}

.lgh_dashboard-page__urltest-details__row-type {
    white-space: nowrap;
    line-height: 1.3;
}

.lgh_dashboard-page__urltest-details__row-meta {
    justify-content: flex-end;
    white-space: nowrap;
}

.lgh_dashboard-page__urltest-details__copy-button {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex: 0 0 20px;
    width: 20px;
    min-width: 20px;
    height: 20px;
    padding: 0;
    box-sizing: border-box;
}

.lgh_dashboard-page__urltest-details__copy-button svg {
    width: 12px;
    height: 12px;
}

.lgh_dashboard-page__urltest-details__copy-placeholder {
    display: block;
    width: 20px;
    min-width: 20px;
    height: 1px;
}

.lgh_dashboard-page__urltest-details__empty {
    margin-top: 4px;
    padding: 24px 0;
    border: 1px dashed var(--border-color-high, #555);
    border-radius: 4px;
    color: var(--text-color-medium, #888);
    background: rgba(128, 128, 128, 0.02);
    font-style: italic;
    text-align: center;
}

.lgh_dashboard-page__urltest-details__footer {
    display: flex;
    justify-content: flex-end;
    margin-top: 14px;
}

@media (max-width: 560px) {
    .lgh_dashboard-page__urltest-details__params {
        grid-template-columns: 1fr;
    }

    .lgh_dashboard-page__urltest-details__row {
        grid-template-columns: minmax(0, 1fr) 20px;
    }

    .lgh_dashboard-page__urltest-details__row-meta {
        grid-column: 1 / -1;
        justify-content: flex-start;
    }
}

`;
