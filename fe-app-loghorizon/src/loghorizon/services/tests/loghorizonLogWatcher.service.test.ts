import { beforeEach, describe, expect, it } from 'vitest';

import { LogHorizonLogWatcher } from '../loghorizonLogWatcher.service';

describe('LogHorizonLogWatcher', () => {
  const watcher = LogHorizonLogWatcher.getInstance();
  let rawLogs = '';
  let seenLines: string[] = [];

  beforeEach(() => {
    watcher.stop();
    watcher.reset();
    rawLogs = '';
    seenLines = [];
  });

  it('emits the initial logread snapshot', async () => {
    watcher.init(() => rawLogs, {
      onNewLog: (line) => seenLines.push(line),
    });

    rawLogs = 'old info\nold error';
    await watcher.checkOnce();

    expect(seenLines).toEqual(['old info', 'old error']);
  });

  it('does not emit the same log line twice', async () => {
    watcher.init(() => rawLogs, {
      onNewLog: (line) => seenLines.push(line),
    });

    rawLogs = 'line 1\nline 2';
    await watcher.checkOnce();
    await watcher.checkOnce();

    rawLogs = 'line 1\nline 2\nline 3';
    await watcher.checkOnce();

    expect(seenLines).toEqual(['line 1', 'line 2', 'line 3']);
  });

  it('forgets old tracked lines only after the tracked window is exceeded', async () => {
    watcher.init(() => rawLogs, {
      maxTrackedLines: 3,
      onNewLog: (line) => seenLines.push(line),
    });

    rawLogs = 'line 1\nline 2\nline 3';
    await watcher.checkOnce();

    rawLogs = 'line 1\nline 2\nline 3\nline 4';
    await watcher.checkOnce();

    rawLogs = 'line 1\nline 2\nline 3\nline 4\nline 5';
    await watcher.checkOnce();

    expect(seenLines).toEqual([
      'line 1',
      'line 2',
      'line 3',
      'line 4',
      'line 5',
    ]);
  });
});
it('ignores a logread response received after pausing and fetches again on resume', async () => {
  const watcher = LogHorizonLogWatcher.getInstance();
  const seen: string[] = [];
  let resolve!: (value: string) => void;
  let called = 0;
  watcher.init(
    () =>
      ++called === 1
        ? new Promise((r) => {
            resolve = r;
          })
        : 'fresh',
    { onNewLog: (line) => seen.push(line) },
  );
  watcher.start();
  try {
    watcher.pause();
    resolve('stale');
    await Promise.resolve();
    expect(seen).toEqual([]);
    watcher.resume();
    await Promise.resolve();
    expect(seen).toEqual(['fresh']);
  } finally {
    watcher.stop();
  }
});
