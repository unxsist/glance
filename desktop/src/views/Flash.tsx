// Flash: put Glance on a board. Pick the board on USB, which board it is
// when it cannot say (2.4" or 2.8"), one confirm; then the engine writes it
// and says how far it is, with the flasher's own lines underneath. The
// firmware is one line ("Firmware 0.5.1"); a choice of stable or preview
// shows only while the engine has images in both.

import { signal } from "@preact/signals";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { go } from "../app/route";
import { useTick } from "../app/motion";
import { host } from "../app/host";
import { engine, lastError, send } from "../app/session";
import type { Board, BoardModelInfo, EngineState, FirmwareChannel, FlashJob, SerialPortInfo } from "../engine/protocol";
import { BoardPicture, Icon, TextLink, Tick } from "./parts";

const FLASHER = "https://unxsist.github.io/glance/flash/";

const stages: Record<string, string> = {
  connecting: "Connecting",
  changingBaud: "Connecting",
  erasing: "Erasing",
  writing: "Writing",
  verifying: "Checking",
  resetting: "Restarting",
  done: "Done",
};

type Channel = FirmwareChannel;

/** A port to open Flash on, set by a board that has newer firmware waiting (Boards); taken once. */
export const flashPort = signal<string | null>(null);

export function Flash() {
  const state = engine.value;
  const [port, setPort] = useState<string | null>(() => {
    const asked = flashPort.value;
    flashPort.value = null;
    return asked;
  });
  const [picks, setChannel] = useState<Channel>("stable");
  // Which board each port has, as picked here; a board that runs Glance says it itself.
  const [picked, setPicked] = useState<Record<string, string>>({});
  if (!state) return null;
  // Boards on USB first; a device that is not a board is only mentioned.
  const ports = state.ports.filter((p) => p.likely || state.flash.some((f) => f.port === p.path));
  const others = state.ports.filter((p) => !ports.includes(p));
  const chosen = ports.find((p) => p.path === port) ?? ports[0];
  const job = chosen ? state.flash.find((f) => f.port === chosen.path) : undefined;
  const board = chosen ? state.boards.find((b) => b.path === chosen.path) : undefined;
  const models = state.firmware?.models ?? [];
  const known = board?.firmware?.modelId ?? null;
  // An engine that knows one model (or none, being older) needs no choice.
  const asks = Boolean(chosen) && !known && models.length > 1;
  const model = known ?? (chosen ? picked[chosen.path] : undefined) ?? (models.length === 1 ? models[0]!.id : null);
  // The channel picked while there is a choice, else the only one there is.
  const channels = state.firmware?.channels ?? [];
  const channel: Channel = channels.includes(picks) ? picks : (channels[0] ?? "stable");
  return (
    <>
      <div class="th">
        <h1>Flash</h1>
        <p>Put Glance on a board</p>
      </div>
      <div class="cols two">
        <div>
          <div class="lbl" style="margin-bottom:12px">
            Board on USB
          </div>
          {ports.length === 0 ? (
            <p class="dim" style="max-width:470px" data-ports="none">
              {state.serial ? "No board is plugged in. Connect one with a USB cable that carries data; it shows up here." : "This engine does not look at USB, so it cannot flash a board."}
            </p>
          ) : (
            ports.map((p, index) => <PortItem key={p.path} port={p} board={state.boards.find((b) => b.path === p.path)} on={p === chosen} first={index === 0} pick={() => setPort(p.path)} />)
          )}
          {others.length > 0 ? <p class="dim" style="font-size:13px;margin-top:12px;padding-left:16px">{`Also plugged in, not a Glance board: ${others.map((o) => `${o.path} (${o.bridge || "serial"})`).join(", ")}`}</p> : null}
          {asks && chosen ? (
            <>
              <div class="lbl" style="margin:34px 0 12px">
                Which board
              </div>
              <Models models={models} model={model} pick={(id) => setPicked({ ...picked, [chosen.path]: id })} />
            </>
          ) : null}
          <Channels state={state} channel={channel} model={model} pick={setChannel} />
        </div>
        <div>{chosen ? <Job state={state} port={chosen} board={board} channel={channel} model={model} asks={asks} job={job} /> : <Idle />}</div>
      </div>
    </>
  );
}

/** A device on USB: the board in its bezel, live when Glance runs on it. */
function PortItem(props: { port: SerialPortInfo; board?: Board; on: boolean; first: boolean; pick: () => void }) {
  const { port, board } = props;
  return (
    <button class={`bitem${props.on ? " on" : ""}`} style={props.first ? undefined : "margin-top:6px"} role="radio" aria-checked={props.on} data-port={port.path} onClick={props.pick}>
      <BoardPicture board={board?.id} page={board?.page} status={board ? board.status : "unplugged"} />
      <div>
        <b>{board ? board.name : "A board without Glance"}</b>
        <div class="st">{board?.firmware ? `Glance ${board.firmware.version}` : board ? "Glance" : "Nothing answers yet"}</div>
        <div class="st dim mono" style="margin-top:1px;font-size:12.5px">{`${port.path} · ${port.bridge || "serial"}`}</div>
      </div>
    </button>
  );
}

/** The two boards Glance runs on look alike; the model is printed on the back. */
const modelWords: Record<string, string> = {
  "2432s024": "The smaller one. Its model is printed on the back.",
  "2432s028": "The larger one, often sold as the Cheap Yellow Display. Its model is printed on the back.",
};

function Models(props: { models: BoardModelInfo[]; model: string | null; pick: (id: string) => void }) {
  return (
    <div role="radiogroup" aria-label="Which board">
      {props.models.map((m) => {
        const on = props.model === m.id;
        return (
          <button class={`opt${on ? " on" : ""}`} role="radio" aria-checked={on} data-model={m.id} onClick={() => props.pick(m.id)}>
            <span class="radio" />
            <span style="flex:1;min-width:0">
              <b>{`${m.screen.replace('"', " inch")}`}</b>
              <span class="mono dim" style="margin-left:10px">
                {m.model}
              </span>
              <span class="dim" style="display:block;font-size:13px;margin-top:3px">
                {modelWords[m.id] ?? "Its model is printed on the back."}
              </span>
            </span>
          </button>
        );
      })}
    </div>
  );
}

/** The version a channel has for a board model; the channel's own with an older engine. */
function versionFor(state: EngineState, channel: Channel, model: string | null): { has: boolean; version: string } {
  const image = state.firmware?.[channel];
  if (!image) return { has: false, version: "" };
  if (!model || Object.keys(image.models).length === 0) return { has: true, version: image.version ?? "" };
  const forModel = image.models[model];
  return forModel ? { has: true, version: forModel.version ?? "" } : { has: false, version: "" };
}

/** The firmware: one line when there is one channel, a choice when there are more. */
function Channels(props: { state: EngineState; channel: Channel; model: string | null; pick: (c: Channel) => void }) {
  const firmware = props.state.firmware;
  const label = (
    <div class="lbl" style="margin:34px 0 12px">
      Firmware
    </div>
  );
  if (!firmware || firmware.channels.length === 0) {
    return (
      <>
        {label}
        <p class="dim" style="max-width:470px">
          {"This engine was built without firmware images. The web flasher writes the same firmware from a browser: "}
          <TextLink onClick={() => host.openExternal(FLASHER)}>open the web flasher</TextLink>
        </p>
      </>
    );
  }
  if (firmware.channels.length === 1) {
    const { has, version } = versionFor(props.state, props.channel, props.model);
    return (
      <div style="margin-top:34px;display:flex;align-items:baseline;gap:12px" data-firmware={props.channel}>
        <span class="lbl">Firmware</span>
        {has ? (
          <span class="mono" style="color:var(--txt)">
            {version}
          </span>
        ) : (
          <span class="dim" style="font-size:13px">
            Not in this build for this board.
          </span>
        )}
      </div>
    );
  }
  const option = (id: Channel, title: string, text: string) => {
    if (!firmware.channels.includes(id)) return null;
    const { has, version } = versionFor(props.state, id, props.model);
    const on = props.channel === id;
    return (
      <button class={`opt${on ? " on" : ""}${id === "preview" ? " warn" : ""}`} role="radio" aria-checked={on} disabled={!has} data-channel={id} onClick={() => props.pick(id)}>
        <span class="radio" />
        <span style="flex:1;min-width:0">
          <b>{title}</b>
          <span class="mono dim" style="margin-left:10px">
            {version}
          </span>
          <span class="dim" style="display:block;font-size:13px;margin-top:3px">
            {has ? text : "Not in this build for this board."}
          </span>
        </span>
      </button>
    );
  };
  return (
    <>
      {label}
      <div role="radiogroup" aria-label="Firmware">
        {option("stable", "Stable", "What most boards run: pages, touch, agents and the deck, over USB.")}
        {option("preview", "Preview", "The newest firmware, ahead of stable. Flash Stable again if anything is off.")}
      </div>
    </>
  );
}

function Idle() {
  return (
    <div class="card cut" style="padding:24px 26px">
      <h4>Nothing to flash</h4>
      <p class="dim" style="margin-top:6px;font-size:13.5px">
        A board on USB shows up on the left. A board that already runs Glance gets new firmware the same way.
      </p>
    </div>
  );
}

/** The one action, its confirm, and then how far it is. */
function Job(props: { state: EngineState; port: SerialPortInfo; board?: Board; channel: Channel; model: string | null; asks: boolean; job?: FlashJob }) {
  const { port, board, channel, model, job } = props;
  const [asking, setAsking] = useState(false);
  const [started, setStarted] = useState<FlashJob | undefined>(undefined);
  useEffect(() => setAsking(false), [port.path, channel, model]);
  const { has, version } = versionFor(props.state, channel, model);
  const missing = props.asks && !model;
  const name = board?.name ?? "this board";
  const running = job?.phase === "running";
  const ended = job && !running && job !== started ? job : undefined;
  const start = async () => {
    setAsking(false);
    setStarted(undefined);
    await send(model ? { op: "flash", port: port.path, channel, model } : { op: "flash", port: port.path, channel });
  };
  const what = `${channel === "stable" ? "Glance" : "the Glance preview"} ${version}`.trim();
  return (
    <div class={`card cut flashcard${running ? " busy" : ""}`} data-flash={job?.phase ?? "ready"}>
      {running && job ? (
        <Progress job={job} />
      ) : ended?.phase === "done" ? (
        <>
          <div class="flashhead ok">
            <Icon name="allow" size={20} />
            <h4>Done</h4>
          </div>
          <p class="dim" style="margin-top:6px;font-size:13.5px">{`It now runs ${what}. It starts again and shows up under Boards in a few seconds.`}</p>
          <div style="display:flex;gap:18px;align-items:center;margin-top:18px">
            <button class="btn sm" data-action="to-boards" onClick={() => go("boards")}>
              Go to Boards
            </button>
            <button class="lnk" onClick={() => setStarted(ended)}>
              Flash another
            </button>
          </div>
        </>
      ) : ended?.phase === "failed" ? (
        <>
          <div class="flashhead att">
            <Icon name="failed" size={20} />
            <h4>It did not work</h4>
          </div>
          <p class="mono" style="margin-top:8px;font-size:12.5px;color:var(--att);overflow-wrap:anywhere">
            {ended.error ?? ""}
          </p>
          <p class="dim" style="margin-top:10px;font-size:13.5px">
            If it cannot connect: hold BOOT on the board, tap RST, let go of BOOT, and try again.
          </p>
          <button class="btn pri sm" style="margin-top:18px" data-action="flash" onClick={() => void start()}>
            Try again
          </button>
        </>
      ) : (
        <>
          <h4>{`Flash ${what}`}</h4>
          <p class="dim" style="margin-top:6px;font-size:13.5px">
            {ended?.phase === "cancelled"
              ? `Stopped. ${name.charAt(0).toUpperCase()}${name.slice(1)} waits in its bootloader until it is flashed again or reset.`
              : missing
                ? "Which board is it? Pick it on the left first: the two take different firmware."
                : `Everything on ${name} is replaced. It takes about a minute; keep it plugged in.`}
          </p>
          {asking ? (
            <div class="confirm" style="display:flex;gap:16px;align-items:center;margin-top:18px">
              <button class={`btn ${channel === "preview" ? "warnb" : "pri"}`} data-action="flash-confirm" onClick={() => void start()}>
                Erase and flash
              </button>
              <button class="lnk" style="color:var(--dim)" onClick={() => setAsking(false)}>
                Cancel
              </button>
            </div>
          ) : (
            <button class="btn pri" style="margin-top:18px" data-action="flash" disabled={!has || missing} onClick={() => setAsking(true)}>
              Flash
            </button>
          )}
        </>
      )}
      {lastError.value ? <p class="oops">{lastError.value}</p> : null}
      {job && job.log.length > 0 && job !== started ? <Log lines={job.log} /> : null}
    </div>
  );
}

function Progress(props: { job: FlashJob }) {
  const { job } = props;
  const stage = stages[job.stage] ?? job.stage;
  const percent = Math.round(job.fraction * 100);
  const counting = job.stage === "writing" || job.stage === "verifying";
  const head = useTick<HTMLHeadingElement>(stage);
  return (
    <>
      <div style="display:flex;justify-content:space-between;align-items:baseline">
        <h4 ref={head}>{stage}</h4>
        <Tick class="mono" style="font-size:22px;color:var(--txt)" value={counting ? `${percent}%` : ""} />
      </div>
      <div class={`track${counting ? "" : " waiting"}`} role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={counting ? percent : undefined} aria-label={stage}>
        <i style={`transform:scaleX(${counting ? job.fraction : 1})`} />
      </div>
      <div style="display:flex;justify-content:space-between;margin-top:14px">
        <span class="dim" style="font-size:13px">
          Keep it plugged in.
        </span>
        <button class="lnk" style="color:var(--dim)" data-action="flash-cancel" onClick={() => void send({ op: "flashCancel", port: job.port })}>
          Stop
        </button>
      </div>
    </>
  );
}

/** The flasher's own lines, newest at the bottom. */
function Log(props: { lines: string[] }) {
  const ref = useRef<HTMLDivElement>(null);
  // Before paint, so a log that comes up (the job ended) already shows its end.
  const shown = props.lines.slice(-40);
  useLayoutEffect(() => {
    if (ref.current) ref.current.scrollTop = ref.current.scrollHeight;
  }, [shown.length, shown.at(-1)]);
  return (
    <div class="code flashlog" ref={ref} aria-label="What the flasher says">
      {shown.join("\n")}
    </div>
  );
}
