// The built-in sample engine: it speaks the studio protocol from memory, so
// the app can be looked at without an engine (a build without one), and so the
// tests and the pixel comparison against the mock-ups have fixed data.
//
// The data is what the chosen mock-ups show: two boards (Desk on USB, Shelf
// on Wi-Fi), one permission and one question waiting, six sessions running.
// Nothing here reaches a board or an agent.

import { type Command, encodeFrame } from "./protocol";
import type { EngineSocket, SocketFactory } from "./socket";

/**
 * Which sample to show:
 * - `boards`: the mock-ups' data, two requests waiting.
 * - `quiet`: the same boards and sessions with nothing waiting.
 * - `deck`: as `boards`, with Desk showing its deck page.
 * - `empty`: nothing plugged in, no agents.
 * - `flash`: as `boards`, with a second board on USB that has no Glance yet.
 */
export type DemoScenario = "boards" | "quiet" | "deck" | "empty" | "flash";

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
  status: "live" | "connecting" | "unplugged";
  /** A request the board was asked to show in place of its page (the picture `permission`). */
  showing?: string | null;
}

interface DemoWaiting {
  kind: "permission" | "question";
  id: string;
  title: string;
  shown?: string;
  patterns?: string[];
  since: number;
}

interface DemoKey {
  label: string;
  icon: string;
  tone?: string;
  kind: string;
  value: string;
  /** The mock-up's own short line, where a rule would not arrive at it. */
  summary?: string;
  check?: string | null;
  lit?: boolean;
  /** Runs code; `allowed` false means it waits for the user. */
  code?: boolean;
  allowed?: boolean;
}

interface DemoDeckPage {
  name: string;
  keys: (DemoKey | null)[];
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
    { id: "240ac4d35e01", name: "Desk", transport: "usb", path: "/dev/ttyUSB0", page: "cockpit", pages: [...catalog], brightness: 0.8, flipped: false, baud: "2.00 Mbaud", status: "live" },
    { id: "240ac4d35e02", name: "Shelf", transport: "wifi", path: "192.168.0.42", page: "playing", pages: [...catalog], brightness: 0.6, flipped: false, baud: "Wi-Fi", status: "live" },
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
    running("s-search", "Search suggestions as you type", "claude", "Claude Code", "storefront", "buildbox", "edit: src/search/suggest.ts", 1),
    running("s-migrate", "Move the reports to the new schema", "codex", "Codex", "ml-pipeline", "buildbox", "shell: alembic upgrade head", 4),
    running("s-flaky", "Find the flaky upload test", "claude", "Claude Code", "api-server", "buildbox", "bash: pytest tests/upload -x", 7),
    { ...running("s-readme", "Rewrite the install notes", "codex", "Codex", "docs", "buildbox", "", 8), status: "idle", statusLabel: "Done" },
    { ...running("s-lint", "Turn on the stricter lint rules", "claude", "Claude Code", "api-server", "buildbox", "", 1), status: "idle", statusLabel: "Done" },
  ];
}

/** The deck of the mock-up: a page for the desk and the "Studio" page the editor shows. */
function sampleDeck(): DemoDeckPage[] {
  const code = (key: DemoKey): DemoKey => ({ code: true, allowed: true, ...key });
  return [
    {
      name: "Desk",
      keys: [
        { label: "Mute", icon: "mute", kind: "media", value: "mute" },
        { label: "Mic", icon: "mic", kind: "media", value: "mic-mute" },
        { label: "Play", icon: "play", kind: "media", value: "play-pause" },
        { label: "Next", icon: "next", kind: "media", value: "next" },
        { label: "Agents", icon: "agent", kind: "page", value: "cockpit" },
        { label: "Clock", icon: "clock", kind: "page", value: "clock" },
        { label: "Music", icon: "music", kind: "page", value: "playing" },
        code({ label: "Lock", icon: "lock", tone: "dim", kind: "keys", value: "super+l" }),
        null,
        null,
        null,
        null,
      ],
    },
    {
      name: "Studio",
      keys: [
        code({ label: "Lamp", icon: "lamp", tone: "warn", kind: "http", value: "http://lamp.local/toggle", summary: "webhook lamp/toggle", lit: true }),
        code({ label: "Build", icon: "code", tone: "ok", kind: "run", value: "make -j8", lit: true }),
        code({ label: "Tests", icon: "test", kind: "run", value: "cargo test 2>&1 | tail -1", summary: "cargo test", check: "cargo test 2>&1 | tail -1" }),
        code({ label: "Deploy", icon: "deploy", tone: "danger", kind: "run", value: "./deploy.sh staging", summary: "deploy.sh staging" }),
        { label: "Fix CI", icon: "agent", tone: "accent2", kind: "launch", value: "fix-ci", summary: "launch agent" },
        { label: "PRs", icon: "git", kind: "open", value: "https://git.example/pulls", summary: "open pull requests" },
        code({ label: "Camera", icon: "camera", kind: "keys", value: "ctrl+shift+c" }),
        { label: "Standup", icon: "calendar", kind: "open", value: "https://calendar.example/today", summary: "open calendar" },
        code({ label: "Coffee", icon: "coffee", tone: "warn", kind: "http", value: "http://machine.local/on", summary: "webhook machine/on" }),
        code({ label: "Fan", icon: "fan", kind: "run", value: "curl -s http://fan.local/toggle", summary: "curl fan.local/toggle", allowed: false }),
        { label: "Logs", icon: "bug", kind: "open", value: "https://logs.example", summary: "open log viewer" },
        { label: "Focus", icon: "timer", tone: "ok", kind: "page", value: "focus" },
      ],
    },
  ];
}

/** Which agent programs the sample computer has, as the mock-up lists them. */
function sampleHooks(): { kind: string; name: string; state: string }[] {
  return [
    { kind: "claude", name: "Claude Code", state: "reporting" },
    { kind: "opencode", name: "OpenCode", state: "self" },
    { kind: "codex", name: "Codex", state: "silent" },
  ];
}

/** The state of one sample engine; every socket made from it shares it. */
export class DemoEngine {
  boards: DemoBoard[];
  sessions: DemoSession[];
  deck: DemoDeckPage[];
  hooks: { kind: string; name: string; state: string }[];
  private readonly empty: boolean;
  private readonly screens: DemoScreens;
  private sockets = new Set<DemoSocket>();
  private versions = new Map<string, number>();
  private nextVirtual = 1;
  private nextRequest = 1;
  /** The sample's settings, as a real engine keeps them in its config. */
  settings = { theme: "neon", night: { start: 22 * 60, end: 7 * 60, level: 0.25 }, lan: false, nightDim: new Set<string>(["240ac4d35e01"]) };
  /** Serial devices: the two boards' own and, in the flash sample, a board without Glance. */
  ports: { path: string; bridge: string; product: string | null; likely: boolean }[];
  /** Flash jobs; the sample plays one out over about twelve seconds. */
  flashes = new Map<string, { image: string; phase: string; stage: string; fraction: number; chip: string | null; error: string | null; log: string[]; timer: ReturnType<typeof setInterval> | null }>();

  constructor(scenario: DemoScenario, screens: DemoScreens) {
    this.screens = screens;
    this.empty = scenario === "empty";
    this.boards = this.empty ? [] : sampleBoards();
    this.sessions = this.empty ? [] : sampleSessions();
    this.deck = sampleDeck();
    this.hooks = this.empty ? [] : sampleHooks();
    if (scenario === "deck") this.boards[0]!.page = "deck";
    this.ports = this.empty ? [] : [{ path: "/dev/ttyUSB0", bridge: "CH340", product: "USB Serial", likely: true }];
    if (scenario === "flash") this.ports.push({ path: "/dev/ttyUSB1", bridge: "CH340", product: "USB Serial", likely: true }, { path: "/dev/ttyACM0", bridge: "CDC", product: "Pico", likely: false });
    if (scenario === "quiet") {
      // Both requests were answered; the two sessions carry on.
      for (const session of this.sessions) {
        if (session.waiting.length === 0) continue;
        session.waiting = [];
        session.status = "idle";
        session.statusLabel = "Done";
        session.activity = "";
      }
    }
  }

  /** What `GET /v1/studio/state` would return, in the engine's own field names. */
  state(): Record<string, unknown> {
    const waiting = this.sessions.reduce((n, s) => n + s.waiting.length, 0);
    return {
      theme: this.settings.theme,
      boards: this.boards.map((b) => ({
        id: b.id, name: b.name, kind: b.transport === "virtual" ? "virtual" : "serial", transport: b.transport, path: b.path,
        status: b.status, statusLabel: b.status === "live" ? "Live" : b.status === "connecting" ? "Connecting" : "Unplugged", error: null, page: b.page,
        pages: b.pages.map((p) => ({ id: p.id, name: p.name, summary: "", source: "catalog" })),
        brightness: b.brightness, flipped: b.flipped, autoDim: false, nightDim: this.settings.nightDim.has(b.id), attention: b.page === "cockpit" ? waiting : 0,
        identified: true,
        firmware: b.transport === "virtual" ? null : { version: "0.5.1", panel: "ST7789", touch: "XPT2046", uid: b.id, model: "ESP32-2432S024", modelId: "2432s024", screen: '2.4"' },
        link: { fps: 12, bps: 21000, frames: 48210, bytes: 91234567, timeouts: 0, errors: 0, rate: b.baud },
      })),
      wall: null,
      pages: catalog.map((p) => ({ id: p.id, name: p.name, summary: "", source: "catalog" })),
      cockpit: {
        sessions: this.sessions.length,
        running: this.sessions.filter((s) => s.status === "running").length,
        attention: waiting,
        agentQuestions: 0,
        hosts: this.empty ? [] : [{ id: "local", name: "OpenCode", connection: "Live", live: true, detail: null, url: "http://127.0.0.1:4096" }],
        reporting: this.hooks,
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
      ports: this.ports,
      firmware: {
        channels: ["stable"],
        stable: { version: "0.5.1", models: { "2432s024": { version: "0.5.1" }, "2432s028": { version: "0.5.1" } } },
        preview: null,
        models: [
          { id: "2432s024", model: "ESP32-2432S024", screen: '2.4"' },
          { id: "2432s028", model: "ESP32-2432S028", screen: '2.8"' },
        ],
      },
      flash: [...this.flashes].map(([port, f]) => ({ port, image: f.image, phase: f.phase, stage: f.stage, fraction: f.fraction, chip: f.chip, error: f.error, log: f.log })),
      night: this.settings.night,
      control: { running: true, lan: this.settings.lan, port: 47474, addresses: this.settings.lan ? ["http://127.0.0.1:47474/studio/", "http://192.0.2.24:47474/studio/"] : ["http://127.0.0.1:47474/studio/"] },
      // The sample looks for boards the way a real engine does; it just never finds one.
      serial: true,
      deck: {
        custom: true,
        problem: null,
        pages: this.deck.map((page) => ({
          name: page.name,
          columns: 4,
          rows: 3,
          keys: page.keys.map(
            (k) =>
              k && {
                label: k.label, icon: k.icon, tone: k.tone ?? "accent", kind: k.kind, value: k.value, editable: true, check: k.check ?? null,
                summary: k.summary ?? "", waits: k.code === true && k.allowed === false, allowed: k.code === true && k.allowed !== false,
                lit: k.lit === true, runs: k.value,
              },
          ),
        })),
      },
    };
  }

  hello(): Record<string, unknown> {
    const theme = (id: string, name: string, background: string, accent: string, accent2: string, text: string) => ({ id, name, background, accent, accent2, text });
    return {
      version: "1",
      display: { width: 320, height: 240 },
      themes: [
        theme("neon", "Neon", "#05070d", "#00e5ff", "#ff2bd6", "#d8f3ff"),
        theme("amber", "Amber", "#0a0600", "#ffa400", "#ff5a1f", "#ffd9a0"),
        theme("matrix", "Matrix", "#000500", "#2bff6a", "#b8ff2b", "#c8ffd4"),
      ],
    };
  }

  /** Plays a flash out: connecting, erasing, writing in steps, verifying, done. */
  private startFlash(port: string, model: string): void {
    const image = `${model === "2432s024" ? "" : `${model}/`}glance-esp32-${model}.bin`;
    const job = { image, phase: "running", stage: "connecting", fraction: 0, chip: null as string | null, error: null as string | null, log: [`Opening ${port} at 115200 baud`, "Connecting..."], timer: null as ReturnType<typeof setInterval> | null };
    this.flashes.set(port, job);
    let tick = 0;
    const lines: Record<number, string[]> = {
      3: ["Chip is ESP32-D0WD-V3 (revision v3.1)", "Features: WiFi, BT, Dual Core, 240MHz", "Changing baud rate to 921600"],
      5: ["Erasing flash (this may take a while)..."],
      9: ["Writing 1,212,416 bytes at 0x00000000"],
    };
    job.timer = setInterval(() => {
      tick += 1;
      job.log.push(...(lines[tick] ?? []));
      if (tick < 5) job.stage = "connecting";
      else if (tick < 9) job.stage = "erasing";
      else if (tick < 49) {
        job.stage = "writing";
        job.fraction = Math.min(1, (tick - 8) / 40);
        if (tick % 8 === 0) job.log.push(`Wrote ${Math.round(job.fraction * 1184)} KB of 1184 KB`);
      } else if (tick < 53) {
        job.stage = "verifying";
        job.fraction = 1;
        if (tick === 49) job.log.push("Hash of data verified.");
      } else {
        job.stage = "done";
        job.phase = "done";
        job.chip = "ESP32-D0WD-V3";
        job.log.push("Hard resetting via RTS pin...");
        if (job.timer) clearInterval(job.timer);
        job.timer = null;
      }
      if (job.log.length > 60) job.log.splice(0, job.log.length - 60);
      this.changed([]);
    }, 250);
  }

  /** Runs one command the way the engine would; the reply without its id. */
  perform(command: Command): { ok: boolean; error?: string; board?: string } {
    const board = "board" in command ? this.boards.find((b) => b.id === command.board) : undefined;
    if ("board" in command && !board) return { ok: false, error: `unknown board ${command.board}` };
    switch (command.op) {
      case "page": {
        if (!board!.pages.some((p) => p.id === command.page)) return { ok: false, error: `board has no page ${command.page}` };
        board!.page = command.page;
        board!.showing = null;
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
        this.boards.push({ id, name, transport: "virtual", path: null, page: "clock", pages: [...catalog], brightness: 1, flipped: false, baud: "in memory", status: "live" });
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
        const asked = session.waiting.find((w) => w.id === command.request);
        session.waiting = session.waiting.filter((w) => w.id !== command.request);
        session.status = session.waiting.length > 0 ? "blocked" : "running";
        session.statusLabel = session.waiting.length > 0 ? "Needs you" : "Running";
        session.activity = command.decision === "reject" ? "was told no" : `shell: ${asked?.shown ?? ""}`;
        // A board that was showing the request goes back to its page.
        const showed = this.boards.filter((b) => b.showing === command.request);
        for (const b of showed) b.showing = null;
        this.changed(showed.map((b) => b.id));
        return { ok: true };
      }
      case "hookInstall": {
        const hook = this.hooks.find((h) => h.kind === command.agent);
        if (!hook) return { ok: false, error: `${command.agent} is not on this computer` };
        hook.state = "reporting";
        break;
      }
      case "deckKey": {
        const page = this.deck[command.page];
        if (!page || command.slot < 0 || command.slot >= 12) return { ok: false, error: "no such key" };
        const old = page.keys[command.slot] ?? null;
        const edit = command.key;
        const code = ["run", "http", "app", "keys", "text", "open"].includes(edit.kind ?? "");
        const check = edit.check === undefined ? (old?.check ?? null) : edit.check;
        // As on the board: the label, the action and the check are what was allowed; the icon and colour are not.
        const same = old !== null && old.label === edit.label && old.kind === edit.kind && old.value === edit.value && (old.check ?? null) === check;
        page.keys[command.slot] = {
          label: edit.label, icon: edit.icon ?? "sparkle", tone: edit.tone, kind: edit.kind ?? "run", value: edit.value, check,
          summary: same ? old.summary : undefined, lit: same ? old.lit : false, code, allowed: code ? same && old.allowed !== false : undefined,
        };
        break;
      }
      case "deckClear": {
        const page = this.deck[command.page];
        if (!page) return { ok: false, error: "no such page" };
        page.keys[command.slot] = null;
        break;
      }
      case "deckSwap": {
        const page = this.deck[command.page];
        if (!page) return { ok: false, error: "no such page" };
        const a = page.keys[command.a] ?? null;
        page.keys[command.a] = page.keys[command.b] ?? null;
        page.keys[command.b] = a;
        break;
      }
      case "deckAddPage":
        this.deck.push({ name: command.name.slice(0, 24) || `Page ${this.deck.length + 1}`, keys: new Array<DemoKey | null>(12).fill(null) });
        break;
      case "deckAllow": {
        const key = this.deck[command.page]?.keys[command.slot];
        if (!key) return { ok: false, error: "no such key" };
        key.allowed = true;
        break;
      }
      case "flash": {
        // As the engine: stable is the only firmware there is.
        if (command.channel !== "stable") return { ok: false, error: `there is no ${command.channel} firmware, only stable (0.5.1)` };
        if (!this.ports.some((p) => p.path === command.port)) return { ok: false, error: `nothing is plugged in on ${command.port}` };
        if (this.flashes.get(command.port)?.phase === "running") return { ok: false, error: `${command.port} is being flashed` };
        // As the engine: the model asked for, else the board on that port (the sample's are all 2.4"), else the 2.4".
        const model = command.model ?? "2432s024";
        if (!["2432s024", "2432s028"].includes(model)) return { ok: false, error: `unknown board model ${model}; models are 2432s024, 2432s028` };
        this.startFlash(command.port, model);
        break;
      }
      case "flashCancel": {
        const job = this.flashes.get(command.port);
        if (!job || job.phase !== "running") return { ok: false, error: `nothing is being flashed on ${command.port}` };
        if (job.timer) clearInterval(job.timer);
        job.timer = null;
        job.phase = "cancelled";
        job.log.push("Cancelled.");
        break;
      }
      case "night":
        this.settings.night = { start: command.start ?? this.settings.night.start, end: command.end ?? this.settings.night.end, level: command.level ?? this.settings.night.level };
        break;
      case "control":
        this.settings.lan = command.lan;
        break;
      case "globalTheme":
        this.settings.theme = command.theme;
        break;
      case "nightDim":
        if (command.on) this.settings.nightDim.add(board!.id);
        else this.settings.nightDim.delete(board!.id);
        break;
      case "hookCheck":
        break;
      case "session": {
        // The board shows that session's request, as the real one does. The sample has one picture of that.
        const asked = this.sessions.find((x) => x.host === command.host && x.id === command.session)?.waiting.find((w) => w.kind === "permission" && w.shown === "git push origin v0.9.0");
        if (!asked || board!.status !== "live") return { ok: true };
        board!.page = "cockpit";
        board!.showing = asked.id;
        this.changed([board!.id]);
        return { ok: true };
      }
      case "touch":
      case "attention":
        return { ok: true };
    }
    this.changed([]);
    return { ok: true };
  }

  // What a real engine is told by boards and agents; here a test, a recording or the console says it
  // (`window.__glanceSample` in a page opened with `?sample=`).

  /** A board goes away, starts answering, or is live again. */
  setStatus(board: string, status: DemoBoard["status"]): void {
    const found = this.boards.find((b) => b.id === board);
    if (!found) return;
    found.status = status;
    this.changed(status === "live" ? [board] : []);
  }

  /** A running session stops and asks to run a command. Returns the request's id. */
  ask(session: string, shown: string, patterns: string[] = []): string | null {
    const found = this.sessions.find((s) => s.id === session);
    if (!found) return null;
    const id = `req-${this.nextRequest++}`;
    found.waiting = [...found.waiting, { kind: "permission", id, title: "Run command", shown, patterns, since: 0 }];
    found.status = "blocked";
    found.statusLabel = "Needs you";
    found.activity = "wants to run a command";
    this.changed([]);
    return id;
  }

  /** A new session starts running. */
  begin(session: { id: string; title: string; kind: "claude" | "codex" | "opencode"; project: string; machine?: string | null; activity?: string; avatar?: number }): void {
    const names = { claude: "Claude Code", codex: "Codex", opencode: "OpenCode" };
    this.sessions = this.sessions.filter((s) => s.id !== session.id);
    // New work goes ahead of what has been running, as the engine lists it.
    const at = this.sessions.findIndex((s) => s.waiting.length === 0);
    this.sessions.splice(at < 0 ? this.sessions.length : at, 0, {
      host: session.kind === "opencode" ? "local" : session.kind, id: session.id, title: session.title, project: session.project, kind: session.kind, kindName: names[session.kind],
      machine: session.machine ?? null, status: "running", statusLabel: "Running", activity: session.activity ?? "", avatar: session.avatar ?? 2, waiting: [],
    });
    this.changed([]);
  }

  /** A session does something else, or with `activity` null finishes. */
  tell(session: string, activity: string | null): void {
    const found = this.sessions.find((s) => s.id === session);
    if (!found) return;
    if (activity === null) {
      found.status = "idle";
      found.statusLabel = "Done";
      found.activity = "";
      found.waiting = [];
    } else {
      found.activity = activity;
    }
    this.changed([]);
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
    const png = await this.screens(board.showing ? "permission" : board.page);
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
