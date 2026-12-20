import { describe, expect, it } from 'vitest';
import { DashboardTrends, medianLatency } from './trends';

describe('live dashboard trends', () => {
  it('uses the elapsed time between snapshots, leaves gaps and drops restarts', () => {
    const series = new DashboardTrends();
    const snapshot = { connections: [], downloadTotal: 100, uploadTotal: 200 };
    expect(series.record(snapshot, 1000)).toBeUndefined();
    expect(series.record({ ...snapshot, downloadTotal: 600 }, 3000)).toEqual({
      down: 250,
      up: 0,
    });
    expect(series.record(snapshot, 4000)).toBeUndefined();
    expect(series.record({ ...snapshot, uploadTotal: 260 }, 5500)).toEqual({
      up: 40,
      down: 0,
    });
    series.failure();
    expect(series.record(snapshot, 7000)).toBeUndefined();
    expect(
      series.record({ ...snapshot, uploadTotal: 560 }, 20000),
    ).toBeUndefined();
    expect(series.failures).toEqual([0, 0, 0, 0, 1, 0, 0]);
    expect(series.up).toEqual([null, 0, null, 40, null, null, null]);
  });
  it('bounds each series, rejects absent totals and records valid idle intervals', () => {
    const series = new DashboardTrends();
    for (let i = 0; i < 1000; i++) {
      series.record(
        { connections: [], downloadTotal: 100, uploadTotal: 200 },
        1000 * i,
      );
      series.latency([10, 30]);
    }
    series.record({ connections: [] }, 1000001);
    expect(series.down).toHaveLength(40);
    expect(series.up).toHaveLength(40);
    expect(series.latencies).toHaveLength(40);
    expect(series.failures).toHaveLength(40);
    expect(series.down.slice(-2)).toEqual([0, null]);
    expect(JSON.stringify(series)).not.toContain('connections');
  });
  it('excludes missing latency and zero placeholders and returns the median of measured delays', () => {
    expect(medianLatency([0, 90, 100, Infinity, 20, 30, -5])).toBe(60);
    expect(medianLatency([300, 80, 10])).toBe(80);
    expect(medianLatency([0, NaN])).toBeNull();
  });
});
it('retains the visible history on a short pause without averaging over the hidden interval', () => {
  const series = new DashboardTrends();
  series.record({ connections: [], downloadTotal: 0, uploadTotal: 0 }, 0);
  series.record({ connections: [], downloadTotal: 300, uploadTotal: 20 }, 1000);
  series.pause();
  series.record(
    { connections: [], downloadTotal: 9000, uploadTotal: 500 },
    3000,
  );
  expect(series.down).toEqual([null, 300, null]);
  expect(series.failures).toEqual([0, 0, 0]);
});
