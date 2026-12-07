// glance.ts: typed helpers for Glance widgets.
//
// A widget is a script in the widget folder. It prints one JSON list of draw
// commands per line on stdout; each line replaces the page. Runs on bun,
// deno and node (22.6+, which strips the types). Only erasable TypeScript is
// used here, so no build step is needed. See docs/widgets.md.
//
//   import { draw, show } from "../glance.ts";
//   show([draw.background(), draw.header("Hello"), draw.text("World", 160, 110, { align: "center", font: "display" })]);

import process from "node:process";
import { createInterface } from "node:readline";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// MARK: Types

/** Theme colour roles; they follow the board's theme. */
export type Role = "background" | "panel" | "edge" | "text" | "dim" | "accent" | "accent2" | "ok" | "warn" | "danger" | "white" | "black" | "clear";
/** A role, a role with alpha (`"accent@0.3"`) or hex (`"#rgb"`, `"#rrggbb"`, `"#rrggbbaa"`). */
export type Color = Role | `${Role}@${number}` | `#${string}`;
/** Tones for HUD widgets (panels, bars, gauges, badges, dots). */
export type Tone = "accent" | "accent2" | "ok" | "warn" | "danger" | "dim";
/** Font roles. Line heights at 1x: tiny 8, small 12, body 16, large 24, mono 14, label 19,
 * labelSmall 16, labelBold 19, heading 24, title 19, titleLarge 24, display 31, displayLarge 46,
 * numeral 71 and numeralHuge 101 (digits and `:.%$-+/` only). */
export type Font =
  | "tiny" | "small" | "body" | "large" | "mono" | "label" | "labelSmall" | "labelBold" | "heading"
  | "title" | "titleLarge" | "display" | "displayLarge" | "numeral" | "numeralHuge";
export type Align = "left" | "center" | "right";
export type Point = [number, number];

/** One draw command, exactly as the Glance executor reads it (docs/agent-api.md). */
export type Command =
  | { op: "clear"; color?: Color }
  | { op: "background" }
  | { op: "header"; title: string; trailing?: string }
  | { op: "rect"; x: number; y: number; w: number; h: number; color?: Color; fill?: boolean; width?: number; radius?: number; chamfer?: number }
  | { op: "gradient"; x: number; y: number; w: number; h: number; from?: Color; to?: Color; horizontal?: boolean }
  | { op: "line"; from: Point; to: Point; color?: Color; width?: number }
  | { op: "polyline"; points: Point[]; color?: Color; width?: number; closed?: boolean }
  | { op: "polygon"; points: Point[]; color?: Color; fill?: boolean; width?: number }
  | { op: "circle"; center: Point; r: number; color?: Color; fill?: boolean; width?: number }
  | { op: "ring"; center: Point; r: number; thickness?: number; start?: number; end?: number; color?: Color }
  | { op: "text"; text: string; x: number; y: number; font?: Font; color?: Color; align?: Align; maxWidth?: number }
  | { op: "paragraph"; text: string; x: number; y: number; w: number; h: number; font?: Font; color?: Color; align?: Align; lineSpacing?: number; maxLines?: number }
  | { op: "panel"; x: number; y: number; w: number; h: number; title?: string; tone?: Tone; highlighted?: boolean }
  | { op: "button"; x: number; y: number; w: number; h: number; label: string; tone?: Tone }
  | { op: "bar"; x: number; y: number; w: number; h: number; value: number; tone?: Tone; segments?: number }
  | { op: "sparkline"; x: number; y: number; w: number; h: number; values: number[]; tone?: Tone; max?: number }
  | { op: "gauge"; center: Point; r: number; value: number; tone?: Tone; thickness?: number; label?: string }
  | { op: "badge"; x: number; y: number; text: string; tone?: Tone }
  | { op: "dot"; x: number; y: number; tone?: Tone; pulsing?: boolean }
  | { op: "stat"; x: number; y: number; label: string; value: string; tone?: Tone }
  | { op: "image"; png: string; x?: number; y?: number; w?: number; h?: number; fit?: "contain" | "cover" | "stretch" | "none" }
  | { op: "pixels"; x: number; y: number; rows: string[]; palette: Record<string, Color>; scale?: number }
  | { op: "scanlines"; x?: number; y?: number; w?: number; h?: number; opacity?: number };

/** A touch on the widget's page. Horizontal swipes change pages and never arrive. */
export type Touch = {
  type: "tap" | "longpress" | "swipe";
  x: number;
  y: number;
  direction?: "up" | "down" | "left" | "right";
  /** Id of the board that was touched. */
  board: string;
  /** Seconds on the engine's clock. */
  t: number;
};

type Opt<T> = Partial<T>;

// MARK: Environment

const env = process.env;

// Glance closes the pipe when it stops a widget; leave quietly instead of
// printing an EPIPE stack trace.
process.stdout.on("error", (e: NodeJS.ErrnoException) => {
  if (e.code === "EPIPE") process.exit(0);
});

/** Screen size in pixels (320 x 240). */
export const screen = {
  width: Number(env.GLANCE_WIDTH ?? 320),
  height: Number(env.GLANCE_HEIGHT ?? 240),
};

/** The theme's colours as hex, for computing shades. Draw with role names
 * (`"accent"`) where you can: they follow each board's own theme. */
export const theme: { name: string } & Record<Exclude<Role, "white" | "black" | "clear">, string> = {
  name: env.GLANCE_THEME ?? "neon",
  background: "#05070d", panel: "#0c1220", edge: "#1e3a5c", text: "#d8f3ff", dim: "#5f7f99",
  accent: "#00e5ff", accent2: "#ff2bd6", ok: "#39ff88", warn: "#ffc400", danger: "#ff3355",
  ...(env.GLANCE_THEME_JSON ? JSON.parse(env.GLANCE_THEME_JSON) : {}),
};

/** The widget's name (its file name without extension). */
export const widgetName: string = env.GLANCE_WIDGET ?? "widget";

/** The touch that started this run, when a tap woke a widget that was not running. */
export const launchTouch: Touch | null = env.GLANCE_TOUCH ? JSON.parse(env.GLANCE_TOUCH) : null;

// MARK: Builders

/** Builders for every draw command. Positional arguments for what is always
 * needed, an options object for the rest. */
export const draw = {
  clear: (color?: Color): Command => ({ op: "clear", ...(color ? { color } : {}) }),
  /** The standard dark HUD backdrop. Start most pages with it. */
  background: (): Command => ({ op: "background" }),
  /** The 22 px title strip. Keep the right end short: the "needs you" marker may sit there. */
  header: (title: string, trailing?: string): Command => ({ op: "header", title, ...(trailing ? { trailing } : {}) }),
  rect: (x: number, y: number, w: number, h: number, o: Opt<{ color: Color; fill: boolean; width: number; radius: number; chamfer: number }> = {}): Command =>
    ({ op: "rect", x, y, w, h, ...o }),
  gradient: (x: number, y: number, w: number, h: number, o: Opt<{ from: Color; to: Color; horizontal: boolean }> = {}): Command =>
    ({ op: "gradient", x, y, w, h, ...o }),
  line: (from: Point, to: Point, o: Opt<{ color: Color; width: number }> = {}): Command => ({ op: "line", from, to, ...o }),
  polyline: (points: Point[], o: Opt<{ color: Color; width: number; closed: boolean }> = {}): Command => ({ op: "polyline", points, ...o }),
  polygon: (points: Point[], o: Opt<{ color: Color; fill: boolean; width: number }> = {}): Command => ({ op: "polygon", points, ...o }),
  circle: (x: number, y: number, r: number, o: Opt<{ color: Color; fill: boolean; width: number }> = {}): Command =>
    ({ op: "circle", center: [x, y], r, ...o }),
  /** An arc; angles in degrees clockwise from 12 o'clock. */
  ring: (x: number, y: number, r: number, o: Opt<{ thickness: number; start: number; end: number; color: Color }> = {}): Command =>
    ({ op: "ring", center: [x, y], r, ...o }),
  /** One line of text; `y` is the top of the line. */
  text: (text: string, x: number, y: number, o: Opt<{ font: Font; color: Color; align: Align; maxWidth: number }> = {}): Command =>
    ({ op: "text", text, x, y, ...o }),
  paragraph: (text: string, x: number, y: number, w: number, h: number,
    o: Opt<{ font: Font; color: Color; align: Align; lineSpacing: number; maxLines: number }> = {}): Command =>
    ({ op: "paragraph", text, x, y, w, h, ...o }),
  panel: (x: number, y: number, w: number, h: number, o: Opt<{ title: string; tone: Tone; highlighted: boolean }> = {}): Command =>
    ({ op: "panel", x, y, w, h, ...o }),
  /** Looks like a button; handle the tap yourself with `onTouch` and `hit`. */
  button: (x: number, y: number, w: number, h: number, label: string, tone?: Tone): Command =>
    ({ op: "button", x, y, w, h, label, ...(tone ? { tone } : {}) }),
  bar: (x: number, y: number, w: number, h: number, value: number, o: Opt<{ tone: Tone; segments: number }> = {}): Command =>
    ({ op: "bar", x, y, w, h, value: clamp01(value), ...o }),
  sparkline: (x: number, y: number, w: number, h: number, values: number[], o: Opt<{ tone: Tone; max: number }> = {}): Command =>
    ({ op: "sparkline", x, y, w, h, values, ...o }),
  gauge: (x: number, y: number, r: number, value: number, o: Opt<{ tone: Tone; thickness: number; label: string }> = {}): Command =>
    ({ op: "gauge", center: [x, y], r, value: clamp01(value), ...o }),
  badge: (x: number, y: number, text: string, tone?: Tone): Command => ({ op: "badge", x, y, text, ...(tone ? { tone } : {}) }),
  dot: (x: number, y: number, tone?: Tone): Command => ({ op: "dot", x, y, ...(tone ? { tone } : {}) }),
  /** A small label over a big value. */
  stat: (x: number, y: number, label: string, value: string, tone?: Tone): Command =>
    ({ op: "stat", x, y, label, value, ...(tone ? { tone } : {}) }),
  /** A PNG (base64 or a data: URL). */
  image: (png: string, o: Opt<{ x: number; y: number; w: number; h: number; fit: "contain" | "cover" | "stretch" | "none" }> = {}): Command =>
    ({ op: "image", png, ...o }),
  /** Pixel art: one string per row, one character per cell; characters not in the palette are transparent. */
  pixels: (x: number, y: number, rows: string[], palette: Record<string, Color>, scale = 4): Command =>
    ({ op: "pixels", x, y, rows, palette, scale }),
  scanlines: (opacity = 0.18): Command => ({ op: "scanlines", opacity }),
};

/** Shows a page: prints the commands as one line. Call it again to replace the page. */
export function show(commands: Command[]): void {
  process.stdout.write(JSON.stringify(commands) + "\n");
}

/** Shows Glance's error page with this message (the script keeps running; the next `show` replaces it). */
export function showError(message: string): void {
  process.stdout.write(JSON.stringify({ error: message }) + "\n");
}

/** Calls `handler` for every touch on the page. Keeps the script alive (it reads stdin),
 * so use it in long-running widgets. */
export function onTouch(handler: (touch: Touch) => void): void {
  const lines = createInterface({ input: process.stdin });
  lines.on("line", (line) => {
    try {
      handler(JSON.parse(line));
    } catch (e) {
      console.error("touch handler:", e);
    }
  });
}

/** Whether a touch landed inside a rectangle. */
export function hit(t: { x: number; y: number }, x: number, y: number, w: number, h: number): boolean {
  return t.x >= x && t.x < x + w && t.y >= y && t.y < y + h;
}

/** Calls `frame` every `ms` milliseconds and shows what it returns. Errors
 * thrown by `frame` show on the error page; the loop keeps going. */
export function animate(ms: number, frame: (t: number) => Command[]): void {
  const start = Date.now();
  const tick = () => {
    try {
      show(frame((Date.now() - start) / 1000));
    } catch (e) {
      showError(e instanceof Error ? e.message : String(e));
    }
  };
  tick();
  setInterval(tick, ms);
}

/** Runs a program and returns its stdout. Throws with its stderr on failure. */
export function run(program: string, args: string[], options: { cwd?: string; timeout?: number } = {}): string {
  return execFileSync(program, args, {
    cwd: options.cwd,
    timeout: options.timeout ?? 15000,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
    maxBuffer: 16 * 1024 * 1024,
  });
}

/** Small JSON state kept between runs (in `$GLANCE_STATE_DIR`). */
export const state = {
  load<T>(fallback: T): T {
    try {
      return JSON.parse(readFileSync(stateFile(), "utf8")) as T;
    } catch {
      return fallback;
    }
  },
  save(value: unknown): void {
    try {
      mkdirSync(env.GLANCE_STATE_DIR ?? ".", { recursive: true });
      writeFileSync(stateFile(), JSON.stringify(value));
    } catch (e) {
      console.error("state:", e);
    }
  },
};

function stateFile(): string {
  return join(env.GLANCE_STATE_DIR ?? ".", `${widgetName}.state.json`);
}

// MARK: Formatting

export function clamp01(v: number): number {
  return Number.isFinite(v) ? Math.max(0, Math.min(1, v)) : 0;
}

/** "3s", "4m", "2h", "5d" since a date. */
export function ago(date: Date | string | number, now = Date.now()): string {
  const s = Math.max(0, (now - new Date(date).getTime()) / 1000);
  if (s < 60) return `${Math.floor(s)}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h`;
  return `${Math.floor(s / 86400)}d`;
}

/** "1:05", "12:34", "1:02:03" for a number of seconds. */
export function duration(seconds: number): string {
  const s = Math.max(0, Math.round(seconds));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  const mm = h > 0 ? String(m).padStart(2, "0") : String(m);
  return (h > 0 ? `${h}:` : "") + `${mm}:${String(r).padStart(2, "0")}`;
}

/** Cuts a string to `max` characters with an ellipsis. */
export function short(text: string, max: number): string {
  return text.length <= max ? text : text.slice(0, Math.max(0, max - 1)) + "…";
}
