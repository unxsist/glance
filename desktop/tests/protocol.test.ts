import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { encodeFrame, parseFrame, parseState } from "../src/engine/protocol";

// What a real engine (0.4.1 with the studio API additions, two virtual
// boards, the sample cockpit) answered to GET /v1/studio/state.
const recorded = JSON.parse(readFileSync(new URL("./fixtures/state-0.4.1.json", import.meta.url), "utf8")) as unknown;

describe("the engine's state", () => {
  const state = parseState(recorded);

  it("lists the boards with what they show", () => {
    expect(state.boards).toHaveLength(2);
    const board = state.boards[0]!;
    expect(board.transport).toBe("virtual");
    expect(board.status).toBe("live");
    expect(board.page).toBe("cockpit");
    expect(board.pages.map((p) => p.id)).toContain("clock");
    expect(board.pages.find((p) => p.id === "cockpit")?.name).toBe("Agent cockpit");
    expect(board.brightness).toBe(1);
    expect(board.flipped).toBe(false);
  });

  it("lists what waits for the user with what is needed to answer it", () => {
    const waiting = state.agents.list.flatMap((s) => s.waiting);
    expect(waiting).toHaveLength(2);
    const permission = waiting.find((w) => w.kind === "permission");
    expect(permission).toMatchObject({
      kind: "permission",
      title: "Run command",
      shown: "git push -u origin billing-stripe-v12",
      whole: true,
      patterns: ["git push *"],
      answers: ["once", "always", "reject"],
      host: "studio",
    });
    expect(permission?.id).toMatch(/^per_/);
    expect(waiting.find((w) => w.kind === "question")?.title).toBe("Which chart library should the usage page use?");
    expect(state.agents.attention).toBe(2);
  });

  it("says which agent each session is", () => {
    const session = state.agents.list.find((s) => s.waiting.length > 0)!;
    expect(session.kind).toBe("opencode");
    expect(session.kindName).toBe("OpenCode");
    expect(session.avatar).toBeGreaterThanOrEqual(1);
    expect(session.avatar).toBeLessThanOrEqual(8);
  });

  it("knows whether the engine looks at serial ports", () => {
    expect(state.serial).toBe(false);
  });
});

describe("an older or odd engine", () => {
  it("offers no answer for a request without an id", () => {
    // Engines before the permission command send only kind, title, detail and since.
    const state = parseState({
      cockpit: { list: [{ host: "local", id: "s1", title: "T", waiting: [{ kind: "permission", title: "Run command", detail: "ls", since: 3, answers: ["once"] }] }] },
    });
    const item = state.agents.list[0]!.waiting[0]!;
    expect(item).toMatchObject({ kind: "permission", shown: "ls", id: null, answers: [], host: "local", session: "s1" });
  });

  it("calls a serial board a USB board when the engine does not say how it is attached", () => {
    const state = parseState({ boards: [{ id: "a", name: "A", kind: "serial", path: "/dev/ttyUSB0", status: "live" }, { id: "b", kind: "virtual" }] });
    expect(state.boards.map((b) => b.transport)).toEqual(["usb", "virtual"]);
    expect(state.boards[1]!.name).toBe("b");
  });

  it("leaves out a board that has not said who it is", () => {
    expect(parseState({ boards: [{ id: "a", identified: false }, { id: "b" }] }).boards.map((b) => b.id)).toEqual(["b"]);
  });

  it("survives nonsense", () => {
    for (const junk of [null, 3, "x", [], { boards: "no", cockpit: 7, ports: [null, 4] }]) {
      const state = parseState(junk);
      expect(state.boards).toEqual([]);
      expect(state.agents.list).toEqual([]);
    }
    expect(parseState({ boards: [{ id: "a", brightness: 7, status: "melting", pages: [{}, { id: "clock" }] }] }).boards[0]).toMatchObject({
      brightness: 1,
      status: "connecting",
      pages: [{ id: "clock", name: "clock" }],
    });
  });

  it("ignores answers it does not know", () => {
    const state = parseState({ cockpit: { list: [{ host: "h", id: "s", waiting: [{ kind: "permission", id: "p", answers: ["once", "sometimes", 4] }] }] } });
    expect(state.agents.list[0]!.waiting[0]).toMatchObject({ answers: ["once"] });
  });
});

describe("frames", () => {
  it("round-trips the binary layout", () => {
    const png = new Uint8Array([137, 80, 78, 71, 1, 2, 3]);
    const patch = { board: "02676c8a41f0", version: 70000, base: 69999, x: 12, y: 200, width: 300, height: 40, png };
    const parsed = parseFrame(encodeFrame(patch));
    expect(parsed).toEqual(patch);
  });

  it("reads the engine's byte order", () => {
    // 0x01, id length 1, "a", version 258, base 0, x 1, y 2, w 320, h 240, then the picture.
    const bytes = new Uint8Array([1, 1, 97, 0, 0, 1, 2, 0, 0, 0, 0, 0, 1, 0, 2, 1, 64, 0, 240, 9, 9]);
    expect(parseFrame(bytes.buffer)).toMatchObject({ board: "a", version: 258, base: 0, x: 1, y: 2, width: 320, height: 240 });
    expect(parseFrame(bytes.buffer)?.png).toEqual(new Uint8Array([9, 9]));
  });

  it("refuses what is not a frame", () => {
    expect(parseFrame(new Uint8Array([2, 0]).buffer)).toBeNull();
    expect(parseFrame(new Uint8Array([1, 4, 97]).buffer)).toBeNull();
    expect(parseFrame(new ArrayBuffer(0))).toBeNull();
  });
});
