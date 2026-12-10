// Boards: every board along the top; the one picked large below, live, to
// touch and to drop a picture on; its pages under it, in order, as pictures
// to drag; and beside it everything about it, nothing folded away. Adding a
// board, and a Wi-Fi board that is away, take the same place.

import { signal } from "@preact/signals";
import { useEffect, useLayoutEffect, useRef } from "preact/hooks";
import { E, T, play, useTick } from "../app/motion";
import { type Polled, usePoll } from "../app/poll";
import { api, engine, lastError, post, send } from "../app/session";
import { boardsLine } from "../app/words";
import { type Wireless, parseWireless } from "../engine/extras";
import type { Board, EngineState } from "../engine/protocol";
import { DropZone, LookChoice, SentRow, canShowFile } from "./BoardExtras";
import { FirstRun } from "./FirstRun";
import { BoardPicture, type TouchPoint } from "./parts";
import { AddBoard, AwayBoard } from "./boards/AddBoard";
import { Inspector, settingUp } from "./boards/Inspector";
import { Rail } from "./boards/Rail";
import { Reel } from "./boards/Reel";

/** What is open: a board's id, "add", or null for the first board. */
const selected = signal<string | null>(null);
/** The boards there were when a virtual one was asked for; the new one opens once it is there. */
const before = signal<string[] | null>(null);

export function Boards() {
  const state = engine.value;
  const wifi = usePoll(async () => parseWireless(await api("GET", "/v1/wireless")), 3000);
  const line = useTick<HTMLParagraphElement>(state ? boardsLine(state) : "");
  const ids = state?.boards.map((b) => b.id) ?? [];
  useEffect(() => {
    const was = before.value;
    if (!was) return;
    const fresh = ids.find((id) => !was.includes(id));
    if (fresh) {
      selected.value = fresh;
      before.value = null;
    }
  }, [ids.join("\n")]);
  if (!state) return null;
  // Boards paired here over Wi-Fi that the engine has not seen since it started.
  const away = (wifi.data?.boards ?? []).filter((w) => w.pairedHere && w.link === "none" && !state.boards.some((b) => b.id === w.id));
  const pick = selected.value;
  const board = state.boards.find((b) => b.id === pick) ?? null;
  const gone = away.find((w) => w.id === pick) ?? null;
  const current = pick === "add" ? "add" : (board?.id ?? gone?.id ?? state.boards[0]?.id ?? "add");
  if (state.boards.length === 0 && away.length === 0 && pick !== "add") return <FirstRun rail />;
  const open = state.boards.find((b) => b.id === current);
  return (
    <>
      <div class="th">
        <h1>Boards</h1>
        <p ref={line}>{boardsLine(state)}</p>
      </div>
      <Rail boards={state.boards} away={away} current={current} onPick={(id) => (selected.value = id)} />
      {open ? (
        <Studio key={open.id} board={open} state={state} wifi={wifi} />
      ) : gone ? (
        <AwayBoard key={gone.id} wifi={gone} polled={wifi} />
      ) : (
        <AddBoard
          state={state}
          wifi={wifi}
          onSetUp={(id) => {
            settingUp.value = id;
            selected.value = id;
          }}
          onVirtual={() => (before.value = ids)}
        />
      )}
    </>
  );
}

/** One board: large and live, its pages under it, everything about it beside it. */
function Studio(props: { board: Board; state: EngineState; wifi: Polled<Wireless> }) {
  const board = props.board;
  const live = board.status === "live";
  const touch = (t: TouchPoint) => {
    const command = { op: "touch" as const, board: board.id, phase: t.phase, x: Math.round(t.x * 319), y: Math.round(t.y * 239) };
    // Moves come at pointer rate and need no answer; the ends are worth one.
    if (t.phase === "move") post(command);
    else void send(command);
  };
  // Another board was picked: it comes up in the same place.
  const card = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => void play(card.current, [{ opacity: 0.25 }, { opacity: 1 }], { duration: T.move, easing: E.out }), []);
  const file = useRef<HTMLInputElement>(null);
  return (
    <div class="studio wide" ref={card} data-board={board.id}>
      <div class="bstage">
        <div class="bpic">
          <DropZone board={board}>
            <BoardPicture board={board.id} page={board.page} status={board.status} onTouch={live ? touch : undefined} />
          </DropZone>
        </div>
        <div class="bhint">
          <span class="dim">{live ? "Tap and swipe on it as on the board. Drop a picture or a video on it to show it." : "It shows again here as soon as it is back."}</span>
          {live ? (
            <span class="set" style="gap:10px">
              <button class="btn sm" data-action="choose-file" onClick={() => file.current?.click()}>
                Choose a file…
              </button>
              <LookChoice />
              <input
                ref={file}
                type="file"
                accept="image/*,video/mp4,video/quicktime,video/webm,.mp4,.m4v,.mov,.webm"
                style="display:none"
                onChange={(e) => {
                  const picked = e.currentTarget.files?.[0];
                  e.currentTarget.value = "";
                  if (picked) canShowFile(board.id, picked);
                }}
              />
            </span>
          ) : null}
        </div>
        <SentRow board={board} />
        {lastError.value ? <p class="oops">{lastError.value}</p> : null}
        <Reel board={board} state={props.state} />
      </div>
      <Inspector board={board} state={props.state} wifi={props.wifi} />
    </div>
  );
}
