// States in plain words. One place, so a board is described the same way
// in the list, the detail, the tray and the menu.

import type { AgentSession, Board, EngineState, Waiting } from "../engine/protocol";

const over: Record<Board["transport"], string> = { usb: "USB", wifi: "Wi-Fi", virtual: "" };

/** "Live over USB", "Unplugged", "Not answering: ..." */
export function boardLine(board: Board): string {
  switch (board.status) {
    case "live":
      return board.transport === "virtual" ? "Virtual board" : `Live over ${over[board.transport]}`;
    case "connecting":
      return "Connecting";
    case "unplugged":
      return board.transport === "wifi" ? "Out of reach" : "Unplugged";
    case "flashing":
      return "Getting new firmware";
    case "failed":
      return board.error ? `Not working: ${board.error}` : "Not working";
  }
}

/** "USB", "Wi-Fi", "Virtual": the short form for the tray. */
export function boardTransport(board: Board): string {
  return board.transport === "virtual" ? "Virtual" : over[board.transport];
}

/** The name of the page a board shows, or of any page by id. */
export function pageName(board: Board, id: string | null = board.page): string {
  if (!id) return "";
  return board.pages.find((p) => p.id === id)?.name ?? id;
}

/** "2 live", "1 of 2 live", "None live". */
export function boardsLine(state: EngineState): string {
  const live = state.boards.filter((b) => b.status === "live").length;
  if (live === state.boards.length) return `${live} live`;
  return live === 0 ? "None live" : `${live} of ${state.boards.length} live`;
}

/** "2 boards live", "1 board live", "No board live". */
export function boardsFoot(state: EngineState): string {
  const live = state.boards.filter((b) => b.status === "live").length;
  return live === 0 ? "No board live" : `${live} board${live === 1 ? "" : "s"} live`;
}

/** "2 need you · 6 running", leaving out what is zero. */
export function agentsLine(state: EngineState): string {
  const waiting = state.agents.list.reduce((n, s) => n + s.waiting.length, 0);
  const running = state.agents.list.filter((s) => s.waiting.length === 0 && s.status === "running").length;
  const parts: string[] = [];
  if (waiting > 0) parts.push(`${waiting} need${waiting === 1 ? "s" : ""} you`);
  if (running > 0) parts.push(`${running} running`);
  return parts.length > 0 ? parts.join(" · ") : "Nothing running";
}

/** "wants to run a command", "asks: ..."; `short` is the tray's form, "wants to run". */
export function waitingLine(item: Waiting, short = false): string {
  if (item.kind === "question") return short ? "asks a question" : `asks: ${item.title.charAt(0).toLowerCase()}${item.title.slice(1)}`;
  const what: Record<string, [string, string]> = {
    "Run command": ["wants to run a command", "wants to run"],
    "Edit file": ["wants to change a file", "wants to change"],
    "Read file": ["wants to read a file", "wants to read"],
    "Fetch URL": ["wants to open a web address", "wants to open"],
    "Search web": ["wants to search the web", "wants to search"],
  };
  return what[item.title]?.[short ? 1 : 0] ?? `asks permission: ${item.title.toLowerCase()}`;
}

/** "Claude Code · glance" */
export function sessionWho(session: AgentSession): string {
  return [session.kindName, session.project].filter((s) => s !== "").join(" · ");
}

/** "ml-pipeline on buildbox", "api-server" */
export function sessionWhere(session: AgentSession): string {
  return session.machine ? `${session.project} on ${session.machine}` : session.project;
}

/** Everything that waits, oldest first, with its session. */
export function waitingItems(state: EngineState): { session: AgentSession; item: Waiting }[] {
  return state.agents.list
    .flatMap((session) => session.waiting.map((item) => ({ session, item })))
    .sort((a, b) => b.item.since - a.item.since);
}
