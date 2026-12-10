// The Boards view's arithmetic, apart from the view so it can be tested:
// where a dragged page lands among the others, the order after it lands, and
// whether a board runs older firmware than this engine can give it.

import type { Board, EngineState } from "../../engine/protocol";

/** `ids` with `id` put at `index`, counted in the list without it; added when it was not in it. */
export function placed(ids: readonly string[], id: string, index: number): string[] {
  const rest = ids.filter((x) => x !== id);
  const at = Math.max(0, Math.min(index, rest.length));
  return [...rest.slice(0, at), id, ...rest.slice(at)];
}

/** The same ids in the same order. */
export function same(a: readonly string[], b: readonly string[]): boolean {
  return a.length === b.length && a.every((x, i) => x === b[i]);
}

/** A grid of equal cells: where it starts, its columns, a cell's size and the gaps between cells. */
export interface Cells {
  left: number;
  top: number;
  columns: number;
  width: number;
  height: number;
  gapX: number;
  gapY: number;
}

/**
 * The cell under (x, y) as an index into a grid of `count` cells, counted
 * left to right and rows top to bottom: where a page dragged there lands.
 * Outside the grid it is the nearest cell; past the last, the last. The
 * cells do not move while a page is dragged (the pages do), so the answer
 * does not flicker as the others make room.
 */
export function cellAt(cells: Cells, count: number, x: number, y: number): number {
  const column = Math.max(0, Math.min(cells.columns - 1, Math.floor((x - cells.left + cells.gapX / 2) / (cells.width + cells.gapX))));
  const row = Math.max(0, Math.floor((y - cells.top + cells.gapY / 2) / (cells.height + cells.gapY)));
  return Math.max(0, Math.min(count - 1, row * cells.columns + column));
}

export interface Box {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

/** Whether (x, y) is in `box`, grown by `margin` on every side. */
export function inside(box: Box, x: number, y: number, margin = 0): boolean {
  return x >= box.left - margin && x <= box.right + margin && y >= box.top - margin && y <= box.bottom + margin;
}

/** "0.5.10" is newer than "0.5.9"; anything that is not numbers counts as 0. */
export function newer(a: string, b: string): boolean {
  const parts = (v: string) => v.split(/[.+-]/).map((n) => Number.parseInt(n, 10) || 0);
  const x = parts(a);
  const y = parts(b);
  for (let i = 0; i < Math.max(x.length, y.length); i += 1) {
    const d = (x[i] ?? 0) - (y[i] ?? 0);
    if (d !== 0) return d > 0;
  }
  return false;
}

/** The firmware version this engine would put on the board when it is newer than the board's own; else null. */
export function firmwareUpdate(board: Board, firmware: EngineState["firmware"]): string | null {
  const image = firmware?.stable;
  if (!board.firmware || !image) return null;
  const id = board.firmware.modelId;
  const offered = (id ? image.models[id]?.version : null) ?? image.version;
  return offered && newer(offered, board.firmware.version) ? offered : null;
}
