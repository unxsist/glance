// Wall: boards hung next to each other as one screen. The picture is the
// boards themselves, live, each in its bezel where the engine places it
// (the spacing moves them); under it the spacing, the test card and
// arranging by tapping. Then what the wall shows, which boards keep their
// own pages, and what the boards do together. Without a wall: making one.

import { useEffect, useState } from "preact/hooks";
import bezel from "../assets/img/bezel.png";
import knob from "../assets/img/art/b/knob-dim.png";
import { enter } from "../app/motion";
import { usePoll } from "../app/poll";
import { api, engine, send } from "../app/session";
import type { Board, EngineState, Wall as WallState, WallBoard } from "../engine/protocol";
import { BoardPicture, Dot, Icon, LiveCanvas, StatusDot } from "./parts";

/** The 2.4" board as the engine measures it, in panel pixels (WallGeometry.swift). */
const OUTLINE = { width: 478.5, height: 284.5 };

interface WallPage {
  id: string;
  name: string;
  summary: string;
}

async function wallCall(method: "POST" | "PUT" | "PATCH" | "DELETE", path: string, body?: unknown): Promise<string | null> {
  try {
    await api(method, `/v1/wall${path}`, body === undefined ? {} : { body });
    return null;
  } catch (e) {
    return e instanceof Error ? e.message : String(e);
  }
}

export function Wall() {
  const state = engine.value;
  const pages = usePoll(async () => {
    const answer = (await api("GET", "/v1/wall")) as { pages?: WallPage[] } | null;
    return Array.isArray(answer?.pages) ? answer.pages : [];
  }, 0);
  const [problem, setProblem] = useState<string | null>(null);
  if (!state) return null;
  const wall = state.wall;
  const run = async (method: "POST" | "PUT" | "PATCH" | "DELETE", path: string, body?: unknown) => setProblem(await wallCall(method, path, body));
  return (
    <>
      <div class="th">
        <h1>Wall</h1>
        <p>{wall ? wallLine(wall) : "Boards side by side as one screen"}</p>
      </div>
      {wall ? (
        <div class="cols two">
          <div>
            <WallCard wall={wall} run={run} />
            {problem ? <p class="oops">{problem}</p> : null}
            <WallPages wall={wall} pages={pages.data ?? []} run={run} />
          </div>
          <div>
            <WallBoards wall={wall} state={state} run={run} />
            <Together wall={wall} run={run} />
          </div>
        </div>
      ) : (
        <MakeWall state={state} run={run} problem={problem} />
      )}
    </>
  );
}

/** "3 boards · 3 x 1 · 12 wall frames a second, 3 ms apart" */
function wallLine(wall: WallState): string {
  const parts = [`${wall.boards.length} boards`, `${wall.columns} x ${wall.rows}`];
  if (wall.mode === "span" && wall.sync.fps > 0) parts.push(`${Math.round(wall.sync.fps)} wall frames a second, ${Math.round(wall.sync.skewMs)} ms apart`);
  return parts.join(" · ");
}

/** The wall's boards, live, each in its bezel at its place; a click is a tap on that board. */
export function WallPicture(props: { wall: WallState; onTap?: (board: WallBoard) => void }) {
  const wall = props.wall;
  const boards = wall.boards;
  if (boards.length === 0) return null;
  const outlineX = (b: WallBoard) => b.outline.x;
  const outlineY = (b: WallBoard) => b.outline.y;
  const minX = Math.min(...boards.map(outlineX));
  const minY = Math.min(...boards.map(outlineY));
  const w = Math.max(...boards.map((b) => outlineX(b) + OUTLINE.width)) - minX;
  const h = Math.max(...boards.map((b) => outlineY(b) + OUTLINE.height)) - minY;
  const pct = (v: number, of: number) => `${((v / of) * 100).toFixed(4)}%`;
  const arranging = wall.arranging;
  return (
    <div class="wallpic" style={`aspect-ratio:${w}/${h}`}>
      {boards.map((b) => {
        const place = arranging ? arranging.order.indexOf(b.id) : -1;
        return (
          <>
            <img
              class="bz"
              src={bezel}
              alt=""
              draggable={false}
              style={`left:${pct(outlineX(b) - minX, w)};top:${pct(outlineY(b) - minY, h)};width:${pct(OUTLINE.width, w)};${b.flipped ? "transform:rotate(180deg)" : ""}`}
            />
            <button
              class={`wsc${b.live ? "" : " away"}`}
              data-board={b.id}
              title={`${b.name}: ${roleWords(b)}`}
              style={`left:${pct(b.rect.x - minX, w)};top:${pct(b.rect.y - minY, h)};width:${pct(320, w)};height:${pct(240, h)}`}
              onClick={() => props.onTap?.(b)}
            >
              <LiveCanvas board={b.id} page={b.page} />
              {arranging && arranging.boards.includes(b.id) ? <span class={`tap${place >= 0 ? " done" : ""}`}>{place >= 0 ? place + 1 : "TAP"}</span> : null}
            </button>
          </>
        );
      })}
    </div>
  );
}

function roleWords(b: WallBoard): string {
  switch (b.role) {
    case "wall":
      return "part of the wall";
    case "own":
      return "its own pages";
    case "pinned":
      return "pinned to its own pages";
    case "companion":
      return "a session's detail";
    case "prompt":
      return "a request";
    case "missing":
      return "not here";
    case "arranging":
      return "waiting for its tap";
    default:
      return b.role;
  }
}

function format(v: number): string {
  return Number.isInteger(v) ? String(v) : v.toFixed(1);
}

/** A spacing slider, -5 to 20 mm in half millimetres; sent when let go. */
function Spacing(props: { label: string; value: number; onSet: (mm: number) => void }) {
  const [held, setHeld] = useState<number | null>(null);
  useEffect(() => setHeld(null), [props.value]);
  const value = held ?? props.value;
  const percent = ((Math.max(-5, Math.min(20, value)) + 5) / 25) * 100;
  return (
    <div style="flex:1;min-width:180px">
      <div class="set" style="justify-content:space-between">
        <span class="lbl">{props.label}</span>
        <span class="mono" style="color:var(--txt)">{`${format(value)} mm`}</span>
      </div>
      <div class="sl" style="margin-top:16px">
        <div class="f" style={`width:${percent}%`} />
        <img class="k" style={`left:${percent}%`} src={knob} alt="" draggable={false} />
        <input
          type="range"
          min={-5}
          max={20}
          step={0.5}
          value={value}
          aria-label={props.label}
          onInput={(e) => setHeld(Number(e.currentTarget.value))}
          onChange={(e) => props.onSet(Number(e.currentTarget.value))}
        />
      </div>
    </div>
  );
}

type Run = (method: "POST" | "PUT" | "PATCH" | "DELETE", path: string, body?: unknown) => Promise<void>;

function WallCard(props: { wall: WallState; run: Run }) {
  const { wall, run } = props;
  const arranging = wall.arranging;
  const tap = (b: WallBoard) => {
    // A click is a tap on the board: while arranging, that is its place.
    void send({ op: "touch", board: b.id, phase: "down", x: 160, y: 120 }).then(() => send({ op: "touch", board: b.id, phase: "up", x: 160, y: 120 }));
  };
  return (
    <div class="card cut" style="padding:26px 28px 22px">
      <WallPicture wall={wall} onTap={tap} />
      {arranging ? (
        <div class="set arrange" ref={enter}>
          <Icon name="needs-you" size={20} />
          <div style="flex:1">
            <b>Tap the boards left to right</b>
            <div class="dim" style="font-size:13px">
              {`Top row first, on the boards or on their pictures here. Each shows TAP until it is tapped, then its place. ${arranging.order.length} of ${arranging.boards.length} done.`}
            </div>
          </div>
        </div>
      ) : null}
      <div class="set" style="gap:22px;margin-top:22px;align-items:flex-end;flex-wrap:wrap">
        <Spacing label={wall.rows > 1 ? "Spacing across" : "Spacing"} value={wall.spacing.x} onSet={(mm) => void run("PATCH", "", { spacing: { x: mm } })} />
        {wall.rows > 1 ? <Spacing label="Down" value={wall.spacing.y} onSet={(mm) => void run("PATCH", "", { spacing: { y: mm } })} /> : null}
        <button
          class={`btn sm${wall.page === "wall-align" ? " pri" : ""}`}
          data-action="test-card"
          title="Diagonal lines across every board: move the slider until they run straight across the bezels"
          onClick={() => void run("POST", "/page", { page: wall.page === "wall-align" ? "split" : "wall-align" })}
        >
          Test card
        </button>
      </div>
      <p class="dim" style="font-size:13px;margin-top:14px">
        The spacing is the gap between the boards' edges in millimetres (0 is touching). Show the test card and move the slider until its lines run straight from one board to the next.
      </p>
      <div class="set" style="gap:10px;margin-top:16px;justify-content:flex-end">
        <button class="btn sm" title="Every board shows its name and place for a few seconds" onClick={() => void run("POST", "/identify", { seconds: 5 })}>
          Identify
        </button>
        {arranging ? (
          <button class="btn sm warnb" onClick={() => void run("DELETE", "/arrange")}>
            Cancel
          </button>
        ) : (
          <button
            class="btn sm pri"
            data-action="arrange"
            title="Every board shows TAP: tap them left to right, top row first"
            onClick={() => void run("POST", "/arrange", { boards: wall.boards.map((b) => b.id), ...(wall.rows > 1 ? { columns: wall.columns } : {}) })}
          >
            Arrange by tapping
          </button>
        )}
      </div>
    </div>
  );
}

function WallPages(props: { wall: WallState; pages: WallPage[]; run: Run }) {
  const { wall, pages, run } = props;
  const showing = wall.page;
  const toggle = (id: string) => {
    const next = wall.pages.includes(id) ? wall.pages.filter((p) => p !== id) : [...wall.pages, id];
    void run("PATCH", "", { pages: next.length > 0 ? next : ["split"] });
  };
  return (
    <>
      <div class="set" style="justify-content:space-between;margin:34px 0 14px">
        <span class="lbl">Wall pages</span>
        <span class="dim" style="font-size:13px">{wall.mode === "split" ? "Each board its own" : "Spanning the wall"}</span>
      </div>
      <div class="wpages">
        {pages
          .filter((p) => p.id !== "wall-align")
          .map((page) => {
            const inList = wall.pages.includes(page.id);
            return (
              <div class={`wpage${page.id === showing ? " on" : ""}`} data-page={page.id}>
                <button class="wshow" onClick={() => void run("POST", "/page", { page: page.id })}>
                  <b>{page.name}</b>
                  <span>{page.summary}</span>
                </button>
                <button
                  class={`wlist${inList ? " in" : ""}`}
                  role="switch"
                  aria-checked={inList}
                  aria-label={`${page.name} in the swipe`}
                  title={inList ? "In the swipe: take it out" : "Not in the swipe: put it in"}
                  onClick={() => toggle(page.id)}
                >
                  {inList ? <Icon name="done" size={12} /> : null}
                </button>
              </div>
            );
          })}
      </div>
      <p class="dim" style="font-size:13px;margin-top:12px">
        Swiping any board of the wall goes to the next page for all of them, through the pages ticked here.
      </p>
    </>
  );
}

function WallBoards(props: { wall: WallState; state: EngineState; run: Run }) {
  const { wall, state, run } = props;
  const sorted = [...wall.boards].sort((a, b) => a.row - b.row || a.column - b.column);
  return (
    <>
      <div class="set" style="justify-content:space-between;margin-bottom:4px">
        <span class="lbl">Boards</span>
        <span class="dim" style="font-size:13px">Left to right</span>
      </div>
      {sorted.map((b) => {
        const board = state.boards.find((x) => x.id === b.id);
        return (
          <div class="hk" style="padding:11px 0" data-board={b.id}>
            {board ? <StatusDot status={board.status} style="margin:0 3px" /> : <Dot tone="off" style="margin:0 3px" />}
            <div style="flex:1;min-width:0">
              <b>{b.name}</b>
              <span>{`row ${b.row + 1}, place ${b.column + 1} · ${roleWords(b)}`}</span>
            </div>
            <button class="btn sm" title="Mounted upside down (USB on the other side)" onClick={() => void send({ op: "flipped", board: b.id, on: !b.flipped })}>
              {b.flipped ? "Turned" : "Upright"}
            </button>
            <button
              class={`btn sm${b.pinned ? " pri" : ""}`}
              title="A pinned board keeps its own pages; wall pages flow around it"
              onClick={() => void run("PATCH", "", { pinned: b.pinned ? wall.boards.filter((x) => x.pinned && x.id !== b.id).map((x) => x.id) : [...wall.boards.filter((x) => x.pinned).map((x) => x.id), b.id] })}
            >
              {b.pinned ? "Pinned" : "Pin"}
            </button>
          </div>
        );
      })}
      <div class="hr" />
    </>
  );
}

function Together(props: { wall: WallState; run: Run }) {
  const { wall, run } = props;
  const row = (key: keyof WallState["together"], label: string, detail: string) => (
    <div class="set" style="margin-top:18px">
      <div style="flex:1">
        <div style="color:var(--txt)">{label}</div>
        <div class="dim" style="font-size:13px">
          {detail}
        </div>
      </div>
      <button
        class={`tg${wall.together[key] ? " on" : ""}`}
        role="switch"
        aria-checked={wall.together[key]}
        aria-label={label}
        onClick={() => void run("PATCH", "", { together: { [key]: !wall.together[key] } })}
      />
    </div>
  );
  return (
    <>
      <div class="lbl" style="margin:30px 0 0">
        Together
      </div>
      {row("companion", "Session detail next door", "Tapping a session opens it on the neighbouring board")}
      {row("prompts", "Requests on a free board", "A permission request or question takes a board of its own")}
      {row("alert", "Sweep when an agent waits", "One alert across the whole wall")}
      <button class="lnk dimmer" style="margin-top:26px" data-action="take-apart" onClick={() => void run("DELETE", "")}>
        Take the wall apart
      </button>
    </>
  );
}

/** No wall yet: choose the boards and how many to a row, then tap them in order or take the order shown. */
function MakeWall(props: { state: EngineState; run: Run; problem: string | null }) {
  const live = props.state.boards.filter((b) => b.status === "live");
  const [chosen, setChosen] = useState<string[]>(() => live.map((b) => b.id));
  const [columns, setColumns] = useState(0);
  const order = live.filter((b) => chosen.includes(b.id)).map((b) => b.id);
  const per = columns === 0 ? order.length : columns;
  return (
    <div class="wide" ref={enter}>
      <p class="dim" style="max-width:720px;font-size:14.5px">
        Hang two or more boards next to each other and they become one screen: a clock across all of them, the agents' pulse, a picture split over the bezels. Choose the boards, then tap them in order on the
        boards themselves.
      </p>
      <div class="wchoose">
        {live.map((b: Board) => {
          const on = chosen.includes(b.id);
          return (
            <button class={`wpick${on ? " on" : ""}`} role="checkbox" aria-checked={on} data-board={b.id} onClick={() => setChosen(on ? chosen.filter((x) => x !== b.id) : [...chosen, b.id])}>
              <BoardPicture board={b.id} page={b.page} status={on ? b.status : "unplugged"} />
              <span>
                <Dot tone={on ? undefined : "off"} />
                {b.name}
              </span>
            </button>
          );
        })}
      </div>
      {live.length < 2 ? <p class="warn" style="margin-top:16px">A wall needs at least two boards that are live.</p> : null}
      <div class="set" style="gap:14px;margin-top:22px;flex-wrap:wrap">
        <span class="lbl">Rows</span>
        <div class="seg" role="radiogroup" aria-label="Boards in a row">
          {[0, 2, 3].map((c) => (
            <button class={columns === c ? "on" : ""} role="radio" aria-checked={columns === c} onClick={() => setColumns(c)}>
              {c === 0 ? "One row" : `${c} per row`}
            </button>
          ))}
        </div>
        <span style="flex:1" />
        <button class="btn sm" data-action="use-order" disabled={order.length < 2} title="Hang them in the order shown here, without tapping" onClick={() => void props.run("PUT", "", { boards: order, columns: per })}>
          Use this order
        </button>
        <button class="btn sm pri" data-action="arrange" disabled={order.length < 2} onClick={() => void props.run("POST", "/arrange", { boards: order, ...(columns === 0 ? {} : { columns }) })}>
          Arrange by tapping
        </button>
      </div>
      {props.problem ? <p class="oops">{props.problem}</p> : null}
    </div>
  );
}
