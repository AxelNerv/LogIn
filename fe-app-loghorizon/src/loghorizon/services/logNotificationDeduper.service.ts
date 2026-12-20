import { redactLine } from '../../helpers/redact';

const LOG_NOTIFICATION_STORAGE_KEY =
  'loghorizon:shown-log-error-notifications:v1';
const MAX_STORED_LOG_NOTIFICATIONS = 500;

export type LogHorizonLogNotification =
  | { kind: 'error'; line: string }
  | {
      kind: 'component-update';
      line: string;
      component: string;
      version: string;
    };

function getSessionStorage(): Storage | null {
  if (typeof window === 'undefined') {
    return null;
  }

  try {
    return window.sessionStorage;
  } catch {
    return null;
  }
}

function readStoredKeys(storage: Storage | null): string[] {
  if (!storage) {
    return [];
  }

  try {
    const parsed = JSON.parse(
      storage.getItem(LOG_NOTIFICATION_STORAGE_KEY) || '[]',
    );

    return Array.isArray(parsed)
      ? parsed.filter((item): item is string => typeof item === 'string')
      : [];
  } catch {
    return [];
  }
}

function writeStoredKeys(storage: Storage | null, keys: string[]) {
  if (!storage) {
    return;
  }

  try {
    storage.setItem(
      LOG_NOTIFICATION_STORAGE_KEY,
      JSON.stringify(keys.slice(-MAX_STORED_LOG_NOTIFICATIONS)),
    );
  } catch {
    // Notifications are still deduped in-memory when sessionStorage is blocked.
  }
}

export function isErrorLogLine(line: string) {
  const lower = line.toLowerCase();
  return (
    lower.includes('[error]') ||
    lower.includes('[fatal]') ||
    (lower.includes('sing-box') &&
      lower.includes('rule-set') &&
      /\b(error|fatal)\b/.test(lower))
  );
}

export function getLogHorizonLogNotification(
  line: string,
): LogHorizonLogNotification | null {
  line = getLogNotificationKey(line);
  if (isErrorLogLine(line)) {
    return { kind: 'error', line };
  }

  const update = line.match(
    /\[component-update\]\s+(loghorizon|sing_box|zapret|zapret2|byedpi)\s+(\S+)/i,
  );

  if (!update) {
    return null;
  }

  return {
    kind: 'component-update',
    line,
    component: update[1].toLowerCase(),
    version: update[2],
  };
}

export function getLogNotificationKey(line: string) {
  return redactLine(line).trim().slice(0, 1024);
}

export class LogNotificationDeduper {
  private readonly storage: Storage | null;
  private readonly seenKeys: Set<string>;

  constructor(storage: Storage | null = getSessionStorage()) {
    this.storage = storage;
    this.seenKeys = new Set(
      readStoredKeys(storage)
        .slice(-MAX_STORED_LOG_NOTIFICATIONS)
        .map(getLogNotificationKey),
    );
    if (this.seenKeys.size) writeStoredKeys(storage, Array.from(this.seenKeys));
  }

  shouldNotify(line: string) {
    if (!getLogHorizonLogNotification(line)) {
      return false;
    }

    const key = getLogNotificationKey(line);

    if (!key || this.seenKeys.has(key)) {
      return false;
    }

    this.seenKeys.add(key);
    if (this.seenKeys.size > MAX_STORED_LOG_NOTIFICATIONS)
      this.seenKeys.delete(this.seenKeys.values().next().value!);
    writeStoredKeys(this.storage, Array.from(this.seenKeys));
    return true;
  }
}
