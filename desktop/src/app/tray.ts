// Keeps the tray in step with the engine and carries out what is picked there.

import { effect } from "@preact/signals";
import { type TraySummary, host } from "./host";
import { go } from "./route";
import { connected, engine, mode, send } from "./session";
import { boardLine, boardsFoot, pageName, sessionWho, waitingItems, waitingLine } from "./words";

export function summary(): TraySummary {
  const state = engine.value;
  if (!connected.value || !state) {
    return { headline: mode.value === "sample" ? "Sample boards" : "The engine is not running", waiting: 0, needsYou: [], boards: [] };
  }
  const waiting = waitingItems(state);
  return {
    headline: waiting.length > 0 ? `${waiting.length} need${waiting.length === 1 ? "s" : ""} you` : boardsFoot(state),
    waiting: waiting.length,
    needsYou: waiting.slice(0, 5).map(({ session, item }) => ({ title: session.title, detail: `${sessionWho(session)} · ${waitingLine(item)}` })),
    boards: state.boards.map((b) => ({
      id: b.id,
      name: b.name,
      line: [boardLine(b), pageName(b)].filter((s) => s !== "").join(" · "),
      page: b.page,
      pages: b.pages.map((p) => ({ id: p.id, name: p.name })),
    })),
  };
}

export function startTray(): void {
  let last = "";
  effect(() => {
    const next = summary();
    const text = JSON.stringify(next);
    if (text === last) return;
    last = text;
    host.setTray(next);
  });
  host.onTrayAction((action) => {
    if (action.kind === "page") void send({ op: "page", board: action.board, page: action.page });
    else go(action.view);
  });
}
