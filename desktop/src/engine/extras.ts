// What the desktop commands and API calls answer with, beyond the state:
// Wi-Fi, making pages, widgets, the command-line tools, the self-test and
// hook previews. Like `parseState`, every parser turns a missing field into
// a safe default. The engine side is app/Sources/GlanceRuntime/Studio/
// StudioDesktop.swift and the control API (docs/agent-api.md).

type Json = Record<string, unknown>;

const obj = (v: unknown): Json => (v !== null && typeof v === "object" && !Array.isArray(v) ? (v as Json) : {});
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const str = (v: unknown, fallback = ""): string => (typeof v === "string" ? v : fallback);
const strOrNull = (v: unknown): string | null => (typeof v === "string" ? v : null);
const num = (v: unknown, fallback = 0): number => (typeof v === "number" && Number.isFinite(v) ? v : fallback);
const numOrNull = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const bool = (v: unknown, fallback = false): boolean => (typeof v === "boolean" ? v : fallback);
const strings = (v: unknown): string[] => arr(v).filter((x): x is string => typeof x === "string");

// MARK: Wi-Fi (GET /v1/wireless)

/** What a board on Wi-Fi reports about its connection. */
export interface WirelessReport {
  /** "connected", "joining", "no network" ... */
  state: string;
  configured: boolean;
  ssid: string;
  rssi: number | null;
  address: string | null;
  /** The computer it talks to, "address:port". */
  host: string | null;
  connects: number;
  drops: number;
  lastError: string | null;
}

export interface WirelessBoard {
  id: string;
  name: string;
  /** How it is attached now: `usb`, `wifi` or `none`. */
  link: string;
  firmwareSupportsWireless: boolean;
  /** This computer holds its pairing key. */
  pairedHere: boolean;
  keyMatches: boolean | null;
  address: string | null;
  status: WirelessReport | null;
}

export interface Wireless {
  host: { running: boolean; port: number | null; error: string | null; paired: string[]; handshakes: number; failedHandshakes: number };
  boards: WirelessBoard[];
}

export function parseReport(v: unknown): WirelessReport | null {
  if (v === null || typeof v !== "object") return null;
  const s = obj(v);
  return {
    state: str(s.state), configured: bool(s.configured), ssid: str(s.ssid), rssi: numOrNull(s.rssi), address: strOrNull(s.address),
    host: strOrNull(s.host), connects: num(s.connects), drops: num(s.drops), lastError: strOrNull(s.lastError),
  };
}

export function parseWireless(v: unknown): Wireless {
  const w = obj(v);
  const host = obj(w.host);
  return {
    host: {
      running: bool(host.running), port: numOrNull(host.port), error: strOrNull(host.error), paired: strings(host.pairedBoards),
      handshakes: num(host.handshakes), failedHandshakes: num(host.failedHandshakes),
    },
    boards: arr(w.boards).map((b) => {
      const board = obj(b);
      return {
        id: str(board.id), name: str(board.name) || str(board.id), link: str(board.link, "none"),
        firmwareSupportsWireless: bool(board.firmwareSupportsWireless), pairedHere: bool(board.pairedHere),
        keyMatches: typeof board.keyMatches === "boolean" ? board.keyMatches : null, address: strOrNull(board.address),
        status: parseReport(board.status),
      };
    }).filter((b) => b.id !== ""),
  };
}

/** Bars out of four for a signal in dBm; 0 for none. */
export function signalBars(rssi: number | null): number {
  if (rssi === null || rssi >= 0) return 0;
  return rssi >= -55 ? 4 : rssi >= -65 ? 3 : rssi >= -75 ? 2 : 1;
}

/** "-58 dBm · good" */
export function signalWords(rssi: number | null): string {
  if (rssi === null || rssi >= 0) return "";
  const words = rssi >= -55 ? "excellent" : rssi >= -65 ? "good" : rssi >= -75 ? "fair" : "weak";
  return `${rssi} dBm · ${words}`;
}

// MARK: Making pages (GET /v1/make, /v1/make/jobs/{id})

export interface MakeAgent {
  kind: string;
  name: string;
  installed: boolean;
  version: string | null;
  path: string | null;
}

export interface MakeTrust {
  programs: string[];
  hosts: string[];
  reads: string[];
  writes: string[];
  /** How often it runs, in words. */
  schedule: string;
  language: string;
  lines: number;
  sha256: string;
  /** Something in it deserves a careful read before it is installed. */
  needsCare: boolean;
  /** What stands out, a line each; `danger` for what can do harm. */
  flags: { danger: boolean; text: string }[];
  environment: string[];
  /** What the code does, a line each; a line that starts with CAREFUL is one to read twice. */
  summary: string[];
}

export interface MakeStep {
  id: string;
  label: string;
  state: "pending" | "active" | "done" | "failed";
  detail: string | null;
}

export interface MakeJob {
  id: string;
  version: number;
  prompt: string;
  /** The made page it changes, when it changes one. */
  refine: string | null;
  boards: string[];
  agent: string;
  agentName: string;
  /** `working`, `ready`, `installed`, `failed`, `declined`, `cancelled`, `discarded`. */
  status: string;
  stageLabel: string;
  progress: number;
  attempt: number;
  maxAttempts: number;
  elapsed: number;
  costUSD: number | null;
  tokens: number | null;
  message: string | null;
  summary: string | null;
  steps: MakeStep[];
  activity: { kind: string; text: string }[];
  hasDraft: boolean;
  trust: MakeTrust | null;
  /** Warnings from Glance's check of the page. */
  warnings: string[];
  title: string | null;
  name: string | null;
  page: string | null;
}

export interface MadePage {
  name: string;
  page: string;
  file: string;
  title: string | null;
  summary: string | null;
  /** Every request that shaped it, oldest first. */
  requests: string[];
}

export interface MakeOverview {
  agents: MakeAgent[];
  /** The agent a new page goes to when none is chosen. */
  agent: string | null;
  settings: { agent: string; maxAttempts: number; minutes: number; budgetUSD: number; allowRemote: boolean };
  /** This client may start and install (this computer, or the LAN when allowed). */
  canStart: boolean;
  sandbox: string;
  active: string | null;
  jobs: MakeJob[];
  made: MadePage[];
}

function parseTrust(v: unknown): MakeTrust | null {
  if (v === null || typeof v !== "object") return null;
  const t = obj(v);
  return {
    programs: strings(t.programs), hosts: strings(t.hosts), reads: strings(t.reads), writes: strings(t.writes),
    schedule: str(t.schedule), language: str(t.language), lines: num(t.lines), sha256: str(t.sha256), needsCare: bool(t.needsCare),
    summary: strings(t.summary), environment: strings(t.environment),
    flags: arr(t.flags).map((f) => ({ danger: bool(obj(f).danger), text: str(obj(f).text) })).filter((f) => f.text !== ""),
  };
}

const stepStates = ["pending", "active", "done", "failed"] as const;

export function parseJob(v: unknown): MakeJob {
  const j = obj(v);
  const tokens = obj(j.tokens);
  const check = obj(j.check);
  const manifest = obj(j.manifest);
  return {
    id: str(j.id), version: num(j.version), prompt: str(j.prompt), refine: strOrNull(j.refine), boards: strings(j.boards),
    agent: str(j.agent), agentName: str(j.agentName) || str(j.agent), status: str(j.status, "working"), stageLabel: str(j.stageLabel),
    progress: Math.max(0, Math.min(1, num(j.progress))), attempt: num(j.attempt, 1), maxAttempts: num(j.maxAttempts, 1), elapsed: num(j.elapsed),
    costUSD: numOrNull(j.costUSD), tokens: j.tokens ? num(tokens.input) + num(tokens.output) : null, message: strOrNull(j.message),
    summary: strOrNull(j.summary),
    steps: arr(j.steps).map((s) => {
      const step = obj(s);
      const state = str(step.state);
      return { id: str(step.id), label: str(step.label), state: (stepStates as readonly string[]).includes(state) ? (state as MakeStep["state"]) : "pending", detail: strOrNull(step.detail) };
    }),
    activity: arr(j.activity).map((a) => ({ kind: str(obj(a).kind), text: str(obj(a).text) })),
    hasDraft: bool(j.hasDraft), trust: parseTrust(j.trust),
    warnings: arr(check.problems).filter((p) => str(obj(p).severity) !== "error").map((p) => str(obj(p).message)).filter((m) => m !== ""),
    title: strOrNull(manifest.title), name: strOrNull(j.name), page: strOrNull(j.page),
  };
}

export function parseMadePage(v: unknown): MadePage {
  const m = obj(v);
  return { name: str(m.name), page: str(m.page), file: str(m.file), title: strOrNull(m.title), summary: strOrNull(m.summary), requests: strings(m.requests) };
}

export function parseMake(v: unknown): MakeOverview {
  const m = obj(v);
  const s = obj(m.settings);
  return {
    agents: arr(m.agents).map((a) => {
      const agent = obj(a);
      return { kind: str(agent.kind), name: str(agent.name) || str(agent.kind), installed: bool(agent.installed), version: strOrNull(agent.version), path: strOrNull(agent.path) };
    }).filter((a) => a.kind !== ""),
    agent: strOrNull(m.agent),
    settings: { agent: str(s.agent, "auto"), maxAttempts: num(s.maxAttempts, 3), minutes: num(s.minutes, 10), budgetUSD: num(s.budgetUSD, 1), allowRemote: bool(s.allowRemote) },
    canStart: bool(m.canStart),
    sandbox: str(m.sandbox),
    active: strOrNull(m.active),
    jobs: arr(m.jobs).map(parseJob).filter((j) => j.id !== ""),
    made: arr(m.widgets).map(parseMadePage).filter((p) => p.name !== ""),
  };
}

/** "Claude Code · 42 s · $0.031 · 2 attempts" */
export function jobFacts(job: MakeJob): string {
  const parts = [job.agentName, `${Math.round(job.elapsed)} s`];
  if (job.costUSD !== null) parts.push(`$${job.costUSD.toFixed(3)}`);
  else if (job.tokens) parts.push(`${Math.round(job.tokens / 1000)}K tokens`);
  if (job.attempt > 1) parts.push(`${job.attempt} attempts`);
  return parts.join(" · ");
}

// MARK: Widgets, tools, self-test, hooks (desktop commands)

export interface WidgetsInfo {
  folder: string;
  /** Every runtime Glance would use; `path` null where it is not installed. */
  runtimes: { name: string; path: string | null }[];
  sandbox: string;
  /** Why this engine runs no widgets, in its own words; null where it does. */
  refusal: string | null;
  /** This build has the examples to copy. */
  examples: boolean;
}

export function parseWidgetsInfo(v: unknown): WidgetsInfo {
  const w = obj(v);
  return {
    folder: str(w.folder),
    runtimes: arr(w.runtimes).map((r) => ({ name: str(obj(r).name), path: strOrNull(obj(r).path) })).filter((r) => r.name !== ""),
    sandbox: str(w.sandbox),
    refusal: strOrNull(w.refusal),
    examples: bool(w.examples),
  };
}

export interface ToolsInfo {
  /** The folder the engine runs from, where both programs are. */
  folder: string | null;
  tools: { name: string; bundled: string | null; onPath: string | null; same: boolean }[];
  folders: { path: string; full: string; onPath: boolean; writable: boolean; exists: boolean }[];
  /** Links can be made here (not on Windows, where the folder goes on PATH). */
  link: boolean;
}

export function parseTools(v: unknown): ToolsInfo {
  const t = obj(v);
  return {
    folder: strOrNull(t.folder),
    tools: arr(t.tools).map((x) => {
      const tool = obj(x);
      return { name: str(tool.name), bundled: strOrNull(tool.bundled), onPath: strOrNull(tool.onPath), same: bool(tool.same) };
    }),
    folders: arr(t.folders).map((x) => {
      const f = obj(x);
      return { path: str(f.path), full: str(f.full) || str(f.path), onPath: bool(f.onPath), writable: bool(f.writable), exists: bool(f.exists) };
    }),
    link: bool(t.link),
  };
}

export interface DoctorLine {
  level: "ok" | "info" | "warn" | "FAIL";
  area: string;
  text: string;
}

export function parseDoctor(v: unknown): DoctorLine[] {
  return arr(obj(v).lines).map((x) => {
    const l = obj(x);
    const level = str(l.level);
    return { level: level === "ok" || level === "warn" || level === "FAIL" ? level : "info", area: str(l.area), text: str(l.text) };
  });
}

export interface HookChange {
  path: string;
  created: boolean;
  deleted: boolean;
  /** A unified diff: lines starting with + are added, - removed. */
  diff: string;
}

export function parseHookPlan(v: unknown): { changes: HookChange[]; stamp: string } {
  const p = obj(v);
  return {
    changes: arr(p.changes).map((x) => {
      const c = obj(x);
      return { path: str(c.path), created: bool(c.created), deleted: bool(c.deleted), diff: str(c.diff) };
    }),
    stamp: str(p.stamp),
  };
}
