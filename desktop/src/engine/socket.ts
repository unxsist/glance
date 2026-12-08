// One connection to an engine's studio socket. The client is written
// against this small interface so the same code runs over the app's Rust
// pipe, a browser WebSocket, the built-in sample engine and the tests' fakes.

export interface EngineAddress {
  /** `http://host:port`, as in the engine's control.json. */
  url: string;
  token: string;
}

export interface EngineSocket {
  onopen: (() => void) | null;
  ontext: ((text: string) => void) | null;
  onbinary: ((data: ArrayBuffer) => void) | null;
  /** Called once, also when the connection never opened. */
  onclose: ((code: number, reason: string) => void) | null;
  send(text: string): void;
  close(): void;
}

export type SocketFactory = (address: EngineAddress) => EngineSocket;

/** `http://host:port` to `ws://host:port/studio/socket`. */
export function socketURL(engineURL: string): string {
  const url = new URL(engineURL);
  url.protocol = url.protocol === "https:" ? "wss:" : "ws:";
  url.pathname = "/studio/socket";
  url.search = "";
  url.hash = "";
  return url.toString();
}

/**
 * A plain browser WebSocket. The engine refuses a socket whose Origin is
 * not its own address, so this only works for a page the engine (or a proxy
 * in front of it, as in `npm run dev`) serves; the app itself goes through
 * the Rust pipe instead.
 */
export const browserSocket: SocketFactory = (address) => {
  const ws = new WebSocket(socketURL(address.url));
  ws.binaryType = "arraybuffer";
  const socket: EngineSocket = {
    onopen: null,
    ontext: null,
    onbinary: null,
    onclose: null,
    send: (text) => {
      if (ws.readyState === WebSocket.OPEN) ws.send(text);
    },
    close: () => ws.close(),
  };
  ws.onopen = () => socket.onopen?.();
  ws.onmessage = (event) => {
    if (typeof event.data === "string") socket.ontext?.(event.data);
    else socket.onbinary?.(event.data as ArrayBuffer);
  };
  ws.onclose = (event) => socket.onclose?.(event.code, event.reason);
  return socket;
};
