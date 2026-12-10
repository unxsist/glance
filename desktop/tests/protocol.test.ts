import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { encodeFrame, keySummary, parseFrame, parseHello, parseState } from "../src/engine/protocol";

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

describe("what a newer engine adds", () => {
  it("is absent, not broken, with an engine that does not send it", () => {
    const state = parseState(recorded);
    expect(state.deck).toBeNull();
    expect(state.agents.reporting).toEqual([]);
    expect(state.boards[0]!.link.rate).toBeNull();
    expect(state.agents.list.every((s) => s.url === null || s.url.startsWith("http"))).toBe(true);
    expect(state.firmware).toBeNull();
    expect(state.flash).toEqual([]);
  });

  it("reads firmware, flashes and settings, clamping what is out of range", () => {
    const state = parseState({
      ...(recorded as object),
      firmware: {
        stable: { version: "0.4.0", models: { "2432s024": { version: "0.4.0" }, "2432s028": null } },
        preview: null,
        models: [{ id: "2432s024", model: "ESP32-2432S024", screen: '2.4"' }, { model: "nameless" }],
      },
      flash: [
        { port: "/dev/ttyUSB0", image: "a.bin", phase: "running", stage: "writing", fraction: 1.7, log: ["one", 2, "three"] },
        { port: "/dev/ttyUSB1", phase: "exploded", fraction: -1 },
        { image: "no port" },
      ],
      theme: "amber",
      night: { start: 1380, end: 360, level: 4 },
      control: { lan: true, port: 47474, addresses: ["http://192.0.2.24:47474/studio/", 7] },
    });
    expect(state.firmware).toEqual({
      channels: ["stable"],
      stable: { version: "0.4.0", models: { "2432s024": { version: "0.4.0" }, "2432s028": null } },
      preview: null,
      models: [{ id: "2432s024", model: "ESP32-2432S024", screen: '2.4"' }],
    });
    // The engine's own list wins; an older engine's is read off the images it has.
    const listed = parseState({ ...(recorded as object), firmware: { channels: ["preview", "stable", "nightly"], stable: null, preview: null, models: [] } });
    expect(listed.firmware?.channels).toEqual(["stable", "preview"]);
    const both = parseState({ ...(recorded as object), firmware: { stable: { version: "0.5.0" }, preview: { version: "0.6.0" }, models: [] } });
    expect(both.firmware?.channels).toEqual(["stable", "preview"]);
    expect(state.flash.map((f) => [f.port, f.phase, f.fraction, f.log])).toEqual([
      ["/dev/ttyUSB0", "running", 1, ["one", "three"]],
      ["/dev/ttyUSB1", "running", 0, []],
    ]);
    expect(state.settings).toEqual({ theme: "amber", night: { start: 1380, end: 360, level: 1 }, control: { running: true, lan: true, port: 47474, addresses: ["http://192.0.2.24:47474/studio/"] } });
  });

  it("reads the board colours the engine offers", () => {
    const hello = parseHello({ display: { width: 320, height: 240 }, themes: [{ id: "neon", name: "Neon", accent: "#00e5ff" }, { name: "nameless" }] });
    expect(hello.themes.map((t) => [t.id, t.name, t.accent, t.accent2])).toEqual([["neon", "Neon", "#00e5ff", "#d86fd0"]]);
  });

  it("reads the deck with gaps, clamps the grid and fills in a summary", () => {
    const state = parseState({
      deck: {
        custom: false,
        problem: "deck file is writable by others (chmod go-w)",
        pages: [
          { name: "Desk", columns: 9, rows: 1, keys: [{ label: "Mute", icon: "mute", tone: "nope", kind: "media", value: "mute" }, null, {}, { label: "Lamp", kind: "http", value: "http://lamp.local/toggle", waits: true }] },
          { keys: "nonsense" },
        ],
      },
    });
    const deck = state.deck!;
    expect(deck).toMatchObject({ custom: false, problem: "deck file is writable by others (chmod go-w)" });
    expect(deck.pages[0]).toMatchObject({ name: "Desk", columns: 5, rows: 1 });
    expect(deck.pages[0]!.keys).toHaveLength(5);
    expect(deck.pages[0]!.keys[0]).toMatchObject({ label: "Mute", tone: "accent", summary: "media mute", editable: true, check: null, waits: false });
    expect(deck.pages[0]!.keys[1]).toBeNull();
    expect(deck.pages[0]!.keys[3]).toMatchObject({ summary: "webhook lamp.local/toggle", waits: true, runs: "http://lamp.local/toggle" });
    expect(deck.pages[1]).toMatchObject({ name: "Page 2", columns: 4, rows: 3 });
    expect(deck.pages[1]!.keys).toHaveLength(12);
  });

  it("words a key's action in one short line", () => {
    expect(keySummary("run", " make -j8 ")).toBe("make -j8");
    expect(keySummary("open", "https://example.com/pulls")).toBe("open example.com/pulls");
    expect(keySummary("launch", "")).toBe("launch agent");
    expect(keySummary("keys", "ctrl+shift+c")).toBe("keys ctrl+shift+c");
    expect(keySummary(null, "anything")).toBe("");
  });

  it("keeps only the agent rows it understands and only web addresses to open", () => {
    const state = parseState({
      cockpit: {
        hosts: [{ id: "local", url: "http://127.0.0.1:4096" }, { id: "odd", url: "file:///etc/passwd" }],
        reporting: [
          { kind: "claude", name: "Claude Code", state: "reporting" },
          { kind: "codex", state: "silent" },
          { kind: "t3", name: "T3 Code", state: "self", version: "0.1.15", detail: "T3 Code runs here, but its t3 command was not found.", problem: true },
          { kind: "x", state: "weird" },
          "junk",
        ],
        list: [{ host: "local", id: "a" }, { host: "odd", id: "b" }],
      },
    });
    expect(state.agents.reporting).toEqual([
      { kind: "claude", name: "Claude Code", state: "reporting", current: true, target: null, version: null, detail: null, problem: false },
      { kind: "codex", name: "codex", state: "silent", current: true, target: null, version: null, detail: null, problem: false },
      { kind: "t3", name: "T3 Code", state: "self", current: true, target: null, version: "0.1.15", detail: "T3 Code runs here, but its t3 command was not found.", problem: true },
    ]);
    expect(state.agents.list.map((s) => s.url)).toEqual(["http://127.0.0.1:4096", null]);
  });
});
