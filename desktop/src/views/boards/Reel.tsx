// A board's pages: the ones it shows, in the order swiping goes through them,
// as pictures; and below them the ones it does not show. Click a picture to
// show it now, drag it to move it, drag it onto the pages below to take it
// off; click one below, or drag it up, to add it. With the keyboard: Alt and
// an arrow key move the focused page, Delete takes it off. The agent feed and
// canvas stay on every board (the engine keeps them, because agents expect
// them), so they move but do not come off.

import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { useFlow } from "../../app/motion";
import { send } from "../../app/session";
import { pagePreviews } from "../../app/surfaces";
import type { Board, EngineState, PageInfo } from "../../engine/protocol";
import { Icon, ScreenPicture } from "../parts";
import { cellAt, inside, placed, same } from "./order";

interface Drag {
  id: string;
  from: "reel" | "shelf";
  startX: number;
  startY: number;
  /** Where on the picture the pointer took it. */
  dx: number;
  dy: number;
  width: number;
  /** The pointer, in the reel's own box. */
  x: number;
  y: number;
  moving: boolean;
  /** Where it would land among the board's pages; null while it is not over them. */
  index: number | null;
  /** Over the pages the board does not show, to take it off. */
  overShelf: boolean;
}

export function Reel(props: { board: Board; state: EngineState }) {
  const b = props.board;
  const ids = b.pages.map((p) => p.id);
  // The order sent, shown until the engine's state has it.
  const [held, setHeld] = useState<string[] | null>(null);
  useEffect(() => setHeld(null), [ids.join("\n")]);
  const shown = held ?? ids;
  const [drag, setDrag] = useState<Drag | null>(null);
  const dragRef = useRef<Drag | null>(null);
  const shownRef = useRef(shown);
  shownRef.current = shown;
  const wrap = useRef<HTMLDivElement>(null);
  const grid = useFlow<HTMLDivElement>();
  const shelf = useRef<HTMLDivElement>(null);
  // Set for the click that ends a drag, so letting go does not also show or add the page.
  const dragged = useRef(false);
  const focusAfter = useRef<string | null>(null);
  // Which change was sent last: only its own wait lets the engine's order back in.
  const sent = useRef(0);

  const info = (id: string): PageInfo => b.pages.find((p) => p.id === id) ?? props.state.pages.find((p) => p.id === id) ?? { id, name: id, summary: "", source: "catalog" };
  const rest = props.state.pages.filter((p) => !shown.includes(p.id));

  const set = async (next: string[]) => {
    if (same(next, ids)) {
      setHeld(null);
      return;
    }
    const mine = ++sent.current;
    setHeld(next);
    await send({ op: "pages", board: b.id, pages: next });
    // The engine's state has the last word, also where it keeps a page it was asked to drop.
    setTimeout(() => sent.current === mine && setHeld(null), 500);
  };
  const fixed = (id: string) => info(id).source === "agent";
  const show = (id: string) => void send({ op: "page", board: b.id, page: id });
  const canTakeOff = (id: string) => shownRef.current.length > 1 && !fixed(id);
  const takeOff = (id: string) => {
    if (canTakeOff(id)) void set(shownRef.current.filter((x) => x !== id));
  };

  useLayoutEffect(() => {
    const id = focusAfter.current;
    if (!id) return;
    focusAfter.current = null;
    grid.current?.querySelector<HTMLElement>(`[data-page="${CSS.escape(id)}"] .pshow`)?.focus();
  });

  /** Picks a page up: a click unless the pointer travels, then a drag that follows it. */
  const begin = (event: PointerEvent, id: string, from: Drag["from"]) => {
    if (event.button !== 0 || !wrap.current) return;
    const tile = event.currentTarget as HTMLElement;
    const r = tile.getBoundingClientRect();
    const box = wrap.current.getBoundingClientRect();
    dragRef.current = { id, from, startX: event.clientX, startY: event.clientY, dx: event.clientX - r.left, dy: event.clientY - r.top, width: from === "reel" ? r.width : 0, x: event.clientX - box.left, y: event.clientY - box.top, moving: false, index: null, overShelf: false };
    const move = (e: PointerEvent) => {
      const d = dragRef.current;
      if (!d || !wrap.current || !grid.current) return;
      if (!d.moving && Math.hypot(e.clientX - d.startX, e.clientY - d.startY) < 6) return;
      if (!d.moving) document.body.classList.add("dragging");
      const outer = wrap.current.getBoundingClientRect();
      const g = grid.current.getBoundingClientRect();
      const css = getComputedStyle(grid.current);
      const columns = css.gridTemplateColumns.split(" ").filter(Boolean).length || 1;
      const gapX = Number.parseFloat(css.columnGap) || 0;
      const gapY = Number.parseFloat(css.rowGap) || 0;
      const first = grid.current.querySelector<HTMLElement>(".ptile");
      const width = (g.width - gapX * (columns - 1)) / columns;
      const height = first?.offsetHeight ?? width;
      const over = inside(g, e.clientX, e.clientY, 22);
      const count = shownRef.current.length + (shownRef.current.includes(d.id) ? 0 : 1);
      const s = shelf.current?.getBoundingClientRect();
      // A page from below is held by its middle, at the size it will have up here.
      const held = d.from === "shelf" && !d.moving ? { dx: width / 2, dy: (width * 3) / 8 } : {};
      const next: Drag = {
        ...d,
        ...held,
        moving: true,
        width: d.width || width,
        x: e.clientX - outer.left,
        y: e.clientY - outer.top,
        index: over ? cellAt({ left: g.left, top: g.top, columns, width, height, gapX, gapY }, count, e.clientX, e.clientY) : null,
        overShelf: !over && d.from === "reel" && !fixed(d.id) && Boolean(s && inside(s, e.clientX, e.clientY, 16)),
      };
      dragRef.current = next;
      setDrag(next);
    };
    const finish = (e: PointerEvent | null) => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      window.removeEventListener("pointercancel", cancel);
      window.removeEventListener("keydown", escape);
      document.body.classList.remove("dragging");
      const d = dragRef.current;
      dragRef.current = null;
      setDrag(null);
      if (!d?.moving) return;
      dragged.current = true;
      setTimeout(() => (dragged.current = false), 0);
      if (!e) return;
      if (d.index !== null) void set(placed(shownRef.current, d.id, d.index));
      else if (d.overShelf) takeOff(d.id);
    };
    const up = (e: PointerEvent) => finish(e);
    const cancel = () => finish(null);
    const escape = (e: KeyboardEvent) => {
      if (e.key === "Escape") finish(null);
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
    window.addEventListener("pointercancel", cancel);
    window.addEventListener("keydown", escape);
  };

  const moving = drag?.moving ? drag : null;
  const order = moving && moving.index !== null ? placed(shown, moving.id, moving.index) : shown;

  const keys = (event: KeyboardEvent, id: string) => {
    const i = shown.indexOf(id);
    const by = event.altKey ? ({ ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 } as Record<string, number>)[event.key] : undefined;
    if (by !== undefined) {
      event.preventDefault();
      const to = i + by;
      if (to < 0 || to >= shown.length) return;
      focusAfter.current = id;
      void set(placed(shown, id, to));
    } else if (event.key === "Delete" || event.key === "Backspace") {
      event.preventDefault();
      if (!canTakeOff(id)) return;
      const next = shown[i + 1] ?? shown[i - 1];
      if (next) focusAfter.current = next;
      takeOff(id);
    }
  };

  return (
    <div class={`reelwrap${moving ? " busy" : ""}`} ref={wrap}>
      <div class="reelhead">
        <span class="lbl">{`Pages on ${b.name}`}</span>
        <span class="mono dim">{shown.length}</span>
        <span class="reelhint dim">Drag to reorder · click to show</span>
        {b.customPages ? (
          <button class="lnk dimmer" data-action="default-pages" title="Show the pages every board without a list of its own shows (Pages, Default)" onClick={() => void send({ op: "resetPages", board: b.id })}>
            Back to the default list
          </button>
        ) : (
          <span class="dim" title="The pages every board without a list of its own shows (Pages, Default). Changing them here gives this board its own list.">
            The default list
          </span>
        )}
      </div>
      <div class="reel" ref={grid} role="list" aria-label={`Pages on ${b.name}, in order`}>
        {order.map((id, i) => {
          const page = info(id);
          const on = id === b.page;
          const lifted = moving?.id === id;
          return (
            <div class={`ptile${on ? " on" : ""}${lifted ? " lifted" : ""}`} key={id} data-flow={id} data-page={id} role="listitem" onPointerDown={(e) => begin(e as unknown as PointerEvent, id, "reel")}>
              <button
                class="pshow"
                title={page.summary || page.name}
                aria-label={`${page.name}, page ${i + 1}${on ? ", on screen" : ""}`}
                aria-current={on ? "true" : undefined}
                onClick={() => !dragged.current && show(id)}
                onKeyDown={(e) => keys(e as unknown as KeyboardEvent, id)}
              >
                <span class="pshot">
                  {on && !lifted ? <ScreenPicture board={b.id} status={b.status} /> : <PagePicture page={page} />}
                  {on ? <span class="pnow">On screen</span> : null}
                </span>
                <span class="ptitle">
                  <span class="mono">{String(i + 1).padStart(2, "0")}</span>
                  {page.name}
                </span>
              </button>
              {canTakeOff(id) ? (
                <button class="poff" title={`Take ${page.name} off ${b.name}`} aria-label={`Take ${page.name} off`} data-action="take-off" onPointerDown={(e) => e.stopPropagation()} onClick={() => takeOff(id)}>
                  <Icon name="failed" size={12} />
                </button>
              ) : null}
            </div>
          );
        })}
      </div>
      <div class={`shelf${moving?.overShelf ? " take" : ""}${moving?.from === "reel" ? " target" : ""}`} ref={shelf}>
        <div class="reelhead">
          <span class="lbl">{`Not on ${b.name}`}</span>
          <span class="mono dim">{rest.length}</span>
          <span class="reelhint dim">
            {moving?.from === "reel" ? (fixed(moving.id) ? `${info(moving.id).name} stays on every board: agents expect it` : `Let go here to take it off ${b.name}`) : "Click one to add it, or drag it up between the others"}
          </span>
        </div>
        {rest.length === 0 ? (
          <p class="dim" style="font-size:13px">{`${b.name} shows every page there is.`}</p>
        ) : (
          <div class="chips">
            {rest.map((page) => (
              <button
                class={`pchip${moving?.id === page.id ? " lifted" : ""}`}
                key={page.id}
                data-page={page.id}
                title={page.summary || page.name}
                aria-label={`Add ${page.name} to ${b.name}`}
                onPointerDown={(e) => begin(e as unknown as PointerEvent, page.id, "shelf")}
                onClick={() => !dragged.current && void set([...shown, page.id])}
              >
                <span class="pmini">
                  <PagePicture page={page} small />
                </span>
                {page.name}
                <span class="pplus" aria-hidden="true">
                  +
                </span>
              </button>
            ))}
          </div>
        )}
      </div>
      {moving ? (
        <div class="pghost" style={`width:${moving.width}px;transform:translate(${moving.x - moving.dx}px,${moving.y - moving.dy}px)`} aria-hidden="true">
          <span class="pshot">
            <PagePicture page={info(moving.id)} />
          </span>
          <span class="ptitle">{info(moving.id).name}</span>
        </div>
      ) : null}
    </div>
  );
}

/** A page's picture, or its kind when there is none to show. */
function PagePicture(props: { page: PageInfo; small?: boolean }) {
  const src = pagePreviews.value[props.page.id];
  if (src) return <ScreenPicture src={src} />;
  const icon = props.page.source === "agent" ? "agent" : props.page.source === "widget" ? "sparkle" : "monitor";
  return (
    <span class="pnone">
      <Icon name={icon} size={props.small ? 12 : 20} />
    </span>
  );
}
