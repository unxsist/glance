// A board's Wi-Fi in the Boards view: what the board and this computer say
// about it, what can be done about it, and setting it up over USB. The
// password goes from its field to the board (through the engine on this
// computer); the app keeps it nowhere and empties the field once it is sent.

import { useRef, useState } from "preact/hooks";
import { api, info } from "../../app/session";
import { go } from "../../app/route";
import { type Wireless, type WirelessBoard, signalBars, signalWords } from "../../engine/extras";
import { TextLink } from "../parts";

/** Four bars from a signal in dBm; amber with one. */
export function SignalBars(props: { rssi: number | null }) {
  const bars = signalBars(props.rssi);
  return (
    <span class={`bars${bars === 1 ? " weak" : ""}`} aria-label={props.rssi === null ? "no signal" : `signal ${props.rssi} dBm`}>
      {[0, 1, 2, 3].map((i) => (
        <i class={i < bars ? "on" : ""} style={`height:${5 + i * 4}px`} />
      ))}
    </span>
  );
}

function pairingWords(w: WirelessBoard): string {
  if (!w.pairedHere) return "not paired with this computer";
  if (w.keyMatches === true) return "paired with this computer";
  if (w.keyMatches === false) return "the board holds another key: set it up again";
  return "key stored here";
}

/** The board's side and the pairing, as facts. */
export function WifiFacts(props: { wifi: WirelessBoard }) {
  const w = props.wifi;
  const s = w.status;
  const address = w.address ?? s?.address ?? null;
  return (
    <dl class="facts">
      {s ? (
        <>
          <dt class="lbl">State</dt>
          <dd class={s.state === "HOST REJECTED BOARD" || s.state === "UPDATE NEEDED" ? "att" : ""}>{s.state.toLowerCase()}</dd>
          {s.ssid ? (
            <>
              <dt class="lbl">Network</dt>
              <dd>{s.ssid}</dd>
            </>
          ) : null}
        </>
      ) : null}
      {address ? (
        <>
          <dt class="lbl">Address</dt>
          <dd class="mono">{address}</dd>
        </>
      ) : null}
      {s?.lastError ? (
        <>
          <dt class="lbl">Last error</dt>
          <dd class="att">{s.lastError}</dd>
        </>
      ) : null}
      {s && s.connects > 0 ? (
        <>
          <dt class="lbl">Connects</dt>
          <dd>{`${s.connects} · ${s.drops} dropped`}</dd>
        </>
      ) : null}
      <dt class="lbl">Pairing</dt>
      <dd class={w.keyMatches === false ? "att" : ""}>{pairingWords(w)}</dd>
    </dl>
  );
}

/** Ask the board again, make it forget the network, or forget it here. */
export function WifiActions(props: { wifi: WirelessBoard; onChange: () => void }) {
  const w = props.wifi;
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const act = async (what: "refresh" | "forget" | "unpair") => {
    setBusy(true);
    setProblem(null);
    try {
      await api("POST", `/v1/wireless/${what}`, { body: { board: w.id }, timeout: 15000 });
    } catch (e) {
      setProblem(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
      props.onChange();
    }
  };
  const reachable = w.link !== "none";
  return (
    <>
      <div class="set" style="gap:8px;margin-top:12px;flex-wrap:wrap">
        {reachable ? (
          <button class="btn sm" disabled={busy} data-action="wifi-refresh" onClick={() => void act("refresh")}>
            Refresh
          </button>
        ) : null}
        {reachable ? (
          <button class="btn sm" disabled={busy} data-action="wifi-forget" title="The board forgets the network and its key and turns Wi-Fi off" onClick={() => void act("forget")}>
            Forget network
          </button>
        ) : null}
        {w.pairedHere ? (
          <button class="btn sm" disabled={busy} data-action="wifi-unpair" title="For a lost board: forget its key here without asking it. It can no longer connect to this computer." onClick={() => void act("unpair")}>
            Unpair
          </button>
        ) : null}
      </div>
      {problem ? <p class="oops">{problem}</p> : null}
    </>
  );
}

/** Gives a board on USB a network. */
export function WifiSetUp(props: { board: { id: string; name: string }; onDone: () => void; onCancel?: () => void }) {
  const [ssid, setSsid] = useState("");
  const password = useRef<HTMLInputElement>(null);
  const [sending, setSending] = useState(false);
  const [result, setResult] = useState<{ ok: boolean; text: string } | null>(null);
  const sendIt = async () => {
    if (!password.current) return;
    const secret = password.current.value;
    // Out of the field at once: nothing keeps it after this.
    password.current.value = "";
    setSending(true);
    setResult(null);
    try {
      await api("POST", "/v1/wireless/setup", { body: { board: props.board.id, ssid, password: secret }, timeout: 15000 });
      setResult({ ok: true, text: `${props.board.name} has the network. Unplug it and give it power anywhere: it joins and finds this computer.` });
    } catch (e) {
      const text = e instanceof Error ? e.message : String(e);
      setResult({ ok: false, text: `${text.charAt(0).toUpperCase()}${text.slice(1)}${/[.!?]$/.test(text) ? "" : "."}` });
    } finally {
      setSending(false);
      props.onDone();
    }
  };
  return (
    <div class="wsetup" data-panel="wifi-setup">
      <label class="fld" style="display:block">
        <span class="lbl">Network name</span>
        <input class="inp" value={ssid} maxLength={32} placeholder="2.4 GHz network" spellcheck={false} autocomplete="off" onInput={(e) => setSsid(e.currentTarget.value)} />
      </label>
      <label class="fld" style="display:block">
        <span class="lbl">Password</span>
        <input class="inp" ref={password} type="password" maxLength={64} placeholder="sent to the board, not kept here" autocomplete="off" />
      </label>
      <p class="dim" style="font-size:12.5px;margin-top:8px">2.4 GHz only. Sent over the cable, so nobody on the network can do this for you; this computer keeps only the pairing key.</p>
      <div class="set" style="gap:16px;margin-top:14px">
        <button class="btn pri sm" disabled={sending || ssid.trim() === ""} data-action="wifi-send" onClick={() => void sendIt()}>
          {sending ? "Sending…" : `Send to ${props.board.name}`}
        </button>
        {props.onCancel ? (
          <button class="lnk dimmer" onClick={props.onCancel}>
            Not now
          </button>
        ) : null}
      </div>
      {result ? (
        <p style={`margin-top:12px;font-size:13px;color:${result.ok ? "var(--acc)" : "var(--att)"}`} role="status">
          {result.text}
        </p>
      ) : null}
    </div>
  );
}

/** This computer as the boards' host: listening, on which port, what the firewall must let in. */
export function HostFacts(props: { wifi: Wireless }) {
  const host = props.wifi.host;
  const os = info.value?.os;
  const firewall =
    os === "macos"
      ? "If macOS asks whether Glance may accept incoming connections, allow it."
      : os === "windows"
        ? "If Windows asks whether Glance may use the network, allow it on private networks."
        : host.port
          ? `A firewall on this computer has to let UDP and TCP ${host.port} in from the local network.`
          : "";
  return (
    <div class="hostfacts" data-panel="host">
      <div class="set" style="justify-content:space-between;margin-bottom:8px">
        <span class="lbl">This computer</span>
        <span class="mono dim">{host.running ? "listening" : "off"}</span>
      </div>
      <dl class="facts">
        {host.running && host.port ? (
          <>
            <dt class="lbl">Port</dt>
            <dd class="mono">{`UDP and TCP ${host.port}`}</dd>
          </>
        ) : null}
        <dt class="lbl">Paired</dt>
        <dd>{`${host.paired.length} board${host.paired.length === 1 ? "" : "s"}`}</dd>
        {host.handshakes > 0 || host.failedHandshakes > 0 ? (
          <>
            <dt class="lbl">Seen</dt>
            <dd>{`${host.handshakes} connections · ${host.failedHandshakes} refused`}</dd>
          </>
        ) : null}
        {host.error ? (
          <>
            <dt class="lbl">Problem</dt>
            <dd class="att">{host.error}</dd>
          </>
        ) : null}
      </dl>
      <p class="dim" style="font-size:12.5px;margin-top:10px">
        Boards find this computer with a broadcast on the local network and prove they were paired here with a key only they and this computer hold. Nothing goes through the internet. {firewall}
      </p>
    </div>
  );
}

/** For a board whose firmware has no Wi-Fi. */
export function NoWifiFirmware() {
  return (
    <p class="warn" style="font-size:13px">
      This board's firmware has no Wi-Fi. <TextLink onClick={() => go("flash")}>Flash</TextLink> firmware 0.3 or later first.
    </p>
  );
}

export { signalWords };
