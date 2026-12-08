// The client against the built-in sample engine: the stubbed API. The same
// pairing runs the app without an engine, so this is also that mode's test.

import { describe, expect, it } from "vitest";
import { EngineClient } from "../src/engine/client";
import { DemoEngine } from "../src/engine/demo";
import type { EngineState, FramePatch } from "../src/engine/protocol";

const address = { url: "http://sample.invalid", token: "sample" };
const png = async (page: string) => new TextEncoder().encode(page);

async function connected(scenario: "boards" | "empty" = "boards") {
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

  it("refuses a wrong token like the engine does", async () => {
    const engine = new DemoEngine("boards", png);
    const client = new EngineClient({ socket: () => engine.socket({ url: address.url, token: "" }) });
    client.connect(address);
    await until(() => client.status.phase === "refused");
    expect(client.status.detail).toBe("wrong or missing token");
  });
});
