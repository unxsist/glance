// The screen mirror: the system's own picker (getDisplayMedia) chooses a
// screen or a window, and the page sends what it shows, fitted into a board's
// 320x240, to the engine's mirror page. Frames go only while some board
// shows that page (the engine says so in every reply); otherwise the page
// asks once a second. Sharing keeps going when the view changes, until it is
// stopped here or in the system's own sharing controls.
//
// Where the window has no getDisplayMedia (the system web view on macOS),
// the app captures the main display itself instead (`host.captureDisplay`).

import { signal } from "@preact/signals";
import { host } from "./host";
import { call, engine, info } from "./session";

const W = 320;
const H = 240;

export interface Sharing {
  /** What is shared, in words. */
  label: string;
  frames: number;
  /** Some board shows the mirror page, so frames go out. */
  wanted: boolean;
  error: string | null;
}

export const sharing = signal<Sharing | null>(null);
export const shareProblem = signal<string | null>(null);

/** What was last sent, for a preview: the canvas the frames are drawn on. */
export const mirrorCanvas: HTMLCanvasElement | null = typeof document === "undefined" ? null : document.createElement("canvas");
if (mirrorCanvas) {
  mirrorCanvas.width = W;
  mirrorCanvas.height = H;
}

/** How this window shares: through the page, through the app, or not at all. */
export function shareWay(): "page" | "app" | null {
  if (typeof navigator !== "undefined" && typeof navigator.mediaDevices?.getDisplayMedia === "function") return "page";
  if (host.kind === "app" && info.value?.os === "macos") return "app";
  return null;
}

let stream: MediaStream | null = null;
let video: HTMLVideoElement | null = null;
let timer: ReturnType<typeof setTimeout> | null = null;
let generation = 0;

/** Why the picker gave nothing, in plain words. */
function explain(error: unknown): string | null {
  const name = error instanceof DOMException ? error.name : "";
  if (name === "AbortError") return null;
  if (name === "NotAllowedError") return "Nothing was shared: the picker was closed, or this system does not let Glance share the screen.";
  if (name === "NotFoundError" || name === "NotReadableError")
    return "The system offered no screen to share. On Linux, Glance shares through the desktop portal: xdg-desktop-portal with PipeWire, and GStreamer's PipeWire plugin.";
  return error instanceof Error ? error.message : String(error);
}

/** Opens the system's picker and starts sending. */
export async function startSharing(): Promise<void> {
  shareProblem.value = null;
  const way = shareWay();
  if (way === null) {
    shareProblem.value = "This window cannot share the screen.";
    return;
  }
  stopSharing();
  const mine = ++generation;
  if (way === "app") {
    sharing.value = { label: "The main display", frames: 0, wanted: false, error: null };
    schedule(mine, 0);
    return;
  }
  try {
    stream = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: 10 }, audio: false });
  } catch (error) {
    shareProblem.value = explain(error);
    return;
  }
  const track = stream.getVideoTracks()[0];
  if (!track) {
    stopSharing();
    shareProblem.value = "The system shared no picture.";
    return;
  }
  // Stopped in the system's own controls: stop here too.
  track.addEventListener("ended", () => mine === generation && stopSharing());
  video = document.createElement("video");
  video.muted = true;
  video.playsInline = true;
  video.srcObject = stream;
  await video.play().catch(() => {});
  sharing.value = { label: surfaceName(track), frames: 0, wanted: false, error: null };
  schedule(mine, 0);
}

/** What is shared, in words: the label a browser gives is an id, the kind of surface is not. */
function surfaceName(track: MediaStreamTrack): string {
  const surface = (track.getSettings() as { displaySurface?: string }).displaySurface;
  return surface === "monitor" ? "The whole screen" : surface === "window" ? "A window" : surface === "browser" ? "A browser tab" : "A screen or a window";
}

export function stopSharing(): void {
  generation++;
  if (timer !== null) clearTimeout(timer);
  timer = null;
  for (const track of stream?.getTracks() ?? []) track.stop();
  stream = null;
  if (video) video.srcObject = null;
  video = null;
  sharing.value = null;
}

function schedule(mine: number, wait: number): void {
  timer = setTimeout(() => void frame(mine), wait);
}

/** Draws the newest picture into the board's size, with black bars, and sends it. */
async function frame(mine: number): Promise<void> {
  if (mine !== generation || !sharing.value || !mirrorCanvas) return;
  const fps = Math.max(1, Math.min(10, engine.value?.mirror?.fps ?? 4));
  const started = performance.now();
  const context = mirrorCanvas.getContext("2d");
  let drawn = false;
  if (context) {
    context.imageSmoothingEnabled = true;
    context.imageSmoothingQuality = "high";
    if (video && video.videoWidth > 0) {
      fit(context, video, video.videoWidth, video.videoHeight);
      drawn = true;
    } else if (!video) {
      drawn = await fromApp(context);
    }
  }
  let wanted = sharing.value.wanted;
  let error: string | null = null;
  if (drawn) {
    try {
      const data = mirrorCanvas.toDataURL("image/png").replace(/^data:image\/png;base64,/, "");
      const reply = await call({ op: "mirrorFrame", data }, 10000);
      wanted = reply.wanted === true;
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
    }
  }
  if (mine !== generation || !sharing.value) return;
  sharing.value = { ...sharing.value, frames: sharing.value.frames + (drawn && !error ? 1 : 0), wanted, error };
  const spent = performance.now() - started;
  schedule(mine, wanted ? Math.max(0, 1000 / fps - spent) : 1000);
}

function fit(context: CanvasRenderingContext2D, source: CanvasImageSource, w: number, h: number): void {
  const scale = Math.min(W / w, H / h);
  const dw = w * scale;
  const dh = h * scale;
  context.fillStyle = "#000";
  context.fillRect(0, 0, W, H);
  context.drawImage(source, (W - dw) / 2, (H - dh) / 2, dw, dh);
}

/** The app's own capture of the main display (macOS), already 320x240 RGBA. */
async function fromApp(context: CanvasRenderingContext2D): Promise<boolean> {
  const rgba = await host.captureDisplay(W, H).catch((error: unknown) => {
    if (sharing.value) sharing.value = { ...sharing.value, error: error instanceof Error ? error.message : String(error) };
    return null;
  });
  if (!rgba || rgba.length !== W * H * 4) return false;
  context.putImageData(new ImageData(new Uint8ClampedArray(rgba), W, H), 0, 0);
  return true;
}
