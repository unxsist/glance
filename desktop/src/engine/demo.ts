// The built-in sample engine: it speaks the studio protocol from memory, so
// the app can be looked at without an engine (Windows today), and so the
// tests and the pixel comparison against the mock-ups have fixed data.
//
// The data is what the chosen mock-ups show: two boards (Desk on USB, Shelf
// on Wi-Fi), one permission and one question waiting, six sessions running.
// Nothing here reaches a board or an agent.

import { type Command, encodeFrame } from "./protocol";
import type { EngineSocket, SocketFactory } from "./socket";

/** Which sample to show. */
export type DemoScenario = "boards" | "empty";

/** The PNG of a page's screen, by page id. */
export type DemoScreens = (page: string) => Promise<Uint8Array | null>;

interface DemoPage {
  id: string;
  name: string;
}

interface DemoBoard {
  id: string;
  name: string;
  transport: "usb" | "wifi" | "virtual";
  path: string | null;
  page: string;
  pages: DemoPage[];
  brightness: number;
  flipped: boolean;
  baud: string;
}

interface DemoWaiting {
  kind: "permission" | "question";
  id: string;
  title: string;
  shown?: string;
  patterns?: string[];
  since: number;
}

interface DemoSession {
  host: string;
  id: string;
  title: string;
  project: string;
  kind: string;
  kindName: string;
  machine: string | null;
  status: string;
  statusLabel: string;
  activity: string;
  avatar: number;
  waiting: DemoWaiting[];
}

const catalog: DemoPage[] = [
  { id: "cockpit", name: "Agents" },
  { id: "playing", name: "Now playing" },
  { id: "deck", name: "Deck" },
  { id: "clock", name: "Clock" },
  { id: "pulse", name: "Pulse" },
  { id: "radar", name: "Radar" },
  { id: "burn", name: "Burn" },
  { id: "focus", name: "Focus" },
  { id: "matrix", name: "Rain" },
  { id: "clock-orbital", name: "Orbital" },
  { id: "life", name: "Life" },
];

function sampleBoards(): DemoBoard[] {
  return [
    { id: "240ac4d35e01", name: "Desk", transport: "usb", path: "/dev/ttyUSB0", page: "cockpit", pages: [...catalog], brightness: 0.8, flipped: false, baud: "2.00 Mbaud" },
    { id: "240ac4d35e02", name: "Shelf", transport: "wifi", path: "192.168.0.42", page: "playing", pages: [...catalog], brightness: 0.6, flipped: false, baud: "Wi-Fi" },
  ];
}

function sampleSessions(): DemoSession[] {
  const running = (id: string, title: string, kind: string, kindName: string, project: string, machine: string | null, activity: string, avatar: number): DemoSession => ({
    host: kind, id, title, project, kind, kindName, machine, status: "running", statusLabel: "Running", activity, avatar, waiting: [],
  });
  return [
    {
      host: "claude", id: "s-firmware", title: "Bump the firmware version and tag it", project: "glance", kind: "claude", kindName: "Claude Code",
      machine: null, status: "blocked", statusLabel: "Needs you", activity: "wants to run a command", avatar: 6,
      waiting: [{ kind: "permission", id: "req-push", title: "Run command", shown: "git push origin v0.9.0", patterns: ["git push"], since: 240 }],
    },
    {
      host: "local", id: "s-charts", title: "Pick a chart library", project: "website", kind: "opencode", kindName: "OpenCode",
      machine: null, status: "blocked", statusLabel: "Needs you", activity: "asks: which chart library should the usage page use?", avatar: 5,
      waiting: [{ kind: "question", id: "q-charts", title: "Which chart library should the usage page use?", since: 60 }],
    },
    running("s-extract", "Speed up feature extraction", "codex", "Codex", "ml-pipeline", "buildbox", "shell: python bench.py --runs 5", 6),
    running("s-webhook", "Webhook retries on the job queue", "claude", "Claude Code", "api-server", null, "bash: cargo test webhook_retry", 2),
    running("s-wishlist", "Wishlist on the product page", "opencode", "OpenCode", "storefront", null, "edit: src/pages/product.tsx", 3),
    running("s-search", "Search suggestions as you type", "claude", "Claude Code", "storefront", null, "edit: src/search/suggest.ts", 1),
    running("s-migrate", "Move the reports to the new schema", "codex", "Codex", "ml-pipeline", "buildbox", "shell: alembic upgrade head", 4),
    running("s-flaky", "Find the flaky upload test", "opencode", "OpenCode", "api-server", "buildbox", "bash: pytest tests/upload -x", 7),
  ];
}

/** The state of one sample engine; every socket made from it shares it. */
export class DemoEngine {
  boards: DemoBoard[];
  sessions: DemoSession[];
  private readonly screens: DemoScreens;
  private sockets = new Set<DemoSocket>();
  private versions = new Map<string, number>();
  private nextVirtual = 1;

  constructor(scenario: DemoScenario, screens: DemoScreens) {
    this.screens = screens;
    this.boards = scenario === "empty" ? [] : sampleBoards();
    this.sessions = scenario === "empty" ? [] : sampleSessions();
  }

  /** What `GET /v1/studio/state` would return, in the engine's own field names. */
  state(): Record<string, unknown> {
    const waiting = this.sessions.reduce((n, s) => n + s.waiting.length, 0);
    return {
      theme: "neon",
      boards: this.boards.map((b) => ({
        id: b.id, name: b.name, kind: b.transport === "virtual" ? "virtual" : "serial", transport: b.transport, path: b.path,
        status: "live", statusLabel: "Live", error: null, page: b.page,
        pages: b.pages.map((p) => ({ id: p.id, name: p.name, summary: "", source: "catalog" })),
        brightness: b.brightness, flipped: b.flipped, autoDim: false, nightDim: false, attention: b.page === "cockpit" ? waiting : 0,
        identified: true,
        firmware: b.transport === "virtual" ? null : { version: "0.4.0", panel: "ST7789", touch: "XPT2046", uid: b.id },
        link: { fps: 12, bps: 21000, frames: 48210, bytes: 91234567, timeouts: 0, errors: 0, rate: b.baud },
      })),
      wall: null,
      pages: catalog.map((p) => ({ id: p.id, name: p.name, summary: "", source: "catalog" })),
      cockpit: {
        sessions: this.sessions.length,
        running: this.sessions.filter((s) => s.status === "running").length,
        attention: waiting,
        agentQuestions: 0,
        hosts: [],
        list: this.sessions.map((s) => ({
          host: s.host, id: s.id, title: s.title, project: s.project, kind: s.kind, kindName: s.kindName, machine: s.machine,
          status: s.status, statusLabel: s.statusLabel, activity: s.activity, avatar: s.avatar,
          waiting: s.waiting.map((w) =>
            w.kind === "permission"
              ? { kind: "permission", title: w.title, detail: w.shown, shown: w.shown, whole: true, patterns: w.patterns ?? [], answers: ["once", "always", "reject"], id: w.id, host: s.host, session: s.id, since: w.since, action: "bash" }
              : { kind: "question", title: w.title, id: w.id, host: s.host, session: s.id, since: w.since },
          ),
        })),
      },
      widgets: [],
      ports: [],
      serial: false,
    };
  }

  hello(): Record<string, unknown> {
    return { version: "1", display: { width: 320, height: 240 } };
  }

  /** Runs one command the way the engine would; the reply without its id. */
  perform(command: Command): { ok: boolean; error?: string; board?: string } {
    const board = "board" in command ? this.boards.find((b) => b.id === command.board) : undefined;
    if ("board" in command && !board) return { ok: false, error: `unknown board ${command.board}` };
    switch (command.op) {
      case "page": {
        if (!board!.pages.some((p) => p.id === command.page)) return { ok: false, error: `board has no page ${command.page}` };
        board!.page = command.page;
        this.changed([board!.id]);
        return { ok: true };
      }
      case "brightness":
        board!.brightness = Math.max(0, Math.min(1, command.value));
        break;
      case "flipped":
        board!.flipped = command.on;
        break;
      case "rename":
        board!.name = command.name.slice(0, 40);
        break;
      case "addBoard": {
        const id = `02676c00000${this.nextVirtual}`;
        const name = command.name || `Virtual ${this.nextVirtual}`;
        this.nextVirtual += 1;
        this.boards.push({ id, name, transport: "virtual", path: null, page: "clock", pages: [...catalog], brightness: 1, flipped: false, baud: "in memory" });
        this.changed([id]);
        return { ok: true, board: id };
      }
      case "removeBoard":
        if (board!.transport !== "virtual") return { ok: false, error: "only virtual boards can be removed" };
        this.boards = this.boards.filter((b) => b !== board);
        break;
      case "permission": {
        const session = this.sessions.find((s) => s.host === command.host && s.waiting.some((w) => w.id === command.request));
        if (!session) return { ok: false, error: "no such request; it may have been answered already" };
        session.waiting = session.waiting.filter((w) => w.id !== command.request);
        session.status = "running";
        session.statusLabel = "Running";
        session.activity = command.decision === "reject" ? "was told no" : "shell: git push origin v0.9.0";
        break;
      }
      case "touch":
      case "attention":
      case "session":
        return { ok: true };
    }
    this.changed([]);
    return { ok: true };
  }

  /** A socket to this engine, for a client. */
  readonly socket: SocketFactory = (address) => {
    const socket = new DemoSocket(this, address.token);
    this.sockets.add(socket);
    return socket;
  };

  forget(socket: DemoSocket): void {
    this.sockets.delete(socket);
  }

  /** The whole screen of a board as a frame message. */
  async frame(board: DemoBoard): Promise<ArrayBuffer | null> {
    const png = await this.screens(board.page);
    if (!png) return null;
    const version = (this.versions.get(board.id) ?? 0) + 1;
    this.versions.set(board.id, version);
    return encodeFrame({ board: board.id, version, base: 0, x: 0, y: 0, width: 640, height: 480, png });
  }

  private changed(boards: string[]): void {
    for (const socket of this.sockets) socket.push(boards);
  }
}

/** One client's connection to the sample engine. Any token but an empty one is accepted. */
class DemoSocket implements EngineSocket {
  onopen: (() => void) | null = null;
  ontext: ((text: string) => void) | null = null;
  onbinary: ((data: ArrayBuffer) => void) | null = null;
  onclose: ((code: number, reason: string) => void) | null = null;
  private open = true;
  private authed = false;

  constructor(
    private readonly engine: DemoEngine,
    private readonly token: string,
  ) {
    this.later(() => this.onopen?.());
  }

  send(text: string): void {
    if (!this.open) return;
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(text) as Record<string, unknown>;
    } catch {
      return;
    }
    this.later(() => this.handle(message));
  }

  close(): void {
    if (!this.open) return;
    this.open = false;
    this.engine.forget(this);
    this.later(() => this.onclose?.(1000, ""), true);
  }

  /** The state, and the screens of `boards`, after something changed. */
  push(boards: string[]): void {
    if (!this.authed) return;
    this.later(() => this.ontext?.(JSON.stringify({ type: "state", state: this.engine.state() })));
    for (const id of boards) void this.sendFrame(id);
  }

  private handle(message: Record<string, unknown>): void {
    if (!this.authed) {
      if (message.op === "auth" && typeof message.token === "string" && message.token !== "" && message.token === this.token) {
        this.authed = true;
        this.ontext?.(JSON.stringify({ type: "auth", ok: true, hello: this.engine.hello() }));
        this.ontext?.(JSON.stringify({ type: "state", state: this.engine.state() }));
        for (const board of this.engine.boards) void this.sendFrame(board.id);
      } else {
        this.ontext?.(JSON.stringify({ type: "auth", ok: false, error: "wrong or missing token" }));
        this.open = false;
        this.engine.forget(this);
        this.onclose?.(4401, "unauthorized");
      }
      return;
    }
    switch (message.op) {
      case "ack":
        break;
      case "ping":
        this.ontext?.('{"type":"pong"}');
        break;
      case "resync":
        if (typeof message.board === "string") void this.sendFrame(message.board);
        break;
      default: {
        const reply = this.engine.perform(message as unknown as Command);
        if (message.id !== undefined) this.ontext?.(JSON.stringify({ type: "reply", id: message.id, ...reply }));
      }
    }
  }

  private async sendFrame(id: string): Promise<void> {
    const board = this.engine.boards.find((b) => b.id === id);
    if (!board) return;
    const frame = await this.engine.frame(board);
    if (frame && this.open) this.onbinary?.(frame);
  }

  private later(fn: () => void, evenClosed = false): void {
    queueMicrotask(() => {
      if (this.open || evenClosed) fn();
    });
  }
}
