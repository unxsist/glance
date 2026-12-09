// The client against the built-in sample engine: the stubbed API. The same
// pairing runs the app without an engine, so this is also that mode's test.

import { describe, expect, it, vi } from "vitest";
import { EngineClient } from "../src/engine/client";
import { inflateSync } from "node:zlib";
import { DemoEngine, type DemoScenario, pngFromRGB } from "../src/engine/demo";
import { parseHookPlan, parseJob, parseMake, parseWidgetsInfo, parseWireless } from "../src/engine/extras";
import type { EngineState, FramePatch } from "../src/engine/protocol";

const address = { url: "http://sample.invalid", token: "sample" };
const png = async (page: string) => new TextEncoder().encode(page);

async function connected(scenario: DemoScenario = "boards") {
  const engine = new DemoEngine(scenario, png);
  const frames: FramePatch[] = [];
  const states: EngineState[] = [];
  const client = new EngineClient({
    socket: engine.socket,
    onState: (s) => states.push(s),
    onFrame: async (patch) => {
      frames.push(patch);
      return true;
    },
  });
  client.connect(address);
  await until(() => client.status.phase === "connected" && client.state !== null);
  return { engine, client, frames, states };
}

async function until(done: () => boolean): Promise<void> {
  for (let i = 0; i < 200 && !done(); i += 1) await new Promise((r) => setTimeout(r, 1));
  if (!done()) throw new Error("timed out");
}

describe("the sample engine", () => {
  it("shows the two boards of the mock-ups, each with its picture", async () => {
    const { client, frames } = await connected();
    expect(client.state?.boards.map((b) => [b.name, b.transport, b.page])).toEqual([
      ["Desk", "usb", "cockpit"],
      ["Shelf", "wifi", "playing"],
    ]);
    await until(() => frames.length === 2);
    expect(frames.map((f) => new TextDecoder().decode(f.png)).sort()).toEqual(["cockpit", "playing"]);
    client.disconnect();
  });

  it("switches a page and sends the new picture", async () => {
    const { client, frames, states } = await connected();
    await until(() => frames.length === 2);
    const desk = client.state!.boards[0]!;
    await client.command({ op: "page", board: desk.id, page: "clock" });
    await until(() => frames.length === 3);
    expect(states.at(-1)?.boards[0]?.page).toBe("clock");
    expect(new TextDecoder().decode(frames[2]!.png)).toBe("clock");
    await expect(client.command({ op: "page", board: desk.id, page: "nope" })).rejects.toThrow("no page");
    client.disconnect();
  });

  it("takes brightness, upside down and a new name", async () => {
    const { client, states } = await connected();
    const id = client.state!.boards[1]!.id;
    await client.command({ op: "brightness", board: id, value: 0.25 });
    await client.command({ op: "flipped", board: id, on: true });
    await client.command({ op: "rename", board: id, name: "Window sill" });
    await until(() => states.at(-1)?.boards[1]?.name === "Window sill");
    expect(states.at(-1)?.boards[1]).toMatchObject({ brightness: 0.25, flipped: true });
    client.disconnect();
  });

  it("lists what needs you and takes the answer", async () => {
    const { client, states } = await connected();
    const waiting = client.state!.agents.list.flatMap((s) => s.waiting);
    expect(waiting.map((w) => w.kind)).toEqual(["permission", "question"]);
    const permission = waiting[0]!;
    expect(permission).toMatchObject({ shown: "git push origin v0.9.0", answers: ["once", "always", "reject"] });
    await client.command({ op: "permission", host: permission.host, request: permission.id!, decision: "once" });
    await until(() => states.at(-1)?.agents.list.flatMap((s) => s.waiting).length === 1);
    await expect(client.command({ op: "permission", host: permission.host, request: permission.id!, decision: "once" })).rejects.toThrow("answered already");
    client.disconnect();
  });

  it("starts empty for the first run, and adds and removes a virtual board", async () => {
    const { client, states, frames } = await connected("empty");
    expect(client.state?.boards).toEqual([]);
    const reply = await client.command({ op: "addBoard" });
    await until(() => states.at(-1)?.boards.length === 1 && frames.length === 1);
    expect(states.at(-1)?.boards[0]).toMatchObject({ id: reply.board, transport: "virtual", status: "live" });
    await client.command({ op: "removeBoard", board: reply.board! });
    await until(() => states.at(-1)?.boards.length === 0);
    client.disconnect();
  });

  it("holds the mock-ups' counts: six running, two finished, four sessions here and six on the other machine", async () => {
    const { client } = await connected();
    const list = client.state!.agents.list;
    const quiet = list.filter((s) => s.waiting.length === 0);
    expect(quiet.filter((s) => s.status === "running")).toHaveLength(6);
    expect(quiet.filter((s) => s.status !== "running")).toHaveLength(2);
    expect(list.filter((s) => s.machine === null)).toHaveLength(4);
    expect(list.filter((s) => s.machine === "buildbox")).toHaveLength(6);
    // The question can be opened in the agent's own page.
    expect(list.find((s) => s.kind === "opencode" && s.waiting.length > 0)?.url).toMatch(/^http:/);
    client.disconnect();
  });

  it("has a sample with nothing waiting and one with the deck on Desk", async () => {
    const quiet = await connected("quiet");
    expect(quiet.client.state!.agents.list.flatMap((s) => s.waiting)).toEqual([]);
    expect(quiet.client.state!.agents.list.filter((s) => s.status === "running")).toHaveLength(6);
    quiet.client.disconnect();
    const deck = await connected("deck");
    expect(deck.client.state!.boards[0]!.page).toBe("deck");
    deck.client.disconnect();
  });

  it("says which agents report, and installs the hook of one that does not", async () => {
    const { client, states } = await connected();
    expect(client.state!.agents.reporting.map((h) => [h.name, h.state])).toEqual([
      ["Claude Code", "reporting"],
      ["OpenCode", "self"],
      ["Codex", "silent"],
    ]);
    await client.command({ op: "hookInstall", agent: "codex" });
    await until(() => states.at(-1)?.agents.reporting[2]?.state === "reporting");
    await expect(client.command({ op: "hookInstall", agent: "nope" })).rejects.toThrow("not on this computer");
    client.disconnect();
  });

  it("hands out the deck, takes edits and one Allow", async () => {
    const { client, states } = await connected();
    const deck = client.state!.deck!;
    expect(deck.pages.map((p) => p.name)).toEqual(["Desk", "Studio"]);
    const studio = deck.pages[1]!;
    expect(studio.keys).toHaveLength(12);
    expect(studio.keys[2]).toMatchObject({ label: "Tests", kind: "run", value: "cargo test 2>&1 | tail -1", summary: "cargo test", allowed: true, waits: false });
    expect(studio.keys[9]).toMatchObject({ label: "Fan", waits: true, allowed: false, runs: "curl -s http://fan.local/toggle" });
    expect(studio.keys[11]).toMatchObject({ label: "Focus", summary: "page focus", waits: false, allowed: false });

    await client.command({ op: "deckAllow", page: 1, slot: 9 });
    await until(() => states.at(-1)?.deck?.pages[1]?.keys[9]?.allowed === true);

    // A new colour keeps the approval; a new command asks again.
    const tests = studio.keys[2]!;
    await client.command({ op: "deckKey", page: 1, slot: 2, key: { label: tests.label, icon: tests.icon, tone: "ok", kind: tests.kind, value: tests.value } });
    await until(() => states.at(-1)?.deck?.pages[1]?.keys[2]?.tone === "ok");
    expect(states.at(-1)?.deck?.pages[1]?.keys[2]).toMatchObject({ allowed: true, check: "cargo test 2>&1 | tail -1" });
    await client.command({ op: "deckKey", page: 1, slot: 2, key: { label: tests.label, icon: tests.icon, tone: "ok", kind: "run", value: "cargo test --release", check: null } });
    await until(() => states.at(-1)?.deck?.pages[1]?.keys[2]?.waits === true);
    expect(states.at(-1)?.deck?.pages[1]?.keys[2]).toMatchObject({ summary: "cargo test --release", check: null });

    await client.command({ op: "deckSwap", page: 1, a: 0, b: 1 });
    await until(() => states.at(-1)?.deck?.pages[1]?.keys[0]?.label === "Build");
    await client.command({ op: "deckClear", page: 1, slot: 0 });
    await until(() => states.at(-1)?.deck?.pages[1]?.keys[0] === null);
    await client.command({ op: "deckAddPage", name: "Home" });
    await until(() => states.at(-1)?.deck?.pages.length === 3);
    expect(states.at(-1)?.deck?.pages[2]).toMatchObject({ name: "Home", columns: 4, rows: 3 });
    client.disconnect();
  });

  it("is told what boards and agents would say: a request arrives, sessions start and finish, a board drops and comes back", async () => {
    const { engine, client, states, frames } = await connected("quiet");
    await until(() => frames.length === 2);
    const waiting = () => states.at(-1)!.agents.list.flatMap((s) => s.waiting);
    expect(waiting()).toEqual([]);

    const id = engine.ask("s-webhook", "cargo publish --dry-run", ["cargo publish"]);
    await until(() => waiting().length === 1);
    expect(waiting()[0]).toMatchObject({ kind: "permission", id, shown: "cargo publish --dry-run", since: 0 });
    await client.command({ op: "permission", host: "claude", request: id!, decision: "once" });
    await until(() => waiting().length === 0);
    expect(states.at(-1)!.agents.list.find((s) => s.id === "s-webhook")).toMatchObject({ status: "running", activity: "shell: cargo publish --dry-run" });

    const before = states.at(-1)!.agents.list.length;
    engine.begin({ id: "s-new", title: "Cache the thumbnails", kind: "codex", project: "storefront", machine: "buildbox", activity: "read: src/thumbs.ts" });
    await until(() => states.at(-1)!.agents.list.length === before + 1);
    expect(states.at(-1)!.agents.list.find((s) => s.id === "s-new")).toMatchObject({ status: "running", kindName: "Codex", machine: "buildbox" });
    engine.tell("s-new", null);
    await until(() => states.at(-1)!.agents.list.find((s) => s.id === "s-new")?.status === "idle");

    const shelf = states.at(-1)!.boards[1]!.id;
    engine.setStatus(shelf, "unplugged");
    await until(() => states.at(-1)!.boards[1]!.status === "unplugged");
    engine.setStatus(shelf, "connecting");
    await until(() => states.at(-1)!.boards[1]!.status === "connecting");
    const sent = frames.length;
    engine.setStatus(shelf, "live");
    await until(() => states.at(-1)!.boards[1]!.status === "live" && frames.length === sent + 1);
    client.disconnect();
  });

  it("shows a request on a board when asked, and the page again once it is answered", async () => {
    const { client, frames } = await connected();
    await until(() => frames.length === 2);
    const desk = client.state!.boards[0]!.id;
    const permission = client.state!.agents.list.flatMap((s) => s.waiting)[0]!;
    const shown = () => new TextDecoder().decode(frames.at(-1)!.png);
    await client.command({ op: "session", board: desk, host: permission.host, session: permission.session });
    await until(() => frames.length === 3);
    expect(shown()).toBe("permission");
    await client.command({ op: "permission", host: permission.host, request: permission.id!, decision: "reject" });
    await until(() => frames.length === 4);
    expect(shown()).toBe("cockpit");
    client.disconnect();
  });

  it("refuses a wrong token like the engine does", async () => {
    const engine = new DemoEngine("boards", png);
    const client = new EngineClient({ socket: () => engine.socket({ url: address.url, token: "" }) });
    client.connect(address);
    await until(() => client.status.phase === "refused");
    expect(client.status.detail).toBe("wrong or missing token");
  });

  it("flashes a board on USB through every stage, and refuses a second flash on the same port", async () => {
    const { client, states } = await connected("flash");
    expect(client.state?.firmware?.channels).toEqual(["stable"]);
    expect(client.state?.firmware?.stable?.models["2432s028"]).toEqual({ version: "0.5.1" });
    expect(client.state?.firmware?.preview).toBeNull();
    expect(client.state?.firmware?.models.map((m) => [m.id, m.screen])).toEqual([["2432s024", '2.4"'], ["2432s028", '2.8"']]);
    expect(client.state?.boards.find((b) => b.path === "/dev/ttyUSB0")?.firmware?.modelId).toBe("2432s024");
    expect(client.state?.ports.map((p) => p.path)).toEqual(["/dev/ttyUSB0", "/dev/ttyUSB1", "/dev/ttyACM0"]);
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      await client.command({ op: "flash", port: "/dev/ttyUSB1", channel: "stable" });
      await until(() => states.at(-1)?.flash[0]?.phase === "running");
      await expect(client.command({ op: "flash", port: "/dev/ttyUSB1", channel: "stable" })).rejects.toThrow(/being flashed/);
      const stages = new Set<string>();
      for (let i = 0; i < 60; i += 1) {
        vi.advanceTimersByTime(250);
        await until(() => states.at(-1)?.flash[0] !== undefined);
        stages.add(states.at(-1)!.flash[0]!.stage);
      }
      const job = states.at(-1)!.flash[0]!;
      expect([...stages]).toEqual(["connecting", "erasing", "writing", "verifying", "done"]);
      expect(job).toMatchObject({ port: "/dev/ttyUSB1", phase: "done", fraction: 1, chip: "ESP32-D0WD-V3" });
      expect(job.log.at(-1)).toMatch(/resetting/);
    } finally {
      vi.useRealTimers();
    }
    await expect(client.command({ op: "flash", port: "/dev/ttyS9", channel: "stable" })).rejects.toThrow(/nothing is plugged in/);
    await expect(client.command({ op: "flash", port: "/dev/ttyUSB1", channel: "stable", model: "2432s099" })).rejects.toThrow(/unknown board model/);
    await expect(client.command({ op: "flash", port: "/dev/ttyUSB1", channel: "preview", model: "2432s028" })).rejects.toThrow(
      "there is no preview firmware, only stable (0.5.1)",
    );
    await client.command({ op: "flash", port: "/dev/ttyUSB1", channel: "stable", model: "2432s028" });
    await until(() => states.at(-1)?.flash[0]?.image === "2432s028/glance-esp32-2432s028.bin");
    client.disconnect();
  });

  it("stops a flash that is running", async () => {
    const { client, states } = await connected("flash");
    await client.command({ op: "flash", port: "/dev/ttyUSB0", channel: "stable" });
    await client.command({ op: "flashCancel", port: "/dev/ttyUSB0" });
    await until(() => states.at(-1)?.flash[0]?.phase === "cancelled");
    expect(states.at(-1)!.flash[0]!.image).toBe("glance-esp32-2432s024.bin");
    await expect(client.command({ op: "flashCancel", port: "/dev/ttyUSB0" })).rejects.toThrow(/nothing is being flashed/);
    client.disconnect();
  });

  it("keeps the settings for every board: colours, night, other computers", async () => {
    const { client, states } = await connected();
    expect(client.state?.settings).toMatchObject({ theme: "neon", night: { start: 1320, end: 420, level: 0.25 }, control: { lan: false } });
    const shelf = client.state!.boards[1]!.id;
    await client.command({ op: "globalTheme", theme: "amber" });
    await client.command({ op: "night", start: 23 * 60 + 30, level: 0.1 });
    await client.command({ op: "control", lan: true });
    await client.command({ op: "nightDim", board: shelf, on: true });
    await until(() => states.at(-1)?.settings.control.lan === true);
    const last = states.at(-1)!;
    expect(last.settings).toMatchObject({ theme: "amber", night: { start: 1410, end: 420, level: 0.1 } });
    expect(last.settings.control.addresses.some((a) => a.includes("192.0.2."))).toBe(true);
    expect(last.boards[1]!.nightDim).toBe(true);
    client.disconnect();
  });
});

describe("the sample engine, for the views beyond the mock-ups", () => {
  const api = async (client: EngineClient, method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE", path: string, body?: unknown) =>
    (await client.command({ op: "api", method, path, ...(body === undefined ? {} : { body }) })).body;

  it("carries the control API only for /v1/ outside the studio, as the engine does", async () => {
    const { client } = await connected();
    await expect(client.command({ op: "api", method: "GET", path: "/v1/studio/state" })).rejects.toThrow(/only \/v1\//);
    await expect(client.command({ op: "api", method: "GET", path: "/v1/../etc" })).rejects.toThrow(/only \/v1\//);
    await expect(client.command({ op: "api", method: "GET", path: "/v1/nothing" })).rejects.toThrow(/unknown endpoint/);
    client.disconnect();
  });

  it("sets a board on USB up for Wi-Fi, and forgets it again", async () => {
    const { client } = await connected();
    let wifi = parseWireless(await api(client, "GET", "/v1/wireless"));
    expect(wifi.host).toMatchObject({ running: true, port: 47475, paired: ["240ac4d35e02"] });
    expect(wifi.boards.map((b) => [b.name, b.link, b.status?.state, b.status?.ssid])).toEqual([
      ["Desk", "usb", "OFF", ""],
      ["Shelf", "wifi", "ONLINE", "Home"],
    ]);
    await expect(client.command({ op: "api", method: "POST", path: "/v1/wireless/setup", body: { board: "240ac4d35e02", ssid: "Home", password: "x" } })).rejects.toThrow(
      /not plugged in by USB/,
    );
    const status = await api(client, "POST", "/v1/wireless/setup", { board: "240ac4d35e01", ssid: "Studio", password: "secret" });
    expect(status).toMatchObject({ state: "STANDBY (USB)", configured: true, ssid: "Studio" });
    expect(JSON.stringify(await api(client, "GET", "/v1/wireless"))).not.toContain("secret");
    await api(client, "POST", "/v1/wireless/forget", { board: "240ac4d35e01" });
    wifi = parseWireless(await api(client, "GET", "/v1/wireless"));
    expect(wifi.boards[0]!.status?.configured).toBe(false);
    client.disconnect();
  });

  it("hangs boards as a wall by tapping them, and moves them apart by the spacing", async () => {
    const { client, states } = await connected("wall");
    const wall = client.state!.wall!;
    expect(wall.boards.map((b) => [b.name, b.column, b.row, b.rect.y])).toEqual([
      ["Desk", 0, 0, 0],
      ["Shelf", 1, 0, 0],
      ["Window", 2, 0, 1],
    ]);
    // The engine's numbers: a 478.5 px wide board plus 4.5 mm (29.4 px) between them; Window is turned round,
    // so its picture sits half a pixel lower in its outline and nearer its other edge.
    expect(wall.boards.map((b) => b.rect.x)).toEqual([0, 508, 1003]);
    await api(client, "PATCH", "/v1/wall", { spacing: { x: 10 } });
    await until(() => states.at(-1)?.wall?.spacing.x === 10);
    expect(states.at(-1)!.wall!.boards[1]!.rect.x).toBe(544);
    await expect(client.command({ op: "api", method: "PATCH", path: "/v1/wall", body: { spacing: { x: 400 } } })).rejects.toThrow("spacing is -30 to 200 mm");

    await api(client, "POST", "/v1/wall/arrange", { boards: ["240ac4d35e03", "240ac4d35e01"], columns: 1 });
    await until(() => states.at(-1)?.wall?.arranging !== null);
    await client.command({ op: "touch", board: "240ac4d35e01", phase: "up", x: 10, y: 10 });
    await client.command({ op: "touch", board: "240ac4d35e03", phase: "up", x: 10, y: 10 });
    await until(() => states.at(-1)?.wall?.arranging === null);
    expect(states.at(-1)!.wall!.boards.map((b) => [b.name, b.row])).toEqual([
      ["Desk", 0],
      ["Window", 1],
    ]);
    await api(client, "DELETE", "/v1/wall");
    await until(() => states.at(-1)?.wall === null);
    client.disconnect();
  });

  it("draws the test card across the wall so each board shows its own part", async () => {
    const { client, frames } = await connected("wall");
    await until(() => frames.length === 3);
    await api(client, "POST", "/v1/wall/page", { page: "wall-align" });
    await until(() => frames.length === 6);
    const cards = frames.slice(3).map((f) => Buffer.from(f.png).toString("base64"));
    expect(cards.every((c) => c.startsWith("iVBORw0KGgo"))).toBe(true);
    expect(new Set(cards).size).toBe(3);
    await expect(client.command({ op: "api", method: "POST", path: "/v1/wall/page", body: { page: "nope" } })).rejects.toThrow("no wall page nope");
    client.disconnect();
  });

  it("makes a page with an agent, and installs it only as it was read", async () => {
    const { client, states } = await connected();
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      const overview = parseMake(await api(client, "GET", "/v1/make"));
      expect(overview.agents.map((a) => a.name)).toEqual(["Claude Code", "Codex"]);
      expect(overview.made.map((m) => m.title)).toEqual(["Weather", "Pomodoro"]);
      await expect(client.command({ op: "api", method: "POST", path: "/v1/make", body: { prompt: "  " } })).rejects.toThrow("Describe the page you want.");
      const started = parseJob(await api(client, "POST", "/v1/make", { prompt: "my open pull requests", boards: ["240ac4d35e01"], origin: "desktop" }));
      expect(started).toMatchObject({ status: "working", stageLabel: "Reading the brief" });
      await expect(client.command({ op: "api", method: "POST", path: "/v1/make", body: { prompt: "another" } })).rejects.toThrow(/being made already/);
      vi.advanceTimersByTime(250 * 40);
      const ready = parseJob(await api(client, "GET", `/v1/make/jobs/${started.id}`));
      expect(ready).toMatchObject({ status: "ready", stageLabel: "Ready to install", progress: 1 });
      expect(ready.steps.every((s) => s.state === "done")).toBe(true);
      expect(ready.trust?.programs).toEqual(["gh"]);
      expect(ready.warnings).toEqual(["The first run took 2.1 s; pages should draw within 2 s."]);
      await expect(
        client.command({ op: "api", method: "POST", path: `/v1/make/jobs/${started.id}/approve`, body: { sha256: "0000", acceptRisks: false, by: "desktop" } }),
      ).rejects.toThrow("The page changed since you looked at it. Look again, then install.");
      const installed = parseJob(await api(client, "POST", `/v1/make/jobs/${started.id}/approve`, { sha256: ready.trust!.sha256, acceptRisks: false, by: "desktop" }));
      expect(installed).toMatchObject({ status: "installed", page: `widget:${ready.name}` });
      await until(() => states.at(-1)!.boards[0]!.page === `widget:${ready.name}`);
      expect(states.at(-1)!.pages.some((p) => p.id === `widget:${ready.name}`)).toBe(true);
    } finally {
      vi.useRealTimers();
    }
    client.disconnect();
  });

  it("says in the engine's own words why it runs no widgets, where it has no sandbox", async () => {
    const { client } = await connected("refuse");
    const info = parseWidgetsInfo(await client.command({ op: "widgetsInfo" }));
    expect(info.refusal).toMatch(/^Glance runs widgets only inside a sandbox/);
    await expect(client.command({ op: "api", method: "POST", path: "/v1/make", body: { prompt: "a clock" } })).rejects.toThrow(info.refusal!);
    await expect(client.command({ op: "widgetExamples" })).rejects.toThrow(info.refusal!);
    expect(client.state!.widgets).toEqual([]);
    client.disconnect();
  });

  it("shows the change to an agent's settings before it is made, and refuses a stale preview", async () => {
    const { client, states } = await connected();
    const plan = parseHookPlan(await client.command({ op: "hookPlan", agent: "codex" }));
    expect(plan.changes).toEqual([expect.objectContaining({ path: "~/.codex/hooks.json", created: true })]);
    expect(plan.changes[0]!.diff).toContain("+");
    await client.command({ op: "hookApply", agent: "codex", stamp: plan.stamp });
    await until(() => states.at(-1)!.agents.reporting.find((h) => h.kind === "codex")?.state === "reporting");
    await expect(client.command({ op: "hookApply", agent: "codex", remove: true, stamp: plan.stamp })).rejects.toThrow(
      "the settings changed since this preview; look at the change again",
    );
    const removal = parseHookPlan(await client.command({ op: "hookPlan", agent: "codex", remove: true }));
    expect(removal.changes[0]!.diff.split("\n").slice(1).every((l) => l.startsWith("-"))).toBe(true);
    await client.command({ op: "hookApply", agent: "codex", remove: true, stamp: removal.stamp });
    await until(() => states.at(-1)!.agents.reporting.find((h) => h.kind === "codex")?.state === "silent");
    client.disconnect();
  });

  it("shows a picture it is given until the board's page changes, and the screen mirror", async () => {
    const { client, frames, states } = await connected();
    await until(() => frames.length === 2);
    const desk = client.state!.boards[0]!.id;
    await client.command({ op: "picture", board: desk, look: "colour", data: btoa("a picture") });
    await until(() => frames.length === 3);
    expect(new TextDecoder().decode(frames[2]!.png)).toBe("a picture");
    expect((await client.command({ op: "mirrorFrame", data: btoa("my screen") })).wanted).toBe(false);
    await client.command({ op: "pages", board: desk, pages: ["cockpit", "screen-mirror"] });
    await client.command({ op: "page", board: desk, page: "screen-mirror" });
    await until(() => frames.length === 5);
    expect(new TextDecoder().decode(frames[4]!.png)).toBe("my screen");
    const reply = await client.command({ op: "mirrorFrame", data: btoa("my screen, later") });
    expect(reply.wanted).toBe(true);
    await until(() => frames.length === 6);
    expect(new TextDecoder().decode(frames[5]!.png)).toBe("my screen, later");
    await client.command({ op: "mirror", look: "colour", fps: 30 });
    await until(() => states.at(-1)!.mirror?.look === "colour");
    expect(states.at(-1)!.mirror).toMatchObject({ fps: 10, live: true, boards: [desk] });
    client.disconnect();
  });

  it("takes a video frame as raw pixels and checks its size", async () => {
    const { client, frames } = await connected();
    await until(() => frames.length === 2);
    const desk = client.state!.boards[0]!.id;
    const rgb = new Uint8Array(4 * 3 * 3).fill(200);
    let text = "";
    for (const b of rgb) text += String.fromCharCode(b);
    const reply = await client.command({ op: "api", method: "POST", path: `/v1/boards/${desk}/video/frame`, query: { w: 4, h: 3, format: "rgb24" }, body64: btoa(text) });
    expect(reply.body).toMatchObject({ visible: true, frames: 1 });
    await until(() => frames.length === 3);
    expect(Buffer.from(frames[2]!.png).subarray(1, 4).toString()).toBe("PNG");
    await expect(client.command({ op: "api", method: "POST", path: `/v1/boards/${desk}/video/frame`, query: { w: 5, h: 3, format: "rgb24" }, body64: btoa(text) })).rejects.toThrow(
      "expected 45 bytes for 5x3 rgb24, got 36",
    );
    client.disconnect();
  });

  it("checks a new control port, pages and pairing as the engine does", async () => {
    const { client, states } = await connected();
    await expect(client.command({ op: "control", port: 80 })).rejects.toThrow("port is 1024 to 65535");
    await client.command({ op: "control", port: 48000 });
    await until(() => states.at(-1)!.settings.control.port === 48000);
    expect(states.at(-1)!.settings.control.addresses).toEqual(["http://127.0.0.1:48000/studio/"]);
    const desk = client.state!.boards[0]!.id;
    await expect(client.command({ op: "pages", board: desk, pages: ["clock", "nope"] })).rejects.toThrow("unknown page nope");
    await client.command({ op: "pages", board: desk, pages: ["clock", "screen-mirror"] });
    await until(() => states.at(-1)!.boards[0]!.customPages);
    expect(states.at(-1)!.boards[0]!.pages.map((p) => p.id)).toEqual(["clock", "screen-mirror"]);
    expect(states.at(-1)!.boards[0]!.page).toBe("clock");
    await expect(client.command({ op: "pair", url: "buildbox", code: "123456" })).rejects.toThrow(/starts with http/);
    await expect(client.command({ op: "pair", url: "http://buildbox:47474", code: "12" })).rejects.toThrow(/pair-code/);
    // As the engine: the token is kept and the host is followed after a restart.
    const paired = await client.command({ op: "pair", url: "http://buildbox:47474", code: "K7Q2-9XWD", name: "Build box" });
    expect(paired).toMatchObject({ ok: true, host: "Build box", file: "~/.config/glance/hosts.json" });
    expect(states.at(-1)!.hosts).toHaveLength(1);
    client.disconnect();
  });
});

describe("the sample's own pictures", () => {
  it("writes a PNG any decoder reads", () => {
    const rgb = new Uint8Array(70000 * 3).map((_, i) => i % 251);
    const png = pngFromRGB(700, 100, rgb);
    expect(Buffer.from(png.subarray(0, 8)).toString("hex")).toBe("89504e470d0a1a0a");
    const view = new DataView(png.buffer);
    expect([view.getUint32(16), view.getUint32(20)]).toEqual([700, 100]);
    const idat = png.subarray(33 + 8, 33 + 8 + view.getUint32(33));
    const raw = inflateSync(idat);
    expect(raw.length).toBe(100 * (700 * 3 + 1));
    expect([...raw.subarray(1, 7)]).toEqual([...rgb.subarray(0, 6)]);
  });
});
