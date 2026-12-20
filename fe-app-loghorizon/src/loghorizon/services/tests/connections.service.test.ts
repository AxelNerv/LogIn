import { afterEach, beforeEach, describe, it, expect, vi } from 'vitest';
import { watchConnections, whileVisible } from '../connections.service';
import { getClashApiSecret } from '../../methods/custom/getClashApiSecret';

vi.mock('../../methods/custom/getClashApiSecret', () => ({
  getClashApiSecret: vi.fn(),
}));

class FakeSocket extends EventTarget {
  static sockets: FakeSocket[] = [];
  constructor(readonly url: string) {
    super();
    FakeSocket.sockets.push(this);
  }
  close = vi.fn(() => {
    this.dispatchEvent(new Event('close'));
  });
  send(data: string) {
    this.dispatchEvent(new MessageEvent('message', { data }));
  }
}
const snapshot = {
  connections: [{ id: 'current' }],
  downloadTotal: 10,
  uploadTotal: 16,
};
const poll = vi.fn(async () => ({ success: true as const, data: snapshot }));
const onData = vi.fn();
const onFailure = vi.fn();
let stop: () => void;
const page = Object.assign(new EventTarget(), { hidden: false });
function hide(hidden: boolean) {
  page.hidden = hidden;
  page.dispatchEvent(new Event('visibilitychange'));
}
function start() {
  stop = whileVisible(() => watchConnections({ poll, onData, onFailure }));
  return vi.advanceTimersByTimeAsync(0);
}
beforeEach(() => {
  vi.useFakeTimers();
  vi.clearAllMocks();
  vi.stubGlobal('document', page);
  vi.stubGlobal('window', {
    location: { protocol: 'http:', hostname: 'lab.test' },
  });
  vi.stubGlobal('WebSocket', FakeSocket);
  FakeSocket.sockets = [];
  page.hidden = false;
  vi.mocked(getClashApiSecret).mockResolvedValue('');
});
afterEach(() => {
  stop?.();
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

describe('Clash snapshot transport', () => {
  it('switches immediately to RPC on failure, retries and ignores late replies after a valid frame', async () => {
    let resolve!: (value: Awaited<ReturnType<typeof poll>>) => void;
    poll.mockImplementationOnce(
      () =>
        new Promise((r) => {
          resolve = r;
        }),
    );
    await start();
    const [ws] = FakeSocket.sockets;
    expect(ws.url).toBe('ws://lab.test:9090/connections');
    ws.dispatchEvent(new Event('error'));
    ws.close();
    expect(poll).toHaveBeenCalledOnce();
    await vi.advanceTimersByTimeAsync(2200);
    expect(FakeSocket.sockets).toHaveLength(2);
    expect(poll).toHaveBeenCalledOnce();
    FakeSocket.sockets[1].send(JSON.stringify(snapshot));
    ws.send(JSON.stringify({ connections: [] }));
    resolve({ success: true, data: { ...snapshot, connections: [] } });
    await vi.advanceTimersByTimeAsync(3000);
    expect(onData).toHaveBeenCalledOnce();
    expect(onData).toHaveBeenCalledWith(snapshot);
    expect(onFailure).not.toHaveBeenCalled();
    expect(poll).toHaveBeenCalledOnce();
  });
  it('recovers from silent connections and bad frames without reporting a false empty list', async () => {
    await start();
    await vi.advanceTimersByTimeAsync(6100);
    expect(poll).toHaveBeenCalledOnce();
    await vi.advanceTimersByTimeAsync(2100);
    FakeSocket.sockets[1].send('{"error":"PRIVATE_MARKER"}');
    expect(FakeSocket.sockets[1].close).toHaveBeenCalledOnce();
    expect(onData.mock.calls.every(([x]) => x.connections.length === 1)).toBe(
      true,
    );
    await vi.advanceTimersByTimeAsync(2500);
    expect(FakeSocket.sockets).toHaveLength(2);
  });
  it.each(['https', 'secret', 'config failure'])(
    'never sends a token in a URL (%s)',
    async (mode) => {
      if (mode === 'https') window.location.protocol = 'https:';
      if (mode === 'secret')
        vi.mocked(getClashApiSecret).mockResolvedValue('PRIVATE_MARKER');
      if (mode === 'config failure')
        vi.mocked(getClashApiSecret).mockRejectedValueOnce(
          new Error('PRIVATE_MARKER'),
        );
      poll.mockRejectedValueOnce(new Error('PRIVATE_MARKER'));
      await start();
      expect(onFailure).toHaveBeenCalledOnce();
      await vi.advanceTimersByTimeAsync(2000);
      expect(onData).toHaveBeenCalledWith(snapshot);
      expect(FakeSocket.sockets).toHaveLength(0);
    },
  );
  it('stops timers, ignores stale data and reconnects once on visibility changes', async () => {
    hide(true);
    await start();
    expect(getClashApiSecret).not.toHaveBeenCalled();
    hide(false);
    hide(false);
    await vi.advanceTimersByTimeAsync(0);
    const [ws] = FakeSocket.sockets;
    ws.close();
    hide(true);
    await vi.advanceTimersByTimeAsync(60000);
    expect(onData).not.toHaveBeenCalled();
    expect(FakeSocket.sockets).toHaveLength(1);
    expect(vi.getTimerCount()).toBe(0);
    hide(false);
    await vi.advanceTimersByTimeAsync(0);
    expect(FakeSocket.sockets).toHaveLength(2);
    stop();
    expect(FakeSocket.sockets[1].close).toHaveBeenCalledOnce();
    expect(vi.getTimerCount()).toBe(0);
  });
  it('does not open a socket after deactivation during settings lookup', async () => {
    let resolve!: (s: string) => void;
    vi.mocked(getClashApiSecret).mockImplementationOnce(
      () =>
        new Promise((r) => {
          resolve = r;
        }),
    );
    await start();
    stop();
    resolve('');
    await vi.advanceTimersByTimeAsync(0);
    expect(FakeSocket.sockets).toHaveLength(0);
    expect(poll).not.toHaveBeenCalled();
  });
});
it('falls back after synchronous construction failure and retries at a bounded interval', async () => {
  const startAttempt = vi.fn();
  vi.stubGlobal(
    'WebSocket',
    class {
      constructor() {
        startAttempt();
        throw new Error('PRIVATE_MARKER');
      }
    },
  );
  await start();
  expect(poll).toHaveBeenCalledOnce();
  await vi.advanceTimersByTimeAsync(60000);
  expect(startAttempt).toHaveBeenCalledTimes(6);
  stop();
  expect(vi.getTimerCount()).toBe(0);
});

it('treats a null connections list as empty but rejects invalid RPC payloads', async () => {
  const onSnapshot = vi.fn();
  const snapshots = vi
    .fn()
    .mockResolvedValueOnce({ success: true, data: { message: 'unavailable' } })
    .mockResolvedValueOnce({
      success: true,
      data: { connections: null, downloadTotal: 0, uploadTotal: 0 },
    });
  window.location.protocol = 'https:';
  stop = watchConnections({ onData: onSnapshot, onFailure, poll: snapshots });
  await vi.advanceTimersByTimeAsync(1600);
  expect(onFailure).toHaveBeenCalledOnce();
  expect(onSnapshot).toHaveBeenCalledOnce();
  expect(onSnapshot).toHaveBeenCalledWith({
    connections: [],
    downloadTotal: 0,
    uploadTotal: 0,
  });
});
