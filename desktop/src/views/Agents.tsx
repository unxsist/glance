// Agents: what needs you first, with its one answer; then what runs.

import { useEffect, useRef, useState } from "preact/hooks";
import { E, T, enter, play, useFlow, useHold, usePulse, useTick } from "../app/motion";
import { engine, lastError, send } from "../app/session";
import { agentsLine, sessionWhere, sessionWho, waitingItems, waitingLine } from "../app/words";
import type { AgentSession, EngineState, Waiting, WaitingPermission } from "../engine/protocol";
import { host } from "../app/host";
import type { AgentHook } from "../engine/protocol";
import { Dot, Icon, TextLink, Tick, waited } from "./parts";

const avatars = import.meta.glob<string>("../assets/img/art/b/avatar-*.png", { eager: true, query: "?url", import: "default" });

export function avatar(session: AgentSession, tone: "accent" | "dim"): string {
  return avatars[`../assets/img/art/b/avatar-${session.avatar}-${tone}.png`] ?? "";
}

type Decision = "once" | "always" | "reject";
type Asked = { session: AgentSession; item: Waiting };

const askedKey = ({ item }: Asked) => `${item.host}/${item.id ?? `${item.session}:${item.kind}`}`;

export function Agents() {
  const state = engine.value;
  const waiting = state ? waitingItems(state) : [];
  // What was just answered here stays a moment, saying so, before it closes.
  const { list, hold, release } = useHold<Asked, Decision>(waiting, askedKey);
  const left = useFlow<HTMLDivElement>();
  const right = useFlow<HTMLDivElement>();
  const [all, setAll] = useState(false);
  // Anything that shows up after the first picture arrived just now.
  const settled = useRef(false);
  useEffect(() => void (settled.current = true), []);
  const line = useTick<HTMLParagraphElement>(state ? agentsLine(state) : "");
  // Which agent programs this computer has is looked for when someone looks here.
  useEffect(() => void send({ op: "hookCheck" }).catch(() => {}), []);
  if (!state) return null;
  const running = state.agents.list.filter((s) => s.waiting.length === 0 && s.status === "running");
  const others = state.agents.list.filter((s) => s.waiting.length === 0 && s.status !== "running");
  const answer = async (asked: Asked, decision: Decision) => {
    const { item } = asked;
    if (item.kind !== "permission" || item.id === null) return;
    const key = askedKey(asked);
    hold(key, decision);
    if (!(await send({ op: "permission", host: item.host, request: item.id, decision }))) release(key);
  };
  const rows = all ? [...running, ...others] : running.slice(0, 3);
  const more = running.length - Math.min(3, running.length);
  const rest = [more > 0 ? `${more} more running` : "", others.length > 0 ? `${others.length} finished` : ""].filter((s) => s !== "");
  return (
    <>
      <div class="th">
        <h1>Agents</h1>
        <p ref={line}>{state.agents.list.length === 0 ? "None reporting yet" : agentsLine(state)}</p>
      </div>
      <div class="cols two">
      <div class="flow" ref={left}>
        {list.length > 0 ? (
          <div class="lbl" style="color:var(--att);margin-bottom:12px" data-flow="needs">
            Needs you
          </div>
        ) : null}
        {list.map((held, index) => (
          <Request key={askedKey(held.item)} asked={held.item} answered={held.mark} first={index === 0} fresh={settled.current} state={state} answer={(decision) => void answer(held.item, decision)} />
        ))}
        {list.length > 0 && lastError.value ? (
          <p class="oops" data-flow="oops">
            {lastError.value}
          </p>
        ) : null}
        {running.length + others.length > 0 ? (
          <div style={`display:flex;justify-content:space-between;margin:${list.length > 0 ? "30px" : "0"} 0 10px`} data-flow="running">
            <span class="lbl">Running</span>
            <Tick class="mono dim" value={running.length} />
          </div>
        ) : null}
        {running.length + others.length > 0
          ? rows.map((s) => (
              <div class="srow" key={`${s.host}/${s.id}`} data-flow={`s:${s.host}/${s.id}`} data-session={s.id}>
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
            ))
          : null}
        {running.length + others.length > 0 && (rest.length > 0 || all) ? (
          <div class="srow" style="color:var(--dim);font-size:13.5px" data-flow="rest">
            {all ? "" : rest.join(", ")}
            <button class="lnk" style="margin-left:auto" onClick={() => setAll(!all)}>
              {all ? "Show fewer" : "Show all"}
            </button>
          </div>
        ) : null}
        {state.agents.list.length === 0 ? (
          <p class="dim" style="width:470px">
            No coding agent is reporting to Glance. Sessions from OpenCode, Claude Code and Codex show up here once they report; glancectl hooks install sets that up.
          </p>
        ) : null}
      </div>
      <div class="flow" ref={right}>
        <Reporting hooks={state.agents.reporting} />
        <Machines sessions={state.agents.list} gap={state.agents.reporting.length > 0} />
      </div>
      </div>
    </>
  );
}

const answeredAs: Record<Decision, string> = { once: "Allowed", always: "Allowed from now on", reject: "Denied" };

/**
 * One thing that waits. Only the first one on the view carries the filled
 * button. Once answered here it says so in the buttons' place until it closes.
 */
function Request(props: { asked: Asked; answered: Decision | null; first: boolean; fresh: boolean; state: EngineState; answer: (decision: Decision) => void }) {
  const { first, answered } = props;
  const { session, item } = props.asked;
  // Its edge is struck once when it arrives, and once in the accent when it is allowed.
  const strike = useRef<HTMLElement>(null);
  useEffect(() => {
    if (props.fresh) play(strike.current, [{ opacity: 1, transform: "scaleY(.4)" }, { opacity: 0, transform: "none" }], { duration: T.hold, easing: E.out });
  }, []);
  useEffect(() => {
    if (answered && answered !== "reject") play(strike.current, [{ opacity: 1 }, { opacity: 0 }], { duration: T.slow, easing: E.out });
  }, [answered]);
  // A board that can show the request, for what cannot be answered from here.
  const board = props.state.boards.find((b) => b.status === "live" && b.pages.some((p) => p.id === "cockpit"));
  const show = () => board && void send({ op: "session", board: board.id, host: item.host, session: item.session });
  const edge = answered === "reject" ? "rgba(150,180,210,.3)" : answered ? "var(--acc)" : first ? "var(--att)" : "rgba(240,185,74,.45)";
  return (
    <div
      class={`card${first ? " cut" : ""}${answered ? " done" : ""}`}
      style={`padding:${first ? "20px" : "15px"} 22px;display:flex;gap:15px;border-left:2px solid ${edge}${first ? "" : ";margin-top:10px"}`}
      data-flow={`req:${askedKey(props.asked)}`}
      data-request={item.id ?? ""}
    >
      <i ref={strike} class={`strike${answered ? " ok" : ""}`} />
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
          <Permission session={session} item={item} first={first} answered={answered} answer={props.answer} board={board?.name} show={show} />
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

function Permission(props: { session: AgentSession; item: WaitingPermission; first: boolean; answered: Decision | null; answer: (d: Decision) => void; board?: string; show: () => void }) {
  const { item, first, answered, answer } = props;
  const can = (decision: Decision) => item.answers.includes(decision);
  const said = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (answered) enter(said.current);
  }, [answered]);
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
      {answered ? (
        <div ref={said} class={`answered${answered === "reject" ? " no" : ""}`} data-answered={answered}>
          <Icon name={answered === "reject" ? "deny" : "allow"} size={16} />
          {answeredAs[answered]}
        </div>
      ) : item.answers.length > 0 ? (
        <div style="display:flex;align-items:center;gap:10px;margin-top:15px">
          {can("once") ? (
            <button class={`btn${first ? " pri" : ""}`} style="width:112px" data-answer="once" onClick={() => answer("once")}>
              Allow
            </button>
          ) : null}
          {can("reject") ? (
            <button class="btn" style="width:92px" data-answer="reject" onClick={() => answer("reject")}>
              Deny
            </button>
          ) : null}
          {can("always") ? (
            <button class="lnk" style="margin-left:12px" data-answer="always" title={item.patterns.join(", ")} onClick={() => answer("always")}>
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
      <div class="lbl" style="margin-bottom:12px" data-flow="reporting">
        Reporting to Glance
      </div>
      {props.hooks.map((hook) => (
        <div class="hk" key={hook.kind} data-flow={`hook:${hook.kind}`} data-hook={hook.kind} data-state={hook.state}>
          <HookLight state={hook.state} />
          <div style="flex:1">
            <b>{hook.name}</b>
            <Tick value={lines[hook.state]} style="display:inline-block" />
          </div>
          {hook.state === "silent" ? (
            <button class="btn sm" disabled={busy === hook.kind} data-action="install-hook" onClick={() => void install(hook.kind)}>
              Install
            </button>
          ) : null}
        </div>
      ))}
      <div class="hr" data-flow="reporting-end" />
    </>
  );
}

/** A tick once the agent reports; it lands when that becomes true. */
function HookLight(props: { state: AgentHook["state"] }) {
  const ref = usePulse<HTMLSpanElement>(props.state, [{ opacity: 0, transform: "scale(.5)" }, { opacity: 1, transform: "none" }], { duration: T.move, easing: E.out });
  return (
    <span ref={ref} style="display:flex">
      {props.state === "silent" ? <Dot tone="off" style="margin:0 5px 0 6px" /> : <Icon name="done" />}
    </span>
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
      <div class="lbl" style={`margin:${props.gap ? "34px" : "0"} 0 12px`} data-flow="machines">
        Machines
      </div>
      {names.map((name) => (
        <div class="hk" style="padding:11px 0" key={name} data-flow={`machine:${name}`}>
          <Dot style="margin:0 5px 0 6px" />
          <div style="flex:1;color:var(--txt)">{name === "" ? "This computer" : name}</div>
          <Tick class="mono dim" value={`${counts.get(name)} session${counts.get(name) === 1 ? "" : "s"}`} />
        </div>
      ))}
      <div class="hr" data-flow="machines-end" />
    </>
  );
}
