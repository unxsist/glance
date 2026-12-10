import { describe, expect, it } from "vitest";
import type { Board, EngineState } from "../src/engine/protocol";
import { cellAt, firmwareUpdate, inside, newer, placed, same } from "../src/views/boards/order";

describe("a board's pages in order", () => {
  const ids = ["cockpit", "playing", "deck", "clock"];

  it("moves a page to where it is dropped", () => {
    expect(placed(ids, "clock", 0)).toEqual(["clock", "cockpit", "playing", "deck"]);
    expect(placed(ids, "cockpit", 2)).toEqual(["playing", "deck", "cockpit", "clock"]);
    expect(placed(ids, "playing", 1)).toEqual(ids);
  });

  it("adds a page that was not on the board, at the place or at the end", () => {
    expect(placed(ids, "radar", 1)).toEqual(["cockpit", "radar", "playing", "deck", "clock"]);
    expect(placed(ids, "radar", 99)).toEqual([...ids, "radar"]);
    expect(placed(ids, "radar", -3)).toEqual(["radar", ...ids]);
  });

  it("knows when nothing changed", () => {
    expect(same(ids, [...ids])).toBe(true);
    expect(same(ids, placed(ids, "clock", 0))).toBe(false);
    expect(same(ids, ids.slice(1))).toBe(false);
  });
});

describe("where a dragged page lands", () => {
  // Three columns of 100 x 80 with gaps of 10 and 14, starting at (20, 40).
  const cells = { left: 20, top: 40, columns: 3, width: 100, height: 80, gapX: 10, gapY: 14 };

  it("is the cell under the pointer, counted in reading order", () => {
    expect(cellAt(cells, 8, 70, 80)).toBe(0);
    expect(cellAt(cells, 8, 180, 80)).toBe(1);
    expect(cellAt(cells, 8, 290, 80)).toBe(2);
    expect(cellAt(cells, 8, 70, 180)).toBe(3);
    expect(cellAt(cells, 8, 180, 180)).toBe(4);
  });

  it("takes a gap to the nearer cell", () => {
    expect(cellAt(cells, 8, 123, 80)).toBe(0);
    expect(cellAt(cells, 8, 127, 80)).toBe(1);
  });

  it("stays in the grid: the nearest cell beside it, the last below it", () => {
    expect(cellAt(cells, 8, -50, 80)).toBe(0);
    expect(cellAt(cells, 8, 900, 80)).toBe(2);
    expect(cellAt(cells, 8, 290, 180)).toBe(5);
    expect(cellAt(cells, 8, 180, 400)).toBe(7);
    expect(cellAt(cells, 1, 290, 400)).toBe(0);
  });

  it("is over the pages near their box", () => {
    const box = { left: 20, top: 40, right: 340, bottom: 228 };
    expect(inside(box, 30, 50)).toBe(true);
    expect(inside(box, 10, 50)).toBe(false);
    expect(inside(box, 10, 50, 22)).toBe(true);
  });
});

describe("firmware for a board", () => {
  it("compares versions as numbers", () => {
    expect(newer("0.5.10", "0.5.9")).toBe(true);
    expect(newer("0.6.0", "0.5.12")).toBe(true);
    expect(newer("0.5.1", "0.5.1")).toBe(false);
    expect(newer("0.5", "0.5.0")).toBe(false);
    expect(newer("0.5.0", "0.5.1")).toBe(false);
  });

  const board = (version: string, modelId: string | null) => ({ firmware: { version, panel: "", touch: "", uid: "", model: "", modelId, screen: null } }) as unknown as Board;
  const firmware = (version: string | null, models: Record<string, { version: string | null } | null>) =>
    ({ channels: ["stable"], stable: { version, models }, preview: null, models: [] }) as unknown as EngineState["firmware"];

  it("offers the board's own model's image when it is newer", () => {
    const engine = firmware("0.5.1", { "2432s024": { version: "0.5.2" }, "2432s028": { version: "0.5.1" } });
    expect(firmwareUpdate(board("0.5.1", "2432s024"), engine)).toBe("0.5.2");
    expect(firmwareUpdate(board("0.5.1", "2432s028"), engine)).toBe(null);
  });

  it("falls back to the engine's one version, and offers nothing it cannot tell", () => {
    expect(firmwareUpdate(board("0.5.0", null), firmware("0.5.1", {}))).toBe("0.5.1");
    expect(firmwareUpdate(board("0.5.1", null), firmware("0.5.1", {}))).toBe(null);
    expect(firmwareUpdate(board("0.5.0", "2432s024"), null)).toBe(null);
    expect(firmwareUpdate({ firmware: null } as unknown as Board, firmware("0.5.1", {}))).toBe(null);
  });
});
