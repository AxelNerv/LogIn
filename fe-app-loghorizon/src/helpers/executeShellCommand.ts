import { logIn } from '../loghorizon/types';
import { redactLine } from './redact';
import { COMMAND_TIMEOUT } from '../constants';
import { withTimeout } from './withTimeout';

interface ExecuteShellCommandParams {
  command: string;
  args: string[];
  timeout?: number;
}

interface ExecuteShellCommandResponse {
  stdout: string;
  stderr: string;
  code?: number;
}

export async function executeShellCommand({
  command,
  args,
  timeout = COMMAND_TIMEOUT,
}: ExecuteShellCommandParams): Promise<ExecuteShellCommandResponse> {
  try {
    return await withTimeout(
      fs.exec(command, args),
      timeout,
      Object.values(logIn.AvailableMethods).includes(
        args[0] as logIn.AvailableMethods,
      )
        ? args[0]
        : 'exec',
    );
  } catch (err) {
    const error = err as Error & { code?: unknown };
    const code = typeof error?.code === 'number' ? error.code : 1;

    return { stdout: '', stderr: redactLine(error?.message || ''), code };
  }
}
