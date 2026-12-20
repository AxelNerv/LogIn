import { beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  executeShellCommand: vi.fn(),
}));

vi.mock('../../../../helpers', () => ({
  executeShellCommand: mocks.executeShellCommand,
}));

import { logIn } from '../../../types';
import { callBaseMethod } from '../callBaseMethod';

describe('callBaseMethod', () => {
  beforeEach(() => {
    mocks.executeShellCommand.mockReset();
  });

  it('fails on non-zero exit code even when stdout is present by default', async () => {
    mocks.executeShellCommand.mockResolvedValue({
      stdout: '{"ok":false}',
      stderr: 'command failed',
      code: 1,
    });

    const response = await callBaseMethod(
      logIn.AvailableMethods.CHECK_DNS_AVAILABLE,
    );

    expect(response).toEqual({
      success: false,
      error: 'command failed',
    });
  });

  it('can return stdout for diagnostic commands with non-zero exit code', async () => {
    mocks.executeShellCommand.mockResolvedValue({
      stdout: 'Global check run\n[FAIL] Sing-box process running',
      stderr: '',
      code: 1,
    });

    const response = await callBaseMethod(
      logIn.AvailableMethods.GLOBAL_CHECK,
      [],
      '/usr/bin/loghorizon',
      { allowNonZeroWithStdout: true },
    );

    expect(response).toEqual({
      success: true,
      data: 'Global check run\n[FAIL] Sing-box process running',
    });
  });

  it('passes a custom timeout to long-running commands', async () => {
    mocks.executeShellCommand.mockResolvedValue({
      stdout: '{"ok":true}',
      stderr: '',
      code: 0,
    });

    await callBaseMethod(
      logIn.AvailableMethods.GLOBAL_CHECK,
      [],
      '/usr/bin/loghorizon',
      { timeout: 60000 },
    );

    expect(mocks.executeShellCommand).toHaveBeenCalledWith({
      command: '/usr/bin/loghorizon',
      args: ['global_check'],
      timeout: 60000,
    });
  });

  it('fails when a JSON method returns non-JSON stdout', async () => {
    mocks.executeShellCommand.mockResolvedValue({
      stdout: 'Warning: broken output',
      stderr: '',
      code: 0,
    });

    const response = await callBaseMethod(
      logIn.AvailableMethods.CHECK_DNS_AVAILABLE,
    );

    expect(response).toEqual({
      success: false,
      error: 'Invalid JSON response from backend',
    });
  });

  it('allows empty stdout when allowEmptyStdout is enabled', async () => {
    mocks.executeShellCommand.mockResolvedValue({
      stdout: '',
      stderr: '',
      code: 0,
    });

    const response = await callBaseMethod(
      logIn.AvailableMethods.ENABLE,
      [],
      '/etc/init.d/loghorizon',
      { allowEmptyStdout: true, expectText: true },
    );

    expect(response).toEqual({
      success: true,
      data: undefined,
    });
  });
});
it('never returns marker URLs in a log preview or an RPC failure', async () => {
  const link = 'https://user:PRIVATE@host/PRIVATE?token=PRIVATE';
  mocks.executeShellCommand
    .mockResolvedValueOnce({
      stdout: '[error] fetch ' + link,
      stderr: '',
      code: 0,
    })
    .mockResolvedValueOnce({ stdout: '', stderr: 'fetch ' + link, code: 1 });
  for (const method of [
    logIn.AvailableMethods.CHECK_LOGS,
    logIn.AvailableMethods.CLASH_API,
  ]) {
    expect(JSON.stringify(await callBaseMethod(method))).not.toContain(
      'PRIVATE',
    );
  }
});
