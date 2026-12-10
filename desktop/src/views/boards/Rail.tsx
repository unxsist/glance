// Every board along the top, each with its live picture, how it is connected,
// the page it shows and what waits on it; the boards paired over Wi-Fi that
// are away; and adding one. Picking one opens it below.

import { useFlow, useMarker, useTick } from "../../app/motion";
import { boardLine, pageName } from "../../app/words";
import type { WirelessBoard } from "../../engine/extras";
import type { Board } from "../../engine/protocol";
import { BoardPicture, Dot, StatusDot } from "../parts";

export function Rail(props: { boards: Board[]; away: WirelessBoard[]; current: string; onPick: (id: string) => void }) {
  const marker = useMarker<HTMLDivElement>(props.current);
  const flow = useFlow<HTMLDivElement>();
  return (
    <div
      class="brail wide"
      role="tablist"
      aria-label="Boards"
      ref={(node) => {
        marker.current = node;
        flow.current = node;
      }}
    >
      {props.boards.map((b) => (
        <RailBoard key={b.id} board={b} on={b.id === props.current} onPick={() => props.onPick(b.id)} />
      ))}
      {props.away.map((w) => (
        <button key={w.id} class={`btile away${w.id === props.current ? " on" : ""}`} role="tab" aria-selected={w.id === props.current} data-board={w.id} data-flow={`away:${w.id}`} onClick={() => props.onPick(w.id)}>
          <BoardPicture status="unplugged" />
          <span class="bt">
            <b>{w.name}</b>
            <span class="st">
              <Dot tone="off" />
              Away
            </span>
            <span class="st dim">Paired over Wi-Fi</span>
          </span>
        </button>
      ))}
      <button class={`btile badd${props.current === "add" ? " on" : ""}`} role="tab" aria-selected={props.current === "add"} data-flow="add" data-action="add" onClick={() => props.onPick("add")}>
        <span class="plus" aria-hidden="true">
          +
        </span>
        <span class="bt">
          <b>Add a board</b>
          <span class="st dim">USB, Wi-Fi or virtual</span>
        </span>
      </button>
    </div>
  );
}

function RailBoard(props: { board: Board; on: boolean; onPick: () => void }) {
  const b = props.board;
  const line = useTick<HTMLSpanElement>(boardLine(b));
  const page = useTick<HTMLSpanElement>(pageName(b));
  return (
    <button class={`btile${props.on ? " on" : ""}`} role="tab" aria-selected={props.on} data-board={b.id} data-flow={`board:${b.id}`} onClick={props.onPick}>
      <BoardPicture board={b.id} page={b.page} status={b.status} />
      <span class="bt">
        <b>{b.name}</b>
        <span class="st" ref={line}>
          <StatusDot status={b.status} />
          {boardLine(b)}
        </span>
        <span class="st dim" ref={page}>
          {pageName(b)}
        </span>
      </span>
      {b.attention > 0 ? (
        <span class="bwait" title={`${b.attention} waiting for you on ${b.name}`}>
          {b.attention}
        </span>
      ) : null}
    </button>
  );
}
