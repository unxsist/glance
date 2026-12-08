// Everything before an engine answers, one screen at a time and in plain
// words: starting, not running, no engine in this build, a token that was
// not accepted, an address where nothing answers.

import { useState } from "preact/hooks";
import { info, leave, mode, retryNow, retryWithToken, startEngine, status, useRemote, useSample } from "../app/session";
import { Brand } from "./Shell";
import { Dot } from "./parts";

function Stage(props: { title: string; children?: preact.ComponentChildren }) {
  return (
    <div class="B">
      <Brand style="position:absolute;left:34px;top:28px;display:flex;align-items:center;gap:11px" />
      <div class="stage" data-stage={props.title}>
        <h1 style="font-size:27px">{props.title}</h1>
        {props.children}
      </div>
    </div>
  );
}

function Waiting(props: { text: string }) {
  return (
    <div class="pill" style="margin-top:30px">
      <Dot style="box-shadow:0 0 0 4px rgba(79,216,238,.16)" />
      {props.text}
    </div>
  );
}

const systems: Record<string, string> = { windows: "Windows", macos: "macOS", linux: "Linux", browser: "a browser" };

export function Connect() {
  const phase = status.value.phase;
  const address = status.value.address;
  const where = address?.url.replace(/^https?:\/\//, "") ?? "";

  if (mode.value === "finding") return <Stage title="Starting Glance" />;
  if (mode.value === "starting") {
    return (
      <Stage title="Starting Glance">
        <Waiting text="Starting the engine" />
      </Stage>
    );
  }

  if (mode.value === "none") {
    const found = info.value;
    if (found?.bundled) {
      return (
        <Stage title="The engine is not running">
          <p class="lead">The engine is the part of Glance that talks to your boards and agents. It did not start.</p>
          {found.problem ? <p class="oops">{found.problem}</p> : null}
          <button class="btn pri" style="margin-top:30px" data-action="start" onClick={() => void startEngine()}>
            Start the engine
          </button>
        </Stage>
      );
    }
    return (
      <Stage title="No engine on this computer">
        <p class="lead">
          {found?.os === "browser"
            ? "This page was opened without an engine to talk to."
            : `Glance for ${systems[found?.os ?? ""] ?? "this system"} is the window only for now: the engine that talks to boards and agents runs on macOS and Linux.`}{" "}
          Connect to Glance on another computer, or look around with sample boards.
        </p>
        <RemoteForm />
        <button class="lnk" style="margin-top:22px" data-action="sample" onClick={() => useSample()}>
          Look around with sample boards
        </button>
      </Stage>
    );
  }

  if (phase === "refused") {
    return (
      <Stage title="The engine did not accept the token">
        <p class="lead">
          The engine at {where} is running, but it wants another token. The token is in control.json in the engine's config folder; the command glanced studio prints it too.
        </p>
        <TokenForm />
        <Other />
      </Stage>
    );
  }

  if (phase === "unreachable" || (phase === "lost" && mode.value !== "sample")) {
    if (mode.value === "local" && info.value?.bundled) {
      return (
        <Stage title="The engine stopped">
          <p class="lead">The engine on this computer no longer answers.</p>
          <button class="btn pri" style="margin-top:30px" data-action="start" onClick={() => void startEngine()}>
            Start the engine
          </button>
        </Stage>
      );
    }
    return (
      <Stage title="Nothing answers there">
        <p class="lead">No Glance engine answers at {where}. Check that it runs and that it listens on the network (glanced run --lan).</p>
        <Waiting text="Still trying" />
        <button class="btn" style="margin-top:22px" onClick={retryNow}>
          Try now
        </button>
        <Other />
      </Stage>
    );
  }

  return (
    <Stage title="Starting Glance">
      <Waiting text={mode.value === "remote" ? `Connecting to ${where}` : "Connecting to the engine"} />
    </Stage>
  );
}

function Other() {
  return (
    <button class="lnk" style="margin-top:22px" onClick={leave}>
      Use another engine
    </button>
  );
}

function RemoteForm() {
  const [address, setAddress] = useState("");
  const [token, setToken] = useState("");
  const [problem, setProblem] = useState<string | null>(null);
  const submit = (event: Event) => {
    event.preventDefault();
    const text = address.trim();
    let url: URL;
    try {
      url = new URL(/^https?:\/\//.test(text) ? text : `http://${text}`);
    } catch {
      setProblem("That does not look like an address. Try mac.local:47474.");
      return;
    }
    if (!url.port) url.port = "47474";
    if (token.trim() === "") {
      setProblem("The engine needs its token too.");
      return;
    }
    useRemote({ url: url.origin, token: token.trim() });
  };
  return (
    <form class="form" onSubmit={submit}>
      <label class="fld">
        <span class="lbl">Address</span>
        <input class="inp mono" name="address" placeholder="mac.local:47474" value={address} onInput={(e) => setAddress(e.currentTarget.value)} autocomplete="off" spellcheck={false} />
      </label>
      <label class="fld">
        <span class="lbl">Token</span>
        <input class="inp mono" name="token" type="password" placeholder="64 characters from control.json" value={token} onInput={(e) => setToken(e.currentTarget.value)} autocomplete="off" spellcheck={false} />
      </label>
      {problem ? <p class="oops">{problem}</p> : null}
      <button class="btn pri" style="margin-top:22px;width:100%" type="submit" data-action="connect">
        Connect
      </button>
      <p class="dim" style="font-size:13px;margin-top:12px">The token travels unencrypted. Use this on a network you trust.</p>
    </form>
  );
}

function TokenForm() {
  const [token, setToken] = useState("");
  return (
    <form
      class="form"
      onSubmit={(event) => {
        event.preventDefault();
        if (token.trim() !== "") retryWithToken(token.trim());
      }}
    >
      <label class="fld">
        <span class="lbl">Token</span>
        <input class="inp mono" name="token" type="password" value={token} onInput={(e) => setToken(e.currentTarget.value)} autocomplete="off" spellcheck={false} />
      </label>
      <button class="btn pri" style="margin-top:22px;width:100%" type="submit">
        Connect
      </button>
    </form>
  );
}
