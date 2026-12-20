import { redactLine, recentLogLines } from '../../../helpers/redact';
import { executeShellCommand } from '../../../helpers';
import { logIn } from '../../types';

interface CallBaseMethodOptions {
  allowNonZeroWithStdout?: boolean;
  allowEmptyStdout?: boolean;
  expectText?: boolean;
  timeout?: number;
}

const TEXT_OUTPUT_METHODS = new Set<logIn.AvailableMethods>([
  logIn.AvailableMethods.GLOBAL_CHECK,
]);

export async function callBaseMethod<T>(
  method: logIn.AvailableMethods,
  args: string[] = [],
  command: string = '/usr/bin/loghorizon',
  options: CallBaseMethodOptions = {},
): Promise<logIn.MethodResponse<T>> {
  try {
    const response = await executeShellCommand({
      command,
      args: [method as string, ...args],
      timeout: options.timeout ?? 15000,
    });
    const exitCode = response.code ?? 0;

    if (
      exitCode !== 0 &&
      !(options.allowNonZeroWithStdout && response.stdout)
    ) {
      return {
        success: false,
        error: redactLine(response.stderr || response.stdout || ''),
      };
    }

    if (response.stdout) {
      if (
        method === logIn.AvailableMethods.CHECK_LOGS ||
        method === logIn.AvailableMethods.CHECK_SING_BOX_LOGS
      )
        return {
          success: true,
          data: recentLogLines(response.stdout).join('\n') as T,
        };
      if (options.expectText || TEXT_OUTPUT_METHODS.has(method)) {
        return {
          success: true,
          data: response.stdout as T,
        };
      }

      try {
        return {
          success: true,
          data: JSON.parse(response.stdout) as T,
        };
      } catch (_e) {
        if (method === logIn.AvailableMethods.SHOW_SING_BOX_CONFIG) {
          return {
            success: true,
            data: response.stdout as T,
          };
        }

        return {
          success: false,
          error: 'Invalid JSON response from backend',
        };
      }
    }

    if (options.allowEmptyStdout) {
      return {
        success: true,
        data: undefined as T,
      };
    }

    return {
      success: false,
      error: redactLine(response.stderr || ''),
    };
  } catch (error) {
    return {
      success: false,
      error: error instanceof Error ? redactLine(error.message) : '',
    };
  }
}
