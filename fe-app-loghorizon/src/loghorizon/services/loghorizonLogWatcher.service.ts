import { recentLogLines } from '../../helpers/redact';
import { logger } from './logger.service';

type LogFetcher = () => Promise<string> | string;

interface LogHorizonLogWatcherOptions {
  intervalMs?: number;
  onNewLog?: (line: string) => void;
  maxTrackedLines?: number;
}

export class LogHorizonLogWatcher {
  private static instance: LogHorizonLogWatcher;
  private fetcher?: LogFetcher;
  private onNewLog?: (line: string) => void;
  private intervalMs = 5000;
  private lastLines = new Set<string>();
  private maxTrackedLines = 500;
  private timer?: ReturnType<typeof setInterval>;
  private running = false;
  private paused = false;
  private checking = false;
  private generation = 0;

  private constructor() {
    if (typeof document !== 'undefined') {
      document.addEventListener('visibilitychange', () => {
        if (document.hidden) this.pause();
        else this.resume();
      });
    }
  }

  static getInstance(): LogHorizonLogWatcher {
    if (!LogHorizonLogWatcher.instance) {
      LogHorizonLogWatcher.instance = new LogHorizonLogWatcher();
    }
    return LogHorizonLogWatcher.instance;
  }

  init(fetcher: LogFetcher, options?: LogHorizonLogWatcherOptions): void {
    this.fetcher = fetcher;
    this.onNewLog = options?.onNewLog;
    this.intervalMs = options?.intervalMs ?? 5000;
    this.maxTrackedLines = options?.maxTrackedLines ?? 500;
    this.lastLines = new Set();
    logger.info(
      '[LogHorizonLogWatcher]',
      `initialized (interval: ${this.intervalMs}ms)`,
    );
  }

  private normalizeLines(raw: string): string[] {
    return recentLogLines(raw, this.maxTrackedLines);
  }

  async checkOnce(): Promise<void> {
    if (!this.fetcher) {
      logger.warn('[LogHorizonLogWatcher]', 'fetcher not found');
      return;
    }

    if (this.paused) {
      logger.debug('[LogHorizonLogWatcher]', 'skipped check — tab not visible');
      return;
    }

    if (this.checking) {
      logger.debug(
        '[LogHorizonLogWatcher]',
        'skipped check — previous check is running',
      );
      return;
    }

    this.checking = true;
    const generation = this.generation;

    try {
      const raw = await this.fetcher();
      if (generation !== this.generation) return;
      const lines = this.normalizeLines(raw);

      for (const line of lines) {
        if (this.lastLines.has(line)) {
          continue;
        }

        this.lastLines.add(line);
        this.onNewLog?.(line);
      }

      if (this.lastLines.size > this.maxTrackedLines) {
        this.lastLines = new Set(
          Array.from(this.lastLines).slice(-this.maxTrackedLines),
        );
      }
    } catch (err) {
      logger.error('[LogHorizonLogWatcher]', 'failed to read logs:', err);
    } finally {
      if (generation === this.generation) this.checking = false;
    }
  }

  start(): void {
    if (this.running) return;
    if (!this.fetcher) {
      logger.warn(
        '[LogHorizonLogWatcher]',
        'attempted to start without fetcher',
      );
      return;
    }

    this.running = true;
    this.paused = typeof document !== 'undefined' && document.hidden;
    if (!this.paused) this.startTimer();
    logger.info(
      '[LogHorizonLogWatcher]',
      `started (interval: ${this.intervalMs}ms)`,
    );
  }

  private startTimer() {
    this.timer = setInterval(() => this.checkOnce(), this.intervalMs);
    void this.checkOnce();
  }

  private stopTimer() {
    this.generation++;
    this.checking = false;
    clearInterval(this.timer);
    this.timer = undefined;
  }

  stop(): void {
    if (!this.running) return;
    this.running = false;
    this.stopTimer();
    this.paused = false;
    logger.info('[LogHorizonLogWatcher]', 'stopped');
  }

  pause(): void {
    if (!this.running || this.paused) return;
    this.paused = true;
    this.stopTimer();
    logger.info('[LogHorizonLogWatcher]', 'paused (tab not visible)');
  }

  resume(): void {
    if (!this.running || !this.paused) return;
    this.paused = false;
    logger.info('[LogHorizonLogWatcher]', 'resumed (tab active)');
    this.startTimer();
  }

  reset(): void {
    this.lastLines = new Set();
    this.checking = false;
    logger.info('[LogHorizonLogWatcher]', 'log history reset');
  }
}
