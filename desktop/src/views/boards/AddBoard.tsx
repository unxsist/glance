// Adding a board, the three ways there are; and a board paired over Wi-Fi
// that is away, with what is known about it.

import type { Polled } from "../../app/poll";
import { go } from "../../app/route";
import { send } from "../../app/session";
import type { Wireless, WirelessBoard } from "../../engine/extras";
import type { EngineState } from "../../engine/protocol";
import { BoardPicture, Dot, Icon, TextLink } from "../parts";
import { HostFacts, WifiActions, WifiFacts } from "./Wireless";

export function AddBoard(props: { state: EngineState; wifi: Polled<Wireless>; onSetUp: (board: string) => void; onVirtual: () => void }) {
  const state = props.state;
  const usb = state.boards.filter((b) => b.transport === "usb" && b.status === "live");
  // Something that looks like a board is plugged in, but no board answers on it.
  const silent = state.ports.find((p) => p.likely && !state.boards.some((b) => b.path === p.path));
  return (
    <div class="card cut addpanel wide" data-panel="add">
      <h2>Add a board</h2>
      <p class="dim" style="margin-top:6px">However it is connected, it shows up in the row above, with its live picture.</p>
      <div class="ways">
        <div class="way">
          <Icon name="usb" size={24} />
          <b>Over USB</b>
          {state.serial ? <p>Plug it in. It shows up by itself a few seconds later.</p> : <p>This engine does not look for boards on USB.</p>}
          {silent ? (
            <p class="warn">
              {`Something on ${silent.path} looks like a board without Glance on it. `}
              <TextLink onClick={() => go("flash")}>Put Glance on it</TextLink>
            </p>
          ) : (
            <p class="dim">
              A new board needs Glance on it first: <TextLink onClick={() => go("flash")}>Flash</TextLink> does that in a minute.
            </p>
          )}
        </div>
        <div class="way">
          <Icon name="network" size={24} />
          <b>On Wi-Fi</b>
          <p>Plug it in once and give it your network. After that it finds this computer by itself, anywhere on the network.</p>
          {usb.length > 0 ? (
            <div class="set" style="gap:8px;flex-wrap:wrap;margin-top:12px">
              {usb.map((b) => (
                <button class="btn sm" data-action="add-wifi" data-board={b.id} onClick={() => props.onSetUp(b.id)}>
                  {`Set up ${b.name}`}
                </button>
              ))}
            </div>
          ) : (
            <p class="dim">No board is plugged in by USB now.</p>
          )}
          {props.wifi.data ? <HostFacts wifi={props.wifi.data} /> : null}
        </div>
        <div class="way">
          <Icon name="monitor" size={24} />
          <b>Virtual</b>
          <p>A board that lives in this computer, for trying pages, the deck and the wall without one on the desk.</p>
          <button class="btn sm" style="margin-top:12px" data-action="add-virtual" onClick={() => void send({ op: "addBoard" }).then((ok) => ok && props.onVirtual())}>
            Open a virtual one
          </button>
        </div>
      </div>
    </div>
  );
}

export function AwayBoard(props: { wifi: WirelessBoard; polled: Polled<Wireless> }) {
  const w = props.wifi;
  return (
    <div class="studio wide" data-away={w.id}>
      <div class="bstage">
        <div class="bpic">
          <BoardPicture status="unplugged" />
        </div>
        <p class="bhint dim">{`${w.name} is not on the network now. It comes back here by itself once it is.`}</p>
      </div>
      <aside class="card cut binsp">
        <div class="bname">
          <input value={w.name} disabled aria-label="Name" />
        </div>
        <div class="st">
          <Dot tone="off" />
          Away
        </div>
        <section>
          <h3 class="lbl">Wi-Fi</h3>
          <WifiFacts wifi={w} />
          <WifiActions wifi={w} onChange={props.polled.reload} />
          <p class="inote" style="margin-top:12px">Unpair a board that is lost: it can no longer connect to this computer, and its key is gone from here.</p>
        </section>
      </aside>
    </div>
  );
}
