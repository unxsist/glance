// A socket the tests hold both ends of, and a clock they turn by hand.

import type { Timers } from "../src/engine/client";
import type { EngineAddress, EngineSocket, SocketFactory } from "../src/engine/socket";

export class FakeSocket implements EngineSocket {
  onopen: (() => void) | null = null;
  ontext: ((text: string) => void) | null = null;
  onbinary: ((data: ArrayBuffer) => void) | null = null;
  onclose: ((code: number, reason: string) => void) | null = null;
  sent: Record<string, unknown>[] = [];
  closed = false;

  constructor(readonly address: EngineAddress) {}

  send(text: string): void {
    this.sent.push(JSON.parse(text) as Record<string, unknown>);
  }
  close(): void {
    this.closed = true;
  }

  /** What the client sent with this `op`. */
  ops(op: string): Record<string, unknown>[] {
    return this.sent.filter((m) => m.op === op);
  }
  /** The engine's side: accept the connection and the token. */
  accept(state: unknown = { boards: [] }): void {
    this.onopen?.();
    this.say({ type: "auth", ok: true, hello: { display: { width: 320, height: 240 } } });
    this.say({ type: "state", state });
  }
  say(message: unknown): void {
    this.ontext?.(JSON.stringify(message));
  }
  drop(code = 1006, reason = ""): void {
    this.onclose?.(code, reason);
  }
}

export function fakeSockets(): { factory: SocketFactory; all: FakeSocket[]; last: () => FakeSocket } {
  const all: FakeSocket[] = [];
  return {
    all,
    factory: (address) => {
      const socket = new FakeSocket(address);
      all.push(socket);
      return socket;
    },
    last: () => all[all.length - 1]!,
  };
}

interface Timer {
  id: number;
  at: number;
  every: number | null;
  fn: () => void;
}

export class FakeClock implements Timers {
  private time = 0;
  private next = 1;
  private timers: Timer[] = [];

  setTimeout(fn: () => void, ms: number): unknown {
    this.timers.push({ id: this.next, at: this.time + ms, every: null, fn });
    return this.next++;
  }
  clearTimeout(handle: unknown): void {
    this.timers = this.timers.filter((t) => t.id !== handle);
  }
  setInterval(fn: () => void, ms: number): unknown {
    this.timers.push({ id: this.next, at: this.time + ms, every: ms, fn });
    return this.next++;
  }
  clearInterval(handle: unknown): void {
    this.clearTimeout(handle);
  }
  now(): number {
    return this.time;
  }
  /** Lets `ms` pass, running what comes due in order. */
  advance(ms: number): void {
    const end = this.time + ms;
    for (;;) {
      const due = this.timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0];
      if (!due) break;
      this.time = due.at;
      if (due.every === null) this.timers = this.timers.filter((t) => t !== due);
      else due.at += due.every;
      due.fn();
    }
    this.time = end;
  }
  /** Timers still waiting. */
  get pending(): number {
    return this.timers.length;
  }
}

/** Lets promise chains (frame queues, command replies) run. */
export async function settle(): Promise<void> {
  for (let i = 0; i < 10; i += 1) await Promise.resolve();
}
