// Settings: what holds for every board (their theme, night), whether other
// computers may reach this engine, and what is running.

import { useEffect, useState } from "preact/hooks";
import knob from "../assets/img/art/b/knob-dim.png";
import { engine, hello, info, mode, send } from "../app/session";
import type { EngineState } from "../engine/protocol";
import { Dot } from "./parts";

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

export function Settings() {
  const state = engine.value;
  if (!state) return null;
  return (
    <>
      <div class="th">
        <h1>Settings</h1>
        <p>For every board</p>
      </div>
      <div class="cols two">
        <div>
          <Themes state={state} />
          <Night state={state} />
        </div>
        <div>
          <Access state={state} />
          <About />
        </div>
      </div>
    </>
  );
}

/** The boards' theme: the colours their screens are drawn in. */
function Themes(props: { state: EngineState }) {
  const themes = hello.value?.themes ?? [];
  if (themes.length === 0) return null;
  const current = props.state.settings.theme;
  return (
    <>
      <div class="lbl" style="margin-bottom:12px">
        The boards' colours
      </div>
      <div class="themes" role="radiogroup" aria-label="The boards' colours">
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
        A board can keep colours of its own; it is set on the board itself.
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
        <img class="k" style={`left:${level}%`} src={knob} alt="" draggable={false} />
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

/** Whether other computers on this network may reach this engine. */
function Access(props: { state: EngineState }) {
  const { control } = props.state.settings;
  const remote = mode.value === "remote";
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
      <div class="hr" />
    </>
  );
}
