// Nothing is connected: one next step and nothing else. No rail, because
// there is nothing yet to go to.

import { sampleScreenURL } from "../app/sample";
import { host } from "../app/host";
import { useArrival } from "../app/motion";
import { engine, send } from "../app/session";
import { Brand } from "./Shell";
import { BoardPicture, Dot } from "./parts";

const FLASHER = "https://unxsist.github.io/glance/flash/";

export function FirstRun(props: { rail?: boolean }) {
  const state = engine.value;
  const stage = useArrival<HTMLDivElement>("first");
  if (!state) return null;
  // A device that looks like a board is plugged in, yet no board answered on it.
  const silent = state.ports.find((p) => p.likely);
  return (
    <>
      {props.rail ? null : <Brand style="position:absolute;left:34px;top:28px;display:flex;align-items:center;gap:11px" />}
      <div class="frstage" style="position:absolute;left:0;right:0;display:flex;flex-direction:column;align-items:center" ref={stage}>
        <div style="position:relative">
          <div style="position:absolute;left:-90px;right:-90px;top:60px;bottom:-50px;background:radial-gradient(closest-side,rgba(var(--p-acc-rgb),.13),transparent)" />
          <BoardPicture width={440} src={sampleScreenURL("boot") ?? undefined} style="filter:drop-shadow(0 26px 30px rgba(0,0,0,.6))" pictureStyle="opacity:.6" />
        </div>
        {silent ? (
          <>
            <h1 style="margin-top:50px;font-size:27px">This board needs Glance on it</h1>
            <p style="font-size:16px;color:var(--p-soft);margin-top:14px;width:470px;text-align:center">
              Something is plugged in on {silent.path}, but it does not answer as a Glance board. A new board needs the Glance firmware once.
            </p>
            <button class="btn pri" style="margin-top:30px" onClick={() => host.openExternal(FLASHER)}>
              Open the flasher in your browser
            </button>
            <p style="font-size:13.5px;color:var(--dim);margin-top:14px">It shows up here as soon as it answers.</p>
          </>
        ) : (
          <>
            <h1 style="margin-top:50px;font-size:27px">Plug in a board</h1>
            <p style="font-size:16px;color:var(--p-soft);margin-top:14px;width:470px;text-align:center">
              Connect a Glance board with a USB cable that carries data. It shows up here by itself.
            </p>
            <div class="pill" style="margin-top:30px">
              <Dot style="box-shadow:0 0 0 4px rgba(var(--p-acc-rgb),.16)" tone={state.serial ? undefined : "off"} ping={state.serial} />
              {state.serial ? "Looking for boards on USB" : "This engine does not look for boards on USB"}
            </div>
            {state.serial ? <p style="font-size:13.5px;color:var(--dim);margin-top:14px">A new board gets its firmware here as soon as it is plugged in.</p> : null}
          </>
        )}
      </div>
      <div style="position:absolute;left:0;right:0;bottom:34px;text-align:center;color:var(--faint);font-size:13.5px">
        No board to hand?{" "}
        <button class="lnk" style="margin-left:4px" data-action="add-virtual" onClick={() => void send({ op: "addBoard" })}>
          Open a virtual one
        </button>
      </div>
    </>
  );
}
