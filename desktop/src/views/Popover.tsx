// The tray popover, as the mock-up draws it: the request that waits first
// with its one filled button, then every board with four quick page keys.

import emblem from "../assets/img/art/b/emblem-accent.png";
import { host } from "../app/host";
import { useLayoutEffect, useRef } from "preact/hooks";
import { connected, engine, send } from "../app/session";
import { boardTransport, boardsFoot, sessionWho, waitingItems, waitingLine } from "../app/words";
import type { Board, PageInfo } from "../engine/protocol";
import { Dot, Icon, ScreenPicture } from "./parts";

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
  const first = waiting[0];
  const answer = (decision: "once" | "reject") => {
    if (first && first.item.kind === "permission" && first.item.id !== null) {
      void send({ op: "permission", host: first.item.host, request: first.item.id, decision });
    }
  };
  // The window is as tall as what there is to show: shorter with nothing waiting.
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (box.current) host.sizePopover(Math.ceil(box.current.getBoundingClientRect().height));
  });
  const running = state ? state.agents.list.filter((s) => s.waiting.length === 0 && s.status === "running").length : 0;
  return (
    <div class={`B popB${first ? " needs" : ""}`} ref={box}>
      <div style="display:flex;align-items:center;gap:10px;height:30px;flex:none">
        <img src={emblem} alt="" style="width:24px" />
        <b style="font:700 13px Orbitron;letter-spacing:.22em;color:var(--txt)">GLANCE</b>
        <span style="margin-left:auto;font-size:13px;display:flex;align-items:center;gap:7px">
          {waiting.length > 0 ? (
            <>
              <Dot tone="att" />
              <span style="color:var(--att)">
                {waiting.length} need{waiting.length === 1 ? "s" : ""} you
              </span>
            </>
          ) : state ? (
            <>
              <Dot />
              <span class="dim">{running > 0 ? `${running} running` : boardsFoot(state)}</span>
            </>
          ) : (
            <>
              <Dot tone="off" />
              <span class="dim">The engine is not running</span>
            </>
          )}
        </span>
      </div>
      {first ? (
        <div class="card" style="margin-top:14px;padding:14px 16px 15px;border-left:2px solid var(--att)">
          <h4 style="font-size:14.5px">{first.session.title}</h4>
          <div class="dim" style="font-size:12.5px;margin-top:1px">
            {`${sessionWho(first.session)} \u00b7 ${waitingLine(first.item, true)}`}
          </div>
          {first.item.kind === "permission" ? (
            <>
              <div class="code" style="margin:10px 0 12px;padding:7px 11px;font-size:13px">
                {first.item.shown}
              </div>
              {first.item.whole && first.item.answers.includes("once") ? (
                <div style="display:flex;gap:8px">
                  <button class="btn pri sm" style="flex:1.3" data-answer="once" onClick={() => answer("once")}>
                    Allow
                  </button>
                  <button class="btn sm" style="flex:1" data-answer="reject" onClick={() => answer("reject")}>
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
      {waiting.slice(1, 3).map(({ session, item }) => (
        <button class="more" onClick={() => host.showMain("agents")}>
          <Dot tone="att" style="opacity:.6" />
          {session.title}
          <span class="dim" style="margin-left:auto;font-size:12.5px">
            {`${item.kind} \u00b7 ${session.kindName}`}
          </span>
        </button>
      ))}
      {state && state.boards.length > 0 ? (
        <>
          <div class="lbl" style={`margin-bottom:9px${waiting.length > 0 ? "" : ";margin-top:16px"}`}>
            Boards
          </div>
          {state.boards.map((board) => (
            <div class="trow" data-board={board.id}>
              <ScreenPicture width={first ? 64 : 88} board={board.id} />
              <div>
                <b style="font:700 15px 'Chakra Petch';color:var(--txt)">{board.name}</b>
                <div class="dim" style="font-size:12.5px">
                  {boardTransport(board)}
                </div>
              </div>
              <div class="qp">
                {quickPages(board).map((page) => (
                  <button class={page.id === board.page ? "on" : ""} title={page.name} aria-label={page.name} onClick={() => void send({ op: "page", board: board.id, page: page.id })}>
                    <Icon name={pageIcons[page.id] ?? "sparkle"} size={16} />
                  </button>
                ))}
              </div>
            </div>
          ))}
        </>
      ) : null}
      <div class="popfoot">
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
