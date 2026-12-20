import { afterEach, expect, it, vi } from 'vitest';
import { logger } from '../logger.service';
import { executeShellCommand } from '../../../helpers/executeShellCommand';
import {
  LogNotificationDeduper,
  getLogHorizonLogNotification,
} from '../logNotificationDeduper.service';

afterEach(() => {
  logger.clear();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

const marker = 'PRIVATE_MARKER';
const link =
  'https://user:PRIVATE_MARKER@host.test/PRIVATE_MARKER?token=PRIVATE_MARKER';

it('keeps bounded, timestamped lines and strips secrets before console or download', () => {
  const sink = vi.spyOn(console, 'warn').mockImplementation(() => {});
  logger.warn('[TEST]', 'oldest');
  for (let i = 0; i < 520; i++)
    logger.warn('[TEST]', 'event ' + i + 'x'.repeat(1500));
  logger.warn(
    '[TEST]',
    'failed ' + link + '\nAuthorization: Bearer ' + marker,
    new Error(marker),
  );
  const lines = logger.getLogs().split('\n');
  expect(lines).toHaveLength(500);
  expect(lines[0]).toContain('event 21');
  expect(lines.every((line) => line.length <= 1024)).toBe(true);
  expect(lines[0]).toMatch(/^\d{4}-\d\d-\d\dT/);
  expect(logger.getLogs()).not.toContain('oldest');
  expect(logger.getLogs()).not.toContain(marker);
  expect(JSON.stringify(sink.mock.calls)).not.toContain(marker);
  expect(logger.getLogs()).toContain('failed');
});

it('does not log command arguments, including plain identifiers', async () => {
  vi.stubGlobal('fs', {
    exec: vi.fn().mockResolvedValue({ stdout: 'ok', stderr: '' }),
  });
  await executeShellCommand({
    command: '/usr/bin/loghorizon',
    args: ['clash_api', marker, link],
  });
  expect(logger.getLogs()).not.toContain(marker);
  expect(logger.getLogs()).toContain('clash_api');
});

it('redacts router notifications before storage and display', () => {
  const line = '[error] fetch ' + link;
  const setItem = vi.fn();
  const deduper = new LogNotificationDeduper({
    getItem: () => null,
    setItem,
  } as unknown as Storage);
  expect(deduper.shouldNotify(line)).toBe(true);
  expect(JSON.stringify(getLogHorizonLogNotification(line))).not.toContain(
    marker,
  );
  expect(JSON.stringify(setItem.mock.calls)).not.toContain(marker);
});
