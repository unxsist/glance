// What a board can do beyond its picture and brightness: Wi-Fi, its own
// colours and light, the order of its pages, and a picture or video dropped
// on it. Boards.tsx places these; they are kept here so that view stays the
// mock-up's.

import { signal } from "@preact/signals";
import { useRef, useState } from "preact/hooks";
import { enter } from "../app/motion";
import { type Look, canShow, chooseLook, clearBoard, dropLook, isVideo, sent, showFile } from "../app/media";
import { usePoll } from "../app/poll";
import { go } from "../app/route";
import { api, hello, info, lastError, send } from "../app/session";
import { type Wireless, type WirelessBoard, parseWireless, signalBars, signalWords } from "../engine/extras";
import type { Board, EngineState, PageInfo } from "../engine/protocol";
import { Dot, Icon, TextLink } from "./parts";

// MARK: Wi-Fi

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

/**
 * Boards on Wi-Fi, this computer as their host, and setting one up while
 * it is plugged in. The password goes from the field to the board over USB
 * (through the engine on this computer); the app keeps it nowhere and
 * empties the field as soon as it is sent.
 */
export function WifiCard() {
  const polled = usePoll(async () => parseWireless(await api("GET", "/v1/wireless")), 3000);
  const wifi = polled.data;
  const shown = wifi?.boards.filter((b) => b.link === "wifi" || b.pairedHere || b.status?.configured) ?? [];
  const connected = shown.filter((b) => b.link === "wifi").length;
  return (
    <div class="card cut bdetail" style="padding:28px 30px 26px" ref={enter} data-card="wifi">
      <h2 style="font:700 20px Orbitron;letter-spacing:.08em;text-transform:uppercase;color:var(--txt)">Wi-Fi</h2>
      <p class="dim" style="margin-top:6px">Set a board up once over USB; after that it finds this computer by itself, anywhere on the network.</p>
      {polled.error && !wifi ? <p class="oops">{polled.error}</p> : null}
      <div class="wgrid">
        <div>
          <div class="set" style="justify-content:space-between;margin-bottom:4px">
            <span class="lbl">On Wi-Fi</span>
            <span class="mono dim">{wifi ? `${connected} connected` : ""}</span>
          </div>
          {wifi && shown.length === 0 ? (
            <p class="dim" style="font-size:13.5px;margin-top:8px">No board has been set up for Wi-Fi yet. Plug one in by USB and give it your network; after that it finds this computer by itself.</p>
          ) : null}
          {shown.map((b) => (
            <WirelessRow key={b.id} board={b} onChange={polled.reload} />
          ))}
          {wifi ? <HostFacts wifi={wifi} /> : null}
        </div>
        <SetUp wifi={wifi} onDone={polled.reload} />
      </div>
    </div>
  );
}

function linkWord(b: WirelessBoard): string {
  return b.link === "wifi" ? "on Wi-Fi" : b.link === "usb" ? "on USB" : b.link === "virtual" ? "virtual" : "away";
}

function pairingWords(b: WirelessBoard): string {
  if (!b.pairedHere) return "not paired with this computer";
  if (b.keyMatches === true) return "paired with this computer";
  if (b.keyMatches === false) return "the board holds another key: set it up again";
  return "key stored here";
}

function WirelessRow(props: { board: WirelessBoard; onChange: () => void }) {
  const b = props.board;
  const s = b.status;
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const act = async (what: "refresh" | "forget" | "unpair") => {
    setBusy(true);
    setProblem(null);
    try {
      await api("POST", `/v1/wireless/${what}`, { body: { board: b.id }, timeout: 15000 });
    } catch (e) {
      setProblem(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
      props.onChange();
    }
  };
  const rssi = b.link === "wifi" ? (s?.rssi ?? null) : null;
  const address = b.address ?? s?.address ?? null;
  return (
    <div class="wrow" data-board={b.id}>
      <div class="set" style="gap:10px">
        <Dot tone={b.link === "wifi" ? undefined : "off"} />
        <b style="font:600 14.5px 'Chakra Petch';color:var(--txt)">{b.name}</b>
        <span class="mono dim" style="margin-left:auto">{linkWord(b)}</span>
      </div>
      <div class="set" style="gap:10px;margin:6px 0 10px 17px">
        <SignalBars rssi={rssi} />
        <span class="dim" style="font-size:13px">{rssi !== null ? signalWords(rssi) : b.link === "usb" ? "plugged in; Wi-Fi waits as standby" : "not on the network now"}</span>
      </div>
      <dl class="facts" style="margin-left:17px">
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
            {address ? (
              <>
                <dt class="lbl">Address</dt>
                <dd class="mono">{address}</dd>
              </>
            ) : null}
            {s.lastError ? (
              <>
                <dt class="lbl">Last error</dt>
                <dd class="att">{s.lastError}</dd>
              </>
            ) : null}
            {s.connects > 0 ? (
              <>
                <dt class="lbl">Connects</dt>
                <dd>{`${s.connects} · ${s.drops} dropped`}</dd>
              </>
            ) : null}
          </>
        ) : null}
        <dt class="lbl">Pairing</dt>
        <dd class={b.keyMatches === false ? "att" : ""}>{pairingWords(b)}</dd>
      </dl>
      <div class="set" style="gap:8px;margin:12px 0 0 17px">
        <button class="btn sm" disabled={busy || b.link === "none"} onClick={() => void act("refresh")}>
          Refresh
        </button>
        <button class="btn sm" disabled={busy || b.link === "none"} title="The board forgets the network and its key and turns Wi-Fi off" onClick={() => void act("forget")}>
          Forget network
        </button>
        {b.pairedHere ? (
          <button class="btn sm" disabled={busy} title="For a lost board: forget its key here without asking it. It can no longer connect to this computer." onClick={() => void act("unpair")}>
            Unpair
          </button>
        ) : null}
      </div>
      {problem ? <p class="oops" style="margin-left:17px">{problem}</p> : null}
    </div>
  );
}

function HostFacts(props: { wifi: Wireless }) {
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
    <>
      <div class="set" style="justify-content:space-between;margin:26px 0 10px">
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
      <p class="dim" style="font-size:13px;margin-top:10px">
        Boards find this computer with a broadcast on the local network and prove they were paired here with a key only they and this computer hold. Nothing goes through the internet. {firewall}
      </p>
    </>
  );
}

function SetUp(props: { wifi: Wireless | null; onDone: () => void }) {
  const usb = props.wifi?.boards.filter((b) => b.link === "usb") ?? [];
  const [chosen, setChosen] = useState<string | null>(null);
  const [ssid, setSsid] = useState("");
  const password = useRef<HTMLInputElement>(null);
  const [sending, setSending] = useState(false);
  const [result, setResult] = useState<{ ok: boolean; text: string } | null>(null);
  const board = usb.find((b) => b.id === chosen) ?? usb[0];
  const sendIt = async () => {
    if (!board || !password.current) return;
    const secret = password.current.value;
    // Out of the field at once: nothing keeps it after this.
    password.current.value = "";
    setSending(true);
    setResult(null);
    try {
      await api("POST", "/v1/wireless/setup", { body: { board: board.id, ssid, password: secret }, timeout: 15000 });
      setResult({ ok: true, text: `${board.name} has the network. Unplug it and give it power anywhere: it joins and finds this computer.` });
    } catch (e) {
      const text = e instanceof Error ? e.message : String(e);
      setResult({ ok: false, text: `${text.charAt(0).toUpperCase()}${text.slice(1)}${/[.!?]$/.test(text) ? "" : "."}` });
    } finally {
      setSending(false);
      props.onDone();
    }
  };
  return (
    <div class="wsetup">
      <div class="lbl">Set up Wi-Fi</div>
      <p class="dim" style="font-size:13px;margin-top:10px">
        Wi-Fi is set up over the USB cable, so nobody on the network can do it for you. The board keeps the network; this computer keeps only the pairing key.
      </p>
      {usb.length === 0 ? (
        <div class="set" style="gap:12px;margin-top:16px;color:var(--txt);font-size:13.5px">
          <Icon name="usb" size={20} />
          <span>Plug a board in by USB to set it up. Virtual boards have no Wi-Fi.</span>
        </div>
      ) : (
        <div class="fld">
          <span class="lbl">Board</span>
          <div class="seg" role="radiogroup" aria-label="Board">
            {usb.map((b) => (
              <button class={b.id === board?.id ? "on" : ""} role="radio" aria-checked={b.id === board?.id} onClick={() => setChosen(b.id)}>
                {b.name}
              </button>
            ))}
          </div>
          {board && !board.firmwareSupportsWireless ? (
            <p class="warn" style="margin-top:10px">
              This board's firmware has no Wi-Fi. Flash firmware 0.3 or later first.{" "}
              <TextLink onClick={() => go("flash")}>Open Flash</TextLink>
            </p>
          ) : null}
        </div>
      )}
      <label class="fld" style="display:block">
        <span class="lbl">Network name</span>
        <input class="inp" value={ssid} maxLength={32} placeholder="2.4 GHz network" spellcheck={false} autocomplete="off" onInput={(e) => setSsid(e.currentTarget.value)} />
      </label>
      <label class="fld" style="display:block">
        <span class="lbl">Password</span>
        <input class="inp" ref={password} type="password" maxLength={64} placeholder="sent to the board, not kept here" autocomplete="off" />
      </label>
      <p class="dim" style="font-size:12.5px;margin-top:8px">The board's radio does 2.4 GHz only. A 5 GHz-only network will not show up.</p>
      <button class="btn pri sm" style="margin-top:16px" disabled={sending || ssid.trim() === "" || !board?.firmwareSupportsWireless} onClick={() => void sendIt()}>
        {sending ? "Sending…" : "Send to board"}
      </button>
      {result ? (
        <p style={`margin-top:12px;font-size:13.5px;color:${result.ok ? "var(--acc)" : "var(--att)"}`} role="status">
          {result.text}
        </p>
      ) : null}
    </div>
  );
}

// MARK: The board's own look and light

/** "Neon · follows the light · dims at night" */
export function lookSummary(board: Board): string {
  const parts = [board.theme ? board.themeName : `${board.themeName}, like every board`];
  if (board.autoDim) parts.push("follows the light");
  return parts.join(" · ");
}

function Toggle(props: { label: string; detail: string; on: boolean; action: string; onChange: (on: boolean) => void }) {
  return (
    <div class="set" style="margin-top:18px">
      <div style="flex:1">
        <div style="color:var(--txt)">{props.label}</div>
        <div class="dim" style="font-size:13px">
          {props.detail}
        </div>
      </div>
      <button class={`tg${props.on ? " on" : ""}`} role="switch" aria-checked={props.on} aria-label={props.label} data-action={props.action} onClick={() => props.onChange(!props.on)} />
    </div>
  );
}

/** Its own colours, how it follows the light, its LED, and a picture or video for its screen. */
export function BoardLook(props: { board: Board; state: EngineState }) {
  const board = props.board;
  const themes = hello.value?.themes ?? [];
  const night = props.state.settings.night;
  const clock = (m: number) => `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
  const file = useRef<HTMLInputElement>(null);
  const hardware = board.transport !== "virtual";
  return (
    <div class="bsettings" ref={enter}>
      <div>
        <span class="lbl">Colours</span>
        <div class="themes" role="radiogroup" aria-label={`${board.name}'s colours`} style="margin-top:10px">
          <button
            class={`theme${board.theme === null ? " on" : ""}`}
            role="radio"
            aria-checked={board.theme === null}
            data-theme=""
            title="The colours every board has unless it has its own, set in Settings"
            onClick={() => board.theme !== null && void send({ op: "theme", board: board.id, theme: null })}
          >
            <span class="chip" style="background:var(--p-bg)">
              <Icon name="link" size={14} />
            </span>
            Global
          </button>
          {themes.map((theme) => (
            <button
              class={`theme${board.theme === theme.id ? " on" : ""}`}
              role="radio"
              aria-checked={board.theme === theme.id}
              data-theme={theme.id}
              onClick={() => board.theme !== theme.id && void send({ op: "theme", board: board.id, theme: theme.id })}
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
        <span class="lbl" style="display:block;margin-top:26px">
          A picture or a video
        </span>
        <p class="dim" style="font-size:13px;margin-top:8px">Drop one on the screen above, or choose a file. It shows on the canvas page until something else draws there.</p>
        <div class="set" style="gap:12px;margin-top:12px">
          <button class="btn sm" onClick={() => file.current?.click()}>
            Choose a file…
          </button>
          <LookChoice />
          <input
            ref={file}
            type="file"
            accept="image/*,video/mp4,video/quicktime,video/webm,.mp4,.m4v,.mov,.webm"
            style="display:none"
            onChange={(e) => {
              const picked = e.currentTarget.files?.[0];
              e.currentTarget.value = "";
              if (picked && canShow(picked)) void showFile(board.id, picked, dropLook.value);
            }}
          />
        </div>
        {board.transport === "virtual" ? (
          <>
            <span class="lbl" style="display:block;margin-top:26px">
              BOOT button
            </span>
            <div class="set" style="gap:10px;margin-top:10px">
              <button class="btn sm" title="A short press shows the next page" onClick={() => void send({ op: "button", board: board.id })}>
                Press
              </button>
              <button class="btn sm" title="A long press turns the picture round" onClick={() => void send({ op: "button", board: board.id, long: true })}>
                Hold
              </button>
            </div>
          </>
        ) : null}
      </div>
      <div>
        {hardware ? (
          <Toggle
            label="Follow the room's light"
            detail={board.light !== null ? `From the board's light sensor; it reads ${board.light} now` : "From the board's light sensor"}
            on={board.autoDim}
            action="auto-dim"
            onChange={(on) => void send({ op: "autoDim", board: board.id, on })}
          />
        ) : null}
        <Toggle
          label="Dim at night"
          detail={`To ${Math.round(night.level * 100)}% from ${clock(night.start)} to ${clock(night.end)}, as Settings says`}
          on={board.nightDim}
          action="night-dim"
          onChange={(on) => void send({ op: "nightDim", board: board.id, on })}
        />
        <Toggle
          label="Dim while you are away"
          detail="While this computer is locked or idle; a request still lights it"
          on={board.awayDim}
          action="away-dim"
          onChange={(on) => void send({ op: "awayDim", board: board.id, on })}
        />
        {hardware ? (
          <Toggle
            label="LED for what waits"
            detail="Amber while something waits for you, red for ten seconds after a run failed"
            on={board.attentionLED}
            action="led"
            onChange={(on) => void send({ op: "attentionLED", board: board.id, on })}
          />
        ) : null}
        {hardware ? (
          <p class="dim" style="font-size:13px;margin-top:22px">
            Wi-Fi for this board: <TextLink onClick={() => (wifiOpen.value = true)}>Wi-Fi</TextLink>
          </p>
        ) : null}
      </div>
    </div>
  );
}

/** The Wi-Fi card is open in place of a board's. */
export const wifiOpen = signal(false);

/** Colour or holo, for the next picture. */
export function LookChoice() {
  const look = dropLook.value;
  const option = (value: Look, label: string, title: string) => (
    <button class={look === value ? "on" : ""} role="radio" aria-checked={look === value} title={title} onClick={() => chooseLook(value)}>
      {label}
    </button>
  );
  return (
    <div class="seg" role="radiogroup" aria-label="How a picture is shown">
      {option("colour", "Colour", "Full colour, sent as a photo")}
      {option("holo", "Holo", "The theme's colours, like the media page: sent exactly and even cheaper, and it matches the board's look")}
    </div>
  );
}

// MARK: The order of its pages

/**
 * A list of pages in order: move, take away, add from every page there is.
 * The board's own list uses it, and so does the default list for boards
 * without one.
 */
export function PageList(props: {
  ids: string[];
  all: PageInfo[];
  /** The page shown now, marked; with `onShow` a name shows it. */
  current?: string | null;
  onShow?: (id: string) => void;
  onSet: (ids: string[]) => Promise<string | null>;
  extra?: preact.ComponentChildren;
}) {
  const { ids, all } = props;
  const [adding, setAdding] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const set = async (next: string[]) => {
    setProblem(null);
    setProblem(await props.onSet(next));
  };
  const move = (i: number, by: number) => {
    const next = [...ids];
    const [page] = next.splice(i, 1);
    next.splice(i + by, 0, page!);
    void set(next);
  };
  const missing = all.filter((p) => !ids.includes(p.id));
  return (
    <div class="peditor" ref={enter}>
      {ids.map((id, i) => {
        const page = all.find((p) => p.id === id);
        const name = page?.name ?? id;
        return (
          <div class="prow" data-page={id}>
            <span class="mono dim" style="width:22px">{String(i + 1).padStart(2, "0")}</span>
            {props.onShow ? (
              <button class="pname" title="Show it now" onClick={() => props.onShow?.(id)}>
                <b style={id === props.current ? "color:var(--acc)" : undefined}>{name}</b>
                <span class="dim">{page?.summary ?? ""}</span>
              </button>
            ) : (
              <span class="pname">
                <b>{name}</b>
                <span class="dim">{page?.summary ?? ""}</span>
              </span>
            )}
            <button class="pbtn" aria-label={`Move ${name} up`} disabled={i === 0} onClick={() => move(i, -1)}>
              <Icon name="back" size={12} turn={270} />
            </button>
            <button class="pbtn" aria-label={`Move ${name} down`} disabled={i === ids.length - 1} onClick={() => move(i, 1)}>
              <Icon name="back" size={12} turn={90} />
            </button>
            <button class="pbtn" aria-label={`Take ${name} out`} disabled={ids.length === 1} onClick={() => void set(ids.filter((x) => x !== id))}>
              <Icon name="deny" size={12} />
            </button>
          </div>
        );
      })}
      <div class="set" style="gap:22px;margin-top:14px;position:relative">
        <button class="lnk" aria-expanded={adding} disabled={missing.length === 0} data-action="add-page" onClick={() => setAdding(!adding)}>
          {missing.length === 0 ? "Every page is in the list" : "Add a page"}
        </button>
        {props.extra}
        {adding ? (
          <div class="menu" style="right:auto;width:440px">
            {missing.map((page) => (
              <button
                data-page={page.id}
                onClick={() => {
                  setAdding(false);
                  void set([...ids, page.id]);
                }}
              >
                <span style="color:var(--txt);flex:none">{page.name}</span>
                <span class="dim" style="margin-left:10px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{page.summary}</span>
              </button>
            ))}
          </div>
        ) : null}
      </div>
      {problem ? <p class="oops">{problem}</p> : null}
    </div>
  );
}

/** The board's pages in order, or back to the default list. */
export function PageEditor(props: { board: Board; state: EngineState; onDone: () => void }) {
  const board = props.board;
  return (
    <PageList
      ids={board.pages.map((p) => p.id)}
      all={props.state.pages}
      current={board.page}
      onShow={(id) => void send({ op: "page", board: board.id, page: id })}
      onSet={async (pages) => ((await send({ op: "pages", board: board.id, pages })) ? null : lastProblem())}
      extra={
        <>
          {board.customPages ? (
            <button class="lnk dimmer" onClick={() => void send({ op: "resetPages", board: board.id })}>
              Back to the default list
            </button>
          ) : null}
          <button class="lnk" style="margin-left:auto" data-action="pages-done" onClick={props.onDone}>
            Done
          </button>
        </>
      }
    />
  );
}

function lastProblem(): string {
  return lastError.value ?? "The engine did not take it.";
}

// MARK: A picture or video dropped on the board

/** The board's picture as a place to drop a file: the left half shows it in colour, the right in holo. */
export function DropZone(props: { board: Board; children: preact.ComponentChildren }) {
  const [over, setOver] = useState<{ video: boolean; half: Look } | null>(null);
  const depth = useRef(0);
  const files = (e: DragEvent) => [...(e.dataTransfer?.types ?? [])].includes("Files");
  const kind = (e: DragEvent) => {
    const item = [...(e.dataTransfer?.items ?? [])].find((i) => i.kind === "file");
    return item ? isVideo({ name: "", type: item.type }) : false;
  };
  const half = (e: DragEvent): Look => {
    const box = (e.currentTarget as HTMLElement).getBoundingClientRect();
    return e.clientX - box.left > box.width / 2 ? "holo" : "colour";
  };
  const live = props.board.status === "live";
  return (
    <div
      class="dropzone"
      title={live ? "Drop a picture or video here to show it on this board" : undefined}
      onDragEnter={(e) => {
        if (!files(e) || !live) return;
        e.preventDefault();
        depth.current += 1;
        setOver({ video: kind(e), half: half(e) });
      }}
      onDragOver={(e) => {
        if (!files(e) || !live) return;
        e.preventDefault();
        if (e.dataTransfer) e.dataTransfer.dropEffect = "copy";
        const h = half(e);
        if (over?.half !== h) setOver({ video: kind(e), half: h });
      }}
      onDragLeave={() => {
        depth.current = Math.max(0, depth.current - 1);
        if (depth.current === 0) setOver(null);
      }}
      onDrop={(e) => {
        if (!files(e) || !live) return;
        e.preventDefault();
        depth.current = 0;
        const look = half(e);
        setOver(null);
        const file = [...(e.dataTransfer?.files ?? [])].find(canShow);
        if (!file) return;
        if (!isVideo(file)) chooseLook(look);
        void showFile(props.board.id, file, look);
      }}
    >
      {props.children}
      {over ? (
        <div class="dropping">
          {over.video ? (
            <div class="on">
              <Icon name="play" size={24} />
              <b>{`Play it on ${props.board.name}`}</b>
              <span>in colour, as fast as the link carries</span>
            </div>
          ) : (
            <>
              <div class={over.half === "colour" ? "on" : ""}>
                <Icon name="camera" size={24} />
                <b>Colour</b>
                <span>full colour, as a photo</span>
              </div>
              <div class={over.half === "holo" ? "on" : ""}>
                <Icon name="sparkle" size={24} />
                <b>Holo</b>
                <span>the theme's colours, cheapest</span>
              </div>
            </>
          )}
        </div>
      ) : null}
    </div>
  );
}

/** What was dropped on the board, with a way to take it off again. */
export function SentRow(props: { board: Board }) {
  const item = sent.value[props.board.id];
  if (!item) return null;
  const detail = item.error
    ? item.error
    : item.video
      ? `on the canvas page, paced to what the link carries${item.fps ? ` (${item.fps.toFixed(1)} a second)` : ""}`
      : `on the canvas page, ${item.look === "holo" ? "in the theme's colours" : "in full colour"}`;
  return (
    <div class="sent" ref={enter} data-sent={props.board.id}>
      <Icon name={item.video ? "play" : "camera"} size={16} />
      <div style="min-width:0;flex:1">
        <b>{item.name}</b>
        <div class={item.error ? "warn" : "dim"} style="font-size:12.5px">
          {detail}
        </div>
      </div>
      <span class="mono dim">{item.video ? (item.playing ? `playing · ${item.frames} frames` : "ended") : item.look}</span>
      <button class="btn sm" title="Give the canvas page back to drawings" onClick={() => void clearBoard(props.board.id)}>
        {item.playing ? "Stop" : "Clear"}
      </button>
    </div>
  );
}

/** Boards on Wi-Fi and those set up for it, for the list's Wi-Fi line. */
export function wifiLine(state: EngineState | null): string {
  const n = state?.boards.filter((b) => b.transport === "wifi" && b.status === "live").length ?? 0;
  return n === 0 ? "" : `${n} on Wi-Fi`;
}
