import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { logger } from '../logger.service';
import { socket } from '../socket.service';

class FakeWebSocket {
  static CONNECTING = 0;
  static OPEN = 1;
  static instances: FakeWebSocket[] = [];

  readyState = FakeWebSocket.CONNECTING;
  private listeners = new Map<string, Array<(event: Event) => void>>();

  constructor(_url: string) {
    FakeWebSocket.instances.push(this);
  }

  addEventListener(type: string, listener: (event: Event) => void) {
    const listeners = this.listeners.get(type) || [];
    listeners.push(listener);
    this.listeners.set(type, listeners);
  }

  emit(type: string) {
    for (const listener of this.listeners.get(type) || []) {
      listener(new Event(type));
    }
  }

  close() {}
  send() {}
}

describe('socket service', () => {
  beforeEach(() => {
    socket.resetAll();
    FakeWebSocket.instances = [];
    vi.stubGlobal('WebSocket', FakeWebSocket);
  });

  afterEach(() => {
    socket.resetAll();
    vi.unstubAllGlobals();
  });

  it('keeps the initial subscriber when the first connection fails', () => {
    const onError = vi.fn();

    socket.subscribe('ws://router.test', vi.fn(), onError);
    FakeWebSocket.instances[0].emit('error');

    expect(onError).toHaveBeenCalledOnce();
  });

  it('removes closed sockets so subsequent subscribe or connect can reconnect', () => {
    const onError = vi.fn();

    socket.subscribe('ws://router.test', vi.fn(), onError);
    expect(FakeWebSocket.instances).toHaveLength(1);

    FakeWebSocket.instances[0].emit('close');
    expect(onError).toHaveBeenCalledWith('Connection closed');

    socket.subscribe('ws://router.test', vi.fn(), onError);
    expect(FakeWebSocket.instances).toHaveLength(2);
  });
});

it('does not forward a socket URL, thrown message or event target even on synchronous failure', () => {
  const url =
    'ws://user:PRIVATE_MARKER@host/PRIVATE_MARKER?token=PRIVATE_MARKER';
  const handler = vi.fn();
  vi.stubGlobal('WebSocket', FakeWebSocket);
  try {
    logger.clear();
    socket.subscribe(
      url,
      () => {
        throw new Error('PRIVATE_MARKER');
      },
      handler,
    );
    const ws = FakeWebSocket.instances[FakeWebSocket.instances.length - 1];
    ws.emit('open');
    ws.emit('message');
    ws.emit('error');
    ws.emit('close');
    vi.stubGlobal(
      'WebSocket',
      class {
        constructor() {
          throw new Error('PRIVATE_MARKER');
        }
      },
    );
    socket.subscribe(url, vi.fn(), handler);
    expect(handler).toHaveBeenCalledTimes(3);
    expect(logger.getLogs()).not.toContain('PRIVATE_MARKER');
    expect(
      handler.mock.calls.every(
        ([reason]) =>
          typeof reason === 'string' && !reason.includes('PRIVATE_MARKER'),
      ),
    ).toBe(true);
  } finally {
    socket.resetAll();
    vi.unstubAllGlobals();
  }
});
