// Deck: the keys of the deck page, a page of them per tab, and the selected
// key's fields beside a live board. Every change is written at once; a key
// that runs something new waits for one Allow before the board will run it.

import { signal } from "@preact/signals";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { E, T, enter, play, useFlow, useHold, useMarker } from "../app/motion";
import { hashParam } from "../app/route";
import { engine, lastError, send } from "../app/session";
import { pagePreviews } from "../app/surfaces";
import { toneName } from "../app/theme";
import type { Board, Deck as DeckModel, DeckKey, DeckKeyEdit, DeckPage } from "../engine/protocol";
import { keySummary } from "../engine/protocol";
import { BoardPicture, Icon } from "./parts";

/** The deck page and key that are open; the address can name them (`#/deck?page=2&key=3`). */
const openPage = signal(Math.max(0, (hashParam("page") ?? 1) - 1));
const openSlot = signal(Math.max(0, (hashParam("key") ?? 1) - 1));

/** What is being typed into the open key, shown on the key itself before the engine has it. */
const typed = signal<{ page: number; slot: number; label: string; icon: string | null } | null>(null);

/** The six tones a key can have and how they look here, in the theme's colours (their names: `toneName`). */
export const tones: { id: string; colour: string }[] = [
  { id: "accent", colour: "var(--p-tone-accent)" },
  { id: "accent2", colour: "var(--p-tone-accent2)" },
  { id: "ok", colour: "var(--p-tone-ok)" },
  { id: "warn", colour: "var(--p-tone-warn)" },
  { id: "danger", colour: "var(--p-tone-danger)" },
  { id: "dim", colour: "var(--p-tone-dim)" },
];

/** What a tap can do, in the order the picker lists it, with the name of the one field it needs. */
export const actions: { kind: string; name: string; field: string; mono: boolean; hint: string }[] = [
  { kind: "run", name: "Run a command", field: "Command", mono: true, hint: "make -j8" },
  { kind: "open", name: "Open a link, file or folder", field: "What to open", mono: true, hint: "https://example.com" },
  { kind: "app", name: "Start an app", field: "App", mono: false, hint: "terminal" },
  { kind: "keys", name: "Press keys", field: "Keys", mono: true, hint: "ctrl+shift+m" },
  { kind: "text", name: "Type text", field: "Text", mono: false, hint: "" },
  { kind: "media", name: "Media key", field: "Key", mono: true, hint: "play-pause" },
  { kind: "http", name: "Call a web address", field: "Address", mono: true, hint: "http://lamp.local/toggle" },
  { kind: "page", name: "Show a page", field: "Page", mono: true, hint: "clock" },
  { kind: "deck", name: "Go to a deck page", field: "Deck page", mono: false, hint: "2" },
  { kind: "launch", name: "Launch an agent", field: "Preset", mono: false, hint: "fix-ci" },
];

/** Icons a key can carry: the painted set, less the ones that only mean a state. */
export const keyIcons = [
  "lamp", "bulb", "code", "test", "deploy", "agent", "git", "camera", "camera-off", "calendar", "coffee", "fan", "bug", "timer",
  "shell", "edit", "search", "web", "browser", "folder", "launch", "link", "lock", "bell", "mail", "chat", "music", "play", "pause",
  "next", "previous", "volume", "mute", "mic", "mic-off", "headphones", "monitor", "keyboard", "brightness", "power", "home", "plug",
  "bolt", "clock", "cpu", "memory", "network", "disk", "temperature", "battery", "cost", "sparkle", "repeat", "shuffle", "record", "settings",
];

export function Deck() {
  const state = engine.value;
  const deck = state?.deck;
  if (!state || !deck) return <NoDeck />;
  const pageIndex = Math.min(openPage.value, Math.max(0, deck.pages.length - 1));
  const page = deck.pages[pageIndex];
  // The board that shows the deck now, else the first that can.
  const board = state.boards.find((b) => b.status === "live" && b.page === "deck") ?? state.boards.find((b) => b.pages.some((p) => p.id === "deck"));
  return (
    <>
      <div class="th">
        <h1>Deck</h1>
        <p>The keys of the deck page</p>
      </div>
      <div class="cols two">
      <div>
        <Tabs deck={deck} page={pageIndex} />
        {page ? <Keys page={page} pageIndex={pageIndex} /> : <p class="dim">This deck has no page yet.</p>}
        {deck.problem ? <p class="oops">{deck.problem}</p> : null}
        {page ? <Waiting page={page} pageIndex={pageIndex} /> : null}
        {lastError.value ? <p class="oops">{lastError.value}</p> : null}
      </div>
      <div>
        {board ? <Mirror board={board} /> : null}
        {page ? <Editor key={`${pageIndex}/${openSlot.value}`} page={page} pageIndex={pageIndex} slot={Math.min(openSlot.value, page.keys.length - 1)} flush={!board} /> : null}
      </div>
      </div>
    </>
  );
}

function NoDeck() {
  return (
    <>
      <div class="th">
        <h1>Deck</h1>
        <p>The keys of the deck page</p>
      </div>
      <p class="dim" style="width:470px">
        This engine does not hand out its deck. Update Glance on the computer the boards hang off, or edit deck.json there.
      </p>
    </>
  );
}

function Tabs(props: { deck: DeckModel; page: number }) {
  const [naming, setNaming] = useState(false);
  const [name, setName] = useState("");
  const add = async () => {
    const next = name.trim();
    setNaming(false);
    setName("");
    if (next === "") return;
    const count = props.deck.pages.length;
    if (await send({ op: "deckAddPage", name: next })) {
      openPage.value = count;
      openSlot.value = 0;
    }
  };
  const marker = useMarker<HTMLDivElement>(props.page, ".on", ["::after"]);
  return (
    <div class="tabs" role="tablist" ref={marker}>
      {props.deck.pages.map((page, index) => (
        <button
          role="tab"
          aria-selected={index === props.page}
          class={index === props.page ? "on" : ""}
          data-deck-page={index}
          onClick={() => {
            openPage.value = index;
            openSlot.value = 0;
          }}
        >
          {page.name}
        </button>
      ))}
      {naming ? (
        <input
          class="tabname"
          value={name}
          maxLength={24}
          placeholder="Name"
          aria-label="Name of the new page"
          ref={(e) => e?.focus()}
          onInput={(e) => setName(e.currentTarget.value)}
          onBlur={() => void add()}
          onKeyDown={(e) => {
            if (e.key === "Enter") e.currentTarget.blur();
            if (e.key === "Escape") {
              setName("");
              setNaming(false);
            }
          }}
        />
      ) : (
        <button data-action="add-deck-page" onClick={() => setNaming(true)}>
          + Page
        </button>
      )}
      <span style="margin-left:auto;font-size:13px;color:var(--faint)">Changes show on your boards at once</span>
    </div>
  );
}

function Keys(props: { page: DeckPage; pageIndex: number }) {
  const { page, pageIndex } = props;
  const [drag, setDrag] = useState<number | null>(null);
  const [over, setOver] = useState<number | null>(null);
  const selected = Math.min(openSlot.value, page.keys.length - 1);
  const grid = useRef<HTMLDivElement>(null);
  const slotBox = (slot: number) => grid.current?.children[slot]?.getBoundingClientRect() ?? null;
  // Another page of keys: they come in one after the other.
  const lastPage = useRef(pageIndex);
  useLayoutEffect(() => {
    if (lastPage.current === pageIndex || !grid.current) return;
    lastPage.current = pageIndex;
    Array.from(grid.current.children).forEach((key, index) => enter(key, 14 * index));
  }, [pageIndex]);
  // Two keys that changed places travel to where the other was.
  const swapped = useRef<{ a: number; b: number; boxA: DOMRect; boxB: DOMRect } | null>(null);
  useLayoutEffect(() => {
    const swap = swapped.current;
    if (!swap) return;
    swapped.current = null;
    const move = (slot: number, from: DOMRect) => {
      const to = slotBox(slot);
      if (to) play(grid.current?.children[slot], [{ transform: `translate(${from.left - to.left}px,${from.top - to.top}px)` }, { transform: "none" }], { duration: T.move, easing: E.travel });
    };
    move(swap.a, swap.boxB);
    move(swap.b, swap.boxA);
  }, [page.keys]);
  const draft = typed.value && typed.value.page === pageIndex ? typed.value : null;
  return (
    <div class="keys" ref={grid} style={page.columns === 4 ? undefined : `grid-template-columns:repeat(${page.columns},1fr)`} role="listbox" aria-label={`Keys of ${page.name}`}>
      {page.keys.map((key, slot) => (
        <button
          role="option"
          aria-selected={slot === selected}
          class={`key${slot === selected ? " sel" : ""}${key ? "" : " gap"}${over === slot && drag !== null && drag !== slot ? " drop" : ""}${drag === slot ? " lift" : ""}`}
          data-slot={slot}
          draggable={key !== null}
          onClick={() => (openSlot.value = slot)}
          onDragStart={(e) => {
            setDrag(slot);
            e.dataTransfer?.setData("text/plain", String(slot));
            if (e.dataTransfer) e.dataTransfer.effectAllowed = "move";
          }}
          onDragOver={(e) => {
            if (drag === null) return;
            e.preventDefault();
            setOver(slot);
          }}
          onDragLeave={() => over === slot && setOver(null)}
          onDragEnd={() => {
            setDrag(null);
            setOver(null);
          }}
          onDrop={(e) => {
            e.preventDefault();
            if (drag !== null && drag !== slot) {
              const boxA = slotBox(drag);
              const boxB = slotBox(slot);
              if (boxA && boxB) swapped.current = { a: drag, b: slot, boxA, boxB };
              void send({ op: "deckSwap", page: pageIndex, a: drag, b: slot });
              openSlot.value = slot;
            }
            setDrag(null);
            setOver(null);
          }}
        >
          <i class="face" />
          {key ? (
            <>
              {key.lit ? <i class="dot on" /> : null}
              {key.waits ? <span class="tag">new</span> : null}
              <Icon name={(draft?.slot === slot ? draft.icon : key.icon) ?? "sparkle"} size={24} />
              <b>{draft?.slot === slot ? draft.label : key.label}</b>
              <small>{key.summary}</small>
            </>
          ) : draft?.slot === slot && draft.label !== "" ? (
            <>
              <Icon name={draft.icon ?? "sparkle"} size={24} />
              <b>{draft.label}</b>
            </>
          ) : (
            <span class="plus" aria-label="Empty key">
              +
            </span>
          )}
        </button>
      ))}
    </div>
  );
}

/** The keys that wait for the user, each with its one Allow. One that was just allowed says so before it closes. */
function Waiting(props: { page: DeckPage; pageIndex: number }) {
  const waiting = props.page.keys.map((key, slot) => ({ key, slot })).filter((e): e is { key: DeckKey; slot: number } => e.key !== null && e.key.waits);
  const { list, hold, release } = useHold<{ key: DeckKey; slot: number }, true>(waiting, (e) => `${props.pageIndex}/${e.slot}`);
  const flow = useFlow<HTMLDivElement>();
  const allow = async (slot: number) => {
    const key = `${props.pageIndex}/${slot}`;
    hold(key, true);
    if (!(await send({ op: "deckAllow", page: props.pageIndex, slot }))) release(key);
  };
  return (
    <div class="flow" ref={flow}>
      {list.map(({ item: { key, slot }, mark }, index) => (
        <div
          class={`card askkey${mark ? " done" : ""}`}
          style={`display:flex;align-items:center;gap:13px;margin-top:${index === 0 ? 22 : 10}px;padding:13px 18px;border-left:2px solid ${mark ? "var(--acc)" : "var(--att)"}`}
          key={`${props.pageIndex}/${slot}`}
          data-flow={`${props.pageIndex}/${slot}`}
          data-waiting-key={slot}
        >
          <span style={`color:${mark ? "var(--acc)" : "var(--att)"};display:flex`}>
            <Icon name={key.icon ?? "sparkle"} size={20} />
          </span>
          <div style="flex:1;min-width:0">
            <span style="color:var(--txt)">{key.label || "A key"} is new and waits for you.</span> <span class="dim">It runs</span>{" "}
            <span class="mono" style="color:var(--p-body)">
              {key.runs}
            </span>
          </div>
          {mark ? (
            <div class="answered" style="height:30px;margin-top:0;font-size:13px" ref={enter} data-answered="once">
              <Icon name="allow" size={16} />
              Allowed
            </div>
          ) : (
            <button class={`btn sm${index === 0 ? " pri" : ""}`} data-action="allow-key" onClick={() => void allow(slot)}>
              Allow
            </button>
          )}
        </div>
      ))}
    </div>
  );
}

function Mirror(props: { board: Board }) {
  const board = props.board;
  const live = board.status === "live" && board.page === "deck";
  const still = pagePreviews.value.deck;
  return (
    <>
      <div style="display:flex;justify-content:space-between;margin-bottom:12px">
        <span class="lbl">{live ? `On ${board.name}, live` : `On ${board.name}`}</span>
        {!live && board.status === "live" ? (
          <button class="lnk" style="font-size:13px;line-height:1.2" data-action="show-deck" onClick={() => void send({ op: "page", board: board.id, page: "deck" })}>
            Show the deck there
          </button>
        ) : null}
      </div>
      <BoardPicture width={312} board={live ? board.id : undefined} status={live ? board.status : undefined} src={live ? undefined : (still ?? undefined)} />
      <div class="hr" style="margin-top:24px" />
    </>
  );
}

function draftOf(key: DeckKey | null): DeckKeyEdit {
  return key ? { label: key.label, icon: key.icon, tone: key.tone, kind: key.kind, value: key.value, check: key.check } : { label: "", icon: null, tone: "accent", kind: "run", value: "", check: null };
}

/** The selected key's fields. Typing is sent after a short pause; a pick at once. */
function Editor(props: { page: DeckPage; pageIndex: number; slot: number; flush: boolean }) {
  const { page, pageIndex, slot } = props;
  const key = page.keys[slot] ?? null;
  const [draft, setDraft] = useState<DeckKeyEdit>(() => draftOf(key));
  const [menu, setMenu] = useState<"action" | "icon" | null>(null);
  const [checking, setChecking] = useState(false);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const pending = useRef<DeckKeyEdit | null>(null);

  const write = (next: DeckKeyEdit) => {
    pending.current = null;
    if (timer.current) clearTimeout(timer.current);
    timer.current = null;
    // An empty slot becomes a key with its first field, not before.
    if (!key && next.label.trim() === "" && next.value.trim() === "") return;
    void send({ op: "deckKey", page: pageIndex, slot, key: next });
  };
  const change = (patch: Partial<DeckKeyEdit>, now = false) => {
    const next = { ...draft, ...patch };
    setDraft(next);
    typed.value = { page: pageIndex, slot, label: next.label, icon: next.icon ?? null };
    if (now) {
      write(next);
    } else {
      pending.current = next;
      if (timer.current) clearTimeout(timer.current);
      timer.current = setTimeout(() => pending.current && write(pending.current), 450);
    }
  };
  // Leaving the key writes what was still being typed.
  useEffect(
    () => () => {
      if (pending.current) write(pending.current);
      typed.value = null;
    },
    [],
  );
  // Another key was picked: its fields come up in the same place.
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => void play(box.current, [{ opacity: 0.25 }, { opacity: 1 }], { duration: T.move, easing: E.out }), []);

  const action = actions.find((a) => a.kind === draft.kind) ?? null;
  const editable = key?.editable ?? true;
  const fromResult = draft.check !== null && draft.check !== undefined && draft.check === draft.value && draft.kind === "run";
  const hasCheck = (draft.check !== null && draft.check !== undefined) || checking;
  const count = page.keys.length;

  return (
    <div class="editor" data-editor={slot} ref={box}>
      <div style={`display:flex;justify-content:space-between;align-items:baseline;margin-top:${props.flush ? 0 : 20}px`}>
        <span style="font:700 17px 'Chakra Petch';color:var(--txt)">{draft.label || (key ? "Key" : "Empty key")}</span>
        <span class="mono dim">{`key ${slot + 1} of ${count}`}</span>
      </div>
      <label class="fld" style="display:block">
        <span class="lbl">Label</span>
        <input class="inp" value={draft.label} maxLength={24} data-field="label" onInput={(e) => change({ label: e.currentTarget.value })} />
      </label>
      <div class="fld" style="display:flex;align-items:center;justify-content:space-between">
        <span class="lbl" style="margin:0">
          Colour
        </span>
        <div style="display:flex;gap:11px;align-items:center" role="radiogroup" aria-label="Colour">
          {tones.map((tone) => (
            <button
              role="radio"
              aria-checked={draft.tone === tone.id}
              aria-label={toneName(tone.id)}
              title={toneName(tone.id)}
              class={`sw${draft.tone === tone.id ? " on" : ""}`}
              style={`background:${tone.colour}`}
              data-tone={tone.id}
              onClick={() => change({ tone: tone.id }, true)}
            />
          ))}
        </div>
      </div>
      <div class="fld" style="position:relative">
        <span class="lbl">When tapped</span>
        <button class="inp pick" style="justify-content:space-between;width:100%" aria-haspopup="listbox" aria-expanded={menu === "action"} disabled={!editable} data-field="kind" onClick={() => setMenu(menu === "action" ? null : "action")}>
          {action?.name ?? (draft.kind === "steps" ? "Several steps" : draft.kind ? draft.kind : "Nothing")}
          <span style="color:var(--dim);display:flex">
            <Icon name="back" size={12} turn={270} />
          </span>
        </button>
        {menu === "action" ? (
          <div class="menu" role="listbox">
            {actions.map((a) => (
              <button
                role="option"
                aria-selected={a.kind === draft.kind}
                class={a.kind === draft.kind ? "on" : ""}
                data-kind={a.kind}
                onClick={() => {
                  setMenu(null);
                  if (a.kind !== draft.kind) change({ kind: a.kind, value: "", check: null }, true);
                }}
              >
                {a.name}
              </button>
            ))}
          </div>
        ) : null}
      </div>
      {editable ? (
        <label class="fld" style="display:block">
          <span class="lbl">{action?.field ?? "Value"}</span>
          <input
            class={`inp${action?.mono === false ? "" : " mono"}`}
            value={draft.value}
            placeholder={action?.hint}
            spellcheck={false}
            data-field="value"
            onInput={(e) => {
              const value = e.currentTarget.value;
              // "From the result" means the same command; it follows what is typed.
              change(fromResult ? { value, check: value } : { value });
            }}
          />
        </label>
      ) : (
        <p class="dim" style="margin-top:16px;font-size:13px">
          This key does more than one plain thing ({keySummary(draft.kind, draft.value) || "several steps"}). Its action is edited in deck.json; the label, colour and icon can be changed here.
        </p>
      )}
      <div class="set" style="margin-top:18px">
        <span style="flex:1;color:var(--txt)">{fromResult || !hasCheck ? "Light up from the result" : "Light up from a check"}</span>
        <button
          class={`tg${hasCheck ? " on" : ""}`}
          role="switch"
          aria-checked={hasCheck}
          aria-label="Light up"
          data-field="check"
          onClick={() => {
            if (hasCheck) {
              setChecking(false);
              change({ check: null }, true);
            } else if (draft.kind === "run" && draft.value.trim() !== "") {
              change({ check: draft.value }, true);
            } else {
              setChecking(true);
            }
          }}
        />
      </div>
      {hasCheck && !fromResult ? (
        <label class="fld" style="display:block;margin-top:10px">
          <span class="lbl">Lit when this succeeds</span>
          <input class="inp mono" value={draft.check ?? ""} placeholder="systemctl --user is-active syncthing" spellcheck={false} data-field="check-command" onInput={(e) => change({ check: e.currentTarget.value === "" ? null : e.currentTarget.value })} />
        </label>
      ) : null}
      {key?.allowed ? (
        <div class="set" style="margin-top:12px;color:var(--dim);font-size:13px;gap:8px">
          <span style="color:var(--acc);display:flex">
            <Icon name="allow" size={14} />
          </span>
          Allowed by you. Changing it asks again.
        </div>
      ) : key?.waits ? (
        <div class="set" style="margin-top:12px;color:var(--dim);font-size:13px;gap:8px">
          <span style="color:var(--att);display:flex">
            <Icon name="needs-you" size={14} />
          </span>
          Waits for your Allow before a board will run it.
        </div>
      ) : null}
      <div class="keytools">
        <div style="position:relative">
          <button class="lnk" aria-haspopup="true" aria-expanded={menu === "icon"} data-action="pick-icon" onClick={() => setMenu(menu === "icon" ? null : "icon")}>
            Icon
          </button>
          {menu === "icon" ? (
            <div class="menu icons" role="listbox" aria-label="Icon">
              {keyIcons.map((name) => (
                <button
                  role="option"
                  aria-selected={draft.icon === name}
                  aria-label={name}
                  title={name}
                  class={draft.icon === name ? "on" : ""}
                  data-icon={name}
                  onClick={() => {
                    setMenu(null);
                    change({ icon: name }, true);
                  }}
                >
                  <Icon name={name} size={20} />
                </button>
              ))}
            </div>
          ) : null}
        </div>
        {key ? (
          <button class="lnk dimmer" data-action="clear-key" onClick={() => void send({ op: "deckClear", page: pageIndex, slot })}>
            Remove this key
          </button>
        ) : null}
      </div>
    </div>
  );
}
