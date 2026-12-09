// A picture or a video shown on a board, as the Mac app's drop does: the
// webview decodes the file, the engine shows it on the board's canvas page.
// A picture goes once (in colour, or posterised into the board's theme:
// holo); a video plays in colour, one frame at a time, no faster than the
// link carries. Nothing leaves this computer but the frames, to the engine.

import { signal } from "@preact/signals";
import { api, apiBytes, call } from "./session";

export type Look = "colour" | "holo";

/** What was last shown on a board, with how it is going. */
export interface Sent {
  name: string;
  video: boolean;
  look: Look;
  playing: boolean;
  error: string | null;
  frames: number;
  /** What the link carries, frames a second, as the engine measures it. */
  fps: number | null;
}

export const sent = signal<Record<string, Sent>>({});

const LOOK_KEY = "glance.dropLook";

function savedLook(): Look {
  try {
    return localStorage.getItem(LOOK_KEY) === "holo" ? "holo" : "colour";
  } catch {
    return "colour";
  }
}

/** Colour or holo for the next picture; remembered. */
export const dropLook = signal<Look>(savedLook());

export function chooseLook(look: Look): void {
  dropLook.value = look;
  try {
    localStorage.setItem(LOOK_KEY, look);
  } catch {
    // Remembered for this run only.
  }
}

const videoNames = /\.(mp4|m4v|mov|webm)$/i;

export function isVideo(file: { name: string; type: string }): boolean {
  return file.type.startsWith("video/") || videoNames.test(file.name);
}

export function canShow(file: { name: string; type: string }): boolean {
  return isVideo(file) || file.type.startsWith("image/") || /\.(png|jpe?g|gif|webp|bmp|avif)$/i.test(file.name);
}

const W = 320;
const H = 240;

function canvas(): [HTMLCanvasElement, CanvasRenderingContext2D] {
  const c = document.createElement("canvas");
  c.width = W;
  c.height = H;
  const context = c.getContext("2d", { willReadFrequently: true });
  if (!context) throw new Error("This window cannot draw pictures.");
  context.imageSmoothingEnabled = true;
  context.imageSmoothingQuality = "high";
  return [c, context];
}

/** Draws `source` (w x h) into the screen: `cover` fills it and crops, else it fits with black bars. */
function place(context: CanvasRenderingContext2D, source: CanvasImageSource, w: number, h: number, cover: boolean): void {
  const scale = cover ? Math.max(W / w, H / h) : Math.min(W / w, H / h);
  const dw = w * scale;
  const dh = h * scale;
  context.fillStyle = "#000";
  context.fillRect(0, 0, W, H);
  context.drawImage(source, (W - dw) / 2, (H - dh) / 2, dw, dh);
}

function update(board: string, change: Partial<Sent>): void {
  const old = sent.value[board];
  if (!old) return;
  sent.value = { ...sent.value, [board]: { ...old, ...change } };
}

const players = new Map<string, { stop: () => void }>();

/** Shows a picture or plays a video on a board's canvas page. */
export async function showFile(board: string, file: File, look: Look): Promise<void> {
  stopPlayer(board);
  const video = isVideo(file);
  sent.value = { ...sent.value, [board]: { name: file.name, video, look: video ? "colour" : look, playing: video, error: null, frames: 0, fps: null } };
  try {
    if (video) await play(board, file);
    else await picture(board, file, look);
  } catch (error) {
    update(board, { error: error instanceof Error ? error.message : String(error), playing: false });
  }
}

async function picture(board: string, file: File, look: Look): Promise<void> {
  let bitmap: ImageBitmap;
  try {
    bitmap = await createImageBitmap(file);
  } catch {
    throw new Error(`${file.name} is not a picture this window can read.`);
  }
  const [c, context] = canvas();
  place(context, bitmap, bitmap.width, bitmap.height, true);
  bitmap.close();
  const data = c.toDataURL("image/png").replace(/^data:image\/png;base64,/, "");
  await call({ op: "picture", board, look, data }, 30000);
  update(board, { frames: 1 });
}

async function play(board: string, file: File): Promise<void> {
  const url = URL.createObjectURL(file);
  const element = document.createElement("video");
  element.muted = true;
  element.playsInline = true;
  element.preload = "auto";
  element.src = url;
  let stopped = false;
  const stop = () => {
    stopped = true;
    element.pause();
    element.removeAttribute("src");
    element.load();
    URL.revokeObjectURL(url);
  };
  players.set(board, { stop });
  try {
    await new Promise<void>((resolve, reject) => {
      element.onloadeddata = () => resolve();
      element.onerror = () => reject(new Error(`${file.name} cannot be played here: this computer has no decoder for it.`));
    });
    await element.play();
    const [, context] = canvas();
    let frames = 0;
    let gap = 1000 / 12;
    while (!stopped && !element.ended) {
      const started = performance.now();
      place(context, element, element.videoWidth, element.videoHeight, false);
      const rgba = context.getImageData(0, 0, W, H).data;
      const rgb = new Uint8Array(W * H * 3);
      for (let i = 0, j = 0; i < rgba.length; i += 4, j += 3) {
        rgb[j] = rgba[i]!;
        rgb[j + 1] = rgba[i + 1]!;
        rgb[j + 2] = rgba[i + 2]!;
      }
      const answer = (await apiBytes(`/v1/boards/${encodeURIComponent(board)}/video/frame`, rgb, { w: W, h: H, format: "rgb24", focus: "1" })) as { linkFPS?: number | null } | null;
      frames += 1;
      const fps = typeof answer?.linkFPS === "number" && answer.linkFPS > 0 ? answer.linkFPS : null;
      if (fps) gap = 1000 / Math.min(30, fps);
      update(board, { frames, fps });
      const wait = gap - (performance.now() - started);
      if (wait > 0) await new Promise((r) => setTimeout(r, wait));
    }
    update(board, { playing: false });
  } finally {
    if (!stopped) stop();
    if (players.get(board)?.stop === stop) players.delete(board);
  }
}

function stopPlayer(board: string): void {
  players.get(board)?.stop();
  players.delete(board);
}

/** Stops a video and gives the canvas page back to drawings. */
export async function clearBoard(board: string): Promise<void> {
  stopPlayer(board);
  const { [board]: _gone, ...rest } = sent.value;
  sent.value = rest;
  try {
    await api("DELETE", `/v1/boards/${encodeURIComponent(board)}/video`);
  } catch {
    // Nothing was showing any more.
  }
}
