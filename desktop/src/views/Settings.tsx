// Settings: what holds for every board (their theme, night), where Glance
// keeps things and whether it starts at login, how agents and scripts reach
// the boards, the screen mirror, and the self-test.

import { signal } from "@preact/signals";
import { useEffect, useRef, useState } from "preact/hooks";
import { host } from "../app/host";
import { mirrorCanvas, shareProblem, shareWay, sharing, startSharing, stopSharing } from "../app/mirror";
import { usePoll } from "../app/poll";
import { art } from "../app/theme";
import { api, call, canRestart, canReveal, engine, findAgain, hello, info, mode, restartEngine, send, status } from "../app/session";
import { type DoctorLine, parseDoctor, parseTools } from "../engine/extras";
import type { Board, EngineState } from "../engine/protocol";
import { BoardPicture, Dot } from "./parts";
import { showOnBoard } from "./Pages";

/** "22:00" from minutes after midnight, and back. */
export function clock(minutes: number): string {
  const m = ((Math.round(minutes) % 1440) + 1440) % 1440;
  return `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
}

export function minutes(text: string): number | null {
  const match = /^(\d{1,2}):(\d{2})$/.exec(text.trim());
  if (!match) return null;
  const h = Number(match[1]);
  const m = Number(match[2]);
  return h < 24 && m < 60 ? h * 60 + m : null;
}

type Tab = "general" | "access" | "mirror" | "doctor";
const tab = signal<Tab>("general");

const lines: Record<Tab, string> = {
  general: "For every board",
  access: "How agents and scripts reach the boards",
  mirror: "A screen or a window of this computer on a board",
  doctor: "What Glance needs, checked here",
};

export function Settings() {
  const state = engine.value;
  if (!state) return null;
  return (
    <>
      <div class="th">
        <h1>Settings</h1>
        <p>{lines[tab.value]}</p>
      </div>
      <div class="wide">
        <div class="tabs" role="tablist">
          {(
            [
              ["general", "General"],
              ["access", "Agent access"],
              ["mirror", "Screen mirror"],
              ["doctor", "Self-test"],
            ] as const
          ).map(([id, name]) => (
            <button class={tab.value === id ? "on" : ""} role="tab" aria-selected={tab.value === id} data-tab={id} onClick={() => (tab.value = id)}>
              {name}
            </button>
          ))}
        </div>
      </div>
      {tab.value === "general" ? (
        <div class="cols two">
          <div>
            <Themes state={state} />
            <Night state={state} />
          </div>
          <div>
            <Startup />
            <Folders state={state} />
            <Access state={state} />
            <About />
          </div>
        </div>
      ) : tab.value === "access" ? (
        <AgentAccess state={state} />
      ) : tab.value === "mirror" ? (
        <Mirror state={state} />
      ) : (
        <SelfTest />
      )}
    </>
  );
}

/** The theme: the colours the boards' screens are drawn in, and this window's. */
function Themes(props: { state: EngineState }) {
  const themes = hello.value?.themes ?? [];
  if (themes.length === 0) return null;
  const current = props.state.settings.theme;
  return (
    <>
      <div class="lbl" style="margin-bottom:12px">
        Colours
      </div>
      <div class="themes" role="radiogroup" aria-label="Colours of the boards and this window">
        {themes.map((theme) => (
          <button
            class={`theme${theme.id === current ? " on" : ""}`}
            role="radio"
            aria-checked={theme.id === current}
            data-theme={theme.id}
            onClick={() => theme.id !== current && void send({ op: "globalTheme", theme: theme.id })}
          >
            <span class="chip" style={`background:${theme.background}`}>
              <i style={`background:${theme.accent}`} />
              <i style={`background:${theme.accent2}`} />
              <i style={`background:${theme.text}`} />
            </span>
            {theme.name}
          </button>
        ))}
      </div>
      <p class="dim" style="font-size:13px;margin-top:10px">
        The boards wear them, and so does this window. A board can keep colours of its own; it is set on the board itself.
      </p>
    </>
  );
}

/** When night is, how dim the boards are then, and which boards dim. */
function Night(props: { state: EngineState }) {
  const { night } = props.state.settings;
  const [held, setHeld] = useState<number | null>(null);
  useEffect(() => {
    if (held === null) return;
    const timer = setTimeout(() => setHeld(null), 900);
    return () => clearTimeout(timer);
  }, [held]);
  const level = Math.round((held ?? night.level) * 100);
  const time = (which: "start" | "end", label: string) => <TimeField label={label} value={night[which]} which={which} />;
  return (
    <>
      <div class="lbl" style="margin:38px 0 14px">
        Night
      </div>
      <div style="display:flex;gap:16px">
        {time("start", "From")}
        {time("end", "Until")}
      </div>
      <div class="set" style="margin-top:22px;justify-content:space-between">
        <span style="color:var(--txt)">As bright as</span>
        <span class="mono" style="color:var(--txt)">{`${level}%`}</span>
      </div>
      <div class="sl" style="margin-top:16px">
        <div class="f" style={`width:${level}%`} />
        <img class="k" style={`left:${level}%`} src={art("knob-dim")} alt="" draggable={false} />
        <input
          type="range"
          min={0}
          max={100}
          value={level}
          aria-label="Brightness at night"
          onInput={(e) => {
            const next = Number(e.currentTarget.value) / 100;
            setHeld(next);
            void send({ op: "night", level: next });
          }}
        />
      </div>
      {props.state.boards.length > 0 ? (
        <>
          <div class="lbl" style="margin:30px 0 4px">
            Boards that dim at night
          </div>
          {props.state.boards.map((board) => (
            <div class="hk" style="padding:11px 0" data-board={board.id}>
              <div style="flex:1;color:var(--txt)">{board.name}</div>
              <button
                class={`tg${board.nightDim ? " on" : ""}`}
                role="switch"
                aria-checked={board.nightDim}
                aria-label={`${board.name} dims at night`}
                onClick={() => void send({ op: "nightDim", board: board.id, on: !board.nightDim })}
              />
            </div>
          ))}
          <div class="hr" />
        </>
      ) : null}
    </>
  );
}

/** A time of day as 24-hour text ("22:00"), sent when it is a time and the field is left. */
function TimeField(props: { label: string; value: number; which: "start" | "end" }) {
  const [text, setText] = useState(clock(props.value));
  useEffect(() => setText(clock(props.value)), [props.value]);
  const bad = minutes(text) === null;
  const commit = () => {
    const m = minutes(text);
    if (m === null) setText(clock(props.value));
    else if (m !== props.value) void send({ op: "night", [props.which]: m });
  };
  return (
    <label class="fld" style="display:block;margin-top:0;flex:1">
      <span class="lbl">{props.label}</span>
      <input
        class={`inp mono${bad ? " bad" : ""}`}
        value={text}
        inputMode="numeric"
        maxLength={5}
        placeholder="22:00"
        spellcheck={false}
        data-field={`night-${props.which}`}
        onInput={(e) => setText(e.currentTarget.value)}
        onBlur={commit}
        onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
      />
    </label>
  );
}

/** Whether Glance starts when the user logs in, in the tray. Only the app can. */
function Startup() {
  const [on, setOn] = useState<boolean | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  useEffect(() => void host.openAtLogin().then(setOn), []);
  if (host.kind !== "app" || on === null) return null;
  const flip = async () => {
    setProblem(null);
    try {
      await host.setOpenAtLogin(!on);
    } catch (error) {
      setProblem(error instanceof Error ? error.message : String(error));
    }
    setOn(await host.openAtLogin());
  };
  return (
    <>
      <div class="lbl" style="margin-bottom:12px">
        Startup
      </div>
      <div class="set">
        <div style="flex:1">
          <div style="color:var(--txt)">Open at login</div>
          <div class="dim" style="font-size:13px">
            Glance starts in the tray when you log in.
          </div>
        </div>
        <button class={`tg${on ? " on" : ""}`} role="switch" aria-checked={on} aria-label="Open at login" data-action="login" onClick={() => void flip()} />
      </div>
      {problem ? <p class="oops">{problem}</p> : null}
      <div class="hr" style="margin:24px 0 30px" />
    </>
  );
}

/** Where pictures, widgets and the config live; chosen with the system's picker when the engine runs here. */
function Folders(props: { state: EngineState }) {
  const folders = props.state.folders;
  const [problem, setProblem] = useState<string | null>(null);
  if (!folders) return null;
  const local = canReveal.value;
  const choose = async (key: "media" | "widgets", title: string, now: string | null) => {
    setProblem(null);
    const picked = await host.chooseFolder(title, now).catch((e: unknown) => (setProblem(String(e)), null));
    if (picked) {
      const reply = await send({ op: "folders", [key]: picked });
      if (!reply) setProblem("The engine kept the folder it had.");
    }
  };
  const reveal = (path: string) => void host.reveal(path).catch((e: unknown) => setProblem(e instanceof Error ? e.message : String(e)));
  const row = (key: "media" | "widgets", name: string, detail: string, path: string | null, fallback: string) => (
    <div class="hk" style="padding:11px 0" data-folder={key}>
      <div style="flex:1;min-width:0">
        <div style="color:var(--txt)">{name}</div>
        <div class="mono dim" style="font-size:12.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap" title={detail}>
          {path ?? fallback}
        </div>
      </div>
      {local ? (
        <>
          <button class="btn sm" data-action={`choose-${key}`} onClick={() => void choose(key, detail, path)}>
            Choose…
          </button>
          {path ? (
            <button class="btn sm" onClick={() => reveal(path)}>
              Open
            </button>
          ) : null}
        </>
      ) : null}
    </div>
  );
  return (
    <>
      <div class="lbl" style="margin-bottom:4px">
        Folders
      </div>
      {row("media", "Media", "Pictures and GIFs for the media page", folders.media, "~/Pictures/Glance (default)")}
      {row("widgets", "Widgets", "Scripts that become pages", folders.widgets, "~/.config/glance/widgets")}
      <div class="hk" style="padding:11px 0">
        <div style="flex:1;min-width:0">
          <div style="color:var(--txt)">Config</div>
          <div class="mono dim" style="font-size:12.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">
            {folders.config}
          </div>
        </div>
        {local ? (
          <button class="btn sm" data-action="show-config" onClick={() => reveal(folders.config)}>
            Show config file
          </button>
        ) : null}
      </div>
      {problem ? <p class="oops">{problem}</p> : null}
      <div class="hr" style="margin:12px 0 30px" />
    </>
  );
}

/** Whether other computers on this network may reach this engine, and on which port. */
function Access(props: { state: EngineState }) {
  const { control } = props.state.settings;
  const remote = mode.value === "remote";
  const [port, setPort] = useState(String(control.port ?? ""));
  const [problem, setProblem] = useState<string | null>(null);
  useEffect(() => setPort(String(control.port ?? "")), [control.port]);
  // The app reaches the engine on that port, so only the app can follow it to a new one.
  const canPort = host.kind === "app" && mode.value === "local";
  const commit = async () => {
    const next = Number(port);
    if (!Number.isInteger(next) || next === control.port) return setPort(String(control.port ?? ""));
    setProblem(null);
    try {
      await call({ op: "control", port: next });
      await findAgain();
    } catch (error) {
      setProblem(error instanceof Error ? error.message : String(error));
      setPort(String(control.port ?? ""));
    }
  };
  return (
    <>
      <div class="lbl" style="margin-bottom:12px">
        Other computers
      </div>
      <div class="set">
        <div style="flex:1">
          <div style="color:var(--txt)">Open to this network</div>
          <div class="dim" style="font-size:13px">
            They still need this computer's token.
          </div>
        </div>
        <button
          class={`tg${control.lan ? " on" : ""}`}
          role="switch"
          aria-checked={control.lan}
          aria-label="Open to this network"
          data-action="lan"
          disabled={remote}
          onClick={() => void send({ op: "control", lan: !control.lan })}
        />
      </div>
      {control.addresses.length > 0 ? (
        <div class="code addr" style="margin-top:14px;font-size:13px;line-height:1.7">
          {control.addresses.map((a) => (
            <div key={a} title={a}>
              {a.replace(/^https?:\/\//, "")}
            </div>
          ))}
        </div>
      ) : null}
      {canPort ? (
        <label class="fld" style="display:flex;align-items:center;gap:14px">
          <span class="lbl" style="margin:0;flex:1">
            Port
          </span>
          <input
            class="inp mono"
            style="width:110px"
            value={port}
            inputMode="numeric"
            maxLength={5}
            data-field="port"
            onInput={(e) => setPort(e.currentTarget.value.replace(/\D/g, ""))}
            onBlur={() => void commit()}
            onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
          />
        </label>
      ) : null}
      {problem ? <p class="oops">{problem}</p> : null}
      {remote ? (
        <p class="dim" style="font-size:13px;margin-top:10px">
          Only the computer the engine runs on can change this.
        </p>
      ) : null}
      <div class="hr" style="margin-top:24px" />
    </>
  );
}

function About() {
  const where = mode.value === "sample" ? "The sample engine" : mode.value === "remote" ? "On another computer" : "On this computer";
  const log = info.value?.log ?? null;
  const [problem, setProblem] = useState<string | null>(null);
  return (
    <>
      <div class="lbl" style="margin:30px 0 4px">
        Glance
      </div>
      <div class="hk" style="padding:11px 0">
        <Dot style="margin:0 5px 0 6px" tone={mode.value === "sample" ? "off" : undefined} />
        <div style="flex:1;color:var(--txt)">{where}</div>
        <span class="mono dim">{info.value?.version ? `version ${info.value.version}` : ""}</span>
      </div>
      {canRestart.value ? (
        <div class="set" style="gap:10px;margin-top:12px">
          {log ? (
            <button class="btn sm" data-action="log" onClick={() => void host.reveal(log).catch((e: unknown) => setProblem(e instanceof Error ? e.message : String(e)))}>
              Show the engine's log
            </button>
          ) : null}
          <button class="btn sm" data-action="restart" onClick={() => void restartEngine()}>
            Restart the engine
          </button>
        </div>
      ) : null}
      {problem ? <p class="oops">{problem}</p> : null}
      <div class="hr" style="margin-top:14px" />
    </>
  );
}

/** Copies `text`, and says so for a moment. */
function Copy(props: { text: string; label?: string }) {
  const [done, setDone] = useState(false);
  useEffect(() => {
    if (!done) return;
    const timer = setTimeout(() => setDone(false), 1500);
    return () => clearTimeout(timer);
  }, [done]);
  return (
    <button class="btn sm" onClick={() => void navigator.clipboard?.writeText(props.text).then(() => setDone(true))}>
      {done ? "Copied" : (props.label ?? "Copy")}
    </button>
  );
}

const snippets = {
  opencode: `{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "glance": {
        "type": "local",
        "command": ["glancectl", "mcp"],
        "timeout": { "execution": 3600000 }
      }
    }
  }
}`,
  opencodeCommand: "opencode mcp add glance --global -- glancectl mcp",
  claude: "claude mcp add --transport stdio --scope user glance -- glancectl mcp",
  codex: `[mcp_servers.glance]
command = "glancectl"
args = ["mcp"]
env_vars = ["GLANCE_HOST", "GLANCE_TOKEN"]
tool_timeout_sec = 3600`,
};

/** Where glancectl and the MCP server find the address and the token, on each system. */
function controlFile(os: string | undefined): string {
  return os === "windows" ? "%LOCALAPPDATA%\\Glance\\control.json" : "~/.config/glance/control.json";
}

/** The control API, the command-line tools, the MCP server and a card to try it with. */
function AgentAccess(props: { state: EngineState }) {
  const { control } = props.state.settings;
  const address = status.value.address;
  const [shown, setShown] = useState(false);
  const [card, setCard] = useState<{ ok: boolean; text: string } | null>(null);
  const port = control.port ?? (address ? Number(new URL(address.url).port) || 47474 : 47474);
  const studio = address ? `${address.url.replace(/\/$/, "")}/studio/#token=${address.token}` : null;
  const test = async () => {
    setCard(null);
    try {
      await api("POST", "/v1/notify", { body: { title: "Hello from the studio", body: "This card came through the control API.", tone: "accent", source: "glance", focus: true } });
      setCard({ ok: true, text: "Sent. It shows on the boards now." });
    } catch (error) {
      setCard({ ok: false, text: error instanceof Error ? error.message : String(error) });
    }
  };
  return (
    <div class="cols two">
      <div>
        <div class="lbl" style="margin-bottom:12px">
          Control API
        </div>
        {control.running ? (
          <>
            <dl class="facts">
              <dt>Address</dt>
              <dd class="mono">{(mode.value === "sample" ? control.addresses[0]?.replace(/\/studio\/?$/, "") : address?.url) ?? "?"}</dd>
              <dt>Listening</dt>
              <dd>{control.lan ? "on every interface (LAN), token required" : "this computer only"}</dd>
            </dl>
            {address && mode.value !== "sample" ? (
              <div class="hk" style="padding:11px 0;margin-top:8px">
                <span class="lbl" style="width:84px;margin:0">
                  Token
                </span>
                <span class="mono" style="flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;color:var(--txt)" data-token>
                  {shown ? address.token : "•".repeat(20)}
                </span>
                <button class="btn sm" data-action="show-token" onClick={() => setShown(!shown)}>
                  {shown ? "Hide" : "Show"}
                </button>
                <Copy text={address.token} />
              </div>
            ) : null}
            {studio && mode.value !== "sample" ? (
              <div class="hk" style="padding:11px 0">
                <span class="lbl" style="width:84px;margin:0">
                  Browser
                </span>
                <span class="dim" style="flex:1;font-size:13px">
                  The same studio as a web page, also for your phone when the network is open.
                </span>
                <button class="btn sm" onClick={() => host.openExternal(studio)}>
                  Open
                </button>
                <Copy text={studio} />
              </div>
            ) : null}
            <p class="dim" style="font-size:13px;margin-top:12px">
              {`glancectl and the MCP server on this computer read the address and token from ${controlFile(info.value?.os)}, so they need no setup.`}
            </p>
          </>
        ) : (
          <p class="oops">It is turned off. Agents cannot reach the boards.</p>
        )}
        <div class="hr" style="margin:24px 0 30px" />
        <Tools />
      </div>
      <div>
        <div class="lbl" style="margin-bottom:12px">
          Give agents the screen (MCP)
        </div>
        <p style="font-size:13.5px;color:var(--p-soft)">Add Glance as an MCP server and agents get glance_notify, glance_ask, glance_draw, glance_image and glance_screenshot.</p>
        {(
          [
            ["OpenCode · ~/.config/opencode/opencode.json", snippets.opencode],
            ["OpenCode · one command", snippets.opencodeCommand],
            ["Claude Code", snippets.claude],
            ["Codex · ~/.codex/config.toml", snippets.codex],
          ] as const
        ).map(([title, text]) => (
          <div style="margin-top:16px" data-snippet={title}>
            <div class="set" style="gap:12px">
              <span class="lbl" style="flex:1;min-width:0;overflow-wrap:anywhere">
                {title}
              </span>
              <Copy text={text} />
            </div>
            <pre class={`code snip${text.includes("\n") ? "" : " one"}`}>{text}</pre>
          </div>
        ))}
        <p class="dim" style="font-size:13px;margin-top:14px">
          {`From another machine, add GLANCE_HOST (this computer's name and port ${port}) and GLANCE_TOKEN to the server's environment, and open this computer to the network under General.`}
        </p>
        <div class="hr" style="margin:24px 0 30px" />
        <div class="lbl" style="margin-bottom:12px">
          Try it
        </div>
        <p class="dim" style="font-size:13px">With the tools linked, from any terminal:</p>
        <pre class="code" style="margin-top:8px;font-size:12.5px">
          {'glancectl notify "Build passed" "main is green" --tone ok\nglancectl ask "Deploy now?" Yes Later\nglancectl screenshot --out board.png'}
        </pre>
        <div class="set" style="gap:14px;margin-top:14px">
          <button class="btn sm pri" data-action="test-card" disabled={!control.running} onClick={() => void test()}>
            Send a test card
          </button>
          {card ? <span class={card.ok ? "dim" : "warn"} style="font-size:13px">{card.text}</span> : null}
        </div>
      </div>
    </div>
  );
}

/** glancectl and glanced on PATH: linked into a folder, or that folder added to PATH (Windows). */
function Tools() {
  const tools = usePoll(async () => parseTools(await call({ op: "toolsInfo" })), 30000);
  const [said, setSaid] = useState<{ ok: boolean; text: string } | null>(null);
  const t = tools.data;
  const link = async (folder: { path: string; onPath: boolean }) => {
    setSaid(null);
    try {
      await call({ op: "toolsLink", folder: folder.path });
      setSaid({ ok: true, text: `Linked into ${folder.path}.${folder.onPath ? "" : " Add it to your PATH to use the commands."}` });
      tools.reload();
    } catch (error) {
      setSaid({ ok: false, text: error instanceof Error ? error.message : String(error) });
    }
  };
  const glancectl = t?.tools.find((x) => x.name === "glancectl")?.bundled ?? null;
  return (
    <>
      <div class="set" style="justify-content:space-between;margin-bottom:12px">
        <span class="lbl">Command-line tools</span>
        {t && t.tools.length > 0 && t.tools.every((x) => x.same) ? <span class="mono dim">linked</span> : null}
      </div>
      <p style="font-size:13.5px;color:var(--p-soft)">glancectl puts cards, questions and drawings on the boards from any script; glanced runs the engine without the app.</p>
      {(t?.tools ?? []).map((tool) => (
        <div class="hk" style="padding:10px 0" data-tool={tool.name}>
          <Dot tone={tool.same ? undefined : "off"} style="margin:0 5px 0 6px" />
          <span class="mono" style="flex:1;color:var(--txt)">{tool.name}</span>
          <span class="mono dim" style="font-size:12.5px">
            {tool.same && tool.onPath ? `linked · ${tool.onPath.replace(/[\\/][^\\/]+$/, "")}` : tool.bundled ? (tool.onPath ? "another one on PATH" : "not on PATH") : "not bundled"}
          </span>
        </div>
      ))}
      {t?.link ? (
        <>
          <div class="lbl" style="margin:18px 0 4px">
            Link into
          </div>
          {t.folders.map((folder) => (
            <div class="hk" style="padding:10px 0" data-link={folder.path}>
              <span class="mono" style="flex:1;color:var(--txt)">{folder.path}</span>
              <span class="mono dim" style="font-size:12px">{[folder.onPath ? "on PATH" : "not on PATH", folder.writable ? "" : "needs admin"].filter(Boolean).join(" · ")}</span>
              <button class={`btn sm${folder.onPath && folder.writable ? " pri" : ""}`} disabled={!folder.writable} onClick={() => void link(folder)}>
                Link here
              </button>
            </div>
          ))}
          {glancectl ? (
            <>
              <p class="dim" style="font-size:13px;margin-top:12px">Or by hand:</p>
              <pre class="code" style="margin-top:6px;font-size:12.5px">{`ln -sf '${glancectl}' /usr/local/bin/glancectl`}</pre>
            </>
          ) : null}
        </>
      ) : t?.folder ? (
        <p class="dim" style="font-size:13px;margin-top:12px">{`Add ${t.folder} to PATH to use the commands from any terminal.`}</p>
      ) : null}
      {said ? <p class={said.ok ? "dim" : "oops"} style="margin-top:10px;font-size:13px">{said.text}</p> : null}
    </>
  );
}

/** The canvas the shared screen is drawn into, shown as it is sent. */
function Preview() {
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (box.current && mirrorCanvas) box.current.appendChild(mirrorCanvas);
    return () => mirrorCanvas?.remove();
  }, []);
  return <div class="mirrorpre" ref={box} />;
}

/** Shares a screen or a window onto the mirror page, and shows that page on boards. */
function Mirror(props: { state: EngineState }) {
  const mirror = props.state.mirror;
  const share = sharing.value;
  const way = shareWay();
  const live = props.state.boards.filter((b) => b.status === "live");
  const showing = live.filter((b) => b.page === "screen-mirror");
  if (!mirror) return <p class="dim">This engine has no screen mirror page.</p>;
  const set = (change: { look?: "holo" | "colour"; fps?: number }) => void send({ op: "mirror", ...change });
  return (
    <div class="cols two">
      <div>
        <div class="card cut mk" data-panel="mirror">
          <p style="font-size:14px;color:var(--p-soft);white-space:normal">A page that shows a screen or a window of this computer on a board. Share it here: the system asks which.</p>
          <div class="set" style="gap:22px;align-items:flex-start;margin-top:18px">
            <div style="width:280px;flex:none">
              {showing[0] ? <BoardPicture board={showing[0].id} page="screen-mirror" status="live" /> : <Preview />}
            </div>
            <div style="flex:1;min-width:0">
              <div class="lbl">{share ? "Sharing" : "Not sharing"}</div>
              <h4 style="margin-top:6px;white-space:normal">{share ? share.label : "Nothing yet"}</h4>
              {share ? (
                <p class="dim" style="font-size:13px;margin-top:6px">
                  {share.wanted ? `${share.frames} frames sent` : "Waiting until a board shows the mirror page"}
                </p>
              ) : null}
              {share?.error ? <p class="oops">{share.error}</p> : null}
              <div class="set" style="gap:10px;margin-top:14px">
                {share ? (
                  <button class="btn sm warnb" data-action="stop-share" onClick={stopSharing}>
                    Stop sharing
                  </button>
                ) : (
                  <button class="btn sm pri" data-action="share" disabled={way === null} onClick={() => void startSharing()}>
                    Share a screen
                  </button>
                )}
              </div>
            </div>
          </div>
          {shareProblem.value ? <p class="oops">{shareProblem.value}</p> : null}
          {way === null ? (
            <p class="warn" style="margin-top:12px">
              This window cannot share the screen: open the Glance app on this computer to share it.
            </p>
          ) : way === "app" ? (
            <p class="dim" style="font-size:13px;margin-top:12px">
              On macOS Glance shares the main display. macOS asks once for the Screen Recording permission, and applies it after Glance restarts.
            </p>
          ) : null}
          <div class="fld" style="margin-top:22px">
            <span class="lbl">Look</span>
            <div class="seg" role="radiogroup" aria-label="Look">
              {(
                [
                  ["holo", "Holo (light on the link)"],
                  ["colour", "Colour"],
                ] as const
              ).map(([id, name]) => (
                <button class={mirror.look === id ? "on" : ""} role="radio" aria-checked={mirror.look === id} data-look={id} onClick={() => set({ look: id })}>
                  {name}
                </button>
              ))}
            </div>
          </div>
          <div class="fld">
            <span class="lbl">Rate</span>
            <div class="set" style="gap:10px">
              <button class="btn sm" aria-label="Fewer frames a second" disabled={mirror.fps <= 1} onClick={() => set({ fps: mirror.fps - 1 })}>
                −
              </button>
              <span class="mono" style="color:var(--txt);width:110px;text-align:center" data-fps>{`${mirror.fps} per second`}</span>
              <button class="btn sm" aria-label="More frames a second" disabled={mirror.fps >= 10} onClick={() => set({ fps: mirror.fps + 1 })}>
                +
              </button>
            </div>
          </div>
          <p class="dim" style="font-size:13px;margin-top:14px">A colour photo costs about a second on the USB link; holo posterises into the theme's colours and keeps up.</p>
        </div>
      </div>
      <div>
        <div class="lbl" style="margin-bottom:4px">
          On a board
        </div>
        {live.map((board: Board) => (
          <div class="hk" style="padding:11px 0" data-board={board.id}>
            <Dot style="margin:0 5px 0 6px" tone={board.page === "screen-mirror" ? undefined : "off"} />
            <div style="flex:1;color:var(--txt)">{board.name}</div>
            {board.page === "screen-mirror" ? (
              <span class="mono dim">shows it</span>
            ) : (
              <button class="btn sm" data-action="show-mirror" onClick={() => void showOnBoard(board, "screen-mirror")}>
                Show it here
              </button>
            )}
          </div>
        ))}
        {live.length === 0 ? <p class="dim" style="font-size:13px">No board is live.</p> : null}
        <div class="hr" />
        <p class="dim" style="font-size:13px;margin-top:12px">Tapping the board switches between colour and holo. The page stays in the board's list; take it out under Boards, Edit.</p>
      </div>
    </div>
  );
}

const levelWords: Record<DoctorLine["level"], string> = { ok: "fine", info: "noted", warn: "to look at", FAIL: "failing" };

/** The engine's self-test: versions, assets, ports, boards, agents, widgets. */
function SelfTest() {
  const [result, setResult] = useState<DoctorLine[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const run = async () => {
    setBusy(true);
    setProblem(null);
    try {
      setResult(parseDoctor(await call({ op: "doctor" }, 60000)));
    } catch (error) {
      setProblem(error instanceof Error ? error.message : String(error));
    }
    setBusy(false);
  };
  useEffect(() => void run(), []);
  const counts = (result ?? []).reduce<Record<string, number>>((all, l) => ({ ...all, [l.level]: (all[l.level] ?? 0) + 1 }), {});
  const summary = (["FAIL", "warn", "ok", "info"] as const).filter((l) => counts[l]).map((l) => `${counts[l]} ${levelWords[l]}`).join(" · ");
  const report = (result ?? []).map((l) => `${l.level.padEnd(4)}  ${l.area.padEnd(10)}  ${l.text}`).join("\n");
  return (
    <div class="wide">
      <div class="set" style="justify-content:space-between;margin-bottom:14px">
        <span class="mono dim">{busy ? "Checking…" : summary}</span>
        <div class="set" style="gap:10px">
          {result ? <Copy text={report} label="Copy the report" /> : null}
          <button class="btn sm pri" data-action="doctor" disabled={busy} onClick={() => void run()}>
            Run again
          </button>
        </div>
      </div>
      {problem ? <p class="oops">{problem}</p> : null}
      {(result ?? []).map((line) => (
        <div class="hk doc" style="padding:10px 0;align-items:flex-start" data-level={line.level}>
          <Dot tone={line.level === "ok" ? undefined : line.level === "info" ? "off" : "att"} style="margin:6px 5px 0 6px" />
          <span class="mono dim" style="width:96px;flex:none;padding-top:2px">{line.area}</span>
          <span style={`flex:1;font-size:13.5px;color:${line.level === "warn" || line.level === "FAIL" ? "var(--att)" : "var(--txt)"}`}>{line.text}</span>
        </div>
      ))}
      <div class="hr" />
      <p class="dim" style="font-size:13px;margin-top:12px">Something wrong? Copy the report and send it along with what you saw.</p>
    </div>
  );
}
