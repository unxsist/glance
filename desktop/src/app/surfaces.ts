// The picture of each board: frames from the engine are painted into one
// off-screen canvas per board, and every place that shows that board (the
// list, the large mirror, the tray) copies from it.

import { signal } from "@preact/signals";
import type { FramePatch } from "../engine/protocol";

interface Surface {
  canvas: HTMLCanvasElement;
  listeners: Set<() => void>;
  /** When a snapshot for the page previews was last taken. */
  snapshotAt: number;
}

const surfaces = new Map<string, Surface>();

/** Bumped when a board gets its first picture, so views that wait for one render again. */
export const surfaceCount = signal(0);

/**
 * How each page looked the last time a board showed it, as image URLs by
 * page id. The engine has no preview of a page that is not showing, so the
 * page picker fills in as pages are visited (the sample engine brings all).
 */
export const pagePreviews = signal<Record<string, string>>({});

/** Which page a board shows now and since when; set from the engine state, read when a snapshot is filed. */
const currentPage = new Map<string, { page: string; since: number }>();

export function notePage(board: string, page: string | null): void {
  if (!page) currentPage.delete(board);
  else if (currentPage.get(board)?.page !== page) currentPage.set(board, { page, since: Date.now() });
}

function surfaceFor(board: string): Surface {
  let surface = surfaces.get(board);
  if (!surface) {
    surface = { canvas: document.createElement("canvas"), listeners: new Set(), snapshotAt: 0 };
    surface.canvas.width = 0;
    surface.canvas.height = 0;
    surfaces.set(board, surface);
  }
  return surface;
}

/** Paints one patch; false when it does not fit what is there (the client then asks for the whole frame). */
export async function applyPatch(patch: FramePatch): Promise<boolean> {
  const surface = surfaceFor(patch.board);
  const whole = patch.base === 0 && patch.x === 0 && patch.y === 0;
  if (!whole && (surface.canvas.width < patch.x + patch.width || surface.canvas.height < patch.y + patch.height)) return false;
  const bitmap = await createImageBitmap(new Blob([patch.png as BlobPart], { type: "image/png" }));
  const first = surface.canvas.width === 0;
  if (whole && (surface.canvas.width !== patch.width || surface.canvas.height !== patch.height)) {
    surface.canvas.width = patch.width;
    surface.canvas.height = patch.height;
  }
  const context = surface.canvas.getContext("2d");
  if (!context) return false;
  context.drawImage(bitmap, patch.x, patch.y, patch.width, patch.height);
  bitmap.close();
  if (first) surfaceCount.value += 1;
  for (const listener of surface.listeners) listener();
  snapshot(patch.board, surface);
  return true;
}

/** How long a page must have been up, and stay up, before its picture is kept (a page change slides in over a few frames). */
const SETTLE = 700;

/**
 * Keeps a small picture of the page for the page picker, at most once every
 * two seconds per board. Frames of the next page arrive a moment before the
 * state that names it, so the picture is only filed when the page was the
 * same well before and well after it was taken.
 */
function snapshot(board: string, surface: Surface): void {
  const showing = currentPage.get(board);
  const now = Date.now();
  if (!showing || now - showing.since < SETTLE || now - surface.snapshotAt < 2000) return;
  surface.snapshotAt = now;
  surface.canvas.toBlob((blob) => {
    if (!blob) return;
    setTimeout(() => {
      if (currentPage.get(board) !== showing) return;
      const old = pagePreviews.value[showing.page];
      if (old?.startsWith("blob:")) URL.revokeObjectURL(old);
      pagePreviews.value = { ...pagePreviews.value, [showing.page]: URL.createObjectURL(blob) };
    }, SETTLE);
  }, "image/png");
}

/** The board's picture, or null before its first frame. */
export function surfaceCanvas(board: string): HTMLCanvasElement | null {
  const surface = surfaces.get(board);
  return surface && surface.canvas.width > 0 ? surface.canvas : null;
}

/** Calls `listener` after every change to the board's picture, until the returned function is called. */
export function watchSurface(board: string, listener: () => void): () => void {
  const surface = surfaceFor(board);
  surface.listeners.add(listener);
  return () => surface.listeners.delete(listener);
}

/** Forgets every picture (another engine was connected). */
export function clearSurfaces(): void {
  for (const surface of surfaces.values()) {
    surface.canvas.width = 0;
    surface.canvas.height = 0;
    for (const listener of surface.listeners) listener();
  }
  currentPage.clear();
  for (const url of Object.values(pagePreviews.value)) if (url.startsWith("blob:")) URL.revokeObjectURL(url);
  pagePreviews.value = {};
}

/** Fills the page previews from pictures that are already there (the sample engine's). */
export function seedPreviews(previews: Record<string, string>): void {
  pagePreviews.value = { ...previews, ...pagePreviews.value };
}
