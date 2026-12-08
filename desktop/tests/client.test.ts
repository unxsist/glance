import { describe, expect, it } from "vitest";
import { type ClientStatus, EngineClient } from "../src/engine/client";
import { type FramePatch, encodeFrame } from "../src/engine/protocol";
import { FakeClock, fakeSockets, settle } from "./fake";

const address = { url: "http://127.0.0.1:47474", token: "secret" };

function setup(onFrame?: (patch: FramePatch) => Promise<boolean>) {
  const sockets = fakeSockets();
  const clock = new FakeClock();
  const phases: ClientStatus["phase"][] = [];
  const client = new EngineClient({
    socket: sockets.factory,
    timers: clock,
    backoff: [100, 200, 400],
    onStatus: (s) => phases.push(s.phase),
    onFrame,
  });
  return { sockets, clock, phases, client };
}

function frame(version: number, base = 0, board = "b1"): ArrayBuffer {
  return encodeFrame({ board, version, base, x: 0, y: 0, width: 320, height: 240, png: new Uint8Array([version]) });
}

describe("connecting", () => {
  it("signs in with the token and keeps the newest state", () => {
    const { sockets, client, phases } = setup();
    client.connect(address);
    const socket = sockets.last();
    expect(socket.address).toEqual(address);
    expect(socket.sent).toEqual([]);
    socket.accept({ boards: [{ id: "b1", name: "Desk", status: "live" }] });
    expect(socket.sent[0]).toEqual({ op: "auth", token: "secret" });
    expect(phases).toEqual(["connecting", "connected"]);
    expect(client.state?.boards[0]?.name).toBe("Desk");
    expect(client.hello?.display).toEqual({ width: 320, height: 240 });
    socket.say({ type: "state", state: { boards: [] } });
    expect(client.state?.boards).toEqual([]);
  });

  it("says the engine is not there, and keeps trying with longer waits", () => {
    const { sockets, client, clock, phases } = setup();
    client.connect(address);
    sockets.last().drop(0, "connection refused");
    expect(client.status).toMatchObject({ phase: "unreachable", detail: "connection refused" });
    clock.advance(99);
    expect(sockets.all).toHaveLength(1);
    clock.advance(1);
    expect(sockets.all).toHaveLength(2);
    sockets.last().drop(0);
    clock.advance(199);
    expect(sockets.all).toHaveLength(2);
    clock.advance(1);
    sockets.last().drop(0);
    clock.advance(400);
    sockets.last().drop(0);
    // The last wait repeats.
    clock.advance(400);
    expect(sockets.all).toHaveLength(5);
    sockets.last().accept();
    expect(phases.at(-1)).toBe("connected");
  });

  it("stops at a token the engine does not accept", () => {
    const { sockets, client, clock } = setup();
    client.connect(address);
    const socket = sockets.last();
    socket.onopen?.();
    socket.say({ type: "auth", ok: false, error: "wrong or missing token" });
    socket.drop(4401, "unauthorized");
    expect(client.status).toMatchObject({ phase: "refused", detail: "wrong or missing token" });
    clock.advance(60000);
    expect(sockets.all).toHaveLength(1);
    // A new token is a new connection.
    client.connect({ ...address, token: "better" });
    sockets.last().accept();
    expect(sockets.last().sent[0]).toEqual({ op: "auth", token: "better" });
    expect(client.status.phase).toBe("connected");
  });

  it("comes back by itself after the engine went away", () => {
    const { sockets, client, clock, phases } = setup();
    client.connect(address);
    sockets.last().accept({ boards: [{ id: "b1" }] });
    sockets.last().drop(1006);
    expect(client.status.phase).toBe("lost");
    expect(client.state?.boards).toHaveLength(1);
    clock.advance(100);
    sockets.last().accept({ boards: [] });
    expect(phases).toEqual(["connecting", "connected", "lost", "connected"]);
    // After a good connection the waits start short again.
    sockets.last().drop(1006);
    clock.advance(100);
    expect(sockets.all).toHaveLength(3);
  });

  it("pings, and takes a silent socket for dead", () => {
    const { sockets, client, clock } = setup();
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    clock.advance(5000);
    expect(socket.ops("ping")).toHaveLength(1);
    socket.say({ type: "pong" });
    clock.advance(15000);
    expect(client.status.phase).toBe("connected");
    // Nothing heard for more than 20 s: no close ever came (a sleeping laptop).
    clock.advance(10000);
    expect(socket.closed).toBe(true);
    expect(client.status.phase).toBe("lost");
  });

  it("ignores a socket it has replaced", () => {
    const { sockets, client } = setup();
    client.connect(address);
    const old = sockets.last();
    client.connect({ ...address, url: "http://127.0.0.1:47475" });
    old.accept({ boards: [{ id: "ghost" }] });
    old.drop(1006);
    expect(client.status.phase).toBe("connecting");
    expect(client.state).toBeNull();
  });

  it("disconnects for good", () => {
    const { sockets, client, clock } = setup();
    client.connect(address);
    sockets.last().accept();
    client.disconnect();
    expect(client.status.phase).toBe("idle");
    expect(sockets.last().closed).toBe(true);
    clock.advance(60000);
    expect(sockets.all).toHaveLength(1);
    expect(clock.pending).toBe(0);
  });
});

describe("commands", () => {
  it("matches each reply to its command", async () => {
    const { sockets, client } = setup();
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    const first = client.command({ op: "page", board: "b1", page: "clock" });
    const second = client.command({ op: "addBoard" });
    const [a, b] = socket.sent.slice(1);
    expect(a).toMatchObject({ op: "page", board: "b1", page: "clock" });
    socket.say({ type: "reply", id: b!.id, ok: true, board: "new" });
    socket.say({ type: "reply", id: a!.id, ok: true });
    expect(await second).toEqual({ ok: true, board: "new" });
    expect(await first).toEqual({ ok: true, board: undefined });
  });

  it("rejects with the engine's own words", async () => {
    const { sockets, client } = setup();
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    const answer = client.command({ op: "permission", host: "claude", request: "p1", decision: "once" });
    // The request keeps its own name next to the id that matches the reply.
    expect(socket.sent[1]).toMatchObject({ op: "permission", request: "p1", id: 1 });
    socket.say({ type: "reply", id: socket.sent[1]!.id, ok: false, error: "this request hides characters" });
    await expect(answer).rejects.toThrow("this request hides characters");
  });

  it("fails what was waiting when the connection is lost, and what is asked while it is down", async () => {
    const { sockets, client } = setup();
    client.connect(address);
    sockets.last().accept();
    const waiting = client.command({ op: "flipped", board: "b1", on: true });
    sockets.last().drop(1006);
    await expect(waiting).rejects.toThrow("lost");
    await expect(client.command({ op: "flipped", board: "b1", on: true })).rejects.toThrow("Not connected");
  });

  it("gives up on a command the engine never answers", async () => {
    const { sockets, client, clock } = setup();
    client.connect(address);
    sockets.last().accept();
    const waiting = client.command({ op: "brightness", board: "b1", value: 0.5 });
    clock.advance(20000);
    await expect(waiting).rejects.toThrow("did not answer");
  });
});

describe("frames", () => {
  it("passes frames on in order and acknowledges each", async () => {
    const seen: number[] = [];
    const { sockets, client } = setup(async (patch) => {
      // The first decode is the slow one: order must hold anyway.
      if (patch.version === 1) await new Promise((r) => setTimeout(r, 5));
      seen.push(patch.version);
      return true;
    });
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    socket.onbinary?.(frame(1));
    socket.onbinary?.(frame(2, 1));
    socket.onbinary?.(frame(3, 2));
    await new Promise((r) => setTimeout(r, 20));
    expect(seen).toEqual([1, 2, 3]);
    expect(socket.ops("ack")).toHaveLength(3);
    expect(socket.ops("resync")).toHaveLength(0);
  });

  it("asks for the whole frame when a change does not fit what it has", async () => {
    const seen: number[] = [];
    const { sockets, client } = setup(async (patch) => {
      seen.push(patch.version);
      return true;
    });
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    socket.onbinary?.(frame(1));
    socket.onbinary?.(frame(5, 4));
    await settle();
    expect(seen).toEqual([1]);
    expect(socket.ops("resync")).toEqual([{ op: "resync", board: "b1" }]);
    expect(socket.ops("ack")).toHaveLength(2);
    socket.onbinary?.(frame(6));
    socket.onbinary?.(frame(7, 6));
    await settle();
    expect(seen).toEqual([1, 6, 7]);
  });

  it("asks again when a picture could not be painted, and still acknowledges", async () => {
    const { sockets, client } = setup(async (patch) => {
      if (patch.version === 2) throw new Error("not a picture");
      return patch.version !== 3;
    });
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    socket.onbinary?.(frame(1));
    socket.onbinary?.(frame(2, 1));
    await settle();
    socket.onbinary?.(frame(3));
    await settle();
    expect(socket.ops("resync")).toHaveLength(2);
    expect(socket.ops("ack")).toHaveLength(3);
  });

  it("starts each board's picture afresh on a new connection", async () => {
    const seen: number[] = [];
    const { sockets, client, clock } = setup(async (patch) => {
      seen.push(patch.version);
      return true;
    });
    client.connect(address);
    sockets.last().accept();
    sockets.last().onbinary?.(frame(9));
    await settle();
    sockets.last().drop(1006);
    clock.advance(100);
    const socket = sockets.last();
    socket.accept();
    // The new engine process also counts from version 9: a change on top of it must not be trusted.
    socket.onbinary?.(frame(10, 9));
    await settle();
    expect(seen).toEqual([9]);
    expect(socket.ops("resync")).toHaveLength(1);
  });

  it("acknowledges what is not a frame", async () => {
    const { sockets, client } = setup();
    client.connect(address);
    const socket = sockets.last();
    socket.accept();
    socket.onbinary?.(new Uint8Array([7, 7]).buffer);
    await settle();
    expect(socket.ops("ack")).toHaveLength(1);
  });
});
