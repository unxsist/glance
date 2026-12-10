# How the app moves

An instrument, not a game HUD. Motion says that something changed and where it
went; it never decorates. Everything at rest is exactly the still picture the
pixel check compares with the mock-ups, so a layer that only exists to move is
invisible until it does.

## The system

Six durations, three curves, one distance. The numbers live in two places that
must agree: `src/app/motion.ts` (`T`, `E`) and `src/theme/motion.css`
(`--t-*`, `--e-*`).

| Token   | ms  | Used for |
|---------|-----|----------|
| `press` | 90  | A control going down under the finger. |
| `quick` | 140 | Hover, focus, a light changing, a control coming back up. |
| `move`  | 240 | Something that travels: the rail marker, a row closing a gap, a switch, two keys changing places. |
| `enter` | 320 | A card or row arriving: up 8 px out of nothing. |
| `leave` | 200 | A card or row leaving: fades out under what stays, 1.5% smaller. |
| `slow`  | 600 | A board's screen coming up or going dark; one ring leaving a light. |
| `hold`  | 900 | How long an answered request stays, saying what was answered, before it closes. |

| Curve    | Value | Used for |
|----------|-------|----------|
| `out`    | `cubic-bezier(.2,.8,.2,1)` | Anything arriving or lighting up: fast, then settles. No overshoot anywhere. |
| `in`     | `cubic-bezier(.5,0,.9,.4)` | Kept for things that leave on their own. |
| `travel` | `cubic-bezier(.6,0,.2,1)` | Between two places: the marker, a row moving, a switch's knob. |

Distances: arrive from 8 px below; press down 1 px and to 98.5%; small things
(icons, swatches, page keys) press to 86-92%.

Stagger: the parts of a view 50 ms apart; the rows of the tray 28 ms; the keys of
a deck page 14 ms; a list's first picture 40 ms.

## Rules

- Transform and opacity only. Colour changes (`quick`) are the one exception,
  on text and small fills.
- Nothing moves on its own except the backdrop, a light that asks for
  something, and a flash with nothing to count yet (a light running along its
  track). Everything else answers a change.
- A row that arrives waits about half a `move` when others have to make room,
  so it never fades in on top of a row still sliding away.
- What the user answered stays for `hold`, in the accent, saying "Allowed" or
  "Denied" in the buttons' place. The user sees the answer land before it goes.
- `prefers-reduced-motion: reduce` turns all of it off: transitions and
  animations become instant (last rule of `motion.css`), and the helpers in
  `motion.ts` do nothing (`still()`). The app still works and still shows
  every state; it just doesn't travel between them.
- Keyboard focus is always drawn (a 2 px ring in the accent at 55%), with no
  delay. Fields light their edge while the caret is in them.

## What moves, where

| Where | What | How |
|-------|------|-----|
| Rail | The marker (bar and its light) travels from the place left to the place picked. Icons press. | `useMarker` FLIPs the `::before`/`::after` of `.on`; `move`, `travel`. |
| Any view | Arriving at it: title, then each column, rising 8 px. | `useArrival`, `enter`, 50 ms apart. |
| Agents | A request arrives: rows below slide down, then the card rises in; its amber edge is struck once (a glow that fades over `hold`). The rail's count and the title line roll over. | `useFlow`, `.strike`, `useTick`. |
| Agents | Allow / Deny: the button presses; the buttons give way to "Allowed" (accent edge, accent strike) or "Denied" (grey edge); after `hold` the card leaves and everything below closes the gap. | `useHold`, `useFlow`. |
| Agents | Sessions start, change and finish: new rows arrive at the top of Running, finished ones leave, counts roll over, a machine's session count ticks. "Reporting to Glance": the tick lands when an agent starts reporting. | `useFlow`, `Tick`, `usePulse`. |
| Boards | Picking a board along the top: the marker under the tiles travels, the board's stage, pages and inspector come up in place. Boards that come and go slide the others aside; a tile's status and page roll over. | `useMarker`, `useFlow`, `useTick`, fade `move`. |
| Boards | A board shows another page: its picture comes up again from 30%, on the stage, in its tile along the top, in the page row and in the tray; the "On screen" badge moves to that page. | `LiveCanvas` `usePulse`, `move`. |
| Boards | Pages: a page picked up leaves an empty place and follows the pointer (fading up over `quick`); the others slide to where it would land, and back on Escape. Let go on the shelf and it leaves the row; a chip dragged from the shelf opens a place for itself. The × shows under the pointer or the keyboard, never while dragging. Alt+arrows move a page the same way. | `useFlow`, `.pghost`, CSS. |
| Boards | A board drops: its screen dims to 20% over `slow`, its light goes hollow. Connecting: 50%, the light pings. Live again: the screen comes up and one ring leaves the light. | `.away` / `.wait`, `StatusDot`. |
| Boards | Switch: the knob travels (`move`, `travel`) and squeezes while held. Slider knob grows a little under the pointer, presses when held. Colour swatches and board tiles press under the finger. | CSS. |
| Deck | Selecting a key: the lit frame crossfades in (`quick`), the old one fades out; hover lights a key to 40%; a press flashes the painted pressed face to 20% and presses the key to 98%. The editor comes up in place. | `::before` / `::after` / `.face`. |
| Deck | Editing: the label being typed shows on the key at once. Two keys dragged onto each other travel to each other's place. Another page of keys comes in key by key; the tab marker travels. | `typed` signal, FLIP. |
| Deck | A new key that waits: Allow presses, "Allowed" holds, the card leaves. | `useHold`, `useFlow`. |
| Flash | Picking a board or a firmware: the picked one lights (`quick`), the option's radio presses. Flash asks first, in place. While it connects and erases a light runs along the track; writing, the fill travels with every step and the percentage and the stage roll over; the log follows its last line. | `.track`, `useTick`. |
| Settings | Colours: the chip presses and the picked one lights (`quick`). The night's brightness slider and the switches move as on Boards. | CSS. |
| Tray | Opening: header, request, boards and footer come in from the top, 28 ms apart. Answering works as on Agents; the next request takes the card's place. The quick page keys' marker travels. | `popoverOpened`, `useHold`, `useMarker`. |
| Controls | Buttons: brightness up under the pointer (filled ones gain their glow), down 1 px and 98.5% under the finger. Links: the underline fades in. Swatches grow under the pointer. Menus open from their edge (`quick`). | CSS. |
| Backdrop | The blurred city drifts 2.4% and grows 6% over 96 s and back, getting a little brighter, in 480 steps (five repaints a second, each far below a pixel). | `.B::before`. |
| Lights | A light that asks for something (the rail's count, the tray's "need you", "Looking for boards on USB") lets one ring go every 2.8 s. | `.dot.ping`. |

## Where it lives

- `src/app/motion.ts`: the tokens and the helpers. `play`, `enter`, `tick`;
  hooks `useFlow` (arrive / move / leave for a list the engine rewrites, by
  `data-flow` keys; a leaving element is kept as its own ghost, live canvases
  included), `useMarker`, `useHold`, `useTick`, `usePulse`, `useArrival`.
- `src/theme/motion.css`: tokens, hover / press / focus, the marker layers, the
  backdrop, lights, and the reduced-motion rule.

## Recordings

`npm run build && npm run record` films every scene in `scripts/scenes.mjs`
(one per row above, plus a 35 s tour) from the sample engine in a headless
Chromium and writes WebM videos to `test-out/record`. `--only a,b` picks
scenes; `--frames-only` and `--encode-only` split capture and encoding.

It stays exact on a slow machine: the page's timers run on a clock the script
turns (installed before the app loads), every animation is set by hand to the
frame's moment, and only then is the picture taken. A frame that takes a second
to capture is still a sixtieth in the video. The browser encodes the video
itself (WebCodecs, VP9, with `webm-muxer`), so nothing beyond Node and a
Chromium is needed. The sample engine is told what boards and agents would say
through `window.__glanceSample` (`ask`, `begin`, `tell`, `setStatus`, `pairAway`).
