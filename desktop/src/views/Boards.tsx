// Boards: every board with its live picture on the left; the selected one
// large on the right with what it shows, its brightness and which way up it
// is. Everything technical is folded into closed rows: the line and
// firmware, and the board's own look and light. Wi-Fi has a card of its own,
// opened from the list.

import { signal } from "@preact/signals";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { E, T, enter, play, useFlow, useMarker, useTick } from "../app/motion";
import knob from "../assets/img/art/b/knob-dim.png";
import { engine, lastError, post, send } from "../app/session";
import { pagePreviews } from "../app/surfaces";
import { boardLine, boardsLine, pageName } from "../app/words";
import type { Board, EngineState } from "../engine/protocol";
import { BoardLook, DropZone, PageEditor, SentRow, WifiCard, lookSummary, wifiLine, wifiOpen } from "./BoardExtras";
import { FirstRun } from "./FirstRun";
import { BoardPicture, Icon, ScreenPicture, StatusDot, Tick, type TouchPoint } from "./parts";

/** The board whose detail is open; the first one until the user picks. */
const selected = signal<string | null>(null);

export function Boards() {
  const state = engine.value;
  const board = state ? (state.boards.find((b) => b.id === selected.value) ?? state.boards[0]) : undefined;
  const list = useFlow<HTMLDivElement>();
  const marker = useMarker<HTMLDivElement>(board?.id);
  const line = useTick<HTMLParagraphElement>(state ? boardsLine(state) : "");
  if (!state) return null;
  if (!board) return <FirstRun rail />;
  return (
    <>
      <div class="th">
        <h1>Boards</h1>
        <p ref={line}>{boardsLine(state)}</p>
      </div>
      <div class="cols boards">
      <div
        class="blist flow"
        ref={(node) => {
          list.current = node;
          marker.current = node;
        }}
      >
        {state.boards.map((b, index) => (
          <BoardItem key={b.id} board={b} on={b.id === board.id} first={index === 0} />
        ))}
        <div class="hr" style="margin:16px 0 14px" data-flow="end" />
        <AddBoard />
        <button class={`addb${wifiOpen.value ? " on" : ""}`} style="margin-top:14px" data-action="wifi" aria-pressed={wifiOpen.value} onClick={() => (wifiOpen.value = !wifiOpen.value)}>
          <Icon name="network" size={16} />
          Wi-Fi
          <span class="mono" style="margin-left:auto;color:var(--faint)">{wifiLine(state)}</span>
        </button>
      </div>
      {wifiOpen.value ? <WifiCard /> : <BoardDetail key={board.id} board={board} state={state} />}
      </div>
    </>
  );
}

/** A board in the list: its live picture, its state in a line, the page it shows. */
function BoardItem(props: { board: Board; on: boolean; first: boolean }) {
  const b = props.board;
  const line = useTick<HTMLDivElement>(boardLine(b));
  const page = useTick<HTMLDivElement>(pageName(b));
  return (
    <button
      class={`bitem${props.on && !wifiOpen.value ? " on" : ""}`}
      style={props.first ? undefined : "margin-top:6px"}
      data-flow={`board:${b.id}`}
      data-board={b.id}
      onClick={() => {
        selected.value = b.id;
        wifiOpen.value = false;
      }}
    >
      <BoardPicture board={b.id} page={b.page} status={b.status} />
      <div>
        <b>{b.name}</b>
        <div class="st" ref={line}>
          <StatusDot status={b.status} />
          {boardLine(b)}
        </div>
        <div class="st dim" style="margin-top:1px;padding-left:14px" ref={page}>
          {pageName(b)}
        </div>
      </div>
    </button>
  );
}

/** A board on USB adds itself; what can be asked for is one that only lives in this computer. */
function AddBoard() {
  const [open, setOpen] = useState(false);
  const serial = engine.value?.serial ?? false;
  return (
    <>
      <button class="addb" data-flow="add" data-action="add" aria-expanded={open} onClick={() => setOpen(!open)}>
        <Icon name="plug" size={16} />
        Add a board
      </button>
      {open ? (
        <div class="addhow" ref={enter}>
          <p>{serial ? "A board on USB shows up here by itself, a few seconds after it is plugged in." : "This engine does not look for boards on USB."}</p>
          <button class="lnk" data-action="add-virtual" onClick={() => void send({ op: "addBoard" }).then(() => setOpen(false))}>
            Open a virtual one
          </button>
        </div>
      ) : null}
    </>
  );
}

function BoardDetail(props: { board: Board; state: EngineState }) {
  const board = props.board;
  const [allPages, setAllPages] = useState(false);
  const [editing, setEditing] = useState(false);
  const [open, setOpen] = useState(false);
  const [lookOpen, setLookOpen] = useState(false);
  const touch = (t: TouchPoint) => {
    const command = { op: "touch" as const, board: board.id, phase: t.phase, x: Math.round(t.x * 319), y: Math.round(t.y * 239) };
    // Moves come at pointer rate and need no answer; the ends are worth one.
    if (t.phase === "move") post(command);
    else void send(command);
  };
  const pages = allPages ? board.pages : board.pages.slice(0, 5);
  // Another board was picked: its card comes up in the same place.
  const card = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => void play(card.current, [{ opacity: 0.25 }, { opacity: 1 }], { duration: T.move, easing: E.out }), []);
  const line = useTick<HTMLDivElement>(boardLine(board));
  return (
    <div class="card cut bdetail" style="padding:28px 30px 8px" ref={card}>
      <div class="bhead">
        <DropZone board={board}>
          <BoardPicture board={board.id} page={board.page} status={board.status} onTouch={board.status === "live" ? touch : undefined} />
        </DropZone>
        <div class="bset">
          <h2 style="font:700 20px Orbitron;letter-spacing:.08em;text-transform:uppercase;color:var(--txt)">{board.name}</h2>
          <div style="display:flex;align-items:center;gap:8px;margin-top:6px;color:#c9d4de" ref={line}>
            <StatusDot status={board.status} />
            {boardLine(board)}
          </div>
          <Brightness board={board} />
          <div class="set" style="margin-top:36px">
            <div style="flex:1">
              <div style="color:var(--txt)">Upside down</div>
              <div class="dim" style="font-size:13px">
                Turn the picture 180&deg;
              </div>
            </div>
            <button
              class={`tg${board.flipped ? " on" : ""}`}
              role="switch"
              aria-checked={board.flipped}
              aria-label="Upside down"
              data-action="flip"
              onClick={() => void send({ op: "flipped", board: board.id, on: !board.flipped })}
            />
          </div>
        </div>
      </div>
      <SentRow board={board} />
      <div class="set" style="margin:30px 0 12px;justify-content:space-between">
        <span class="lbl">Shows</span>
        <span class="set" style="gap:22px">
          {editing ? null : (
            <button class="lnk" data-action="edit-pages" onClick={() => setEditing(true)}>
              Edit
            </button>
          )}
          {board.pages.length > 5 && !editing ? (
            <button class="lnk" onClick={() => setAllPages(!allPages)}>
              {allPages ? "Fewer pages" : `All ${board.pages.length} pages`}
            </button>
          ) : null}
        </span>
      </div>
      {editing ? (
        <PageEditor board={board} state={props.state} onDone={() => setEditing(false)} />
      ) : (
        <div class={`pgs${allPages ? " all" : ""}`}>
          {pages.map((page) => (
            <button class={`pg${page.id === board.page ? " on" : ""}`} data-page={page.id} onClick={() => void send({ op: "page", board: board.id, page: page.id })}>
              {page.id === board.page ? <ScreenPicture board={board.id} status={board.status} /> : <ScreenPicture src={pagePreviews.value[page.id]} />}
              <span>{page.name}</span>
            </button>
          ))}
        </div>
      )}
      {lastError.value ? <p class="oops">{lastError.value}</p> : null}
      <div class="hr" style="margin-top:24px" />
      <button class="set fold" style="height:52px" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span style="color:var(--txt)">Line and firmware</span>
        <Tick class="mono dim" style="margin-left:auto" value={lineSummary(board)} />
        <span style="color:var(--faint);display:flex">
          <Icon name="back" size={12} turn={open ? 270 : 180} />
        </span>
      </button>
      {open ? <LineAndFirmware board={board} /> : null}
      <div class="hr" />
      <button class="set fold" style="height:52px" aria-expanded={lookOpen} data-action="look" onClick={() => setLookOpen(!lookOpen)}>
        <span style="color:var(--txt)">Look, light and pictures</span>
        <Tick class="mono dim" style="margin-left:auto" value={lookSummary(board)} />
        <span style="color:var(--faint);display:flex">
          <Icon name="back" size={12} turn={lookOpen ? 270 : 180} />
        </span>
      </button>
      {lookOpen ? <BoardLook board={board} state={props.state} /> : null}
    </div>
  );
}

/** "USB · firmware 0.5.1", plus the trouble when there is any. */
function lineSummary(board: Board): string {
  const parts: string[] = [board.transport === "usb" ? "USB" : board.transport === "wifi" ? "Wi-Fi" : "in this computer"];
  if (board.link.rate && board.link.rate !== parts[0]) parts.push(board.link.rate);
  if (board.firmware) parts.push(`firmware ${board.firmware.version}`);
  const trouble = board.link.errors + board.link.timeouts;
  if (trouble > 0) parts.push(`${trouble} hiccup${trouble === 1 ? "" : "s"}`);
  return parts.join(" · ");
}

/** The brightness slider. While it is dragged it shows the hand's value, not the engine's echo of an earlier one. */
function Brightness(props: { board: Board }) {
  const board = props.board;
  const [held, setHeld] = useState<number | null>(null);
  useEffect(() => {
    if (held === null) return;
    const timer = setTimeout(() => setHeld(null), 900);
    return () => clearTimeout(timer);
  }, [held]);
  const value = held ?? board.brightness;
  const percent = Math.round(value * 100);
  return (
    <>
      <div class="set" style="margin-top:34px;justify-content:space-between">
        <span class="lbl">Brightness</span>
        <span class="mono" style="color:var(--txt)">{`${percent}%`}</span>
      </div>
      <div class="sl" style="margin-top:16px">
        <div class="f" style={`width:${percent}%`} />
        <img class="k" style={`left:${percent}%`} src={knob} alt="" draggable={false} />
        <input
          type="range"
          min={0}
          max={100}
          value={percent}
          aria-label="Brightness"
          onInput={(event) => {
            const next = Number(event.currentTarget.value) / 100;
            setHeld(next);
            void send({ op: "brightness", board: board.id, value: next });
          }}
        />
      </div>
    </>
  );
}

function LineAndFirmware(props: { board: Board }) {
  const board = props.board;
  const [name, setName] = useState(board.name);
  const rows: [string, string][] = [];
  if (board.path) rows.push([board.transport === "wifi" ? "Address" : "Port", board.path]);
  if (board.firmware) {
    rows.push(["Firmware", board.firmware.version]);
    rows.push(["Panel", [board.firmware.panel, board.firmware.touch].filter((s) => s !== "").join(", ")]);
  }
  rows.push(["Frames", `${board.link.fps.toFixed(1)} a second, ${Math.round(board.link.bps / 1000)} kB a second`]);
  rows.push(["Trouble", board.link.errors + board.link.timeouts === 0 ? "none" : `${board.link.errors} errors, ${board.link.timeouts} timeouts`]);
  rows.push(["Board id", board.id]);
  const rename = () => {
    const next = name.trim();
    if (next !== "" && next !== board.name) void send({ op: "rename", board: board.id, name: next });
  };
  return (
    <div class="details" ref={enter}>
      <label class="fld">
        <span class="lbl">Name</span>
        <input class="inp" value={name} maxLength={40} onInput={(e) => setName(e.currentTarget.value)} onBlur={rename} onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()} />
      </label>
      <dl>
        {rows.map(([label, value]) => (
          <>
            <dt class="lbl">{label}</dt>
            <dd class="mono">{value}</dd>
          </>
        ))}
      </dl>
      {board.transport === "virtual" ? (
        <button class="lnk" data-action="remove" onClick={() => void send({ op: "removeBoard", board: board.id })}>
          Remove this virtual board
        </button>
      ) : null}
    </div>
  );
}
