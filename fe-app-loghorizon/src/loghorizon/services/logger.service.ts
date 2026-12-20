import { downloadAsTxt } from '../../helpers/downloadAsTxt';
import { redactLine } from '../../helpers/redact';

type LogLevel = 'debug' | 'info' | 'warn' | 'error';
const sources = new Set([
  '[DASHBOARD]',
  '[DIAGNOSTIC]',
  '[MONITORING]',
  '[UPDATES]',
  '[SHELL]',
  '[SOCKET]',
  '[RUNTIME_UI_STATE]',
  '[SYSTEM_INFO]',
  '[SERVICES_INFO]',
  '[LogHorizonLogWatcher]',
  '[TAB]',
]);

class Logger {
  private logs: {
    time: string;
    level: LogLevel;
    source: string;
    message: string;
  }[] = [];

  private push(
    level: LogLevel,
    source: unknown,
    action?: unknown,
    detail?: unknown,
  ): void {
    // Never stringify responses, event targets, stack traces or arbitrary errors.
    const time = new Date().toISOString();
    const area =
      typeof source === 'string' && sources.has(source) ? source : '[UI]';
    const operation = typeof action === 'string' ? redactLine(action) : '';
    const kind =
      detail instanceof TypeError
        ? 'TypeError'
        : detail instanceof SyntaxError
          ? 'SyntaxError'
          : detail instanceof Error
            ? 'Error'
            : '';
    const message = [
      time,
      '[' + level.toUpperCase() + ']',
      area,
      operation,
      kind,
    ]
      .filter(Boolean)
      .join(' ')
      .slice(0, 1024);
    this.logs.push({ time, level, source: area, message });
    if (this.logs.length > 500) this.logs.shift();
    console[level === 'debug' ? 'log' : level](message);
  }

  debug(source: unknown, action?: unknown, detail?: unknown) {
    this.push('debug', source, action, detail);
  }
  info(source: unknown, action?: unknown, detail?: unknown) {
    this.push('info', source, action, detail);
  }
  warn(source: unknown, action?: unknown, detail?: unknown) {
    this.push('warn', source, action, detail);
  }
  error(source: unknown, action?: unknown, detail?: unknown) {
    this.push('error', source, action, detail);
  }

  clear() {
    this.logs = [];
  }

  getLogs() {
    return this.logs.map((entry) => entry.message).join('\n');
  }

  supportEvents() {
    return this.logs
      .filter(({ level }) => level === 'warn' || level === 'error')
      .slice(-50)
      .map(({ time, level, source }) => ({ time, level, source }));
  }

  download(filename = 'logs.txt') {
    if (typeof document !== 'undefined')
      downloadAsTxt(this.getLogs(), filename);
  }
}
export const logger = new Logger();
