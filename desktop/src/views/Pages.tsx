// Pages: what the boards can show beyond the pages that come with Glance.
// Make a page: describe it, a coding agent on this computer writes it,
// Glance checks it, and nothing runs until the code is read and installed.
// Widgets: the scripts in the widget folder, each a page. The default list:
// the pages a board without a list of its own goes through.
//
// An engine that runs no widgets (on Windows, until it has a sandbox) says
// why, and that sentence is shown here as it is; the tabs stay.

import { signal } from "@preact/signals";
import { useEffect, useState } from "preact/hooks";
import { enter } from "../app/motion";
import { usePoll } from "../app/poll";
import { host } from "../app/host";
import { api, apiPicture, call, canReveal, engine, send } from "../app/session";
import { type MadePage, type MakeJob, type MakeOverview, type WidgetsInfo, jobFacts, parseJob, parseMake, parseWidgetsInfo } from "../engine/extras";
import type { Board, EngineState, Widget } from "../engine/protocol";
import { PageList } from "./BoardExtras";
import { BoardPicture, Dot, Icon, TextLink } from "./parts";

type Tab = "make" | "widgets" | "default";

const tab = signal<Tab>("make");

/** The board a new page goes to and where "Show" shows it: the first one live. */
function targetBoard(state: EngineState): Board | undefined {
  return state.boards.find((b) => b.status === "live");
}

/** Puts a page on a board's list if it is not there, then shows it. */
export async function showOnBoard(board: Board, page: string): Promise<void> {
  if (!board.pages.some((p) => p.id === page)) await send({ op: "pages", board: board.id, pages: [...board.pages.map((p) => p.id), page] });
  await send({ op: "page", board: board.id, page });
}

export function Pages() {
  const state = engine.value;
  const info = usePoll(async () => parseWidgetsInfo(await call({ op: "widgetsInfo" })), 15000);
  if (!state) return null;
  const refusal = info.data?.refusal ?? null;
  return (
    <>
      <div class="th">
        <h1>Pages</h1>
        <p>{tab.value === "make" ? "Describe a page; your coding agent writes it, Glance checks it, you approve the code" : tab.value === "widgets" ? "Your own pages, as scripts" : "What a board without a list of its own shows"}</p>
      </div>
      <div class="wide">
        <div class="tabs" role="tablist">
          {(
            [
              ["make", "Make a page"],
              ["widgets", "Widgets"],
              ["default", "The default list"],
            ] as const
          ).map(([id, name]) => (
            <button class={tab.value === id ? "on" : ""} role="tab" aria-selected={tab.value === id} data-tab={id} onClick={() => (tab.value = id)}>
              {name}
            </button>
          ))}
        </div>
        {refusal && tab.value !== "default" ? (
          <div class="refusal" role="status" ref={enter}>
            <Icon name="lock" size={20} />
            <p>{refusal}</p>
          </div>
        ) : null}
      </div>
      {tab.value === "make" ? <Make state={state} refusal={refusal} /> : tab.value === "widgets" ? <Widgets state={state} info={info.data} reload={info.reload} /> : <DefaultList state={state} />}
    </>
  );
}

// MARK: Make a page

function Make(props: { state: EngineState; refusal: string | null }) {
  const [fast, setFast] = useState(false);
  const make = usePoll(async () => parseMake(await api("GET", "/v1/make")), fast ? 1000 : 5000, fast);
  const overview = make.data;
  const working = overview?.jobs.some((j) => j.status === "working") ?? false;
  useEffect(() => setFast(working), [working]);
  const [prompt, setPrompt] = useState("");
  const [refine, setRefine] = useState<string | null>(null);
  const jobs = overview?.jobs.filter((j) => j.status !== "discarded" && j.status !== "installed") ?? [];
  return (
    <div class="cols two">
      <div>
        {make.error && !overview ? <p class="oops">{make.error}</p> : null}
        {jobs.map((job) =>
          job.status === "ready" ? (
            <Ready key={job.id} job={job} state={props.state} onDone={make.reload} />
          ) : job.status === "working" ? (
            <Working key={job.id} job={job} onDone={make.reload} />
          ) : (
            <Ended
              key={job.id}
              job={job}
              onRetry={() => {
                setPrompt(job.prompt);
                setRefine(job.refine);
              }}
              onDone={make.reload}
            />
          ),
        )}
        {overview ? (
          <Describe
            overview={overview}
            state={props.state}
            prompt={prompt}
            setPrompt={setPrompt}
            refine={refine}
            setRefine={setRefine}
            busy={working}
            refusal={props.refusal}
            onStarted={make.reload}
          />
        ) : null}
      </div>
      <div>
        {overview ? <WhoWrites overview={overview} /> : null}
        {overview ? (
          <MadePages
            made={overview.made}
            state={props.state}
            onChange={(name) => {
              setRefine(name);
              setPrompt("");
            }}
          />
        ) : null}
      </div>
    </div>
  );
}

function Describe(props: {
  overview: MakeOverview;
  state: EngineState;
  prompt: string;
  setPrompt: (v: string) => void;
  refine: string | null;
  setRefine: (v: string | null) => void;
  busy: boolean;
  refusal: string | null;
  onStarted: () => void;
}) {
  const { overview, refine } = props;
  const installed = overview.agents.filter((a) => a.installed);
  const [agent, setAgent] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [starting, setStarting] = useState(false);
  const chosen = installed.find((a) => a.kind === agent) ?? installed.find((a) => a.kind === overview.agent) ?? installed[0];
  const board = targetBoard(props.state);
  const s = overview.settings;
  const cost =
    chosen?.kind === "claude"
      ? `Costs money: up to $${s.budgetUSD.toFixed(2)} a page (usually a few cents)`
      : chosen?.kind === "codex"
        ? "Uses your Codex allowance: tokens, shown as it goes"
        : "Needs Claude Code or Codex, signed in on this computer";
  const changing = refine ? (overview.made.find((m) => m.name === refine)?.title ?? refine) : null;
  const start = async () => {
    setError(null);
    setStarting(true);
    try {
      await api("POST", "/v1/make", {
        body: { prompt: props.prompt.trim(), ...(refine ? { refine } : {}), ...(chosen ? { agent: chosen.kind } : {}), boards: board ? [board.id] : [], origin: "desktop" },
      });
      props.setPrompt("");
      props.setRefine(null);
      props.onStarted();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setStarting(false);
    }
  };
  return (
    <div class="card cut mk" data-panel="describe">
      <div class="set" style="justify-content:space-between">
        <span class="lbl">{changing ? "Change a page" : "Describe a page"}</span>
        {changing ? (
          <span class="set" style="gap:14px">
            <span class="dim" style="font-size:13px">{`Changing ${changing}`}</span>
            <TextLink onClick={() => props.setRefine(null)}>Make a new one instead</TextLink>
          </span>
        ) : null}
      </div>
      <textarea
        class="inp area"
        rows={3}
        maxLength={2000}
        placeholder={changing ? "bigger text, and amber when it gets busy" : "my open pull requests and whether their checks pass"}
        value={props.prompt}
        data-field="prompt"
        onInput={(e) => props.setPrompt(e.currentTarget.value)}
        onKeyDown={(e) => {
          if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) void start();
        }}
      />
      <div class="set" style="gap:14px;margin-top:14px">
        <span class="lbl">Agent</span>
        <div class="seg" role="radiogroup" aria-label="Agent">
          {overview.agents.map((a) => (
            <button
              class={chosen?.kind === a.kind ? "on" : ""}
              role="radio"
              aria-checked={chosen?.kind === a.kind}
              disabled={!a.installed}
              title={a.installed ? (a.path ?? "") : `${a.name} is not installed`}
              onClick={() => setAgent(a.kind)}
            >
              {`${a.name}${a.version ? ` ${a.version}` : ""}`}
            </button>
          ))}
        </div>
      </div>
      <div class="cost">
        <Icon name="cost" size={20} />
        <div>
          <b>{cost}</b>
          <p>
            {`Your own ${chosen?.name ?? "agent"} account pays for it, as if you ran it yourself. At most ${s.maxAttempts} attempts and ${Math.round(s.minutes)} minutes; you can cancel at any time. Nothing it writes runs as a page until you approve the code.`}
          </p>
        </div>
      </div>
      <div class="set" style="gap:14px;margin-top:16px">
        <button
          class="btn pri"
          data-action="make"
          disabled={!!props.refusal || props.busy || starting || !chosen || props.prompt.trim().length < 3 || !overview.canStart}
          onClick={() => void start()}
        >
          {props.busy || starting ? "Making a page…" : changing ? "Change it" : "Make it"}
        </button>
        {board ? <span class="dim" style="font-size:13px">{`Progress shows on ${board.name}.`}</span> : null}
      </div>
      {!overview.canStart ? <p class="warn" style="margin-top:12px">Only the computer the engine runs on may start making pages, unless the engine allows the network in make.json.</p> : null}
      {error && error !== props.refusal ? <p class="oops">{error}</p> : null}
    </div>
  );
}

/** A job's picture in one theme, fetched again when the job's version changes. */
function useJobPicture(job: MakeJob, theme: string, draft: boolean): string | null {
  const [src, setSrc] = useState<string | null>(null);
  const version = draft ? job.hasDraft && job.version : job.version;
  useEffect(() => {
    let alive = true;
    if (draft && !job.hasDraft) return;
    void apiPicture(`/v1/make/jobs/${encodeURIComponent(job.id)}/picture`, draft ? { theme, draft: "1" } : { theme })
      .then((url) => alive && setSrc(url))
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [job.id, version, theme]);
  return src;
}

function stepTone(state: string): "att" | "off" | undefined {
  return state === "failed" ? "att" : state === "pending" ? "off" : undefined;
}

function Working(props: { job: MakeJob; onDone: () => void }) {
  const { job } = props;
  const draft = useJobPicture(job, "neon", true);
  const elapsed = `${Math.floor(job.elapsed / 60)}:${String(Math.round(job.elapsed) % 60).padStart(2, "0")}`;
  const spend = job.costUSD !== null ? `$${job.costUSD.toFixed(3)} so far` : job.tokens ? `${Math.round(job.tokens / 1000)}K tokens` : "no spend reported yet";
  return (
    <div class="card cut mk" data-job={job.id} data-panel="working">
      <div class="set" style="justify-content:space-between">
        <span class="lbl">Being made</span>
        <span class="mono dim">{`${job.agentName} · attempt ${job.attempt} of ${job.maxAttempts}`}</span>
      </div>
      <h4 style="margin-top:10px;white-space:normal">{`“${job.prompt}”`}</h4>
      <div class="set" style="gap:22px;align-items:flex-start;margin-top:16px">
        <div style="flex:1;min-width:0">
          <b class="mkstage">{job.stageLabel}</b>
          <div class="track" style="margin-top:12px">
            <i style={`transform:scaleX(${job.progress})`} />
          </div>
          <div style="margin-top:14px">
            {job.steps.map((step) => (
              <div class="step">
                <Dot tone={stepTone(step.state)} ping={step.state === "active"} />
                <span class={step.state === "pending" ? "dim" : ""}>{step.label}</span>
                {step.detail ? <span class="mono dim">{step.detail}</span> : null}
              </div>
            ))}
          </div>
          <div class="mono dim" style="margin-top:10px">{`${elapsed} · ${spend}`}</div>
        </div>
        {draft ? (
          <div style="width:220px;flex:none">
            <BoardPicture src={draft} />
            <div class="lbl" style="text-align:center;margin-top:6px">
              Latest draft
            </div>
          </div>
        ) : null}
      </div>
      {job.activity.length > 0 ? <div class="code" style="margin-top:16px;font-size:12.5px;line-height:1.6">{job.activity.slice(-6).map((a) => a.text).join("\n")}</div> : null}
      <div class="set" style="gap:14px;margin-top:16px">
        <button class="btn sm warnb" onClick={() => void api("POST", `/v1/make/jobs/${encodeURIComponent(job.id)}/cancel`).finally(props.onDone)}>
          Cancel
        </button>
        <span class="dim" style="font-size:13px">Stops the agent; nothing is installed.</span>
      </div>
    </div>
  );
}

function Ready(props: { job: MakeJob; state: EngineState; onDone: () => void }) {
  const { job } = props;
  const trust = job.trust;
  const [readIt, setReadIt] = useState(false);
  const [showSource, setShowSource] = useState(false);
  const [source, setSource] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const pictures = { Neon: useJobPicture(job, "neon", false), Amber: useJobPicture(job, "amber", false), Matrix: useJobPicture(job, "matrix", false) };
  useEffect(() => {
    if (!showSource || source !== null) return;
    void api("GET", `/v1/make/jobs/${encodeURIComponent(job.id)}/source`)
      .then((s) => setSource(typeof (s as { text?: unknown })?.text === "string" ? (s as { text: string }).text : ""))
      .catch((e: unknown) => setError(e instanceof Error ? e.message : String(e)));
  }, [showSource]);
  const install = async () => {
    if (!trust) return;
    setError(null);
    try {
      const done = parseJob(await api("POST", `/v1/make/jobs/${encodeURIComponent(job.id)}/approve`, { body: { sha256: trust.sha256, acceptRisks: readIt, by: "desktop" } }));
      const board = targetBoard(props.state);
      if (board && done.page) await showOnBoard(board, done.page);
      props.onDone();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };
  return (
    <div class="card cut mk ready" data-job={job.id} data-panel="ready">
      <div class="set" style="justify-content:space-between">
        <span class="lbl" style="color:var(--att)">Ready: look before you install</span>
        <span class="mono dim">{job.name ? `widget:${job.name}` : ""}</span>
      </div>
      <div class="set" style="justify-content:space-between;margin-top:10px">
        <h4 style="font-size:19px">{job.title ?? job.name ?? "A new page"}</h4>
        <span class="mono dim">{jobFacts(job)}</span>
      </div>
      <p class="dim" style="font-size:13.5px;margin-top:4px">{`“${job.prompt}”${job.summary ? ` · ${job.summary}` : ""}`}</p>
      <div class="looks">
        {Object.entries(pictures).map(([name, src]) => (
          <div>
            <BoardPicture src={src ?? undefined} />
            <div class="lbl" style="text-align:center;margin-top:6px">
              {name}
            </div>
          </div>
        ))}
      </div>
      <div class="set" style="gap:24px;align-items:flex-start;margin-top:18px">
        <div style="flex:1;min-width:0">
          <span class="lbl">What the code does</span>
          <ul class="does">
            {(trust?.summary ?? []).map((line) => {
              const careful = line.startsWith("CAREFUL");
              return (
                <li class={careful ? "careful" : ""}>
                  <Icon name={careful ? "needs-you" : "done"} size={14} />
                  {line}
                </li>
              );
            })}
          </ul>
          {job.warnings.length > 0 ? <p class="warn" style="font-size:12.5px;margin-top:8px">{`Check warnings: ${job.warnings.slice(0, 2).join("; ")}`}</p> : null}
        </div>
        <div style="width:250px;flex:none">
          {trust?.needsCare ? (
            <label class="set" style="gap:10px;margin-bottom:12px;color:var(--att);font-size:13px;cursor:pointer">
              <input type="checkbox" checked={readIt} onChange={(e) => setReadIt(e.currentTarget.checked)} />
              I have read the code and accept what it does
            </label>
          ) : null}
          <div class="set" style="gap:10px">
            <button class="btn pri" data-action="install" disabled={!trust || (trust.needsCare && !readIt)} onClick={() => void install()}>
              Install
            </button>
            <button class="btn" data-action="discard" onClick={() => void api("POST", `/v1/make/jobs/${encodeURIComponent(job.id)}/discard`).finally(props.onDone)}>
              Discard
            </button>
          </div>
          <p class="dim" style="font-size:12.5px;margin-top:10px">{`Installing is the approval: this exact code then runs as you, ${trust?.schedule.toLowerCase() || "as a page"}, on every board that shows it.`}</p>
        </div>
      </div>
      <div class="set" style="gap:14px;margin-top:16px">
        <button class="btn sm" data-action="source" onClick={() => setShowSource(!showSource)}>
          {showSource ? "Hide the code" : `Read the code (${trust?.lines ?? 0} lines)`}
        </button>
        {trust?.sha256 ? <span class="mono dim">{`sha256 ${trust.sha256.slice(0, 16)}…`}</span> : null}
      </div>
      {showSource && source !== null ? <pre class="code src">{source}</pre> : null}
      {error ? <p class="oops">{error}</p> : null}
    </div>
  );
}

function Ended(props: { job: MakeJob; onRetry: () => void; onDone: () => void }) {
  const { job } = props;
  return (
    <div class="card cut mk" data-job={job.id} data-panel="ended">
      <span class="lbl" style={job.status === "cancelled" ? undefined : "color:var(--att)"}>
        {job.stageLabel}
      </span>
      <h4 style="margin-top:10px;white-space:normal">{`“${job.prompt}”`}</h4>
      {job.message ? <p style="margin-top:6px;font-size:13.5px">{job.message}</p> : null}
      <div class="set" style="gap:10px;margin-top:14px">
        <button class="btn sm" onClick={props.onRetry}>
          Try again
        </button>
        <button class="btn sm" onClick={() => void api("POST", `/v1/make/jobs/${encodeURIComponent(job.id)}/discard`).finally(props.onDone)}>
          Dismiss
        </button>
      </div>
    </div>
  );
}

function WhoWrites(props: { overview: MakeOverview }) {
  const { overview } = props;
  const s = overview.settings;
  return (
    <>
      <div class="lbl" style="margin-bottom:4px">
        Who writes it
      </div>
      {overview.agents.map((a) => (
        <div class="hk" style="padding:11px 0">
          <Dot tone={a.installed ? undefined : "off"} style="margin:0 3px" />
          <div style="flex:1;color:var(--txt)">{a.name}</div>
          <span class="mono dim">{a.installed ? (a.version ?? "") : "not installed"}</span>
        </div>
      ))}
      <div class="hr" />
      <dl class="facts" style="margin-top:14px">
        <dt class="lbl">Limits</dt>
        <dd>{`$${s.budgetUSD.toFixed(2)}, ${s.maxAttempts} attempts, ${Math.round(s.minutes)} min a page`}</dd>
        <dt class="lbl">Sandbox</dt>
        <dd>{overview.sandbox}</dd>
      </dl>
      <p class="dim" style="font-size:13px;margin-top:12px">
        The agent runs headless in a job folder with your own sign-in; the drafts it previews and Glance's check run in that sandbox. Limits are in make.json next to the config.
      </p>
    </>
  );
}

function MadePages(props: { made: MadePage[]; state: EngineState; onChange: (name: string) => void }) {
  const folder = props.state.folders?.widgets ?? null;
  const board = targetBoard(props.state);
  return (
    <>
      <div class="set" style="justify-content:space-between;margin:34px 0 4px">
        <span class="lbl">Made pages</span>
        <span class="mono dim">{props.made.length}</span>
      </div>
      {props.made.length === 0 ? <p class="dim" style="font-size:13px;margin-top:8px">Pages you make and install appear here, with every request that shaped them.</p> : null}
      {props.made.map((page) => (
        <div class="made" data-made={page.name}>
          <div class="set" style="gap:10px">
            <Icon name="sparkle" size={16} />
            <b>{page.title ?? page.name}</b>
            <span class="mono dim" style="margin-left:auto">{page.page}</span>
          </div>
          {page.requests.slice(-2).map((r) => (
            <p class="dim">{`“${r}”`}</p>
          ))}
          <div class="set" style="gap:8px;margin-top:10px">
            <button class="btn sm" onClick={() => props.onChange(page.name)}>
              Change
            </button>
            <button class="btn sm" disabled={!board} title={board ? `Show it on ${board.name}` : "No board is live"} onClick={() => board && void showOnBoard(board, page.page)}>
              Show
            </button>
            {canReveal.value && folder ? (
              <button class="btn sm" onClick={() => void host.reveal(`${folder}/${page.file}`).catch(() => {})}>
                Reveal
              </button>
            ) : null}
          </div>
        </div>
      ))}
    </>
  );
}

// MARK: Widgets

function widgetState(w: Widget): { label: string; tone: "att" | "off" | undefined; detail: string | null } {
  const next = w.in === null ? null : w.in <= 0 ? "now" : w.in < 60 ? `in ${Math.round(w.in)}s` : `in ${Math.round(w.in / 60)}m`;
  switch (w.state) {
    case "starting":
      return { label: "Starting", tone: "att", detail: null };
    case "running":
      return { label: "Running", tone: undefined, detail: null };
    case "waiting":
      return { label: "Waiting", tone: undefined, detail: next ? `next run ${next}` : null };
    case "failed":
      return { label: "Failed", tone: "att", detail: next ? `retry ${next}` : null };
  }
}

function Widgets(props: { state: EngineState; info: WidgetsInfo | null; reload: () => void }) {
  const { state, info } = props;
  const [message, setMessage] = useState<{ ok: boolean; text: string } | null>(null);
  const board = targetBoard(state);
  const folder = info?.folder || state.folders?.widgets || "";
  const examples = async () => {
    setMessage(null);
    try {
      const r = (await call({ op: "widgetExamples" })) as { installed?: string[]; skipped?: string[] };
      const installed = r.installed ?? [];
      setMessage(installed.length === 0 ? { ok: true, text: `The examples are already there (${(r.skipped ?? []).join(", ")}).` } : { ok: true, text: `Installed ${installed.join(", ")}.` });
      props.reload();
    } catch (e) {
      setMessage({ ok: false, text: e instanceof Error ? e.message : String(e) });
    }
  };
  return (
    <div class="cols two">
      <div>
        {state.widgets.length === 0 && !info?.refusal ? (
          <div class="card cut mk">
            <span class="lbl">No widgets yet</span>
            <p style="margin-top:10px;font-size:14px">
              Every script in the widget folder becomes a page on every board: TypeScript, JavaScript, Python, shell, anything executable. It prints one JSON line per frame. Install the examples to see how.
            </p>
          </div>
        ) : null}
        {state.widgets.map((w) => {
          const s = widgetState(w);
          const showing = state.boards.find((b) => b.page === w.id);
          return (
            <div class={`card wdg${w.state === "failed" ? " bad" : ""}`} data-widget={w.id}>
              <div class="set" style="gap:10px">
                <Icon name="task" size={20} />
                <b>{w.title}</b>
                <span class="mono dim">{w.id}</span>
                <span class="set" style="gap:8px;margin-left:auto;font-size:13px">
                  {showing ? <span class="dim">{`on ${showing.name}`}</span> : null}
                  <Dot tone={s.tone} />
                  <span style={s.tone === "att" ? "color:var(--att)" : "color:var(--txt)"}>{s.label}</span>
                </span>
              </div>
              <div class="mono dim" style="margin:6px 0 0 30px">{w.path}</div>
              <div class="dim" style="margin:2px 0 0 30px;font-size:13px">{`${w.runs} run${w.runs === 1 ? "" : "s"} · ${w.frames} frame${w.frames === 1 ? "" : "s"}${s.detail ? ` · ${s.detail}` : ""}`}</div>
              {w.state === "failed" && w.message ? <p class="warn" style="margin:6px 0 0 30px">{w.message}</p> : null}
              {w.state === "failed" && w.stderr.length > 0 ? <div class="code" style="margin:10px 0 0 30px;font-size:12.5px">{w.stderr.slice(-6).join("\n")}</div> : null}
              <div class="set" style="gap:8px;margin:12px 0 0 30px">
                <button class="btn sm" disabled={!board} onClick={() => board && void showOnBoard(board, w.id)}>
                  Show on a board
                </button>
                {canReveal.value ? (
                  <button class="btn sm" onClick={() => void host.reveal(w.path).catch(() => {})}>
                    Reveal
                  </button>
                ) : null}
              </div>
            </div>
          );
        })}
      </div>
      <div>
        <div class="lbl">Folder</div>
        <div class="code" style="margin-top:10px;font-size:13px">{folder}</div>
        <div class="set" style="gap:8px;margin-top:12px">
          {canReveal.value ? (
            <button class="btn sm" disabled={!!info?.refusal} onClick={() => void host.reveal(folder).catch((e: unknown) => setMessage({ ok: false, text: String(e) }))}>
              Open folder
            </button>
          ) : null}
          <button class="btn sm" data-action="examples" disabled={!info?.examples || !!info?.refusal} onClick={() => void examples()}>
            Install examples
          </button>
        </div>
        {message ? <p style={`margin-top:10px;font-size:13px;color:${message.ok ? "var(--acc)" : "var(--att)"}`}>{message.text}</p> : null}
        <p class="dim" style="font-size:13px;margin-top:10px">
          Saving a script reloads it. Widgets show up on every board; take one off a board under Boards, Edit.
        </p>
        <div class="lbl" style="margin-top:30px">
          Runtimes
        </div>
        {(info?.runtimes ?? []).map((r) => (
          <div class="hk" style="padding:9px 0">
            <Dot tone={r.path ? undefined : "off"} style="margin:0 3px" />
            <span class="mono" style="color:var(--txt);flex:1">{r.name}</span>
            <span class="mono dim" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;direction:rtl">
              <bdi>{r.path ?? "not found"}</bdi>
            </span>
          </div>
        ))}
        <div class="hr" />
        <p class="dim" style="font-size:13px;margin-top:10px">.ts and .js widgets need bun, node (22.6 or later) or deno.</p>
        <div class="lbl" style="margin-top:30px">
          The contract
        </div>
        <pre class="code" style="margin-top:10px;font-size:12.5px">{`#!/bin/sh
# glance: interval=30 title="Uptime"
echo '[{"op":"header","title":"UPTIME"},
  {"op":"text","text":"'"$(uptime)"'",
   "x":12,"y":40,"font":"label"}]'`}</pre>
        <p class="dim" style="font-size:13px;margin-top:10px">Touches arrive on stdin as JSON lines. docs/widgets.md has every draw command.</p>
      </div>
    </div>
  );
}

// MARK: The default list

function DefaultList(props: { state: EngineState }) {
  const { state } = props;
  const ids = state.defaultPages.length > 0 ? state.defaultPages : state.pages.filter((p) => p.source === "catalog").slice(0, 5).map((p) => p.id);
  const own = state.boards.filter((b) => b.customPages);
  return (
    <div class="cols two">
      <div>
        <PageList
          ids={ids}
          all={state.pages}
          onSet={async (pages) => {
            try {
              await call({ op: "defaultPages", pages });
              return null;
            } catch (e) {
              return e instanceof Error ? e.message : String(e);
            }
          }}
        />
      </div>
      <div>
        <p class="dim" style="font-size:13.5px">
          A board without a list of its own goes through these pages, in this order, when it is swiped or its BOOT button is pressed. A board gets a list of its own under Boards, Edit.
        </p>
        {own.length > 0 ? (
          <>
            <div class="lbl" style="margin-top:24px">
              Boards with a list of their own
            </div>
            {own.map((b) => (
              <div class="hk" style="padding:10px 0">
                <div style="flex:1;color:var(--txt)">{b.name}</div>
                <span class="mono dim">{`${b.pages.length} pages`}</span>
                <TextLink class="lnk dimmer" onClick={() => void send({ op: "resetPages", board: b.id })}>
                  Use the default list
                </TextLink>
              </div>
            ))}
          </>
        ) : null}
      </div>
    </div>
  );
}
