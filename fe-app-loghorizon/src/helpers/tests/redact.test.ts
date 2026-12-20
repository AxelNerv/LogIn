import { expect, it } from 'vitest';
import { redactLine, recentLogLines } from '../redact';

it.each([
  'failed: wss://login:PRIVATE@router/path/PRIVATE?token=PRIVATE#PRIVATE',
  'failed: https%3A%2F%2Fhost%2FPRIVATE%3Fkey%3DPRIVATE',
  'JSON https:\\/\\/host\\/PRIVATE',
  'GET /subscription/PRIVATE?key=PRIVATE HTTP/1.1',
  'AUTHORIZATION: Basic PRIVATE',
  'token="PRIVATE"',
  '{"api_key":"PRIVATE"}',
  'option yacd_secret_key PRIVATE',
  'vless://PRIVATE@host',
  'proxy://host/path?token=PRIVATE',
  'https://PRIVATE@host/PRIVATE auth_token=PRIVATE',
  'Authorization: Bearer PRIVATE\nnew line',
])('masks private data in %s', (line) => {
  expect(redactLine(line)).not.toContain('PRIVATE');
  expect(redactLine(line)).not.toContain('\n');
});

it('bounds retained lines and their length without cutting into an unredacted URL', () => {
  const text = [
    'old',
    ...Array(500).fill('https://host/PRIVATE ' + 'x'.repeat(3000)),
  ].join('\n');
  const lines = recentLogLines(text);
  expect(lines).toHaveLength(500);
  expect(lines[0]).not.toContain('old');
  expect(
    lines.every((line) => line.length <= 1024 && !line.includes('PRIVATE')),
  ).toBe(true);
});
