// Flash: put Glance on a board. Pick the board on USB, stable or preview
// firmware, one confirm; then the engine writes it and says how far it is,
// with the flasher's own lines underneath.

import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { go } from "../app/route";
import { useTick } from "../app/motion";
import { host } from "../app/host";
import { engine, lastError, send } from "../app/session";
import type { Board, EngineState, FlashJob, SerialPortInfo } from "../engine/protocol";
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

type Channel = "stable" | "preview";

export function Flash() {
  const state = engine.value;
  const [port, setPort] = useState<string | null>(null);
  const [channel, setChannel] = useState<Channel>("stable");
  if (!state) return null;
  // Boards on USB first; a device that is not a board is only mentioned.
  const ports = state.ports.filter((p) => p.likely || state.flash.some((f) => f.port === p.path));
  const others = state.ports.filter((p) => !ports.includes(p));
  const chosen = ports.find((p) => p.path === port) ?? ports[0];
  const job = chosen ? state.flash.find((f) => f.port === chosen.path) : undefined;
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
              {state.serial ? "No board is plugged in. Connect one with a USB-C cable that carries data; it shows up here." : "This engine does not look at USB, so it cannot flash a board."}
            </p>
          ) : (
            ports.map((p, index) => <PortItem key={p.path} port={p} board={state.boards.find((b) => b.path === p.path)} on={p === chosen} first={index === 0} pick={() => setPort(p.path)} />)
          )}
          {others.length > 0 ? <p class="dim" style="font-size:13px;margin-top:12px;padding-left:16px">{`Also plugged in, not a Glance board: ${others.map((o) => `${o.path} (${o.bridge || "serial"})`).join(", ")}`}</p> : null}
          <div class="lbl" style="margin:34px 0 12px">
            Firmware
          </div>
          <Channels state={state} channel={channel} pick={setChannel} />
        </div>
        <div>{chosen ? <Job state={state} port={chosen} board={state.boards.find((b) => b.path === chosen.path)} channel={channel} job={job} /> : <Idle />}</div>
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

function Channels(props: { state: EngineState; channel: Channel; pick: (c: Channel) => void }) {
  const firmware = props.state.firmware;
  if (!firmware || (!firmware.stable && !firmware.preview)) {
    return (
      <p class="dim" style="max-width:470px">
        {"This engine was built without firmware images. The web flasher writes the same firmware from a browser: "}
        <TextLink onClick={() => host.openExternal(FLASHER)}>open the web flasher</TextLink>
      </p>
    );
  }
  const option = (id: Channel, title: string, text: string) => {
    const image = firmware[id];
    if (!image) return null;
    const on = props.channel === id;
    return (
      <button class={`opt${on ? " on" : ""}${id === "preview" ? " warn" : ""}`} role="radio" aria-checked={on} data-channel={id} onClick={() => props.pick(id)}>
        <span class="radio" />
        <span style="flex:1;min-width:0">
          <b>{title}</b>
          <span class="mono dim" style="margin-left:10px">
            {image.version ?? ""}
          </span>
          <span class="dim" style="display:block;font-size:13px;margin-top:3px">
            {text}
          </span>
        </span>
      </button>
    );
  };
  return (
    <div role="radiogroup" aria-label="Firmware">
      {option("stable", "Stable", "What most boards run: pages, touch, agents and the deck, over USB.")}
      {option("preview", "Preview", "Adds photos and video, a faster line and Wi-Fi. Not yet run on every board; flash Stable again if it misbehaves.")}
    </div>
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
function Job(props: { state: EngineState; port: SerialPortInfo; board?: Board; channel: Channel; job?: FlashJob }) {
  const { port, board, channel, job } = props;
  const [asking, setAsking] = useState(false);
  const [started, setStarted] = useState<FlashJob | undefined>(undefined);
  useEffect(() => setAsking(false), [port.path, channel]);
  const version = props.state.firmware?.[channel]?.version ?? "";
  const name = board?.name ?? "this board";
  const running = job?.phase === "running";
  const ended = job && !running && job !== started ? job : undefined;
  const start = async () => {
    setAsking(false);
    setStarted(undefined);
    await send({ op: "flash", port: port.path, channel });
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
            <button class="btn pri" style="margin-top:18px" data-action="flash" disabled={!props.state.firmware?.[channel]} onClick={() => setAsking(true)}>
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
