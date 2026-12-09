// Agents: what needs you first, with its one answer; then what runs.

import { useState } from "preact/hooks";
import { engine, lastError, send } from "../app/session";
import { agentsLine, sessionWhere, sessionWho, waitingItems, waitingLine } from "../app/words";
import type { AgentSession, EngineState, Waiting, WaitingPermission } from "../engine/protocol";
import { host } from "../app/host";
import type { AgentHook } from "../engine/protocol";
import { Dot, Icon, TextLink, waited } from "./parts";

const avatars = import.meta.glob<string>("../assets/img/art/b/avatar-*.png", { eager: true, query: "?url", import: "default" });

export function avatar(session: AgentSession, tone: "accent" | "dim"): string {
  return avatars[`../assets/img/art/b/avatar-${session.avatar}-${tone}.png`] ?? "";
}

export function Agents() {
  const state = engine.value;
  if (!state) return null;
  const waiting = waitingItems(state);
  const running = state.agents.list.filter((s) => s.waiting.length === 0 && s.status === "running");
  const others = state.agents.list.filter((s) => s.waiting.length === 0 && s.status !== "running");
  return (
    <>
      <div class="th">
        <h1>Agents</h1>
        <p>{state.agents.list.length === 0 ? "None reporting yet" : agentsLine(state)}</p>
      </div>
      <div class="cols two">
      <div>
        {waiting.length > 0 ? (
          <>
            <div class="lbl" style="color:var(--att);margin-bottom:12px">
              Needs you
            </div>
            {waiting.map(({ session, item }, index) => (
              <Request key={`${item.host}/${item.id ?? index}`} session={session} item={item} first={index === 0} state={state} />
            ))}
            {lastError.value ? <p class="oops">{lastError.value}</p> : null}
          </>
        ) : null}
        {running.length + others.length > 0 ? <Running running={running} others={others} gap={waiting.length > 0} /> : null}
        {state.agents.list.length === 0 ? (
          <p class="dim" style="width:470px">
            No coding agent is reporting to Glance. Sessions from OpenCode, Claude Code and Codex show up here once they report; glancectl hooks install sets that up.
          </p>
        ) : null}
      </div>
      <div>
        <Reporting hooks={state.agents.reporting} />
        <Machines sessions={state.agents.list} gap={state.agents.reporting.length > 0} />
      </div>
      </div>
    </>
  );
}

/** One thing that waits. Only the first one on the view carries the filled button. */
function Request(props: { session: AgentSession; item: Waiting; first: boolean; state: EngineState }) {
  const { session, item, first } = props;
  const [busy, setBusy] = useState(false);
  const answer = async (decision: "once" | "always" | "reject") => {
    if (item.kind !== "permission" || item.id === null) return;
    setBusy(true);
    await send({ op: "permission", host: item.host, request: item.id, decision });
    setBusy(false);
  };
  // A board that can show the request, for what cannot be answered from here.
  const board = props.state.boards.find((b) => b.status === "live" && b.pages.some((p) => p.id === "cockpit"));
  const show = () => board && void send({ op: "session", board: board.id, host: item.host, session: item.session });
  return (
    <div
      class={`card${first ? " cut" : ""}`}
      style={`padding:${first ? "20px" : "15px"} 22px;display:flex;gap:15px;border-left:2px solid ${first ? "var(--att)" : "rgba(240,185,74,.45)"}${first ? "" : ";margin-top:10px"}`}
      data-request={item.id ?? ""}
    >
      <img class="av" src={avatar(session, first ? "accent" : "dim")} alt="" />
      <div style="flex:1;min-width:0">
        <div style="display:flex;justify-content:space-between;align-items:baseline;gap:12px">
          <h4>{session.title}</h4>
          <span class="mono dim">{waited(item.since)}</span>
        </div>
        <div class="dim" style="font-size:13.5px;margin-top:2px">
          {`${sessionWho(session)} \u00b7 ${waitingLine(item)}`}
        </div>
        {item.kind === "permission" ? (
          <Permission session={session} item={item} first={first} busy={busy} answer={answer} board={board?.name} show={show} />
        ) : (
          <Elsewhere session={session} board={board?.name} show={show} />
        )}
      </div>
    </div>
  );
}

/** Where a request is answered when it cannot be answered here: on a board, or in the agent's own window. */
function Elsewhere(props: { session: AgentSession; board?: string; show: () => void }) {
  const { session, board } = props;
  const url = session.url;
  const open = url ? <TextLink onClick={() => host.openExternal(url)}>open it in {session.kindName}</TextLink> : null;
  return (
    <div style="margin-top:8px;font-size:13.5px;color:#a9b7c4">
      {board ? (
        <>
          <TextLink class="quiet" title={`Show it on ${board}`} onClick={props.show}>
            {open ? `Answer it on ${board}, or ` : `Answer it on ${board}`}
          </TextLink>
          {open}
        </>
      ) : open ? (
        <>Answer it in its own window: {open}</>
      ) : (
        `Answer it in ${session.kindName}.`
      )}
    </div>
  );
}

function Permission(props: { session: AgentSession; item: WaitingPermission; first: boolean; busy: boolean; answer: (d: "once" | "always" | "reject") => void; board?: string; show: () => void }) {
  const { item, first, busy, answer } = props;
  const can = (decision: "once" | "always" | "reject") => item.answers.includes(decision);
  return (
    <>
      <div class="code" style="margin-top:13px">
        {item.shown}
      </div>
      {!item.whole ? (
        <p class="warn" style="margin-top:10px">
          This request hides characters, shown as ? above. Deny it here, or allow it in the terminal where it is shown whole.
        </p>
      ) : null}
      {item.answers.length > 0 ? (
        <div style="display:flex;align-items:center;gap:10px;margin-top:15px">
          {can("once") ? (
            <button class={`btn${first ? " pri" : ""}`} style="width:112px" disabled={busy} data-answer="once" onClick={() => answer("once")}>
              Allow
            </button>
          ) : null}
          {can("reject") ? (
            <button class="btn" style="width:92px" disabled={busy} data-answer="reject" onClick={() => answer("reject")}>
              Deny
            </button>
          ) : null}
          {can("always") ? (
            <button class="lnk" style="margin-left:12px" disabled={busy} data-answer="always" title={item.patterns.join(", ")} onClick={() => answer("always")}>
              Always allow{item.patterns.length === 1 ? ` ${item.patterns[0]}` : ""}
            </button>
          ) : null}
        </div>
      ) : (
        <Elsewhere session={props.session} board={props.board} show={props.show} />
      )}
    </>
  );
}

function Running(props: { running: AgentSession[]; others: AgentSession[]; gap: boolean }) {
  const [all, setAll] = useState(false);
  const list = all ? [...props.running, ...props.others] : props.running.slice(0, 3);
  const more = props.running.length - Math.min(3, props.running.length);
  const rest = [more > 0 ? `${more} more running` : "", props.others.length > 0 ? `${props.others.length} finished` : ""].filter((s) => s !== "");
  return (
    <>
      <div style={`display:flex;justify-content:space-between;margin:${props.gap ? "30px" : "0"} 0 10px`}>
        <span class="lbl">Running</span>
        <span class="mono dim">{props.running.length}</span>
      </div>
      {list.map((s) => (
        <div class="srow" data-session={s.id}>
          <img class="av" src={avatar(s, "dim")} alt="" />
          <div style="min-width:0">
            <b>{s.title}</b>
            <div class="do">{s.activity || s.statusLabel}</div>
          </div>
          <div class="who">
            {s.kindName}
            <div class="dim" style="font-size:12.5px">
              {sessionWhere(s)}
            </div>
          </div>
        </div>
      ))}
      {rest.length > 0 || all ? (
        <div class="srow" style="color:var(--dim);font-size:13.5px">
          {all ? "" : rest.join(", ")}
          <button class="lnk" style="margin-left:auto" onClick={() => setAll(!all)}>
            {all ? "Show fewer" : "Show all"}
          </button>
        </div>
      ) : null}
    </>
  );
}

/**
 * The agent programs found on this computer. One that reports gets a quiet
 * tick; one that is found without the hook gets the one Install. An agent
 * that is not installed has no row, and with nothing found the block is absent.
 */
function Reporting(props: { hooks: AgentHook[] }) {
  const [busy, setBusy] = useState<string | null>(null);
  if (props.hooks.length === 0) return null;
  const lines: Record<AgentHook["state"], string> = {
    reporting: "Reports to Glance",
    self: "Reports by itself, nothing to install",
    silent: "Installed, not reporting yet",
  };
  const install = async (kind: string) => {
    setBusy(kind);
    await send({ op: "hookInstall", agent: kind });
    setBusy(null);
  };
  return (
    <>
      <div class="lbl" style="margin-bottom:12px">
        Reporting to Glance
      </div>
      {props.hooks.map((hook) => (
        <div class="hk" data-hook={hook.kind} data-state={hook.state}>
          {hook.state === "silent" ? <Dot tone="off" style="margin:0 5px 0 6px" /> : <Icon name="done" />}
          <div style="flex:1">
            <b>{hook.name}</b>
            <span>{lines[hook.state]}</span>
          </div>
          {hook.state === "silent" ? (
            <button class="btn sm" disabled={busy === hook.kind} data-action="install-hook" onClick={() => void install(hook.kind)}>
              Install
            </button>
          ) : null}
        </div>
      ))}
      <div class="hr" />
    </>
  );
}

/** The other computers agents run on. Absent while everything runs on this one. */
function Machines(props: { sessions: AgentSession[]; gap: boolean }) {
  const counts = new Map<string, number>();
  for (const s of props.sessions) counts.set(s.machine ?? "", (counts.get(s.machine ?? "") ?? 0) + 1);
  if ([...counts.keys()].every((name) => name === "")) return null;
  const names = [...counts.keys()].sort((a, b) => (a === "" ? -1 : b === "" ? 1 : a.localeCompare(b)));
  return (
    <>
      <div class="lbl" style={`margin:${props.gap ? "34px" : "0"} 0 12px`}>
        Machines
      </div>
      {names.map((name) => (
        <div class="hk" style="padding:11px 0">
          <Dot style="margin:0 5px 0 6px" />
          <div style="flex:1;color:var(--txt)">{name === "" ? "This computer" : name}</div>
          <span class="mono dim">
            {counts.get(name)} session{counts.get(name) === 1 ? "" : "s"}
          </span>
        </div>
      ))}
      <div class="hr" />
    </>
  );
}
