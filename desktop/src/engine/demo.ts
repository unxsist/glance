// The built-in sample engine: it speaks the studio protocol from memory, so
// the app can be looked at without an engine (a build without one), and so the
// tests and the pixel comparison against the mock-ups have fixed data.
//
// The data is what the chosen mock-ups show: two boards (Desk on USB, Shelf
// on Wi-Fi), one permission and one question waiting, six sessions running.
// Beyond the mock-ups it has what every other view needs: Wi-Fi, a wall,
// widgets, pages being made, the screen mirror, the command-line tools and
// the self-test, answered the way the engine answers them (the `api` command
// carries the control API; see engine/extras.ts). Nothing here reaches a
// board or an agent.

import { type Command, encodeFrame } from "./protocol";
import type { EngineSocket, SocketFactory } from "./socket";

/**
 * Which sample to show:
 * - `boards`: the mock-ups' data, two requests waiting.
 * - `quiet`: the same boards and sessions with nothing waiting.
 * - `deck`: as `boards`, with Desk showing its deck page.
 * - `empty`: nothing plugged in, no agents.
 * - `flash`: as `boards`, with a second board on USB that has no Glance yet.
 * - `wall`: as `boards`, with a third board and the three hung as a wall.
 * - `make`: as `boards`, with a page made and waiting to be installed.
 * - `refuse`: as `boards`, on an engine that runs no widgets (Windows), saying why.
 */
export type DemoScenario = "boards" | "quiet" | "deck" | "empty" | "flash" | "wall" | "make" | "refuse";

export const demoScenarios: readonly DemoScenario[] = ["boards", "quiet", "deck", "empty", "flash", "wall", "make", "refuse"];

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
  theme?: string | null;
  autoDim?: boolean;
  attentionLED?: boolean;
  awayDim?: boolean;
  customPages?: boolean;
  /** What its light sensor reads, when it has one. */
  light?: number | null;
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

/** Pages a board can be given beyond the catalog: the agents' own, and the mirror. */
const extraPages: (DemoPage & { source: string; summary: string })[] = [
  { id: "agent-feed", name: "Agent feed", source: "agent", summary: "Cards and questions from agents." },
  { id: "agent-canvas", name: "Agent canvas", source: "agent", summary: "Drawings from agents." },
  { id: "screen-mirror", name: "Screen mirror", source: "catalog", summary: "A screen or window of this computer, live; tap to switch colour and holo" },
];

/** The pages a wall can show, as the engine lists them. */
const wallPages = [
  { id: "split", name: "Each board its own", summary: "Every board shows its own pages" },
  { id: "wall-clock", name: "Panoramic clock", summary: "Hours, minutes and seconds a board each, one seconds rail along the wall" },
  { id: "wall-pulse", name: "Wall pulse", summary: "The agents' heartbeat as one monitor trace sweeping across every board" },
  { id: "wall-matrix", name: "Wall rain", summary: "Digital rain over the whole wall; falls between boards, spells the time on glass" },
  { id: "wall-media", name: "Wall media", summary: "Pictures and videos from the media folder across the whole wall" },
  { id: "wall-align", name: "Align", summary: "Test card for setting the spacing between boards by eye" },
];

/** What a board shows of a wall page, in the sample: the page's own picture, or the test card. */
const wallScreens: Record<string, string> = { "wall-clock": "clock", "wall-pulse": "pulse", "wall-matrix": "matrix", "wall-media": "playing" };

const themeNames: Record<string, string> = { neon: "Neon", amber: "Amber", matrix: "Matrix" };

// MARK: Pictures the sample makes itself (the wall's test card, video frames)

const crcTable = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n += 1) {
    let c = n;
    for (let k = 0; k < 8; k += 1) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

/** An RGB picture as a PNG (stored, not compressed: the sample only hands it to the app next door). */
export function pngFromRGB(width: number, height: number, rgb: Uint8Array): Uint8Array {
  const row = width * 3 + 1;
  const raw = new Uint8Array(row * height);
  for (let y = 0; y < height; y += 1) raw.set(rgb.subarray(y * width * 3, (y + 1) * width * 3), y * row + 1);
  const blocks = Math.max(1, Math.ceil(raw.length / 65535));
  const z = new Uint8Array(2 + raw.length + blocks * 5 + 4);
  z[0] = 0x78;
  z[1] = 0x01;
  let o = 2;
  for (let i = 0; i < raw.length || (i === 0 && raw.length === 0); i += 65535) {
    const n = Math.min(65535, raw.length - i);
    z[o++] = i + n >= raw.length ? 1 : 0;
    z[o++] = n & 255;
    z[o++] = n >> 8;
    z[o++] = ~n & 255;
    z[o++] = (~n >> 8) & 255;
    z.set(raw.subarray(i, i + n), o);
    o += n;
    if (raw.length === 0) break;
  }
  let a = 1;
  let b = 0;
  for (const byte of raw) {
    a = (a + byte) % 65521;
    b = (b + a) % 65521;
  }
  new DataView(z.buffer).setUint32(o, ((b << 16) | a) >>> 0);
  const chunk = (type: string, data: Uint8Array): Uint8Array => {
    const out = new Uint8Array(12 + data.length);
    const view = new DataView(out.buffer);
    view.setUint32(0, data.length);
    for (let i = 0; i < 4; i += 1) out[4 + i] = type.charCodeAt(i);
    out.set(data, 8);
    let c = 0xffffffff;
    for (let i = 4; i < 8 + data.length; i += 1) c = crcTable[(c ^ out[i]!) & 255]! ^ (c >>> 8);
    view.setUint32(8 + data.length, (c ^ 0xffffffff) >>> 0);
    return out;
  };
  const header = new Uint8Array(13);
  new DataView(header.buffer).setUint32(0, width);
  new DataView(header.buffer).setUint32(4, height);
  header.set([8, 2, 0, 0, 0], 8);
  const parts = [new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", header), chunk("IDAT", z), chunk("IEND", new Uint8Array(0))];
  const png = new Uint8Array(parts.reduce((n, part) => n + part.length, 0));
  let at = 0;
  for (const part of parts) {
    png.set(part, at);
    at += part.length;
  }
  return png;
}

/** One board's part of the wall's test card: lines that run on across the boards when the spacing is right. */
function testCard(rect: { x: number; y: number }, name: string): Uint8Array {
  const w = 320;
  const h = 240;
  const rgb = new Uint8Array(w * h * 3);
  const put = (x: number, y: number, r: number, g: number, b: number) => {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    const i = (y * w + x) * 3;
    rgb[i] = r;
    rgb[i + 1] = g;
    rgb[i + 2] = b;
  };
  for (let y = 0; y < h; y += 1) {
    for (let x = 0; x < w; x += 1) {
      const wx = x + rect.x;
      const wy = y + rect.y;
      put(x, y, 5, 7, 13);
      if (wx % 40 === 0 || wy % 40 === 0) put(x, y, 0, 60, 72);
      if (Math.abs(((wx - wy) % 120 + 120) % 120) < 2) put(x, y, 0, 229, 255);
      if (Math.abs(((wx + wy) % 120 + 120) % 120) < 2) put(x, y, 255, 43, 214);
      if (x < 2 || y < 2 || x >= w - 2 || y >= h - 2) put(x, y, 0, 229, 255);
    }
  }
  // The board's name as a block of light in the middle: enough to tell which is which.
  const bar = Math.min(200, 20 + name.length * 14);
  for (let y = 112; y < 128; y += 1) for (let x = 160 - bar / 2; x < 160 + bar / 2; x += 1) put(Math.round(x), y, 216, 243, 255);
  return pngFromRGB(w, h, rgb);
}

const toBase64 = (bytes: Uint8Array): string => {
  let text = "";
  for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(text);
};

const fromBase64 = (text: string): Uint8Array => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

/** What the engine's reply to a command carries besides ok and error. */
type DemoReply = { ok: boolean; error?: string; board?: string; [field: string]: unknown };

/** A control API answer, as the `api` command passes it on. */
const answer = (status: number, body: unknown): DemoReply => (status >= 400 ? { ok: false, error: str(obj(body).error) || `HTTP ${status}`, status, body } : { ok: true, status, body });
const fail = (status: number, error: string): DemoReply => answer(status, { error });
const obj = (v: unknown): Record<string, unknown> => (v !== null && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {});
const str = (v: unknown): string => (typeof v === "string" ? v : "");

/** What a hook install would change, per agent, as the engine shows it. */
const hookFiles: Record<string, { path: string; diff: string; removeDiff: string }> = {
  claude: {
    path: "~/.claude/settings.json",
    diff: [
      "@@ -1,4 +1,14 @@",
      " {",
      '   "model": "opus",',
      '+  "hooks": {',
      '+    "SessionStart": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "async": true }] }],',
      '+    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "async": true }] }],',
      '+    "PreToolUse": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "async": true }] }],',
      '+    "PermissionRequest": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "timeout": 660 }] }],',
      '+    "PostToolUse": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "async": true }] }],',
      '+    "Notification": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "async": true }] }],',
      '+    "Stop": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "async": true }] }],',
      '+    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "glancectl", "args": ["hook", "claude"], "timeout": 2 }] }]',
      "+  },",
      '   "theme": "dark"',
      " }",
    ].join("\n"),
    removeDiff: "",
  },
  codex: {
    path: "~/.codex/hooks.json",
    diff: [
      "@@ -0,0 +1,8 @@",
      "+{",
      '+  "hooks": {',
      '+    "SessionStart": [{ "hooks": [{ "type": "command", "command": "glancectl hook codex", "async": true }] }],',
      '+    "PermissionRequest": [{ "hooks": [{ "type": "command", "command": "glancectl hook codex" }] }],',
      '+    "Stop": [{ "hooks": [{ "type": "command", "command": "glancectl hook codex", "async": true }] }],',
      '+    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "glancectl hook codex", "timeout": 2 }] }]',
      "+  }",
      "+}",
    ].join("\n"),
    removeDiff: "",
  },
  opencode: {
    path: "~/.config/opencode/plugins/glance.js",
    diff: ["@@ -0,0 +1,3 @@", "+// Glance: reports this OpenCode's sessions to the boards.", '+import { glance } from "glancectl/opencode";', "+export const Glance = glance({ command: \"glancectl\" });"].join("\n"),
    removeDiff: "",
  },
};

/** The self-test, as an engine on Linux with two boards writes it. */
const doctorLines = [
  { level: "ok", area: "system", text: "Linux x86_64, engine 0.9.0" },
  { level: "ok", area: "config", text: "~/.config/glance/config.json" },
  { level: "ok", area: "assets", text: "fonts and pictures found" },
  { level: "ok", area: "firmware", text: "stable 0.5.1 for 2432s024 and 2432s028" },
  { level: "ok", area: "cli", text: "glancectl on PATH" },
  { level: "ok", area: "serial", text: "1 port: /dev/ttyUSB0 (CH340)" },
  { level: "ok", area: "board", text: "Desk: live on USB, firmware 0.5.1, 12 fps" },
  { level: "ok", area: "board", text: "Shelf: live on Wi-Fi, firmware 0.5.1, signal -58 dBm" },
  { level: "ok", area: "wifi", text: "listening on UDP and TCP 47475, 1 board paired" },
  { level: "ok", area: "control", text: "http://127.0.0.1:47474 (this computer only)" },
  { level: "ok", area: "opencode", text: "http://127.0.0.1:4096: live" },
  { level: "ok", area: "hooks", text: "Claude Code: reporting" },
  { level: "info", area: "hooks", text: "OpenCode: reports by itself" },
  { level: "warn", area: "hooks", text: "Codex: no hooks yet; install them to see its sessions" },
  { level: "ok", area: "widgets", text: "~/.config/glance/widgets: 3 widgets" },
  { level: "ok", area: "runtimes", text: "deno 2.5.6, node 22.21.0, python3 3.13.7" },
  { level: "ok", area: "sandbox", text: "sandboxed with bubblewrap: reads and network allowed, writes only to the folder it was given" },
];

function sampleBoards(): DemoBoard[] {
  return [
    { id: "240ac4d35e01", name: "Desk", transport: "usb", path: "/dev/ttyUSB0", page: "cockpit", pages: [...catalog], brightness: 0.8, flipped: false, baud: "2.00 Mbaud", status: "live", attentionLED: true, light: 412 },
    { id: "240ac4d35e02", name: "Shelf", transport: "wifi", path: "192.168.0.42", page: "playing", pages: [...catalog], brightness: 0.6, flipped: false, baud: "Wi-Fi", status: "live", theme: "amber", autoDim: true, light: 96 },
  ];
}

interface DemoWidget {
  name: string;
  title: string;
  state: "running" | "waiting" | "failed";
  message?: string;
  stderr?: string[];
}

function sampleWidgets(): DemoWidget[] {
  return [
    { name: "git-status", title: "Git status", state: "running" },
    { name: "world-clock", title: "World clock", state: "waiting" },
    { name: "github-actions", title: "CI runs", state: "failed", message: "exited with status 1", stderr: ["gh: not logged in to any GitHub hosts.", "Run gh auth login to authenticate."] },
  ];
}

interface DemoMade {
  name: string;
  title: string;
  summary: string;
  requests: string[];
}

function sampleMade(): DemoMade[] {
  return [
    { name: "made-weather", title: "Weather", summary: "Today and the next three days", requests: ["the weather here, with three days ahead", "bigger numbers, and amber when it rains"] },
    { name: "made-pomodoro", title: "Pomodoro", summary: "25 minutes on, 5 off, tap to start", requests: ["a pomodoro timer I can start by tapping"] },
  ];
}

interface DemoJob {
  id: string;
  prompt: string;
  refine: string | null;
  agent: string;
  status: string;
  tick: number;
  boards: string[];
  name: string;
  timer: ReturnType<typeof setInterval> | null;
}

/** The code a sample page comes with, for "Read the code". */
const sampleSource = `// glance: interval=1m title="Pull requests"
// made: "my open pull requests and whether their checks pass"
import { ago, draw, run, short, show, type Command } from "../glance.ts";

type Check = { status: string; conclusion: string | null };
type PR = { number: number; title: string; createdAt: string; statusCheckRollup: Check[] };

const prs: PR[] = JSON.parse(run("gh", ["pr", "list", "--author", "@me", "--json", "number,title,createdAt,statusCheckRollup"]));
const state = (p: PR) =>
  p.statusCheckRollup.some((c) => c.conclusion === "FAILURE") ? "fail"
  : p.statusCheckRollup.some((c) => c.status !== "COMPLETED") ? "running" : "pass";
const tone = { pass: "ok", running: "accent", fail: "danger" } as const;
const word = { pass: "PASS", running: "RUNS", fail: "FAIL" } as const;

const page: Command[] = [draw.background(), draw.header("PULL REQUESTS", \`\${prs.length} OPEN\`)];
prs.slice(0, 4).forEach((p, i) => {
  const y = 32 + i * 50, s = state(p);
  page.push(
    draw.rect(8, y, 304, 44, { color: \`\${tone[s]}@0.08\`, chamfer: 6 }),
    draw.rect(8, y, 3, 44, { color: tone[s] }),
    draw.text(\`#\${p.number}\`, 18, y + 5, { font: "labelBold", color: "dim" }),
    draw.text(short(p.title, 30), 18, y + 21, { font: "label", color: "text", maxWidth: 230 }),
    draw.badge(258, y + 6, word[s], tone[s]),
    draw.text(ago(Date.parse(p.createdAt)), 300, y + 26, { font: "small", color: "dim", align: "right" }),
  );
});
show(page);
`;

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
function sampleHooks(): { kind: string; name: string; state: string; current: boolean; target: string; version: string }[] {
  return [
    { kind: "claude", name: "Claude Code", state: "reporting", current: true, target: "~/.claude/settings.json", version: "2.1.4" },
    { kind: "opencode", name: "OpenCode", state: "self", current: true, target: "~/.config/opencode/plugins/glance.js", version: "1.4.2" },
    { kind: "codex", name: "Codex", state: "silent", current: true, target: "~/.codex/hooks.json", version: "0.71.0" },
  ];
}

/** The state of one sample engine; every socket made from it shares it. */
export class DemoEngine {
  boards: DemoBoard[];
  sessions: DemoSession[];
  deck: DemoDeckPage[];
  hooks: ReturnType<typeof sampleHooks>;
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
  /** Boards on Wi-Fi: the network each has, whether this computer holds its key. */
  wireless = new Map<string, { ssid: string; paired: boolean; rssi: number; address: string }>();
  /** Boards paired here over Wi-Fi that have not been on the network since the engine started (`pairAway`). */
  away: { id: string; name: string }[] = [];
  /** Boards hung as a wall, in rows; null when every board is on its own. */
  wall: { rows: string[][]; spacing: { x: number; y: number }; page: string; pages: string[]; pinned: string[]; together: { companion: boolean; prompts: boolean; alert: boolean }; arranging: { order: string[]; boards: string[] } | null } | null = null;
  widgets: DemoWidget[];
  made: DemoMade[];
  jobs: DemoJob[] = [];
  private nextJob = 1;
  /** What this engine says when asked for widgets or pages, where it has none (Windows). */
  readonly refusal: string | null;
  /** Pages a board without a list of its own shows. */
  defaultPages = catalog.slice(0, 5).map((p) => p.id);
  mirror = { look: "holo" as "holo" | "colour", fps: 4, frame: null as Uint8Array | null, at: 0 };
  /** Pictures shown on boards' canvas pages, by board. */
  private canvases = new Map<string, Uint8Array>();
  folders = { config: "~/.config/glance/config.json", widgets: "~/.config/glance/widgets", media: null as string | null };
  control = { port: 47474 };
  tools = { linked: false };
  private arrangeColumns = 3;
  private arrangedFresh = false;
  private videoFrames = 0;
  hosts: { id: string; name: string; connection: string; live: boolean; detail: string | null; url: string | null }[];

  constructor(scenario: DemoScenario, screens: DemoScreens) {
    this.screens = screens;
    this.empty = scenario === "empty";
    this.refusal = scenario === "refuse" ? "Glance runs widgets only inside a sandbox, and has none on Windows yet, so widgets and making pages are off here. The pages that come with Glance work." : null;
    this.widgets = this.empty || this.refusal ? [] : sampleWidgets();
    this.made = this.empty || this.refusal ? [] : sampleMade();
    this.hosts = this.empty ? [] : [{ id: "local", name: "OpenCode", connection: "Live", live: true, detail: null, url: "http://127.0.0.1:4096" }];
    this.boards = this.empty ? [] : sampleBoards();
    if (!this.empty) this.wireless.set("240ac4d35e02", { ssid: "Home", paired: true, rssi: -58, address: "192.168.0.42" });
    if (scenario === "wall") {
      this.boards.push({ id: "240ac4d35e03", name: "Window", transport: "usb", path: "/dev/ttyUSB1", page: "clock", pages: [...catalog], brightness: 0.8, flipped: true, baud: "2.00 Mbaud", status: "live" });
      this.wall = {
        rows: [this.boards.map((b) => b.id)], spacing: { x: 4.5, y: 4.5 }, page: "split", pages: ["split", "wall-clock", "wall-pulse", "wall-align"], pinned: [],
        together: { companion: true, prompts: true, alert: true }, arranging: null,
      };
    }
    if (scenario === "make") {
      this.jobs.push({ id: "20261209-1", prompt: "my open pull requests and whether their checks pass", refine: null, agent: "claude", status: "ready", tick: 40, boards: [], name: "pull-requests", timer: null });
    }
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
        theme: b.theme ?? null, themeName: themeNames[b.theme ?? this.settings.theme] ?? "Neon", customPages: b.customPages === true,
        attentionLED: b.attentionLED === true, awayDim: b.awayDim === true, light: b.light ?? null,
        id: b.id, name: b.name, kind: b.transport === "virtual" ? "virtual" : "serial", transport: b.transport, path: b.path,
        status: b.status, statusLabel: b.status === "live" ? "Live" : b.status === "connecting" ? "Connecting" : "Unplugged", error: null, page: b.page,
        pages: b.pages.map((p) => ({ id: p.id, name: p.name, summary: "", source: "catalog" })),
        brightness: b.brightness, flipped: b.flipped, autoDim: b.autoDim === true, nightDim: this.settings.nightDim.has(b.id), attention: b.page === "cockpit" ? waiting : 0,
        identified: true,
        firmware: b.transport === "virtual" ? null : { version: "0.5.1", panel: "ST7789", touch: "XPT2046", uid: b.id, model: "ESP32-2432S024", modelId: "2432s024", screen: '2.4"' },
        link: { fps: 12, bps: 21000, frames: 48210, bytes: 91234567, timeouts: 0, errors: 0, rate: b.baud },
      })),
      wall: this.wallState(),
      pages: [
        ...catalog.map((p) => ({ id: p.id, name: p.name, summary: "", source: "catalog" })),
        ...extraPages.map((p) => ({ id: p.id, name: p.name, summary: p.summary, source: p.source })),
        ...this.widgets.map((w) => ({ id: `widget:${w.name}`, name: w.title, summary: `${w.name}.ts`, source: "widget" })),
        ...this.made.map((m) => ({ id: `widget:${m.name}`, name: m.title, summary: `${m.name}.ts`, source: "widget" })),
      ],
      defaultPages: this.defaultPages,
      mirror: { look: this.mirror.look, fps: this.mirror.fps, live: Date.now() - this.mirror.at < 3000, boards: this.boards.filter((b) => b.page === "screen-mirror").map((b) => b.id) },
      folders: this.folders,
      cockpit: {
        sessions: this.sessions.length,
        running: this.sessions.filter((s) => s.status === "running").length,
        attention: waiting,
        agentQuestions: 0,
        hosts: this.hosts,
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
      widgets: this.widgets.map((w) => ({
        id: `widget:${w.name}`, name: w.name, title: w.title, path: `${this.folders.widgets}/${w.name}.ts`, state: w.state, message: w.message ?? null,
        in: w.state === "running" ? null : 42, frames: w.state === "failed" ? 0 : 1284, runs: w.state === "failed" ? 3 : 96, stderr: w.stderr ?? [],
      })),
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
      control: {
        running: true, lan: this.settings.lan, port: this.control.port,
        addresses: this.settings.lan ? [`http://127.0.0.1:${this.control.port}/studio/`, `http://192.0.2.24:${this.control.port}/studio/`] : [`http://127.0.0.1:${this.control.port}/studio/`],
      },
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
  perform(command: Command): DemoReply | Promise<DemoReply> {
    const board = "board" in command ? this.boards.find((b) => b.id === command.board) : undefined;
    if ("board" in command && !board) return { ok: false, error: `unknown board ${command.board}` };
    switch (command.op) {
      case "page": {
        if (!board!.pages.some((p) => p.id === command.page)) return { ok: false, error: `board has no page ${command.page}` };
        board!.page = command.page;
        board!.showing = null;
        this.canvases.delete(board!.id);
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
        if (command.port !== undefined && (!Number.isInteger(command.port) || command.port < 1024 || command.port > 65535)) return { ok: false, error: "port is 1024 to 65535" };
        if (command.lan !== undefined) this.settings.lan = command.lan;
        if (command.port !== undefined) this.control.port = command.port;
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
        if (command.phase === "up") this.arrangeTap(board!.id);
        return { ok: true };
      case "attention":
        return { ok: true };
      case "pages": {
        const known = new Map([...catalog, ...extraPages, ...this.widgets.map((w) => ({ id: `widget:${w.name}`, name: w.title })), ...this.made.map((m) => ({ id: `widget:${m.name}`, name: m.title }))].map((p) => [p.id, p]));
        const unknown = command.pages.find((p) => !known.has(p));
        if (unknown) return { ok: false, error: `unknown page ${unknown}` };
        if (command.pages.length === 0) return { ok: false, error: "a board needs at least one page" };
        board!.pages = command.pages.map((id) => ({ id, name: known.get(id)!.name }));
        board!.customPages = true;
        if (!command.pages.includes(board!.page)) board!.page = command.pages[0]!;
        this.changed([board!.id]);
        return { ok: true };
      }
      case "resetPages":
        board!.pages = [...catalog];
        board!.customPages = false;
        break;
      case "theme":
        if (command.theme !== null && !themeNames[command.theme]) return { ok: false, error: `unknown theme ${command.theme}` };
        board!.theme = command.theme;
        break;
      case "autoDim":
        board!.autoDim = command.on;
        break;
      case "attentionLED":
        board!.attentionLED = command.on;
        break;
      case "awayDim":
        board!.awayDim = command.on;
        break;
      case "button":
        // As a virtual board's BOOT button: a press is the next page, a long press turns the picture round.
        if (board!.transport !== "virtual") return { ok: true };
        if (command.long) {
          board!.flipped = !board!.flipped;
          break;
        }
        return this.perform({ op: "swipe", board: board!.id, direction: "left" });
      case "swipe": {
        if (command.direction !== "left" && command.direction !== "right") return { ok: true };
        const at = board!.pages.findIndex((p) => p.id === board!.page);
        const step = command.direction === "left" ? 1 : board!.pages.length - 1;
        board!.page = board!.pages[(at + step) % board!.pages.length]!.id;
        board!.showing = null;
        this.canvases.delete(board!.id);
        this.changed([board!.id]);
        return { ok: true };
      }
      case "api":
        return this.api(command);
      case "hookPlan": {
        const file = hookFiles[command.agent];
        const hook = this.hooks.find((h) => h.kind === command.agent);
        if (!file || !hook) return { ok: false, error: `${command.agent} is not on this computer` };
        const removing = command.remove === true;
        const diff = removing ? file.diff.replace(/^\+/gm, "-").replace(/^@@ -0,0 \+1,(\d+) @@/m, "@@ -1,$1 +0,0 @@") : file.diff;
        const created = !removing && file.diff.startsWith("@@ -0,0");
        return { ok: true, changes: [{ path: file.path, created, deleted: removing && command.agent === "opencode", diff }], stamp: `${command.agent}-${removing ? "remove" : "add"}-${hook.state}` };
      }
      case "hookApply": {
        const hook = this.hooks.find((h) => h.kind === command.agent);
        if (!hook) return { ok: false, error: `${command.agent} is not on this computer` };
        if (command.stamp !== undefined && command.stamp !== `${command.agent}-${command.remove ? "remove" : "add"}-${hook.state}`) {
          return { ok: false, error: "the settings changed since this preview; look at the change again" };
        }
        hook.state = command.remove ? (command.agent === "opencode" ? "self" : "silent") : "reporting";
        hook.current = true;
        break;
      }
      case "widgetsInfo":
        return {
          ok: true, folder: this.folders.widgets, sandbox: this.refusal ? "not sandboxed (no bubblewrap or sandbox-exec available here)" : "sandboxed with bubblewrap: reads and network allowed, writes only to the folder it was given",
          runtimes: [
            { name: "bun", path: null },
            { name: "node", path: this.refusal ? null : "/usr/bin/node" },
            { name: "deno", path: this.refusal ? null : "~/.deno/bin/deno" },
            { name: "python3", path: "/usr/bin/python3" },
          ],
          refusal: this.refusal, examples: true,
        };
      case "widgetExamples": {
        if (this.refusal) return { ok: false, error: this.refusal };
        const have = new Set(this.widgets.map((w) => w.name));
        const all = ["git-status", "world-clock", "github-actions", "system-load", "weather"];
        const installed = all.filter((n) => !have.has(n));
        for (const name of installed) this.widgets.push({ name, title: name.split("-").map((w) => w[0]!.toUpperCase() + w.slice(1)).join(" "), state: "running" });
        this.changed([]);
        return { ok: true, installed, skipped: all.filter((n) => have.has(n)) };
      }
      case "widgetsRescan":
        if (this.refusal) return { ok: false, error: this.refusal };
        break;
      case "picture": {
        const png = fromBase64(command.data);
        if (png.length < 8) return { ok: false, error: "that is not a PNG or JPEG picture" };
        this.canvases.set(board!.id, png);
        this.changed([board!.id]);
        return { ok: true };
      }
      case "mirrorFrame": {
        this.mirror.frame = fromBase64(command.data);
        const fresh = Date.now() - this.mirror.at >= 3000;
        this.mirror.at = Date.now();
        const showing = this.boards.filter((b) => b.page === "screen-mirror").map((b) => b.id);
        if (showing.length > 0 || fresh) this.changed(showing);
        return { ok: true, wanted: showing.length > 0 };
      }
      case "mirror":
        if (command.look) this.mirror.look = command.look;
        if (command.fps !== undefined) this.mirror.fps = Math.max(1, Math.min(10, Math.round(command.fps)));
        break;
      case "folders": {
        if (command.widgets !== undefined) {
          if (this.refusal) return { ok: false, error: this.refusal };
          if (command.widgets !== null && !command.widgets.startsWith("/") && !command.widgets.startsWith("~")) return { ok: false, error: "give the whole path of a folder" };
          this.folders.widgets = command.widgets ?? "~/.config/glance/widgets";
        }
        if (command.media !== undefined) {
          if (command.media !== null && !command.media.startsWith("/") && !command.media.startsWith("~")) return { ok: false, error: "give the whole path of a folder" };
          this.folders.media = command.media;
        }
        break;
      }
      case "defaultPages": {
        const unknown = command.pages.find((p) => !catalog.some((c) => c.id === p) && !extraPages.some((c) => c.id === p));
        if (unknown) return { ok: false, error: `unknown page ${unknown}` };
        if (command.pages.length === 0) return { ok: false, error: "a board needs at least one page" };
        this.defaultPages = [...command.pages];
        break;
      }
      case "pair": {
        if (!/^https?:\/\/[^/]+/.test(command.url)) return { ok: false, error: "the address starts with http:// and names the other computer" };
        if (command.code.trim().length < 4) return { ok: false, error: "the code is the one glance-watch pair-code printed there" };
        // As the engine: the token is kept, and the engine follows the new computer once it restarts.
        const host = command.url.replace(/^https?:\/\//, "").replace(/[:/].*$/, "");
        return { ok: true, host: command.name?.trim() || host, file: "~/.config/glance/hosts.json" };
      }
      case "doctor":
        return { ok: true, lines: this.refusal ? [...doctorLines.filter((l) => !["runtimes", "sandbox", "widgets"].includes(l.area)), { level: "info", area: "widgets", text: this.refusal }] : doctorLines };
      case "toolsInfo":
        return {
          ok: true, folder: "/opt/glance/bin",
          tools: ["glancectl", "glanced"].map((name) => ({ name, bundled: `/opt/glance/bin/${name}`, onPath: this.tools.linked ? `~/.local/bin/${name}` : null, same: this.tools.linked })),
          folders: [
            { path: "~/.local/bin", full: "~/.local/bin", onPath: true, writable: true, exists: true },
            { path: "/usr/local/bin", full: "/usr/local/bin", onPath: true, writable: false, exists: true },
          ],
          link: true,
        };
      case "toolsLink":
        if (command.folder !== "~/.local/bin") return { ok: false, error: `${command.folder} is not writable; pick another folder` };
        this.tools.linked = true;
        return { ok: true, linked: ["glancectl", "glanced"].map((n) => `~/.local/bin/${n}`) };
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

  /** A board paired here over Wi-Fi that is not on the network, as after the engine started without it. */
  pairAway(id: string, name: string): void {
    if (this.away.some((a) => a.id === id) || this.boards.some((b) => b.id === id)) return;
    this.away.push({ id, name });
    this.changed([]);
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
    const png = await this.picture(board);
    if (!png) return null;
    const version = (this.versions.get(board.id) ?? 0) + 1;
    this.versions.set(board.id, version);
    return encodeFrame({ board: board.id, version, base: 0, x: 0, y: 0, width: 640, height: 480, png });
  }

  /** What a board shows now: a request, a picture it was given, the mirror, its part of the wall, or its page. */
  private async picture(board: DemoBoard): Promise<Uint8Array | null> {
    if (board.showing) return this.screens("permission");
    const given = this.canvases.get(board.id);
    if (given) return given;
    if (board.page === "screen-mirror") return this.mirror.frame ?? this.screens("screen-mirror");
    const wall = this.wall;
    if (wall && wall.rows.flat().includes(board.id) && !wall.pinned.includes(board.id)) {
      if (wall.page === "wall-align") {
        const rect = (this.wallState()?.boards as { id: string; rect: { x: number; y: number } }[] | undefined)?.find((b) => b.id === board.id)?.rect;
        return testCard(rect ?? { x: 0, y: 0 }, board.name);
      }
      if (wallScreens[wall.page]) return this.screens(wallScreens[wall.page]!);
    }
    return this.screens(board.page);
  }

  private changed(boards: string[]): void {
    for (const socket of this.sockets) socket.push(boards);
  }

  // MARK: The wall

  /** The wall as the engine reports it: each board's picture on one canvas, in panel pixels, bezels included. */
  wallState(): Record<string, unknown> | null {
    const w = this.wall;
    if (!w) return null;
    // The 2.4" board, as the engine measures it (WallGeometry.swift).
    const outline = { width: 478.5, height: 284.5, left: 85.5, top: 22 };
    const perMM = 320 / 48.96;
    const pitchX = outline.width + w.spacing.x * perMM;
    const pitchY = outline.height + w.spacing.y * perMM;
    const raw = w.rows.flatMap((row, r) =>
      row.map((id, c) => {
        const b = this.boards.find((x) => x.id === id);
        const flipped = b?.flipped ?? false;
        const left = flipped ? outline.width - outline.left - 320 : outline.left;
        const top = flipped ? outline.height - outline.top - 240 : outline.top;
        return { id, b, row: r, column: c, flipped, sx: c * pitchX + left, sy: r * pitchY + top, ox: c * pitchX, oy: r * pitchY };
      }),
    );
    const minX = Math.min(...raw.map((r) => r.sx));
    const minY = Math.min(...raw.map((r) => r.sy));
    const round1 = (v: number) => Math.round(v * 10) / 10;
    const boards = raw.map((r) => {
      const pinned = w.pinned.includes(r.id);
      const own = pinned || w.page === "split";
      return {
        id: r.id, name: r.b?.name ?? r.id, column: r.column, row: r.row, flipped: r.flipped, pinned, live: r.b?.status === "live",
        role: w.arranging ? "arranging" : !r.b ? "missing" : pinned ? "pinned" : own ? "own" : "wall", page: own ? (r.b?.page ?? null) : null,
        rect: { x: Math.round(r.sx - minX), y: Math.round(r.sy - minY), w: 320, h: 240 }, outline: { x: round1(r.ox - minX), y: round1(r.oy - minY) },
      };
    });
    const gap = (mm: number, edge: number) => Math.round(edge + mm * perMM);
    return {
      mode: w.arranging ? "arranging" : w.page === "split" ? "split" : "span", page: w.page, pages: w.pages,
      width: Math.max(...boards.map((b) => b.rect.x + 320)), height: Math.max(...boards.map((b) => b.rect.y + 240)),
      columns: Math.max(...w.rows.map((r) => r.length)), rows: w.rows.length,
      gap: { x: w.rows.some((r) => r.length > 1) ? gap(w.spacing.x, outline.width - 320) : null, y: w.rows.length > 1 ? gap(w.spacing.y, outline.height - 240) : null },
      boards,
      settings: { rows: w.rows, spacing: w.spacing, pages: w.pages, pinned: w.pinned, together: w.together, sync: "aligned" },
      sync: { mode: "aligned", frames: 18234, stragglers: 0, fps: 11.8, skewMedianMs: 3.1, skew95Ms: 7.4, skewMaxMs: 12, framesApart: 0, latencyMs: {} },
      arranging: w.arranging,
    };
  }

  private wallAPI(method: string, rest: string[], body: Record<string, unknown>): DemoReply {
    const known = (id: unknown) => typeof id === "string" && this.boards.some((b) => b.id === id);
    const wallBoards = () => this.wall?.rows.flat() ?? [];
    const snapshot = () => answer(200, { wall: this.wallState(), pages: wallPages });
    const route = `${method} ${rest.join("/")}`;
    switch (route) {
      case "GET ":
        return snapshot();
      case "PUT ": {
        let rows: string[][];
        if (Array.isArray(body.rows)) rows = (body.rows as unknown[]).map((r) => (Array.isArray(r) ? r.filter((x): x is string => typeof x === "string") : []));
        else if (Array.isArray(body.boards)) {
          const ids = (body.boards as unknown[]).filter((x): x is string => typeof x === "string");
          const columns = Math.max(1, Math.min(ids.length, typeof body.columns === "number" ? body.columns : ids.length));
          rows = [];
          for (let i = 0; i < ids.length; i += columns) rows.push(ids.slice(i, i + columns));
        } else return fail(400, "body needs \"rows\" or \"boards\"");
        rows = rows.filter((r) => r.length > 0);
        const ids = rows.flat();
        if (ids.length < 2) return fail(400, "a wall needs at least two boards");
        if (new Set(ids).size !== ids.length) return fail(400, "a board can be in the wall once");
        const unknown = ids.find((id) => !known(id));
        if (unknown) return fail(404, `no board ${unknown}`);
        this.wall = {
          rows, spacing: this.wall?.spacing ?? { x: 4.5, y: 4.5 }, page: "split", pages: this.wall?.pages ?? ["split", "wall-clock", "wall-pulse", "wall-matrix", "wall-media"],
          pinned: [], together: this.wall?.together ?? { companion: true, prompts: true, alert: true }, arranging: null,
        };
        this.changed(ids);
        return snapshot();
      }
      case "PATCH ": {
        const w = this.wall;
        if (!w) return fail(404, "no wall; arrange boards into one first");
        const spacing = obj(body.spacing);
        for (const axis of ["x", "y"] as const) {
          const v = spacing[axis];
          if (v === undefined) continue;
          if (typeof v !== "number" || v < -30 || v > 200) return fail(400, "spacing is -30 to 200 mm");
          w.spacing[axis] = Math.round(v * 10) / 10;
        }
        if (Array.isArray(body.pages)) {
          const pages = (body.pages as unknown[]).filter((p): p is string => typeof p === "string" && wallPages.some((x) => x.id === p));
          w.pages = pages.length > 0 ? pages : ["split"];
        }
        if (Array.isArray(body.pinned)) w.pinned = (body.pinned as unknown[]).filter((p): p is string => typeof p === "string" && wallBoards().includes(p));
        const together = obj(body.together);
        for (const key of ["companion", "prompts", "alert"] as const) if (typeof together[key] === "boolean") w.together[key] = together[key] as boolean;
        this.changed(wallBoards());
        return snapshot();
      }
      case "DELETE ": {
        const ids = wallBoards();
        this.wall = null;
        this.changed(ids);
        return answer(200, { wall: null, pages: wallPages });
      }
      case "POST arrange": {
        const ids = Array.isArray(body.boards) ? (body.boards as unknown[]).filter((x): x is string => typeof x === "string") : this.boards.filter((b) => b.status === "live").map((b) => b.id);
        if (ids.length < 2) return fail(400, "a wall needs at least two boards");
        const unknown = ids.find((id) => !known(id));
        if (unknown) return fail(404, `no board ${unknown}`);
        this.arrangeColumns = typeof body.columns === "number" ? body.columns : ids.length;
        if (!this.wall) {
          this.wall = { rows: [ids], spacing: { x: 4.5, y: 4.5 }, page: "split", pages: ["split", "wall-clock", "wall-pulse", "wall-matrix", "wall-media"], pinned: [], together: { companion: true, prompts: true, alert: true }, arranging: null };
          this.arrangedFresh = true;
        }
        this.wall.arranging = { order: [], boards: ids };
        this.changed(ids);
        return snapshot();
      }
      case "DELETE arrange": {
        const w = this.wall;
        if (!w?.arranging) return snapshot();
        const ids = w.arranging.boards;
        w.arranging = null;
        if (this.arrangedFresh) this.wall = null;
        this.arrangedFresh = false;
        this.changed(ids);
        return snapshot();
      }
      case "POST identify":
        if (!this.wall) return fail(404, "no wall; arrange boards into one first");
        return answer(200, { identifying: true, seconds: typeof body.seconds === "number" ? body.seconds : 5 });
      case "POST page": {
        const w = this.wall;
        if (!w) return fail(404, "no wall; arrange boards into one first");
        const page = str(body.page);
        if (!wallPages.some((p) => p.id === page)) return fail(404, `no wall page ${page}`);
        w.page = page;
        this.changed(wallBoards());
        return snapshot();
      }
      default:
        return fail(404, `unknown wall endpoint ${method} /v1/wall/${rest.join("/")}`);
    }
  }

  /** A tap while the boards are being arranged: the next board in reading order. */
  private arrangeTap(board: string): void {
    const w = this.wall;
    if (!w?.arranging || !w.arranging.boards.includes(board) || w.arranging.order.includes(board)) return;
    w.arranging.order.push(board);
    if (w.arranging.order.length === w.arranging.boards.length) {
      const order = w.arranging.order;
      const columns = Math.max(1, this.arrangeColumns);
      w.rows = [];
      for (let i = 0; i < order.length; i += columns) w.rows.push(order.slice(i, i + columns));
      w.arranging = null;
      this.arrangedFresh = false;
    }
    this.changed(this.wall?.rows.flat() ?? []);
  }

  // MARK: Wi-Fi

  private wirelessJSON(): Record<string, unknown> {
    const paired = [...this.boards.filter((b) => this.wireless.get(b.id)?.paired).map((b) => b.id), ...this.away.map((a) => a.id)];
    return {
      host: { running: true, port: 47475, bind: "0.0.0.0", error: null, pairedBoards: paired, offers: 3, handshakes: 14, failedHandshakes: 0 },
      boards: this.boards.filter((b) => b.transport !== "virtual").map((b) => ({
        id: b.id, name: b.name, link: b.status === "unplugged" ? "none" : b.transport, firmwareSupportsWireless: true,
        pairedHere: this.wireless.get(b.id)?.paired ?? false, keyMatches: this.wireless.get(b.id)?.paired ? true : null,
        address: b.transport === "wifi" ? b.path : null, status: this.wirelessStatus(b),
      })).concat(this.away.map((a) => ({
        id: a.id, name: a.name, link: "none", firmwareSupportsWireless: true, pairedHere: true, keyMatches: null, address: null,
        status: { state: "LOOKING FOR HOST", configured: true, ssid: "Home", rssi: null, address: null, host: null, keyID: null, connects: 0, drops: 0, lastError: null },
      }))),
    };
  }

  private wirelessStatus(b: DemoBoard): Record<string, unknown> {
    const w = this.wireless.get(b.id);
    if (!w) return { state: "OFF", configured: false, ssid: "", rssi: null, address: null, host: null, keyID: null, connects: 0, drops: 0, lastError: null };
    const online = b.transport === "wifi" && b.status === "live";
    return {
      state: online ? "ONLINE" : b.transport === "usb" ? "STANDBY (USB)" : "LOOKING FOR HOST", configured: true, ssid: w.ssid,
      rssi: online ? w.rssi : null, address: online ? w.address : null, host: online ? "192.0.2.24:47475" : null, keyID: w.paired ? "5e01c0de" : null,
      connects: online ? 9 : 0, drops: online ? 1 : 0, lastError: null,
    };
  }

  private wirelessAPI(method: string, rest: string[], body: Record<string, unknown>): DemoReply {
    if (method === "GET" && rest.length === 0) return answer(200, this.wirelessJSON());
    if (method !== "POST" || rest.length !== 1) return fail(404, `unknown wireless endpoint ${method} /v1/wireless/${rest.join("/")}`);
    if (rest[0] === "unpair" && this.away.some((a) => a.id === body.board)) {
      this.away = this.away.filter((a) => a.id !== body.board);
      this.changed([]);
      return answer(200, { board: body.board, unpaired: true });
    }
    const board = this.boards.find((b) => b.id === body.board);
    if (!board) return fail(404, `no board ${str(body.board)}`);
    switch (rest[0]) {
      case "setup": {
        const ssid = str(body.ssid);
        if (typeof body.ssid !== "string") return fail(400, "ssid is required");
        if (board.transport !== "usb" || board.status !== "live") return fail(503, `${board.name} is not plugged in by USB`);
        if (ssid.length === 0 || ssid.length > 32) return fail(409, "the network name is 1 to 32 characters");
        this.wireless.set(board.id, { ssid, paired: true, rssi: -61, address: "192.168.0.57" });
        this.changed([]);
        return answer(200, this.wirelessStatus(board));
      }
      case "forget":
        if (board.status !== "live") return fail(503, `${board.name} is not connected`);
        this.wireless.delete(board.id);
        this.changed([]);
        return answer(200, this.wirelessStatus(board));
      case "unpair": {
        const w = this.wireless.get(board.id);
        if (w) w.paired = false;
        this.changed([]);
        return answer(200, { board: board.id, unpaired: true });
      }
      case "refresh":
        return answer(200, { board: board.id, asked: true });
      default:
        return fail(404, `unknown wireless endpoint ${method} /v1/wireless/${rest[0]}`);
    }
  }

  // MARK: Making pages

  private jobJSON(job: DemoJob): Record<string, unknown> {
    // The steps a job goes through, by tick (250 ms each): reading, finding the data, writing, looking, checking.
    const t = job.tick;
    const stage = job.status !== "working" ? "done" : t < 4 ? "reading" : t < 12 ? "exploring" : t < 24 ? "writing" : t < 32 ? "previewing" : "checking";
    const order = ["reading", "exploring", "writing", "previewing", "checking", "done"];
    const at = order.indexOf(stage);
    const finished = job.status === "ready" || job.status === "installed";
    const step = (id: string, label: string, i: number, detail: string | null) => ({
      id, label, state: finished || at > i ? "done" : at === i ? (job.status === "working" ? "active" : "failed") : "pending", detail,
    });
    const labels: Record<string, string> = {
      ready: "Ready to install", installed: "Installed", failed: "Could not make it", cancelled: "Cancelled", discarded: "Discarded",
    };
    const working: Record<string, string> = { reading: "Reading the brief", exploring: "Finding the data", writing: "Writing the page", previewing: "Looking at draft 1", checking: "Checking it", done: "Done" };
    const activityAll = [
      { kind: "tool", text: "read BRIEF.md" },
      { kind: "tool", text: "shell: gh pr list --author @me --json title,statusCheckRollup" },
      { kind: "text", text: "Three open pull requests; two have passing checks." },
      { kind: "tool", text: `write ${job.name}.ts` },
      { kind: "tool", text: "shell: ./try" },
      { kind: "text", text: "The list fits; the third title is cut with an ellipsis." },
      { kind: "tool", text: "glance check" },
    ];
    const activity = activityAll.slice(0, Math.min(activityAll.length, Math.ceil((t + 1) / 6)));
    const ready = finished;
    const agentName = job.agent === "codex" ? "Codex" : "Claude Code";
    return {
      id: job.id, version: job.tick, prompt: job.prompt, kind: job.refine ? "refine" : "make", refine: job.refine, boards: job.boards, origin: "desktop",
      agent: job.agent, agentName, model: null, status: job.status, stage, stageLabel: job.status === "working" ? working[stage] : labels[job.status] ?? job.status,
      progress: ready ? 1 : Math.min(0.95, t / 40), attempt: 1, maxAttempts: 3, started: 0, elapsed: Math.round(t * 1.4), finished: ready ? 1 : null,
      costUSD: job.agent === "codex" ? null : Math.round(t * 0.0011 * 10000) / 10000, tokens: job.agent === "codex" ? { input: t * 900, output: t * 140 } : null,
      message: job.status === "failed" ? "The check failed three times: the page drew nothing." : null,
      summary: ready ? "Your open pull requests, each with its checks: green when they pass, blue while they run, red when they fail." : null,
      steps: [
        step("read", "Read the brief", 0, null),
        step("explore", "Find the data", 1, t >= 4 ? "gh pr list --author @me" : null),
        step("write", "Write the page", 2, t >= 12 ? `${job.name}.ts` : null),
        step("look", "Look at it", 3, t >= 24 ? "draft 1" : null),
        step("check", "Check it", 4, null),
      ],
      activity, drafts: t >= 24 ? 1 : 0, hasDraft: t >= 24,
      check: ready ? { ok: true, problems: [{ severity: "warning", code: "slow", message: "The first run took 2.1 s; pages should draw within 2 s." }] } : null, checks: [],
      manifest: ready ? { title: "Pull requests", summary: "Your open pull requests and their checks" } : null,
      trust: ready
        ? {
            programs: ["gh"], hosts: ["api.github.com"], reads: [], writes: [], environment: ["GH_TOKEN"], flags: [{ danger: false, text: "runs gh, which uses your GitHub login" }],
            schedule: "every minute", language: "TypeScript", lines: sampleSource.split("\n").length, sha256: "3f9a1c0e5b7d4e2a9c8b6f1d0e3a5c7b9d2f4e6a8c0b1d3f5e7a9c2b4d6f8e0a",
            needsCare: false, summary: ["Runs gh pr list once a minute.", "Draws the titles and a check badge per pull request.", "Writes no files."],
          }
        : null,
      file: t >= 12 ? `${job.name}.ts` : null, name: job.name, installed: job.status === "installed" ? job.name : null,
      page: job.status === "installed" ? `widget:${job.name}` : null, approvedBy: job.status === "installed" ? "desktop" : null,
    };
  }

  private makeJSON(): Record<string, unknown> {
    return {
      agents: [
        { kind: "claude", name: "Claude Code", installed: true, version: "2.1.4", path: "~/.local/bin/claude" },
        { kind: "codex", name: "Codex", installed: true, version: "0.71.0", path: "/usr/local/bin/codex" },
      ],
      agent: "claude", defaultModel: null,
      settings: this.makeSettings,
      canStart: true,
      sandbox: this.refusal ? "not sandboxed (no bubblewrap or sandbox-exec available here)" : "sandboxed with bubblewrap: reads and network allowed, writes only to the folder it was given",
      active: this.jobs.find((j) => j.status === "working")?.id ?? null,
      jobs: [...this.jobs].reverse().filter((j) => j.status !== "discarded").map((j) => this.jobJSON(j)),
      widgets: this.made.map((m) => ({ name: m.name, page: `widget:${m.name}`, file: `${m.name}.ts`, requests: m.requests, updated: 0, title: m.title, summary: m.summary, agent: "claude", model: null })),
    };
  }

  makeSettings = { agent: "auto", model: null as string | null, maxAttempts: 3, minutes: 10, budgetUSD: 1, allowRemote: false };

  private startJob(prompt: string, agent: string, refine: string | null, boards: string[]): DemoJob {
    const id = `20261209-${this.nextJob + 1}`;
    this.nextJob += 1;
    const words = prompt.toLowerCase().replace(/[^a-z0-9 ]/g, "").split(/\s+/).filter((w) => w.length > 2 && !["the", "and", "with", "that", "show", "page"].includes(w));
    const name = refine ?? (words.slice(0, 2).join("-") || "page");
    const job: DemoJob = { id, prompt, refine, agent: agent === "codex" ? "codex" : "claude", status: "working", tick: 0, boards, name, timer: null };
    job.timer = setInterval(() => {
      job.tick += 1;
      if (job.tick >= 40) {
        job.status = "ready";
        if (job.timer) clearInterval(job.timer);
        job.timer = null;
      }
      this.changed([]);
    }, 250);
    this.jobs.push(job);
    return job;
  }

  private async makeAPI(method: string, rest: string[], body: Record<string, unknown>, query: Record<string, unknown>): Promise<DemoReply> {
    const route = `${method} ${rest[0] ?? ""}`;
    if (rest.length === 0 && method === "GET") return answer(200, this.makeJSON());
    if (rest.length === 0 && method === "POST") {
      if (this.refusal) return fail(501, this.refusal);
      const prompt = str(body.prompt).trim();
      if (typeof body.prompt !== "string") return fail(400, 'body needs "prompt": the page you want, in a sentence');
      if (prompt === "") return fail(400, "Describe the page you want.");
      if (prompt.length > 2000) return fail(400, "Keep the description under 2000 characters.");
      if (this.jobs.some((j) => j.status === "working")) return fail(409, "A page is being made already. Wait for it, or cancel it.");
      const refine = typeof body.refine === "string" ? body.refine : null;
      if (refine && !this.made.some((m) => m.name === refine)) return fail(404, `no made page ${refine}`);
      const boards = Array.isArray(body.boards) ? (body.boards as unknown[]).filter((b): b is string => typeof b === "string") : [];
      const job = this.startJob(prompt, str(body.agent), refine, boards);
      this.changed([]);
      return answer(202, this.jobJSON(job));
    }
    if (route === "GET settings") return answer(200, this.makeSettings);
    if (route === "PUT settings") {
      if (typeof body.agent === "string" && ["auto", "claude", "codex"].includes(body.agent)) this.makeSettings.agent = body.agent;
      if (typeof body.maxAttempts === "number") this.makeSettings.maxAttempts = Math.max(1, Math.min(6, Math.round(body.maxAttempts)));
      if (typeof body.minutes === "number") this.makeSettings.minutes = Math.max(2, Math.min(60, body.minutes));
      if (typeof body.budgetUSD === "number") this.makeSettings.budgetUSD = Math.max(0.1, Math.min(50, body.budgetUSD));
      if (typeof body.allowRemote === "boolean") this.makeSettings.allowRemote = body.allowRemote;
      return answer(200, this.makeSettings);
    }
    if (route === "GET widgets" && rest.length === 1) return answer(200, (this.makeJSON().widgets as unknown[]));
    if (route === "GET widgets" && rest.length === 2) {
      const made = this.made.find((m) => m.name === rest[1]);
      if (!made) return fail(404, `no made page ${rest[1]}`);
      return answer(200, { name: made.name, page: `widget:${made.name}`, file: `${made.name}.ts`, requests: made.requests, title: made.title, summary: made.summary, source: sampleSource });
    }
    if (route === "GET widgets" && rest.length === 3 && rest[2] === "picture") {
      const png = await this.screens(`widget:${rest[1]}`);
      return png ? { ok: true, status: 200, contentType: "image/png", base64: toBase64(png) } : fail(404, `no picture for ${rest[1]}`);
    }
    const job = rest[0] === "jobs" ? this.jobs.find((j) => j.id === rest[1]) : undefined;
    if (rest[0] === "jobs" && !job) return fail(404, `no job ${rest[1] ?? ""}`);
    if (job && method === "GET" && rest.length === 2) return answer(200, this.jobJSON(job));
    if (job && method === "GET" && rest[2] === "picture") {
      const theme = str(query.theme) || "neon";
      if (!["neon", "amber", "matrix"].includes(theme)) return fail(400, "theme must be neon, amber or matrix");
      if (job.tick < 24) return fail(404, "no picture yet");
      const png = (theme !== "neon" && (await this.screens(`widget:${job.name}@${theme}`))) || (await this.screens(`widget:${job.name}`));
      return png ? { ok: true, status: 200, contentType: "image/png", base64: toBase64(png) } : fail(404, "no picture yet");
    }
    if (job && method === "GET" && rest[2] === "source") {
      if (job.tick < 12) return fail(404, "no source yet");
      const json = this.jobJSON(job);
      return answer(200, { file: `${job.name}.ts`, text: sampleSource, final: job.status !== "working", trust: json.trust });
    }
    if (job && method === "POST" && rest.length === 3) {
      switch (rest[2]) {
        case "cancel":
          if (job.status !== "working") return fail(409, "It is not being made any more.");
          if (job.timer) clearInterval(job.timer);
          job.timer = null;
          job.status = "cancelled";
          break;
        case "discard":
          if (job.timer) clearInterval(job.timer);
          job.timer = null;
          job.status = "discarded";
          break;
        case "approve":
        case "install": {
          if (job.status !== "ready") return fail(409, "Only a page that is ready can be installed.");
          const trust = this.jobJSON(job).trust as { sha256: string };
          if (str(body.sha256) !== trust.sha256) return fail(409, "The page changed since you looked at it. Look again, then install.");
          job.status = "installed";
          const existing = this.made.find((m) => m.name === job.name);
          if (existing) existing.requests.push(job.prompt);
          else this.made.push({ name: job.name, title: "Pull requests", summary: "Your open pull requests and their checks", requests: [job.prompt] });
          for (const id of job.boards) {
            const board = this.boards.find((b) => b.id === id);
            if (board && !board.pages.some((p) => p.id === `widget:${job.name}`)) board.pages.push({ id: `widget:${job.name}`, name: "Pull requests" });
            if (board) board.page = `widget:${job.name}`;
          }
          this.changed(job.boards);
          break;
        }
        default:
          return fail(404, `unknown job action ${rest[2]}`);
      }
      this.changed([]);
      return answer(200, this.jobJSON(job));
    }
    return fail(404, `unknown make endpoint ${method} /v1/make/${rest.join("/")}`);
  }

  // MARK: The control API, as the \`api\` command carries it

  private async api(command: Extract<Command, { op: "api" }>): Promise<DemoReply> {
    if (!command.path.startsWith("/v1/") || command.path.startsWith("/v1/studio") || command.path.includes("..")) {
      return { ok: false, error: "only /v1/ paths outside /v1/studio" };
    }
    const segments = command.path.split("?")[0]!.split("/").filter((x) => x !== "").map(decodeURIComponent);
    const body = obj(command.body);
    const query = obj(command.query);
    const [, area, ...rest] = segments;
    switch (area) {
      case "wireless":
        return this.wirelessAPI(command.method, rest, body);
      case "wall":
        return this.wallAPI(command.method, rest, body);
      case "make":
        return this.makeAPI(command.method, rest, body, query);
      case "notify": {
        if (command.method !== "POST") return fail(404, "POST /v1/notify");
        if (str(body.title) === "" && str(body.body) === "") return fail(400, "a card needs a title or a body");
        return answer(200, { shown: this.boards.filter((b) => b.status === "live").map((b) => b.id) });
      }
      case "boards": {
        const board = this.boards.find((b) => b.id === rest[0]);
        if (!board) return fail(404, `no board ${rest[0] ?? ""}`);
        if (rest[1] !== "video") return fail(404, `unknown endpoint ${command.method} ${command.path}`);
        if (command.method === "DELETE") {
          this.canvases.delete(board.id);
          this.changed([board.id]);
          return answer(200, { board: board.id, visible: false });
        }
        if (command.method !== "POST" || rest[2] !== "frame") return fail(404, `unknown endpoint ${command.method} ${command.path}`);
        const w = Number(query.w);
        const h = Number(query.h);
        const format = str(query.format) || "rgb24";
        const bpp = format === "rgba" ? 4 : format === "rgb24" ? 3 : 0;
        if (!bpp) return fail(400, "format is rgb24 or rgba");
        const data = command.body64 ? fromBase64(command.body64) : new Uint8Array(0);
        if (!(w > 0 && h > 0) || data.length !== w * h * bpp) return fail(400, `expected ${w * h * bpp} bytes for ${w}x${h} ${format}, got ${data.length}`);
        let rgb = data;
        if (bpp === 4) {
          rgb = new Uint8Array(w * h * 3);
          for (let i = 0; i < w * h; i += 1) rgb.set(data.subarray(i * 4, i * 4 + 3), i * 3);
        }
        this.canvases.set(board.id, pngFromRGB(w, h, rgb));
        this.videoFrames += 1;
        this.changed([board.id]);
        return answer(200, { board: board.id, visible: true, width: w, height: h, linkFPS: 11.6, frames: this.videoFrames });
      }
      default:
        return fail(404, `unknown endpoint ${command.method} ${command.path}`);
    }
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
        const send = (r: DemoReply) => {
          if (message.id !== undefined && this.open) this.ontext?.(JSON.stringify({ type: "reply", id: message.id, ...r }));
        };
        if (reply instanceof Promise) void reply.then(send, (e: unknown) => send({ ok: false, error: String(e) }));
        else send(reply);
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
