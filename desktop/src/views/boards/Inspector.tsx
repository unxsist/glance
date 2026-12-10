// Everything about one board beside it, nothing folded away: its name, how it
// looks and lights up, how it is connected (Wi-Fi included), and the board
// itself with its firmware.

import { signal } from "@preact/signals";
import { useEffect, useState } from "preact/hooks";
import type { Polled } from "../../app/poll";
import { go } from "../../app/route";
import { hello, send } from "../../app/session";
import { art } from "../../app/theme";
import { boardLine } from "../../app/words";
import type { Wireless } from "../../engine/extras";
import type { Board, EngineState } from "../../engine/protocol";
import { flashPort } from "../Flash";
import { Icon, StatusDot, Tick } from "../parts";
import { firmwareUpdate } from "./order";
import { NoWifiFirmware, SignalBars, WifiActions, WifiFacts, WifiSetUp, signalWords } from "./Wireless";

/** The board whose Wi-Fi set-up is open, when "Add a board" asked for it. */
export const settingUp = signal<string | null>(null);

export function Inspector(props: { board: Board; state: EngineState; wifi: Polled<Wireless> }) {
  const b = props.board;
  const line = boardLine(b);
  return (
    <aside class="card cut binsp" data-inspector={b.id} aria-label={`${b.name}'s settings`}>
      <NameField board={b} />
      <div class="st">
        <StatusDot status={b.status} />
        <Tick value={line} />
        {b.firmware?.screen ? <span class="mono dim" style="margin-left:auto">{`${b.firmware.screen} board`}</span> : null}
      </div>
      <section>
        <h3 class="lbl">Display</h3>
        <Brightness board={b} />
        <Row label="Upside down" detail="Turns the picture 180°">
          <Switch label="Upside down" on={b.flipped} action="flip" onChange={(on) => void send({ op: "flipped", board: b.id, on })} />
        </Row>
        <Colours board={b} />
      </section>
      <section>
        <h3 class="lbl">Light</h3>
        {b.transport !== "virtual" ? (
          <Row label="Follow the room's light" detail={b.light !== null ? `Its light sensor reads ${b.light} now` : "From its light sensor"}>
            <Switch label="Follow the room's light" on={b.autoDim} action="auto-dim" onChange={(on) => void send({ op: "autoDim", board: b.id, on })} />
          </Row>
        ) : null}
        <Row label="Dim at night" detail={nightWords(props.state)}>
          <Switch label="Dim at night" on={b.nightDim} action="night-dim" onChange={(on) => void send({ op: "nightDim", board: b.id, on })} />
        </Row>
        <Row label="Dim while you are away" detail="While this computer is locked or idle">
          <Switch label="Dim while you are away" on={b.awayDim} action="away-dim" onChange={(on) => void send({ op: "awayDim", board: b.id, on })} />
        </Row>
        {b.transport !== "virtual" ? (
          <Row label="LED for what waits" detail="Amber while something waits for you, red after a failed run">
            <Switch label="LED for what waits" on={b.attentionLED} action="led" onChange={(on) => void send({ op: "attentionLED", board: b.id, on })} />
          </Row>
        ) : null}
      </section>
      <section>
        <h3 class="lbl">Connection</h3>
        <Connection board={b} wifi={props.wifi} />
      </section>
      <section>
        <h3 class="lbl">Board</h3>
        <Device board={b} state={props.state} />
      </section>
    </aside>
  );
}

function nightWords(state: EngineState): string {
  const night = state.settings.night;
  const clock = (m: number) => `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
  return `To ${Math.round(night.level * 100)}% from ${clock(night.start)} to ${clock(night.end)}`;
}

/** The name, edited where it stands. */
function NameField(props: { board: Board }) {
  const b = props.board;
  const [name, setName] = useState(b.name);
  useEffect(() => setName(b.name), [b.name]);
  const rename = () => {
    const next = name.trim();
    if (next !== "" && next !== b.name) void send({ op: "rename", board: b.id, name: next });
    else setName(b.name);
  };
  return (
    <label class="bname" title="Rename it">
      <input
        value={name}
        maxLength={40}
        spellcheck={false}
        aria-label="Name"
        data-field="name"
        onInput={(e) => setName(e.currentTarget.value)}
        onBlur={rename}
        onKeyDown={(e) => {
          if (e.key === "Enter") e.currentTarget.blur();
          if (e.key === "Escape") {
            setName(b.name);
            requestAnimationFrame(() => (e.target as HTMLInputElement).blur());
          }
        }}
      />
      <Icon name="edit" size={14} />
    </label>
  );
}

function Row(props: { label: string; detail?: string; children: preact.ComponentChildren }) {
  return (
    <div class="irow">
      <span class="il">
        {props.label}
        {props.detail ? <small>{props.detail}</small> : null}
      </span>
      {props.children}
    </div>
  );
}

function Switch(props: { label: string; on: boolean; action: string; onChange: (on: boolean) => void }) {
  return <button class={`tg${props.on ? " on" : ""}`} role="switch" aria-checked={props.on} aria-label={props.label} data-action={props.action} onClick={() => props.onChange(!props.on)} />;
}

/** The brightness slider. While it is dragged it shows the hand's value, not the engine's echo of an earlier one. */
function Brightness(props: { board: Board }) {
  const board = props.board;
  const [held, setHeld] = useState<number | null>(null);
  useEffect(() => {
    if (held === null) return;
    const timer = setTimeout(() => setHeld(null), 900);
    return () => clearTimeout(timer);
  }, [held]);
  const percent = Math.round((held ?? board.brightness) * 100);
  return (
    <div class="ibright">
      <Icon name="brightness" size={16} />
      <div class="sl">
        <div class="f" style={`width:${percent}%`} />
        <img class="k" style={`left:${percent}%`} src={art("knob-dim")} alt="" draggable={false} />
        <input
          type="range"
          min={0}
          max={100}
          value={percent}
          aria-label="Brightness"
          onInput={(event) => {
            const next = Number(event.currentTarget.value) / 100;
            setHeld(next);
            void send({ op: "brightness", board: board.id, value: next });
          }}
        />
      </div>
      <span class="mono">{`${percent}%`}</span>
    </div>
  );
}

/** Its own colours, or the ones every board has (Settings). */
function Colours(props: { board: Board }) {
  const b = props.board;
  const themes = hello.value?.themes ?? [];
  return (
    <div class="swatches" role="radiogroup" aria-label={`${b.name}'s colours`}>
      <button
        class={`swatch${b.theme === null ? " on" : ""}`}
        role="radio"
        aria-checked={b.theme === null}
        data-swatch=""
        title="The colours every board has unless it has its own, set in Settings"
        onClick={() => b.theme !== null && void send({ op: "theme", board: b.id, theme: null })}
      >
        <span class="chip" style="background:var(--p-bg)">
          <Icon name="link" size={12} />
        </span>
        Global
      </button>
      {themes.map((t) => (
        <button
          class={`swatch${b.theme === t.id ? " on" : ""}`}
          role="radio"
          aria-checked={b.theme === t.id}
          data-swatch={t.id}
          onClick={() => b.theme !== t.id && void send({ op: "theme", board: b.id, theme: t.id })}
        >
          <span class="chip" style={`background:${t.background}`}>
            <i style={`background:${t.accent}`} />
            <i style={`background:${t.accent2}`} />
            <i style={`background:${t.text}`} />
          </span>
          {t.name}
        </button>
      ))}
    </div>
  );
}

/** USB, Wi-Fi or neither, and Wi-Fi set up from here. */
function Connection(props: { board: Board; wifi: Polled<Wireless> }) {
  const b = props.board;
  const w = props.wifi.data?.boards.find((x) => x.id === b.id) ?? null;
  const [setUp, setSetUp] = useState(settingUp.value === b.id);
  useEffect(() => {
    if (settingUp.value === b.id) settingUp.value = null;
  }, []);
  const trouble = b.link.errors + b.link.timeouts;
  if (b.transport === "virtual") {
    return <p class="inote">It lives in this computer: no cable, no network.</p>;
  }
  if (b.transport === "wifi") {
    const rssi = w?.status?.rssi ?? null;
    return (
      <>
        <div class="ilink">
          <SignalBars rssi={b.status === "live" ? rssi : null} />
          <span>
            <b>Wi-Fi</b>
            <small>{b.status === "live" ? (rssi !== null ? signalWords(rssi) : "connected") : "not on the network now"}</small>
          </span>
        </div>
        {w ? <WifiFacts wifi={w} /> : null}
        {w ? <WifiActions wifi={w} onChange={props.wifi.reload} /> : null}
      </>
    );
  }
  return (
    <>
      <div class="ilink">
        <Icon name="usb" size={16} />
        <span>
          <b>USB</b>
          <small class="mono">{[b.path, b.link.rate].filter(Boolean).join(" · ")}</small>
        </span>
        <span class={`mono${trouble > 0 ? " att" : " dim"}`} style="margin-left:auto">
          {trouble > 0 ? `${trouble} hiccup${trouble === 1 ? "" : "s"}` : "no trouble"}
        </span>
      </div>
      <div class="ilink">
        <SignalBars rssi={null} />
        <span>
          <b>Wi-Fi</b>
          <small>{w?.status?.configured ? `Waits on ${w.status.ssid || "its network"} for when it is unplugged` : "Not set up"}</small>
        </span>
        {!setUp && w && w.firmwareSupportsWireless ? (
          <button class="lnk" style="margin-left:auto" data-action="wifi-setup" onClick={() => setSetUp(true)}>
            {w.status?.configured ? "Change" : "Set up"}
          </button>
        ) : null}
      </div>
      {w && !w.firmwareSupportsWireless ? <NoWifiFirmware /> : null}
      {setUp && w?.firmwareSupportsWireless ? <WifiSetUp board={b} onDone={props.wifi.reload} onCancel={() => setSetUp(false)} /> : null}
      {w?.status?.configured && !setUp ? <WifiActions wifi={w} onChange={props.wifi.reload} /> : null}
    </>
  );
}

/** The board itself: firmware, model, its id; a virtual one's button, and taking it away. */
function Device(props: { board: Board; state: EngineState }) {
  const b = props.board;
  const update = firmwareUpdate(b, props.state.firmware);
  const facts: [string, string][] = [];
  if (b.firmware) {
    if (b.firmware.model) facts.push(["Model", b.firmware.model]);
    const panel = [b.firmware.panel, b.firmware.touch].filter((s) => s !== "").join(", ");
    if (panel) facts.push(["Panel", panel]);
  }
  facts.push(["Frames", `${b.link.fps.toFixed(1)} a second`]);
  facts.push(["Data", `${Math.round(b.link.bps / 1000)} kB a second`]);
  facts.push(["Board id", b.id]);
  return (
    <>
      {b.firmware ? (
        <div class="ilink">
          <Icon name={update ? "bolt" : "done"} size={16} />
          <span>
            <b>{`Glance ${b.firmware.version}`}</b>
            <small>{update ? (b.transport === "usb" ? `Firmware ${update} is ready for it` : `Firmware ${update} is ready: plug it in by USB to put it on`) : "The newest firmware there is"}</small>
          </span>
          {update && b.transport === "usb" ? (
            <button
              class="btn pri sm"
              style="margin-left:auto"
              data-action="update-firmware"
              onClick={() => {
                flashPort.value = b.path;
                go("flash");
              }}
            >
              Update
            </button>
          ) : null}
        </div>
      ) : null}
      <dl class="facts" style="margin-top:10px">
        {facts.map(([label, value]) => (
          <>
            <dt class="lbl">{label}</dt>
            <dd class="mono">{value}</dd>
          </>
        ))}
      </dl>
      {b.transport === "virtual" ? (
        <>
          <div class="irow" style="margin-top:8px">
            <span class="il">
              BOOT button
              <small>A press shows the next page; holding it turns the picture</small>
            </span>
            <span class="set" style="gap:6px">
              <button class="btn sm" onClick={() => void send({ op: "button", board: b.id })}>
                Press
              </button>
              <button class="btn sm" onClick={() => void send({ op: "button", board: b.id, long: true })}>
                Hold
              </button>
            </span>
          </div>
          <button class="lnk dimmer" style="margin-top:14px" data-action="remove" onClick={() => void send({ op: "removeBoard", board: b.id })}>
            Remove this virtual board
          </button>
        </>
      ) : null}
    </>
  );
}
