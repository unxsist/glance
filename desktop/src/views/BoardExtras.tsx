// Pieces of a board shared beyond the Boards view: a picture or video
// dropped on it and what it shows now, and a list of pages in order (the
// Pages view's default list).

import { useRef, useState } from "preact/hooks";
import { enter } from "../app/motion";
import { type Look, canShow, chooseLook, clearBoard, dropLook, isVideo, sent, showFile } from "../app/media";
import type { Board, PageInfo } from "../engine/protocol";
import { Icon } from "./parts";

/** Shows a chosen file on the board, as the look picked for pictures says. */
export function canShowFile(board: string, file: File): void {
  if (canShow(file)) void showFile(board, file, dropLook.value);
}

/** Colour or holo, for the next picture. */
export function LookChoice() {
  const look = dropLook.value;
  const option = (value: Look, label: string, title: string) => (
    <button class={look === value ? "on" : ""} role="radio" aria-checked={look === value} title={title} onClick={() => chooseLook(value)}>
      {label}
    </button>
  );
  return (
    <div class="seg" role="radiogroup" aria-label="How a picture is shown">
      {option("colour", "Colour", "Full colour, sent as a photo")}
      {option("holo", "Holo", "The theme's colours, like the media page: sent exactly and even cheaper, and it matches the board's look")}
    </div>
  );
}

// MARK: The order of its pages

/**
 * A list of pages in order: move, take away, add from every page there is.
 * The board's own list uses it, and so does the default list for boards
 * without one.
 */
export function PageList(props: {
  ids: string[];
  all: PageInfo[];
  /** The page shown now, marked; with `onShow` a name shows it. */
  current?: string | null;
  onShow?: (id: string) => void;
  onSet: (ids: string[]) => Promise<string | null>;
  extra?: preact.ComponentChildren;
}) {
  const { ids, all } = props;
  const [adding, setAdding] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const set = async (next: string[]) => {
    setProblem(null);
    setProblem(await props.onSet(next));
  };
  const move = (i: number, by: number) => {
    const next = [...ids];
    const [page] = next.splice(i, 1);
    next.splice(i + by, 0, page!);
    void set(next);
  };
  const missing = all.filter((p) => !ids.includes(p.id));
  return (
    <div class="peditor" ref={enter}>
      {ids.map((id, i) => {
        const page = all.find((p) => p.id === id);
        const name = page?.name ?? id;
        return (
          <div class="prow" data-page={id}>
            <span class="mono dim" style="width:22px">{String(i + 1).padStart(2, "0")}</span>
            {props.onShow ? (
              <button class="pname" title="Show it now" onClick={() => props.onShow?.(id)}>
                <b style={id === props.current ? "color:var(--acc)" : undefined}>{name}</b>
                <span class="dim">{page?.summary ?? ""}</span>
              </button>
            ) : (
              <span class="pname">
                <b>{name}</b>
                <span class="dim">{page?.summary ?? ""}</span>
              </span>
            )}
            <button class="pbtn" aria-label={`Move ${name} up`} disabled={i === 0} onClick={() => move(i, -1)}>
              <Icon name="back" size={12} turn={270} />
            </button>
            <button class="pbtn" aria-label={`Move ${name} down`} disabled={i === ids.length - 1} onClick={() => move(i, 1)}>
              <Icon name="back" size={12} turn={90} />
            </button>
            <button class="pbtn" aria-label={`Take ${name} out`} disabled={ids.length === 1} onClick={() => void set(ids.filter((x) => x !== id))}>
              <Icon name="deny" size={12} />
            </button>
          </div>
        );
      })}
      <div class="set" style="gap:22px;margin-top:14px;position:relative">
        <button class="lnk" aria-expanded={adding} disabled={missing.length === 0} data-action="add-page" onClick={() => setAdding(!adding)}>
          {missing.length === 0 ? "Every page is in the list" : "Add a page"}
        </button>
        {props.extra}
        {adding ? (
          <div class="menu" style="right:auto;width:440px">
            {missing.map((page) => (
              <button
                data-page={page.id}
                onClick={() => {
                  setAdding(false);
                  void set([...ids, page.id]);
                }}
              >
                <span style="color:var(--txt);flex:none">{page.name}</span>
                <span class="dim" style="margin-left:10px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{page.summary}</span>
              </button>
            ))}
          </div>
        ) : null}
      </div>
      {problem ? <p class="oops">{problem}</p> : null}
    </div>
  );
}

// MARK: A picture or video dropped on the board

/** The board's picture as a place to drop a file: the left half shows it in colour, the right in holo. */
export function DropZone(props: { board: Board; children: preact.ComponentChildren }) {
  const [over, setOver] = useState<{ video: boolean; half: Look } | null>(null);
  const depth = useRef(0);
  const files = (e: DragEvent) => [...(e.dataTransfer?.types ?? [])].includes("Files");
  const kind = (e: DragEvent) => {
    const item = [...(e.dataTransfer?.items ?? [])].find((i) => i.kind === "file");
    return item ? isVideo({ name: "", type: item.type }) : false;
  };
  const half = (e: DragEvent): Look => {
    const box = (e.currentTarget as HTMLElement).getBoundingClientRect();
    return e.clientX - box.left > box.width / 2 ? "holo" : "colour";
  };
  const live = props.board.status === "live";
  return (
    <div
      class="dropzone"
      title={live ? "Drop a picture or video here to show it on this board" : undefined}
      onDragEnter={(e) => {
        if (!files(e) || !live) return;
        e.preventDefault();
        depth.current += 1;
        setOver({ video: kind(e), half: half(e) });
      }}
      onDragOver={(e) => {
        if (!files(e) || !live) return;
        e.preventDefault();
        if (e.dataTransfer) e.dataTransfer.dropEffect = "copy";
        const h = half(e);
        if (over?.half !== h) setOver({ video: kind(e), half: h });
      }}
      onDragLeave={() => {
        depth.current = Math.max(0, depth.current - 1);
        if (depth.current === 0) setOver(null);
      }}
      onDrop={(e) => {
        if (!files(e) || !live) return;
        e.preventDefault();
        depth.current = 0;
        const look = half(e);
        setOver(null);
        const file = [...(e.dataTransfer?.files ?? [])].find(canShow);
        if (!file) return;
        if (!isVideo(file)) chooseLook(look);
        void showFile(props.board.id, file, look);
      }}
    >
      {props.children}
      {over ? (
        <div class="dropping">
          {over.video ? (
            <div class="on">
              <Icon name="play" size={24} />
              <b>{`Play it on ${props.board.name}`}</b>
              <span>in colour, as fast as the link carries</span>
            </div>
          ) : (
            <>
              <div class={over.half === "colour" ? "on" : ""}>
                <Icon name="camera" size={24} />
                <b>Colour</b>
                <span>full colour, as a photo</span>
              </div>
              <div class={over.half === "holo" ? "on" : ""}>
                <Icon name="sparkle" size={24} />
                <b>Holo</b>
                <span>the theme's colours, cheapest</span>
              </div>
            </>
          )}
        </div>
      ) : null}
    </div>
  );
}

/** What was dropped on the board, with a way to take it off again. */
export function SentRow(props: { board: Board }) {
  const item = sent.value[props.board.id];
  if (!item) return null;
  const detail = item.error
    ? item.error
    : item.video
      ? `on the canvas page, paced to what the link carries${item.fps ? ` (${item.fps.toFixed(1)} a second)` : ""}`
      : `on the canvas page, ${item.look === "holo" ? "in the theme's colours" : "in full colour"}`;
  return (
    <div class="sent" ref={enter} data-sent={props.board.id}>
      <Icon name={item.video ? "play" : "camera"} size={16} />
      <div style="min-width:0;flex:1">
        <b>{item.name}</b>
        <div class={item.error ? "warn" : "dim"} style="font-size:12.5px">
          {detail}
        </div>
      </div>
      <span class="mono dim">{item.video ? (item.playing ? `playing · ${item.frames} frames` : "ended") : item.look}</span>
      <button class="btn sm" title="Give the canvas page back to drawings" onClick={() => void clearBoard(props.board.id)}>
        {item.playing ? "Stop" : "Clear"}
      </button>
    </div>
  );
}
