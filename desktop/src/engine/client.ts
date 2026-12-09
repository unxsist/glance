// The connection to one engine: sign in, keep the newest state, pass frames
// on in order, send commands and match their replies, and come back by
// itself when the engine goes away. No UI and no framework in here.

import {
  type Command,
  type EngineState,
  type FramePatch,
  type Hello,
  type Reply,
  parseFrame,
  parseHello,
  parseState,
} from "./protocol";
import type { EngineAddress, EngineSocket, SocketFactory } from "./socket";

/**
 * Where the connection stands, in the order a user meets them:
 * - `idle`: nothing asked for yet.
 * - `connecting`: the first attempt at this address.
 * - `unreachable`: nothing answers there; still trying.
 * - `refused`: the engine answers but does not accept the token; not retrying.
 * - `connected`
 * - `lost`: it was connected and went away; trying to get back.
 */
export type Phase = "idle" | "connecting" | "unreachable" | "refused" | "connected" | "lost";

export interface ClientStatus {
  phase: Phase;
  address: EngineAddress | null;
  /** The engine's or the socket's own words about the last failure. */
  detail: string | null;
}

/** Where frames go. Resolve false when a patch could not be applied; the client then asks for the whole frame. */
export type FrameSink = (patch: FramePatch) => Promise<boolean>;

export interface Timers {
  setTimeout(fn: () => void, ms: number): unknown;
  clearTimeout(handle: unknown): void;
  setInterval(fn: () => void, ms: number): unknown;
  clearInterval(handle: unknown): void;
  now(): number;
}

const realTimers: Timers = {
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (h) => clearTimeout(h as ReturnType<typeof setTimeout>),
  setInterval: (fn, ms) => setInterval(fn, ms),
  clearInterval: (h) => clearInterval(h as ReturnType<typeof setInterval>),
  now: () => Date.now(),
};

export interface ClientOptions {
  socket: SocketFactory;
  onStatus?: (status: ClientStatus) => void;
  onState?: (state: EngineState) => void;
  onHello?: (hello: Hello) => void;
  onFrame?: FrameSink;
  timers?: Timers;
  /** Waits between attempts, in ms; the last one repeats. */
  backoff?: number[];
  /** How long a command may go unanswered, in ms. */
  commandTimeout?: number;
  /** The engine drops a socket it has not heard from for 45 s. */
  pingInterval?: number;
  /** A socket that has been silent this long is taken for dead, in ms. */
  silenceLimit?: number;
}

/** The engine closes with this code when it does not accept the token. */
export const CLOSE_UNAUTHORIZED = 4401;

export class CommandError extends Error {}

interface Pending {
  resolve: (reply: Reply) => void;
  reject: (error: Error) => void;
  timer: unknown;
}

export class EngineClient {
  status: ClientStatus = { phase: "idle", address: null, detail: null };
  state: EngineState | null = null;
  hello: Hello | null = null;

  private readonly options: ClientOptions;
  private readonly timers: Timers;
  private readonly backoff: number[];
  private socket: EngineSocket | null = null;
  private authed = false;
  private everConnected = false;
  private attempt = 0;
  private retryTimer: unknown = null;
  private pingTimer: unknown = null;
  private lastHeard = 0;
  private sequence = 0;
  private pending = new Map<number, Pending>();
  /** The frame version each board's picture is at, and the decode queue that keeps patches in order. */
  private versions = new Map<string, number>();
  private chains = new Map<string, Promise<void>>();

  constructor(options: ClientOptions) {
    this.options = options;
    this.timers = options.timers ?? realTimers;
    this.backoff = options.backoff ?? [400, 800, 1500, 3000, 5000];
  }

  /** Connects to `address`, replacing any connection there was. */
  connect(address: EngineAddress): void {
    this.teardown();
    this.everConnected = false;
    this.attempt = 0;
    this.state = null;
    this.hello = null;
    this.setStatus({ phase: "connecting", address, detail: null });
    this.open();
  }

  /** Stops for good (until the next `connect`). */
  disconnect(): void {
    this.teardown();
    this.setStatus({ phase: "idle", address: null, detail: null });
  }

  /** Tries again now instead of waiting for the next attempt. */
  retryNow(): void {
    const address = this.status.address;
    if (!address || this.status.phase === "connected" || this.status.phase === "idle") return;
    if (this.status.phase === "refused") {
      this.connect(address);
      return;
    }
    this.clearRetry();
    this.closeSocket();
    this.open();
  }

  /** Sends a command and resolves with the engine's reply; rejects with its error text (or after `timeout` ms). */
  command(command: Command, timeout?: number): Promise<Reply> {
    const socket = this.socket;
    if (!socket || !this.authed) return Promise.reject(new CommandError("Not connected to the engine."));
    const id = ++this.sequence;
    return new Promise<Reply>((resolve, reject) => {
      const timer = this.timers.setTimeout(() => {
        this.pending.delete(id);
        reject(new CommandError("The engine did not answer."));
      }, timeout ?? this.options.commandTimeout ?? 20000);
      this.pending.set(id, { resolve, reject, timer });
      socket.send(JSON.stringify({ ...command, id }));
    });
  }

  /** Sends a command nobody waits for (pointer moves). */
  post(command: Command): void {
    if (this.socket && this.authed) this.socket.send(JSON.stringify(command));
  }

  // MARK: connection

  private open(): void {
    const address = this.status.address;
    if (!address) return;
    this.authed = false;
    let socket: EngineSocket;
    try {
      socket = this.options.socket(address);
    } catch (error) {
      this.closed(null, 0, String(error));
      return;
    }
    this.socket = socket;
    this.lastHeard = this.timers.now();
    socket.onopen = () => {
      if (this.socket !== socket) return;
      socket.send(JSON.stringify({ op: "auth", token: address.token }));
    };
    socket.ontext = (text) => {
      if (this.socket === socket) this.received(text);
    };
    socket.onbinary = (data) => {
      if (this.socket === socket) this.frame(data);
    };
    socket.onclose = (code, reason) => this.closed(socket, code, reason);
  }

  private received(text: string): void {
    this.lastHeard = this.timers.now();
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(text) as Record<string, unknown>;
    } catch {
      return;
    }
    switch (message.type) {
      case "auth":
        if (message.ok !== true) {
          // The close that follows carries the code; remember the words.
          this.refusal = typeof message.error === "string" ? message.error : "wrong or missing token";
          return;
        }
        this.authed = true;
        this.everConnected = true;
        this.attempt = 0;
        this.versions.clear();
        this.hello = parseHello(message.hello);
        this.options.onHello?.(this.hello);
        this.startPing();
        this.setStatus({ phase: "connected", address: this.status.address, detail: null });
        break;
      case "state":
        this.state = parseState(message.state);
        this.options.onState?.(this.state);
        break;
      case "reply": {
        const id = typeof message.id === "number" ? message.id : -1;
        const waiting = this.pending.get(id);
        if (!waiting) return;
        this.pending.delete(id);
        this.timers.clearTimeout(waiting.timer);
        if (message.ok === true) {
          const { type: _type, id: _id, ...rest } = message;
          waiting.resolve({ ...rest, ok: true, board: typeof message.board === "string" ? message.board : undefined });
        } else {
          waiting.reject(new CommandError(typeof message.error === "string" ? message.error : "The engine refused."));
        }
        break;
      }
      default:
        break;
    }
  }

  private refusal: string | null = null;

  private closed(socket: EngineSocket | null, code: number, reason: string): void {
    if (socket !== this.socket) return;
    this.socket = null;
    this.stopPing();
    this.failPending("The connection to the engine was lost.");
    const address = this.status.address;
    if (!address) return;
    if (code === CLOSE_UNAUTHORIZED || this.refusal !== null) {
      const detail = this.refusal ?? reason;
      this.refusal = null;
      this.setStatus({ phase: "refused", address, detail: detail || null });
      return;
    }
    const wait = this.backoff[Math.min(this.attempt, this.backoff.length - 1)] ?? 5000;
    this.attempt += 1;
    this.setStatus({ phase: this.everConnected ? "lost" : "unreachable", address, detail: reason || null });
    this.retryTimer = this.timers.setTimeout(() => {
      this.retryTimer = null;
      this.open();
    }, wait);
  }

  private startPing(): void {
    this.stopPing();
    const every = this.options.pingInterval ?? 5000;
    const limit = this.options.silenceLimit ?? 20000;
    this.pingTimer = this.timers.setInterval(() => {
      const socket = this.socket;
      if (!socket) return;
      if (this.timers.now() - this.lastHeard > limit) {
        // A sleeping laptop or a frozen engine: no close ever arrives.
        socket.close();
        this.closed(socket, 0, "no answer");
        return;
      }
      socket.send('{"op":"ping"}');
    }, every);
  }

  private stopPing(): void {
    if (this.pingTimer !== null) this.timers.clearInterval(this.pingTimer);
    this.pingTimer = null;
  }

  private clearRetry(): void {
    if (this.retryTimer !== null) this.timers.clearTimeout(this.retryTimer);
    this.retryTimer = null;
  }

  private closeSocket(): void {
    const socket = this.socket;
    this.socket = null;
    this.authed = false;
    if (socket) {
      socket.onopen = socket.ontext = socket.onbinary = socket.onclose = null;
      socket.close();
    }
  }

  private teardown(): void {
    this.clearRetry();
    this.stopPing();
    this.closeSocket();
    this.refusal = null;
    this.failPending("The connection to the engine was closed.");
  }

  private failPending(message: string): void {
    for (const waiting of this.pending.values()) {
      this.timers.clearTimeout(waiting.timer);
      waiting.reject(new CommandError(message));
    }
    this.pending.clear();
  }

  private setStatus(status: ClientStatus): void {
    this.status = status;
    this.options.onStatus?.(status);
  }

  // MARK: frames

  /**
   * One frame message. Patches are applied in order per board; a crop only
   * goes on top of the version it was made from, otherwise the whole frame
   * is asked for again. Every frame is acknowledged, applied or not: the
   * engine holds back after two unacknowledged ones.
   */
  private frame(data: ArrayBuffer): void {
    this.lastHeard = this.timers.now();
    const socket = this.socket;
    const patch = parseFrame(data);
    const ack = () => {
      if (this.socket === socket) socket?.send('{"op":"ack"}');
    };
    if (!patch) {
      ack();
      return;
    }
    const resync = () => {
      if (this.socket === socket) socket?.send(JSON.stringify({ op: "resync", board: patch.board }));
    };
    const previous = this.chains.get(patch.board) ?? Promise.resolve();
    const next = previous.then(async () => {
      try {
        if (this.socket !== socket) return;
        if (patch.base !== 0 && patch.base !== this.versions.get(patch.board)) {
          resync();
          return;
        }
        const applied = this.options.onFrame ? await this.options.onFrame(patch) : true;
        if (applied) this.versions.set(patch.board, patch.version);
        else resync();
      } catch {
        resync();
      } finally {
        ack();
      }
    });
    this.chains.set(patch.board, next);
  }
}
