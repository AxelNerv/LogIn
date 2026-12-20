import {
  canUseDirectClashApi,
  getClashWsUrl,
} from '../../helpers/getClashApiUrl';
import { getClashApiSecret } from '../methods/custom/getClashApiSecret';
import { logger } from './logger.service';
import { socket } from './socket.service';

export interface ClashSnapshot {
  connections: { id?: string }[];
  downloadTotal?: number;
  uploadTotal?: number;
  memory?: number;
}

function readSnapshot(data: unknown): ClashSnapshot {
  const snapshot = data as ClashSnapshot;
  // Some controllers serialize an empty list as null. An unrelated error
  // object must never be treated as an instruction to close every row.
  if (snapshot?.connections === null) return { ...snapshot, connections: [] };
  if (
    !Array.isArray(snapshot?.connections) ||
    snapshot.connections.some(
      (row) => !row || typeof row.id !== 'string' || !row.id,
    )
  ) {
    throw new Error('Invalid connections snapshot');
  }
  return snapshot;
}

export function whileVisible(start: () => () => void) {
  let stop: (() => void) | undefined;
  function sync() {
    if (document.hidden || document.visibilityState === 'hidden') {
      stop?.();
      stop = undefined;
    } else {
      stop ??= start();
    }
  }
  document.addEventListener('visibilitychange', sync);
  sync();
  return () => {
    document.removeEventListener('visibilitychange', sync);
    stop?.();
    stop = undefined;
  };
}

interface ConnectionOptions {
  poll: () => Promise<{ success: boolean; data?: unknown }>;
  onData: (data: ClashSnapshot) => void;
  onFailure: () => void;
  onInterruption?: () => void;
}

const POLL_INTERVAL = 1500;
const FRAME_TIMEOUT = 6000;
const INITIAL_RETRY = 2000;
const MAX_RETRY = 30000;

export function watchConnections({
  poll,
  onData,
  onFailure,
  onInterruption,
}: ConnectionOptions) {
  let stopped = false;
  let polling = false;
  let generation = 0;
  let retryDelay = INITIAL_RETRY;
  let attempt = 0;
  let pollTimer: ReturnType<typeof setTimeout> | undefined;
  let retryTimer: ReturnType<typeof setTimeout> | undefined;
  let watchdog: ReturnType<typeof setTimeout> | undefined;
  let url = '';

  function stopPolling() {
    polling = false;
    generation++;
    clearTimeout(pollTimer);
  }

  async function pollOnce(id: number) {
    try {
      const result = await poll();
      if (id !== generation) return;
      if (!result.success) throw new Error('RPC failed');
      onData(readSnapshot(result.data));
    } catch (error) {
      if (id !== generation) return;
      logger.error('[MONITORING]', 'Connections polling failed', error);
      onFailure();
    } finally {
      if (id === generation)
        pollTimer = setTimeout(() => void pollOnce(id), POLL_INTERVAL);
    }
  }

  function startPolling() {
    if (stopped || polling) return;
    polling = true;
    void pollOnce(++generation);
  }

  function disconnect() {
    clearTimeout(watchdog);
    if (url) socket.disconnect(url);
    url = '';
  }

  function recover() {
    if (stopped || !url) return;
    disconnect();
    onInterruption?.();
    startPolling();
    attempt++;
    logger.warn(
      '[SOCKET]',
      'Connections retry ' + attempt + ' in ' + retryDelay + ' ms',
    );
    retryTimer = setTimeout(connect, retryDelay);
    retryDelay = Math.min(retryDelay * 2, MAX_RETRY);
  }

  function connect() {
    if (stopped) return;
    url = getClashWsUrl() + '/connections';
    watchdog = setTimeout(recover, FRAME_TIMEOUT);
    socket.subscribe(
      url,
      (message) => {
        try {
          const snapshot = readSnapshot(JSON.parse(message));
          // Keep RPC alive until the replacement stream actually delivers data.
          stopPolling();
          onData(snapshot);
          attempt = 0;
          retryDelay = INITIAL_RETRY;
          clearTimeout(watchdog);
          watchdog = setTimeout(recover, FRAME_TIMEOUT);
        } catch (error) {
          logger.warn('[SOCKET]', 'Invalid connections frame', error);
          recover();
        }
      },
      recover,
    );
  }

  // Browsers can print failed WebSocket URLs themselves. Use authenticated
  // LuCI RPC whenever direct access would require a secret in the URL.
  if (canUseDirectClashApi()) {
    watchdog = setTimeout(startPolling, FRAME_TIMEOUT);
    void getClashApiSecret()
      .then((secret) => {
        if (stopped) return;
        clearTimeout(watchdog);
        if (secret) startPolling();
        else connect();
      })
      .catch(() => {
        clearTimeout(watchdog);
        startPolling();
      });
  } else startPolling();

  return () => {
    stopped = true;
    stopPolling();
    clearTimeout(retryTimer);
    disconnect();
  };
}
