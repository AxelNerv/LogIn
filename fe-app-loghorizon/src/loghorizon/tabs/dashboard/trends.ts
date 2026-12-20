import type { ClashSnapshot } from '../../services/connections.service';
import { svgEl } from '../../../helpers/svgEl';
import { prettyBytes } from '../../../helpers/prettyBytes';

const WINDOW = 40;
type Series = (number | null)[];
function append(series: Series, value: number | null) {
  series.push(value);
  if (series.length > WINDOW) series.shift();
}

export function medianLatency(values: number[]) {
  const valid = values
    .filter((v) => Number.isFinite(v) && v > 0)
    .sort((a, b) => a - b);
  if (!valid.length) return null;
  const mid = Math.floor(valid.length / 2);
  return valid.length % 2 ? valid[mid] : (valid[mid - 1] + valid[mid]) / 2;
}

export class DashboardTrends {
  readonly down: Series = [];
  readonly up: Series = [];
  readonly latencies: Series = [];
  readonly failures: number[] = [];
  private previous?: { down: number; up: number; time: number };

  latency(values: number[]) {
    append(this.latencies, medianLatency(values));
  }

  pause() {
    this.previous = undefined;
  }

  failure() {
    this.previous = undefined;
    append(this.down, null);
    append(this.up, null);
    append(this.failures, 1);
  }

  record(
    { downloadTotal: down, uploadTotal: up }: ClashSnapshot,
    time = performance.now(),
  ) {
    const last = this.previous;
    this.previous = undefined;
    let rate;
    if (
      typeof down === 'number' &&
      typeof up === 'number' &&
      Number.isFinite(down) &&
      Number.isFinite(up) &&
      down >= 0 &&
      up >= 0
    ) {
      this.previous = { down, up, time };
      if (
        last &&
        down >= last.down &&
        up >= last.up &&
        time - last.time >= 250 &&
        time - last.time <= 6000
      ) {
        const seconds = (time - last.time) / 1000;
        rate = {
          down: Math.round((down - last.down) / seconds),
          up: Math.round((up - last.up) / seconds),
        };
      }
    }
    append(this.down, rate?.down ?? null);
    append(this.up, rate?.up ?? null);
    append(this.failures, 0);
    return rate;
  }
}

function chart(label: string, series: Series, value: string, kind: string) {
  const max = Math.max(1, ...series.map((v) => v ?? 0));
  const points = series.flatMap((v, i) => {
    if (v === null) return [];
    const height = v === 0 ? 1 : Math.max(2, Math.round((v / max) * 32));
    return [
      svgEl('rect', {
        x: (WINDOW - series.length + i) * 5,
        y: 32 - height,
        width: 4,
        height,
        rx: 1,
        fill: 'currentColor',
      }),
    ];
  });
  const image = svgEl(
    'svg',
    {
      viewBox: '0 0 200 32',
      preserveAspectRatio: 'none',
      role: 'img',
      'aria-label': label + ' · ' + value,
    },
    points,
  );
  return E('div', { class: 'lgh-trend lgh-trend--' + kind }, [
    E('div', {}, [E('span', {}, label), E('b', {}, value)]),
    image,
  ]);
}

export function renderTrends(trends: DashboardTrends) {
  const container = document.getElementById('dashboard-trends');
  if (!container) return;
  const peak = (values: Series) =>
    values.some((v) => v !== null)
      ? prettyBytes(Math.max(...values.map((v) => v ?? 0))) + '/s'
      : '—';
  const median = trends.latencies[trends.latencies.length - 1];
  container.replaceChildren(
    E(
      'small',
      {},
      _('Last %s updates · latency uses cached test results').replace(
        '%s',
        String(WINDOW),
      ),
    ),
    E('div', { class: 'lgh_dashboard-page__widgets-section' }, [
      chart(_('Peak download'), trends.down, peak(trends.down), 'down'),
      chart(_('Peak upload'), trends.up, peak(trends.up), 'up'),
      chart(
        _('Median latency'),
        trends.latencies,
        median == null ? '—' : median + ' ms',
        'latency',
      ),
      chart(
        _('Update failures'),
        trends.failures,
        String(trends.failures.reduce((n, x) => n + x, 0)),
        'failures',
      ),
    ]),
  );
}
