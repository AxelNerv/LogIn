import { expect, it } from 'vitest';
import { logger } from '../../../services/logger.service';
import { supportReport } from '../supportReport';
import { getDiagnosticsChecks } from '../diagnostic.store';

it('exports only known statuses, timestamps and event metadata, even if raw diagnostics contain private values', () => {
  const text =
    'PRIVATE_MARKER device 10.0.0.9 ab:cd:ef:12:34:56 https://hidden.example/secret';
  logger.clear();
  logger.error('[MONITORING]', text);
  logger.warn(text, text);
  const check = {
    ...getDiagnosticsChecks(text)[0],
    title: text,
    state: 'error' as const,
    checkedAt: 1000,
    items: [{ key: text, value: text, state: 'error' as const }],
  };
  const exportText = supportReport([
    check,
    { ...check, code: text },
    { ...check, code: 'NFT', state: text as 'error' },
  ]);
  const report = JSON.parse(exportText);
  expect(exportText).not.toMatch(
    /PRIVATE_MARKER|10\.0\.0|ab:cd|hidden\.example|secret/,
  );
  expect(report.checks).toEqual([
    { code: 'DNS', state: 'error', checkedAt: '1970-01-01T00:00:01.000Z' },
  ]);
  expect(report.events[0]).toEqual({
    source: '[MONITORING]',
    level: 'error',
    time: expect.any(String),
  });
  logger.clear();
});
