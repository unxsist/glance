// The window once an engine answers: the rail on the left, a view on the
// right. With no board at all there is no rail, only the one next step.

import emblem from "../assets/img/art/b/emblem-accent.png";
import { useArrival, useMarker, useTick } from "../app/motion";
import { go, places, view } from "../app/route";
import { engine, info, leave, mode, sampleChosen, status, waitingCount } from "../app/session";
import { boardsFoot } from "../app/words";
import { Agents } from "./Agents";
import { Boards } from "./Boards";
import { Deck } from "./Deck";
import { FirstRun } from "./FirstRun";
import { Flash } from "./Flash";
import { Settings } from "./Settings";
import { Dot, Icon } from "./parts";
import { NotYet } from "./NotYet";

export function Brand(props: { style?: string }) {
  return (
    <div class="brand" style={props.style}>
      <img src={emblem} alt="" style={props.style ? "width:30px" : undefined} />
      <b>GLANCE</b>
    </div>
  );
}

export function Shell() {
  const state = engine.value;
  // The sample engine shows every place the mock-ups draw; a real one only what exists.
  const shown = places.filter((p) => p.built || mode.value === "sample");
  const current = shown.find((p) => p.id === view.value) ?? shown[0]!;
  const empty = !state || (state.boards.length === 0 && state.agents.list.length === 0);
  const rail = useMarker<HTMLElement>(current.id);
  const main = useArrival<HTMLDivElement>(current.id);
  const count = useTick<HTMLSpanElement>(waitingCount.value);
  const foot = useTick<HTMLElement>(state ? boardsFoot(state) : "");
  if (!state) return null;
  return (
    <div class="B">
      {empty ? (
        <FirstRun />
      ) : (
        <>
          <div class="side">
            <Brand />
            <nav class="nav" ref={rail}>
              {shown.map((place) => (
                <>
                  {place.gap ? <div style="height:18px" /> : null}
                  <a class={place.id === current.id ? "on" : ""} href={`#/${place.id}`} onClick={() => go(place.id)} data-place={place.id}>
                    <Icon name={place.icon} />
                    {place.name}
                    {place.id === "agents" && waitingCount.value > 0 ? (
                      <span class="n">
                        <Dot tone="att" ping />
                        <span ref={count}>{waitingCount.value}</span>
                      </span>
                    ) : null}
                  </a>
                </>
              ))}
            </nav>
            <div class="foot">
              <Dot tone={state.boards.some((b) => b.status === "live") ? undefined : "off"} />
              <b ref={foot} style="font-weight:inherit">{boardsFoot(state)}</b>
              <span>{info.value?.version ?? ""}</span>
            </div>
          </div>
          <div class="main" ref={main}>{current.id === "boards" ? <Boards /> : current.id === "agents" ? <Agents /> : current.id === "deck" ? <Deck /> : current.id === "flash" ? <Flash /> : current.id === "settings" ? <Settings /> : <NotYet place={current} />}</div>
        </>
      )}
      {mode.value === "sample" && sampleChosen.value ? (
        <div class="notice">
          Sample boards and agents. Nothing here is real.
          <button class="lnk" onClick={leave}>
            Leave the sample
          </button>
        </div>
      ) : mode.value === "remote" ? (
        <div class="notice">
          The engine at {status.value.address?.url.replace(/^https?:\/\//, "")}
          <button class="lnk" onClick={leave}>
            Disconnect
          </button>
        </div>
      ) : null}
      {status.value.phase === "lost" ? (
        <div class="veil">
          <div class="pill">
            <Dot tone="att" />
            Lost the engine. Trying again
          </div>
        </div>
      ) : null}
    </div>
  );
}
