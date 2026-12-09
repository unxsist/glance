// The engine's studio protocol, as the desktop app uses it: the state the
// engine pushes, the commands it takes and the binary frame layout. The
// engine side is app/Sources/GlanceRuntime/Studio (docs/web-studio.md).
//
// Everything that comes off the wire goes through `parseState` first, so a
// field an older engine does not send becomes a safe default instead of an
// `undefined` somewhere in a view.

export interface PageInfo {
  id: string;
  name: string;
  summary: string;
  source: "catalog" | "agent" | "widget";
}

export type BoardStatus = "connecting" | "live" | "unplugged" | "flashing" | "failed";

export interface Board {
  id: string;
  name: string;
  /** How it is attached. */
  transport: "usb" | "wifi" | "virtual";
  /** The serial port, for a board on USB. */
  path: string | null;
  status: BoardStatus;
  /** Why it failed, in the engine's words. */
  error: string | null;
  /** The page it shows now. */
  page: string | null;
  pages: PageInfo[];
  brightness: number;
  flipped: boolean;
  autoDim: boolean;
  nightDim: boolean;
  /** How many things wait for the user on this board. */
  attention: number;
  /** False until the board has told the engine who it is. */
  identified: boolean;
  /** `modelId` is the board model's id (`2432s024`, `2432s028`) when the firmware says it. */
  firmware: { version: string; panel: string; touch: string; uid: string; model: string; modelId: string | null; screen: string | null } | null;
  /** `rate` is the line's speed in words ("2.00 Mbaud"), when the engine says it. */
  link: { fps: number; bps: number; frames: number; bytes: number; timeouts: number; errors: number; rate: string | null };
}

export type Decision = "once" | "always" | "reject";

export interface WaitingPermission {
  kind: "permission";
  /** A short headline: "Run command", "Edit file". */
  title: string;
  /** The request with every hidden character shown as `?`. */
  shown: string;
  /** False when the request hides characters; it can then only be denied here. */
  whole: boolean;
  /** Rules an "always" would save. */
  patterns: string[];
  /** The decisions the engine accepts. Empty with an engine too old to answer from here. */
  answers: Decision[];
  id: string | null;
  host: string;
  session: string;
  /** Seconds it has been waiting, when the state was made. */
  since: number;
}

export interface WaitingQuestion {
  kind: "question";
  title: string;
  id: string | null;
  host: string;
  session: string;
  since: number;
}

export type Waiting = WaitingPermission | WaitingQuestion;

export interface AgentSession {
  host: string;
  id: string;
  title: string;
  project: string;
  /** `opencode`, `claude`, `codex`, ...; empty with an older engine. */
  kind: string;
  /** "Claude Code", "Codex", "OpenCode". */
  kindName: string;
  /** The other computer it runs on; null for this one. */
  machine: string | null;
  status: string;
  statusLabel: string;
  activity: string;
  /** Which of the painted portraits it has, 1 to 8. */
  avatar: number;
  waiting: Waiting[];
  /** Where the agent's own window opens (OpenCode's web page), when it has one. */
  url: string | null;
}

/**
 * An agent program found on this computer and whether it reports to Glance:
 * - `reporting`: its hook is in place.
 * - `self`: it reports through its own server; there is nothing to install.
 * - `silent`: found, but without the hook; the app offers to install it.
 */
export interface AgentHook {
  kind: string;
  name: string;
  state: "reporting" | "self" | "silent";
}

/** One key of the deck, as far as the app edits it (the engine keeps every other field of the file). */
export interface DeckKey {
  label: string;
  icon: string | null;
  /** `accent`, `accent2`, `ok`, `warn`, `danger` or `dim`. */
  tone: string;
  /** What a tap does: `run`, `open`, `app`, `keys`, `text`, `media`, `http`, `page`, `deck`, `launch`, `steps`; null for none. */
  kind: string | null;
  /** The command, address, chord, page ... of that action. */
  value: string;
  /** False when the action is more than one plain value (steps, a request with headers); it is then edited in the file. */
  editable: boolean;
  /** The command that lights the key up, when it has one. */
  check: string | null;
  /** One short line for under the label; the engine's words when it sends them. */
  summary: string;
  /** It runs code and has not been allowed yet. */
  waits: boolean;
  /** It runs code and was allowed. */
  allowed: boolean;
  /** Lit right now. */
  lit: boolean;
  /** Everything the key does, for the approval: the command or address in full. */
  runs: string;
}

export interface DeckPage {
  name: string;
  columns: number;
  rows: number;
  /** In reading order; null is a gap. */
  keys: (DeckKey | null)[];
}

export interface Deck {
  pages: DeckPage[];
  /** False while the board shows the built-in deck and no file exists yet. */
  custom: boolean;
  /** Why the file runs nothing (owned by someone else, writable by others), or why it could not be read. */
  problem: string | null;
}

export interface SerialPortInfo {
  path: string;
  product: string | null;
  /** The USB-serial chip, as the engine names it ("CH340"). */
  bridge: string;
  /** Looks like a Glance board (the CH340 of the CYD). */
  likely: boolean;
}

export interface EngineState {
  boards: Board[];
  /** Every page a board could show. */
  pages: PageInfo[];
  agents: {
    sessions: number;
    running: number;
    /** Things waiting for the user, over all agents. */
    attention: number;
    list: AgentSession[];
    /** The agent programs on this computer; empty with an engine that does not say. */
    reporting: AgentHook[];
  };
  /** The deck's keys; null with an engine that does not send them. */
  deck: Deck | null;
  ports: SerialPortInfo[];
  /** Whether the engine looks for boards on serial ports at all. */
  serial: boolean;
  /** The firmware images this engine can write; null with an engine that does not say. */
  firmware: {
    /** The channels with an image, stable first: only `stable` as Glance is published now. */
    channels: FirmwareChannel[];
    stable: FirmwareImage | null;
    preview: FirmwareImage | null;
    models: BoardModelInfo[];
  } | null;
  /** Flash jobs, running and finished. */
  flash: FlashJob[];
  settings: Settings;
}

export type FirmwareChannel = "stable" | "preview";

export interface FirmwareImage {
  /** The 2.4" board's image's version, as older engines say it. */
  version: string | null;
  /** Per board model id: that model's image, or null where there is none. Empty with an older engine. */
  models: Record<string, { version: string | null } | null>;
}

/** A board model Glance knows: `{id: "2432s028", model: "ESP32-2432S028", screen: "2.8\""}`. */
export interface BoardModelInfo {
  id: string;
  model: string;
  screen: string;
}

export interface FlashJob {
  port: string;
  image: string;
  phase: "running" | "done" | "failed" | "cancelled";
  /** "connecting", "erasing", "writing", "verifying" ... */
  stage: string;
  fraction: number;
  chip: string | null;
  error: string | null;
  /** The flasher's last lines. */
  log: string[];
}

export interface Settings {
  /** The boards' theme, by id. */
  theme: string;
  /** Night, in minutes after midnight, and the brightness then (0..1). */
  night: { start: number; end: number; level: number };
  /** The engine's address for other computers. */
  control: { lan: boolean; port: number | null; addresses: string[] };
}

export interface ThemeInfo {
  id: string;
  name: string;
  background: string;
  accent: string;
  accent2: string;
  text: string;
}

export interface Hello {
  display: { width: number; height: number };
  themes: ThemeInfo[];
}

/** A command for the engine. `board` is a board id. */
export type Command =
  | { op: "page"; board: string; page: string }
  | { op: "brightness"; board: string; value: number }
  | { op: "flipped"; board: string; on: boolean }
  | { op: "rename"; board: string; name: string }
  | { op: "touch"; board: string; phase: "down" | "move" | "up"; x: number; y: number }
  | { op: "attention"; board: string }
  | { op: "session"; board: string; host: string; session: string }
  | { op: "addBoard"; name?: string }
  | { op: "removeBoard"; board: string }
  /** `request` is the waiting entry's id; a command's own `id` names its reply on the socket. */
  | { op: "permission"; host: string; request: string; decision: Decision }
  /** Puts Glance's hook into an agent's own settings. */
  | { op: "hookInstall"; agent: string }
  /** Look (again) for the agent programs on this computer; the answer arrives in the state. */
  | { op: "hookCheck" }
  | { op: "flash"; port: string; channel: FirmwareChannel; model?: string }
  | { op: "flashCancel"; port: string }
  | { op: "night"; start?: number; end?: number; level?: number }
  | { op: "control"; lan: boolean }
  | { op: "globalTheme"; theme: string }
  | { op: "nightDim"; board: string; on: boolean }
  /** Writes the fields of one key (making it when the slot is empty). `check`: null removes it, absent leaves it. */
  | { op: "deckKey"; page: number; slot: number; key: DeckKeyEdit }
  | { op: "deckClear"; page: number; slot: number }
  | { op: "deckSwap"; page: number; a: number; b: number }
  | { op: "deckAddPage"; name: string }
  /** Allows a key that waits, as it is now. */
  | { op: "deckAllow"; page: number; slot: number };

export interface DeckKeyEdit {
  label: string;
  icon: string | null;
  tone: string;
  kind: string | null;
  value: string;
  check?: string | null;
}

export interface Reply {
  ok: boolean;
  error?: string;
  /** `addBoard` answers with the new board's id. */
  board?: string;
}

/** A rectangle of a board's screen as PNG, on top of version `base` (0: the whole screen). */
export interface FramePatch {
  board: string;
  version: number;
  base: number;
  x: number;
  y: number;
  width: number;
  height: number;
  png: Uint8Array;
}

type Json = Record<string, unknown>;

const obj = (v: unknown): Json => (v !== null && typeof v === "object" && !Array.isArray(v) ? (v as Json) : {});
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const str = (v: unknown, fallback = ""): string => (typeof v === "string" ? v : fallback);
const strOrNull = (v: unknown): string | null => (typeof v === "string" ? v : null);
const num = (v: unknown, fallback = 0): number => (typeof v === "number" && Number.isFinite(v) ? v : fallback);
const bool = (v: unknown, fallback = false): boolean => (typeof v === "boolean" ? v : fallback);

function parsePage(v: unknown): PageInfo {
  const p = obj(v);
  const source = str(p.source);
  return {
    id: str(p.id),
    name: str(p.name) || str(p.id),
    summary: str(p.summary),
    source: source === "agent" || source === "widget" ? source : "catalog",
  };
}

const boardStatuses: readonly BoardStatus[] = ["connecting", "live", "unplugged", "flashing", "failed"];

function parseBoard(v: unknown): Board {
  const b = obj(v);
  const status = str(b.status) as BoardStatus;
  const firmware = b.firmware == null ? null : obj(b.firmware);
  const link = obj(b.link);
  return {
    id: str(b.id),
    name: str(b.name) || str(b.id),
    // Engines before 0.4.2 send only `kind`, which calls a Wi-Fi board virtual.
    transport: b.transport === "usb" || b.transport === "wifi" || b.transport === "virtual" ? b.transport : b.kind === "serial" ? "usb" : "virtual",
    path: strOrNull(b.path),
    status: boardStatuses.includes(status) ? status : "connecting",
    error: strOrNull(b.error),
    page: strOrNull(b.page),
    pages: arr(b.pages).map(parsePage).filter((p) => p.id !== ""),
    brightness: Math.max(0, Math.min(1, num(b.brightness, 1))),
    flipped: bool(b.flipped),
    autoDim: bool(b.autoDim),
    nightDim: bool(b.nightDim),
    attention: num(b.attention),
    identified: bool(b.identified, true),
    firmware: firmware && {
      version: str(firmware.version),
      panel: str(firmware.panel),
      touch: str(firmware.touch),
      uid: str(firmware.uid),
      model: str(firmware.model),
      modelId: strOrNull(firmware.modelId),
      screen: strOrNull(firmware.screen),
    },
    link: {
      fps: num(link.fps),
      bps: num(link.bps),
      frames: num(link.frames),
      bytes: num(link.bytes),
      timeouts: num(link.timeouts),
      errors: num(link.errors),
      rate: strOrNull(link.rate),
    },
  };
}

const decisions: readonly Decision[] = ["once", "always", "reject"];

function parseWaiting(v: unknown, session: { host: string; id: string }): Waiting {
  const w = obj(v);
  const common = {
    title: str(w.title),
    id: strOrNull(w.id),
    host: str(w.host) || session.host,
    session: str(w.session) || session.id,
    since: num(w.since),
  };
  if (w.kind !== "permission") return { kind: "question", ...common };
  const id = common.id;
  return {
    kind: "permission",
    ...common,
    // An engine that sends no `shown` has not checked the text for hidden
    // characters, and takes no answer from here either: show it, offer nothing.
    shown: str(w.shown) || str(w.detail),
    whole: bool(w.whole, true),
    patterns: arr(w.patterns).map((p) => str(p)).filter((p) => p !== ""),
    answers: id === null ? [] : arr(w.answers).filter((a): a is Decision => decisions.includes(a as Decision)),
  };
}

function parseSession(v: unknown, hosts: Map<string, string>): AgentSession {
  const s = obj(v);
  const ref = { host: str(s.host), id: str(s.id) };
  return {
    ...ref,
    title: str(s.title) || ref.id,
    project: str(s.project),
    kind: str(s.kind),
    kindName: str(s.kindName) || str(s.hostName) || "Agent",
    machine: strOrNull(s.machine),
    status: str(s.status),
    statusLabel: str(s.statusLabel) || str(s.status),
    activity: str(s.activity),
    avatar: Math.max(1, Math.min(8, Math.round(num(s.avatar, 1)))),
    waiting: arr(s.waiting).map((w) => parseWaiting(w, ref)),
    url: hosts.get(ref.host) ?? null,
  };
}

function parseHook(v: unknown): AgentHook | null {
  const h = obj(v);
  const state = str(h.state);
  if (str(h.kind) === "" || (state !== "reporting" && state !== "self" && state !== "silent")) return null;
  return { kind: str(h.kind), name: str(h.name) || str(h.kind), state };
}

const tones = ["accent", "accent2", "ok", "warn", "danger", "dim"];

/** One line for under a key's label, from what the key does. */
export function keySummary(kind: string | null, value: string): string {
  const text = value.trim();
  switch (kind) {
    case null:
      return "";
    case "run":
      return text;
    case "http":
      return `webhook ${text.replace(/^[a-z]+:\/\//i, "")}`;
    case "open":
      return `open ${text.replace(/^[a-z]+:\/\//i, "")}`;
    case "launch":
      return text === "" ? "launch agent" : `launch ${text}`;
    case "steps":
      return "several steps";
    case "text":
      return `types ${text}`;
    default:
      return `${kind} ${text}`.trim();
  }
}

function parseDeckKey(v: unknown): DeckKey | null {
  if (v === null || typeof v !== "object") return null;
  const k = obj(v);
  const kind = strOrNull(k.kind);
  const value = str(k.value);
  const tone = str(k.tone);
  return {
    label: str(k.label),
    icon: strOrNull(k.icon),
    tone: tones.includes(tone) ? tone : "accent",
    kind,
    value,
    editable: bool(k.editable, true),
    check: strOrNull(k.check),
    summary: str(k.summary) || keySummary(kind, value),
    waits: bool(k.waits),
    allowed: bool(k.allowed),
    lit: bool(k.lit),
    runs: str(k.runs) || value,
  };
}

function parseDeck(v: unknown): Deck | null {
  if (v === null || typeof v !== "object") return null;
  const d = obj(v);
  return {
    pages: arr(d.pages).map((p, index) => {
      const page = obj(p);
      const columns = Math.max(1, Math.min(5, Math.round(num(page.columns, 4))));
      const rows = Math.max(1, Math.min(4, Math.round(num(page.rows, 3))));
      const keys = arr(page.keys).slice(0, columns * rows).map(parseDeckKey);
      while (keys.length < columns * rows) keys.push(null);
      return { name: str(page.name) || `Page ${index + 1}`, columns, rows, keys };
    }),
    custom: bool(d.custom, true),
    problem: strOrNull(d.problem),
  };
}

/** The engine's state message, with every field the app reads present. */
export function parseState(v: unknown): EngineState {
  const s = obj(v);
  const cockpit = obj(s.cockpit);
  // Where each host's own page is, for "open it in ...".
  const hosts = new Map<string, string>();
  for (const h of arr(cockpit.hosts)) {
    const host = obj(h);
    if (typeof host.url === "string" && /^https?:\/\//.test(host.url)) hosts.set(str(host.id), host.url);
  }
  return {
    // A board that has not said who it is yet has no name or pages to show.
    boards: arr(s.boards).map(parseBoard).filter((b) => b.id !== "" && b.identified),
    pages: arr(s.pages).map(parsePage).filter((p) => p.id !== ""),
    agents: {
      sessions: num(cockpit.sessions),
      running: num(cockpit.running),
      attention: num(cockpit.attention) + num(cockpit.agentQuestions),
      list: arr(cockpit.list).map((v) => parseSession(v, hosts)),
      reporting: arr(cockpit.reporting).map(parseHook).filter((h): h is AgentHook => h !== null),
    },
    deck: parseDeck(s.deck),
    ports: arr(s.ports).map((p) => {
      const port = obj(p);
      return { path: str(port.path), product: strOrNull(port.product), bridge: str(port.bridge), likely: bool(port.likely) };
    }),
    serial: bool(s.serial, true),
    firmware: parseFirmware(s.firmware),
    flash: arr(s.flash).map(parseFlash).filter((f) => f.port !== ""),
    settings: parseSettings(s),
  };
}

function parseFirmware(v: unknown): EngineState["firmware"] {
  if (v === null || typeof v !== "object") return null;
  const f = obj(v);
  const image = (i: unknown): FirmwareImage | null => {
    if (i === null || typeof i !== "object") return null;
    const models: FirmwareImage["models"] = {};
    for (const [id, m] of Object.entries(obj(obj(i).models))) models[id] = m !== null && typeof m === "object" ? { version: strOrNull(obj(m).version) } : null;
    return { version: strOrNull(obj(i).version), models };
  };
  const models = arr(f.models)
    .map((m) => ({ id: str(obj(m).id), model: str(obj(m).model), screen: str(obj(m).screen) }))
    .filter((m) => m.id !== "");
  const stable = image(f.stable), preview = image(f.preview);
  // An engine that does not list them: the channels it has an image in.
  const known: FirmwareChannel[] = ["stable", "preview"];
  const channels = Array.isArray(f.channels)
    ? known.filter((c) => (f.channels as unknown[]).includes(c))
    : known.filter((c) => (c === "stable" ? stable : preview) !== null);
  return { channels, stable, preview, models };
}

const phases = ["running", "done", "failed", "cancelled"] as const;

function parseFlash(v: unknown): FlashJob {
  const f = obj(v);
  const phase = str(f.phase);
  return {
    port: str(f.port),
    image: str(f.image),
    phase: (phases as readonly string[]).includes(phase) ? (phase as FlashJob["phase"]) : "running",
    stage: str(f.stage),
    fraction: Math.max(0, Math.min(1, num(f.fraction))),
    chip: strOrNull(f.chip),
    error: strOrNull(f.error),
    log: arr(f.log).filter((l): l is string => typeof l === "string"),
  };
}

function parseSettings(s: Record<string, unknown>): Settings {
  const night = obj(s.night);
  const control = obj(s.control);
  return {
    theme: str(s.theme, "neon"),
    night: { start: num(night.start, 22 * 60), end: num(night.end, 7 * 60), level: Math.max(0, Math.min(1, num(night.level, 0.25))) },
    control: {
      lan: bool(control.lan),
      port: typeof control.port === "number" ? control.port : null,
      addresses: arr(control.addresses).filter((a): a is string => typeof a === "string"),
    },
  };
}

export function parseHello(v: unknown): Hello {
  const h = obj(v);
  const display = obj(h.display);
  return {
    display: { width: num(display.width, 320), height: num(display.height, 240) },
    themes: arr(h.themes)
      .map((t) => {
        const theme = obj(t);
        return { id: str(theme.id), name: str(theme.name) || str(theme.id), background: str(theme.background, "#000000"), accent: str(theme.accent, "#4fd8ee"), accent2: str(theme.accent2, "#d86fd0"), text: str(theme.text, "#eef4f8") };
      })
      .filter((t) => t.id !== ""),
  };
}

/**
 * A binary message: `0x01`, id length, id, version (u32), base version (u32,
 * 0 for a whole frame), x, y, w, h (u16 each), PNG; all big-endian.
 * Null for anything else.
 */
export function parseFrame(data: ArrayBuffer): FramePatch | null {
  const view = new DataView(data);
  if (view.byteLength < 2 || view.getUint8(0) !== 1) return null;
  const idLength = view.getUint8(1);
  const o = 2 + idLength;
  if (view.byteLength < o + 16) return null;
  const board = new TextDecoder().decode(new Uint8Array(data, 2, idLength));
  const patch: FramePatch = {
    board,
    version: view.getUint32(o),
    base: view.getUint32(o + 4),
    x: view.getUint16(o + 8),
    y: view.getUint16(o + 10),
    width: view.getUint16(o + 12),
    height: view.getUint16(o + 14),
    png: new Uint8Array(data, o + 16),
  };
  return patch.width > 0 && patch.height > 0 ? patch : null;
}

/** The inverse of `parseFrame`; the demo engine and the tests make frames with it. */
export function encodeFrame(patch: FramePatch): ArrayBuffer {
  const id = new TextEncoder().encode(patch.board).subarray(0, 255);
  const out = new Uint8Array(2 + id.length + 16 + patch.png.length);
  const view = new DataView(out.buffer);
  out[0] = 1;
  out[1] = id.length;
  out.set(id, 2);
  const o = 2 + id.length;
  view.setUint32(o, patch.version);
  view.setUint32(o + 4, patch.base);
  view.setUint16(o + 8, patch.x);
  view.setUint16(o + 10, patch.y);
  view.setUint16(o + 12, patch.width);
  view.setUint16(o + 14, patch.height);
  out.set(patch.png, o + 16);
  return out.buffer;
}
