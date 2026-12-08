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
  firmware: { version: string; panel: string; touch: string; uid: string } | null;
  link: { fps: number; bps: number; frames: number; bytes: number; timeouts: number; errors: number };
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
}

export interface SerialPortInfo {
  path: string;
  product: string | null;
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
  };
  ports: SerialPortInfo[];
  /** Whether the engine looks for boards on serial ports at all. */
  serial: boolean;
}

export interface Hello {
  display: { width: number; height: number };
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
  | { op: "permission"; host: string; request: string; decision: Decision };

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
    },
    link: {
      fps: num(link.fps),
      bps: num(link.bps),
      frames: num(link.frames),
      bytes: num(link.bytes),
      timeouts: num(link.timeouts),
      errors: num(link.errors),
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

function parseSession(v: unknown): AgentSession {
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
  };
}

/** The engine's state message, with every field the app reads present. */
export function parseState(v: unknown): EngineState {
  const s = obj(v);
  const cockpit = obj(s.cockpit);
  return {
    // A board that has not said who it is yet has no name or pages to show.
    boards: arr(s.boards).map(parseBoard).filter((b) => b.id !== "" && b.identified),
    pages: arr(s.pages).map(parsePage).filter((p) => p.id !== ""),
    agents: {
      sessions: num(cockpit.sessions),
      running: num(cockpit.running),
      attention: num(cockpit.attention) + num(cockpit.agentQuestions),
      list: arr(cockpit.list).map(parseSession),
    },
    ports: arr(s.ports).map((p) => {
      const port = obj(p);
      return { path: str(port.path), product: strOrNull(port.product), likely: bool(port.likely) };
    }),
    serial: bool(s.serial, true),
  };
}

export function parseHello(v: unknown): Hello {
  const display = obj(obj(v).display);
  return { display: { width: num(display.width, 320), height: num(display.height, 240) } };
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
