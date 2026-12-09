// The tray popover, as the mock-up draws it: the request that waits first
// with its one filled button, pages being made, followed computers that are
// not reached, then every board with four quick page keys.

import emblem from "../assets/img/art/b/emblem-accent.png";
import { host } from "../app/host";
import { signal } from "@preact/signals";
import { useEffect, useLayoutEffect, useRef } from "preact/hooks";
import { E, T, enter, play, useFlow, useHold, useMarker } from "../app/motion";
import { usePoll } from "../app/poll";
import { api, connected, engine, send } from "../app/session";
import { parseMake } from "../engine/extras";
import { boardTransport, boardsFoot, sessionWho, waitingItems, waitingLine } from "../app/words";
import type { AgentSession, Board, PageInfo, Waiting } from "../engine/protocol";
import { Dot, Icon, ScreenPicture, Tick } from "./parts";

/** Counts the times the popover was opened; each one brings its rows in again. */
export const popoverOpened = signal(0);

type Asked = { session: AgentSession; item: Waiting };
const askedKey = ({ item }: Asked) => `${item.host}/${item.id ?? `${item.session}:${item.kind}`}`;

/** The painted icon that stands for a page on a quick key. */
const pageIcons: Record<string, string> = {
  cockpit: "agent",
  launch: "launch",
  playing: "music",
  deck: "keyboard",
  clock: "clock",
  burn: "cost",
  vitals: "cpu",
  pulse: "running",
  radar: "search",
  focus: "timer",
  media: "camera",
  "agent-feed": "chat",
  "agent-canvas": "edit",
};

function quickPages(board: Board): PageInfo[] {
  const first = board.pages.slice(0, 4);
  const current = board.pages.find((p) => p.id === board.page);
  // The page that is showing always has its key.
  if (current && !first.includes(current)) first[first.length - 1] = current;
  return first;
}

export function Popover() {
  const state = connected.value ? engine.value : null;
  const waiting = state ? waitingItems(state) : [];
  // The request answered here stays a moment, saying so, before the next one takes its place.
  const { list, hold, release } = useHold<Asked, "once" | "reject">(waiting, askedKey);
  const first = list[0];
  const answer = async (decision: "once" | "reject") => {
    if (!first || first.mark) return;
    const { item } = first.item;
    if (item.kind !== "permission" || item.id === null) return;
    const key = askedKey(first.item);
    hold(key, decision);
    if (!(await send({ op: "permission", host: item.host, request: item.id, decision }))) release(key);
  };
  // The window is as tall as what there is to show: shorter with nothing waiting.
  const box = useFlow<HTMLDivElement>();
  useLayoutEffect(() => {
    if (box.current) host.sizePopover(Math.ceil(box.current.getBoundingClientRect().height));
  });
  // Opened: what it shows comes in from the top, one row after the other.
  const opened = popoverOpened.value;
  const there = state !== null;
  useLayoutEffect(() => {
    if (!box.current || !there) return;
    Array.from(box.current.children).forEach((row, index) => enter(row, 28 * index));
  }, [opened, there]);
  const said = useRef<HTMLDivElement>(null);
  const strike = useRef<HTMLElement>(null);
  const mark = first?.mark ?? null;
  useEffect(() => {
    if (!mark) return;
    enter(said.current);
    if (mark === "once") play(strike.current, [{ opacity: 1 }, { opacity: 0 }], { duration: T.slow, easing: E.out });
  }, [mark]);
  const running = state ? state.agents.list.filter((s) => s.waiting.length === 0 && s.status === "running").length : 0;
  const head = waiting.length > 0 ? `${waiting.length} need${waiting.length === 1 ? "s" : ""} you` : state ? (running > 0 ? `${running} running` : boardsFoot(state)) : "The engine is not running";
  const session = first?.item.session;
  const item = first?.item.item;
  return (
    <div class={`B popB flow${first ? " needs" : ""}`} ref={box}>
      <div style="display:flex;align-items:center;gap:10px;height:30px;flex:none" data-flow="head">
        <img src={emblem} alt="" style="width:24px" />
        <b style="font:700 13px Orbitron;letter-spacing:.22em;color:var(--txt)">GLANCE</b>
        <span style="margin-left:auto;font-size:13px;display:flex;align-items:center;gap:7px">
          {waiting.length > 0 ? <Dot tone="att" ping /> : <Dot tone={state ? undefined : "off"} />}
          <Tick value={head} class={waiting.length > 0 ? undefined : "dim"} style={waiting.length > 0 ? "color:var(--att)" : undefined} />
        </span>
      </div>
      {session && item ? (
        <div
          class={`card${mark ? " done" : ""}`}
          style={`margin-top:14px;padding:14px 16px 15px;border-left:2px solid ${mark === "reject" ? "rgba(150,180,210,.3)" : mark ? "var(--acc)" : "var(--att)"}`}
          key={askedKey(first.item)}
          data-flow={`req:${askedKey(first.item)}`}
        >
          <i ref={strike} class={`strike${mark ? " ok" : ""}`} />
          <h4 style="font-size:14.5px">{session.title}</h4>
          <div class="dim" style="font-size:12.5px;margin-top:1px">
            {`${sessionWho(session)} \u00b7 ${waitingLine(item, true)}`}
          </div>
          {item.kind === "permission" ? (
            <>
              <div class="code" style="margin:10px 0 12px;padding:7px 11px;font-size:13px">
                {item.shown}
              </div>
              {mark ? (
                <div ref={said} class={`answered${mark === "reject" ? " no" : ""}`} style="height:30px;margin-top:0;font-size:13px" data-answered={mark}>
                  <Icon name={mark === "reject" ? "deny" : "allow"} size={16} />
                  {mark === "reject" ? "Denied" : "Allowed"}
                </div>
              ) : item.whole && item.answers.includes("once") ? (
                <div style="display:flex;gap:8px">
                  <button class="btn pri sm" style="flex:1.3" data-answer="once" onClick={() => void answer("once")}>
                    Allow
                  </button>
                  <button class="btn sm" style="flex:1" data-answer="reject" onClick={() => void answer("reject")}>
                    Deny
                  </button>
                </div>
              ) : (
                <button class="lnk" onClick={() => host.showMain("agents")}>
                  Open it in Glance
                </button>
              )}
            </>
          ) : (
            <button class="lnk" style="margin-top:8px" onClick={() => host.showMain("agents")}>
              Open it in Glance
            </button>
          )}
        </div>
      ) : null}
      {list.slice(1, 3).map(({ item: asked }) => (
        <button class="more" key={askedKey(asked)} data-flow={`more:${askedKey(asked)}`} onClick={() => host.showMain("agents")}>
          <Dot tone="att" style="opacity:.6" />
          {asked.session.title}
          <span class="dim" style="margin-left:auto;font-size:12.5px">
            {`${asked.item.kind} \u00b7 ${asked.session.kindName}`}
          </span>
        </button>
      ))}
      {state ? <Making /> : null}
      {state
        ? state.hosts
            .filter((h) => !h.live)
            .map((h) => (
              <div class="more" style="padding:9px 2px" key={`host:${h.id}`} data-flow={`host:${h.id}`}>
                <Dot tone="att" style="opacity:.6" />
                {h.name}
                <span class="dim" style="margin-left:auto;font-size:12.5px">
                  {h.connection}
                </span>
              </div>
            ))
        : null}
      {state && state.boards.length > 0 ? (
        <>
          <div class="lbl" style={`margin-bottom:9px${list.length > 0 ? "" : ";margin-top:16px"}`} data-flow="boards">
            Boards
          </div>
          {state.boards.map((board) => (
            <BoardRow key={board.id} board={board} small={first !== undefined} />
          ))}
        </>
      ) : null}
      <div class="popfoot" data-flow="foot">
        <button class="lnk" onClick={() => host.showMain("boards")}>
          Open Glance
        </button>
        <button class="dim quit" style="font-size:13.5px" onClick={() => host.quit()}>
          Quit
        </button>
      </div>
    </div>
  );
}

/** A board in the tray: its live picture and four quick page keys, whose marker travels to the one picked. */
function BoardRow(props: { board: Board; small: boolean }) {
  const board = props.board;
  const keys = useMarker<HTMLDivElement>(board.page, ".on", ["::after"]);
  return (
            <div class="trow" data-flow={`board:${board.id}`} data-board={board.id}>
              <ScreenPicture width={props.small ? 64 : 88} board={board.id} page={board.page} status={board.status} />
              <div>
                <b style="font:700 15px 'Chakra Petch';color:var(--txt)">{board.name}</b>
                <div class="dim" style="font-size:12.5px">
                  {boardTransport(board)}
                </div>
              </div>
              <div class="qp" ref={keys}>
                {quickPages(board).map((page) => (
                  <button class={page.id === board.page ? "on" : ""} title={page.name} aria-label={page.name} onClick={() => void send({ op: "page", board: board.id, page: page.id })}>
                    <Icon name={pageIcons[page.id] ?? "sparkle"} size={16} />
                  </button>
                ))}
              </div>
            </div>
  );
}

/** Pages being made, and made pages that wait to be looked at before they run. */
function Making() {
  const make = usePoll(async () => parseMake(await api("GET", "/v1/make")), 3000);
  const jobs = (make.data?.jobs ?? []).filter((j) => j.status === "working" || j.status === "ready").slice(0, 2);
  return (
    <>
      {jobs.map((job) => {
        const ready = job.status === "ready";
        return (
          <button class="card mkrow" key={job.id} data-flow={`job:${job.id}`} data-job={job.id} onClick={() => host.showMain("pages")}>
            <div class="set" style="gap:8px">
              <Icon name="sparkle" size={16} />
              <span class="lbl" style={`color:${ready ? "var(--att)" : "var(--acc)"}`}>{ready ? "Ready to install" : "Making a page"}</span>
              {job.costUSD !== null ? <span class="mono dim" style="margin-left:auto">{`$${job.costUSD.toFixed(2)}`}</span> : null}
            </div>
            <b>{job.title ?? job.prompt}</b>
            {ready ? (
              <span class="dim">Look at it and its code before it runs.</span>
            ) : (
              <>
                <div class="track" style="margin-top:8px">
                  <i style={`transform:scaleX(${job.progress})`} />
                </div>
                <span class="dim">{job.stageLabel}</span>
              </>
            )}
          </button>
        );
      })}
    </>
  );
}
