// What the app is connected to and how that is going. One place decides
// between the engine on this computer, an engine somewhere else and the
// sample engine; the views only read the signals below.

import { computed, signal } from "@preact/signals";
import { type ClientStatus, CommandError, EngineClient } from "../engine/client";
import { DemoEngine, type DemoScenario, demoScenarios } from "../engine/demo";
import type { Command, EngineState, Hello, Reply } from "../engine/protocol";
import type { EngineAddress, SocketFactory } from "../engine/socket";
import { type EngineInfo, host } from "./host";
import { samplePreviews, sampleScreens } from "./sample";
import { applyPatch, clearSurfaces, notePage, seedPreviews } from "./surfaces";

/**
 * - `finding`: asking the host what is there.
 * - `starting`: the bundled engine is being started.
 * - `local`: the engine on this computer.
 * - `remote`: an engine at an address the user gave.
 * - `sample`: the built-in sample engine; nothing is real.
 * - `none`: no engine to talk to and none chosen yet.
 */
export type Mode = "finding" | "starting" | "local" | "remote" | "sample" | "none";

export const mode = signal<Mode>("finding");
export const info = signal<EngineInfo | null>(null);
export const status = signal<ClientStatus>({ phase: "idle", address: null, detail: null });
export const engine = signal<EngineState | null>(null);
/** What the engine said once when it was connected to (its themes). */
export const hello = signal<Hello | null>(null);
/** The last thing that went wrong with a command, for a line under the control that caused it. */
export const lastError = signal<string | null>(null);
/** True when the user chose the sample engine in the app (not by `?sample=` in the address): the app then says so. */
export const sampleChosen = signal(false);

export const connected = computed(() => status.value.phase === "connected" || (status.value.phase === "lost" && engine.value !== null));
export const waitingCount = computed(() => engine.value?.agents.list.reduce((n, s) => n + s.waiting.length, 0) ?? 0);
export const liveBoards = computed(() => engine.value?.boards.filter((b) => b.status === "live").length ?? 0);
/** Files the engine names are on this computer and the app can show them in the file manager. */
export const canReveal = computed(() => host.kind === "app" && mode.value === "local");
/** The engine runs because this app started it, so the app can restart it. */
export const canRestart = computed(() => host.kind === "app" && mode.value === "local" && info.value?.managed === true);

let client: EngineClient | null = null;
let sample: DemoEngine | null = null;

function makeClient(socket: SocketFactory): EngineClient {
  return new EngineClient({
    socket,
    onStatus: (s) => (status.value = s),
    onState: (s) => {
      for (const board of s.boards) notePage(board.id, board.page);
      engine.value = s;
    },
    onFrame: applyPatch,
    onHello: (h) => (hello.value = h),
  });
}

function connect(next: Mode, address: EngineAddress, socket = host.socket): void {
  client?.disconnect();
  clearSurfaces();
  engine.value = null;
  lastError.value = null;
  mode.value = next;
  client = makeClient(socket);
  client.connect(address);
}

const REMOTE_KEY = "glance.remote";

function savedRemote(): EngineAddress | null {
  try {
    const saved = JSON.parse(localStorage.getItem(REMOTE_KEY) ?? "null") as EngineAddress | null;
    return saved && typeof saved.url === "string" && typeof saved.token === "string" ? saved : null;
  } catch {
    return null;
  }
}

/** Finds an engine and connects: the one running here, else the bundled one, else what the user chose before. */
export async function boot(options: { start: boolean } = { start: true }): Promise<void> {
  const scenario = new URLSearchParams(location.search).get("sample");
  if (scenario !== null) {
    // By address the sample is the mock-ups' own, version and all (for looking and for the pixel check).
    info.value = { os: "browser", version: "0.4.0", bundled: false, running: null, managed: false, problem: null };
    startSample((demoScenarios as readonly string[]).includes(scenario) ? (scenario as DemoScenario) : "boards");
    return;
  }
  mode.value = "finding";
  let found: EngineInfo;
  try {
    found = await host.info();
  } catch (error) {
    found = { os: "browser", version: "", bundled: false, running: null, managed: false, problem: String(error) };
  }
  info.value = found;
  if (found.running) {
    connect("local", found.running);
    return;
  }
  // The tray popover never starts an engine; the main window does.
  if (found.bundled && options.start) {
    await startEngine();
    return;
  }
  const remote = savedRemote();
  if (remote) connect("remote", remote);
  else mode.value = "none";
}

/** Starts the bundled engine and connects to it. */
export async function startEngine(): Promise<void> {
  mode.value = "starting";
  try {
    const started = await host.start();
    info.value = started;
    if (started.running) connect("local", started.running);
    else mode.value = "none";
  } catch (error) {
    info.value = { ...(info.value as EngineInfo), running: null, problem: String(error instanceof Error ? error.message : error) };
    mode.value = "none";
  }
}

/** Restarts the engine this app started and connects to it again (its token may be new). */
export async function restartEngine(): Promise<void> {
  client?.disconnect();
  client = null;
  engine.value = null;
  mode.value = "starting";
  try {
    const started = await host.restart();
    info.value = started;
    if (started.running) connect("local", started.running);
    else mode.value = "none";
  } catch (error) {
    info.value = { ...(info.value as EngineInfo), problem: String(error instanceof Error ? error.message : error) };
    void boot();
  }
}

/**
 * Finds the engine here again after it moved to another port: the engine
 * writes its new address, and the app connects there.
 */
export async function findAgain(): Promise<void> {
  const before = status.value.address?.url ?? null;
  for (let i = 0; i < 25; i++) {
    await new Promise((r) => setTimeout(r, 200));
    const found = await host.info().catch(() => null);
    if (found?.running && found.running.url !== before) {
      info.value = found;
      connect("local", found.running);
      return;
    }
  }
}

/** Connects to an engine on another computer and remembers it. */
export function useRemote(address: EngineAddress): void {
  try {
    localStorage.setItem(REMOTE_KEY, JSON.stringify(address));
  } catch {
    // Private mode or a full disk: it works for this run.
  }
  connect("remote", address);
}

/** Shows the sample engine, at the user's request. */
export function useSample(): void {
  sampleChosen.value = true;
  startSample("boards");
}

function startSample(scenario: DemoScenario): void {
  sample = new DemoEngine(scenario, sampleScreens);
  // For a test, a recording or the console: say what boards and agents would (see DemoEngine).
  (window as unknown as { __glanceSample?: DemoEngine }).__glanceSample = sample;
  connect("sample", { url: "http://sample.invalid", token: "sample" }, sample.socket);
  seedPreviews(samplePreviews());
}

/** Leaves the sample or the remote engine and looks again for one here. */
export function leave(): void {
  client?.disconnect();
  client = null;
  sample = null;
  sampleChosen.value = false;
  try {
    localStorage.removeItem(REMOTE_KEY);
  } catch {
    // Nothing was saved then.
  }
  clearSurfaces();
  engine.value = null;
  void boot();
}

/** Drops the connection without choosing anything else (the popover, when it hides). */
export function disconnect(): void {
  client?.disconnect();
  client = null;
  engine.value = null;
}

/** Tries the same engine again with another token. */
export function retryWithToken(token: string): void {
  const address = status.value.address;
  if (!address) return;
  const next = { url: address.url, token };
  if (mode.value === "remote") useRemote(next);
  else connect(mode.value, next);
}

export function retryNow(): void {
  client?.retryNow();
}

/** Sends a command; resolves false (and sets `lastError`) when the engine refuses or is gone. */
export async function send(command: Command): Promise<Reply | null> {
  if (!client) return null;
  try {
    const reply = await client.command(command);
    lastError.value = null;
    return reply;
  } catch (error) {
    lastError.value = error instanceof CommandError ? error.message : String(error);
    return null;
  }
}

/**
 * Sends a command and gives back the reply; throws the engine's own words
 * when it refuses. For views that show the answer, or the refusal, in place
 * (it leaves `lastError` alone).
 */
export async function call(command: Command, timeout?: number): Promise<Reply> {
  if (!client) throw new CommandError("Not connected to the engine.");
  return client.command(command, timeout);
}

type ApiMethod = "GET" | "POST" | "PUT" | "PATCH" | "DELETE";

/**
 * A control API request carried by the engine connection (the `api`
 * command): the webview makes no requests of its own. Resolves with the
 * JSON body; throws the engine's words for an error status.
 */
export async function api(method: ApiMethod, path: string, options: { body?: unknown; query?: Record<string, string | number | boolean>; timeout?: number } = {}): Promise<unknown> {
  const reply = await call({ op: "api", method, path, ...(options.body !== undefined ? { body: options.body } : {}), ...(options.query ? { query: options.query } : {}) }, options.timeout);
  return reply.body;
}

/** As `api`, for a picture: a data URL of what came back. */
export async function apiPicture(path: string, query?: Record<string, string | number | boolean>): Promise<string> {
  const reply = await call({ op: "api", method: "GET", path, ...(query ? { query } : {}) });
  const type = typeof reply.contentType === "string" ? reply.contentType : "image/png";
  if (typeof reply.base64 !== "string") throw new CommandError("The engine sent no picture.");
  return `data:${type};base64,${reply.base64}`;
}

/** As `api`, with raw bytes for the body (a video frame). */
export async function apiBytes(path: string, bytes: Uint8Array, query: Record<string, string | number | boolean>): Promise<unknown> {
  let text = "";
  for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  const reply = await call({ op: "api", method: "POST", path, query, body64: btoa(text) });
  return reply.body;
}

/** Sends a command nobody waits for (pointer moves on a board). */
export function post(command: Command): void {
  client?.post(command);
}
