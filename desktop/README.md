# Glance desktop

One app for macOS, Linux and Windows, built with [Tauri 2](https://tauri.app). It is the window and the
tray icon; the engine (`glanced`, in `app/`) stays what it is and does the work. This folder is the
foundation: the engine client, the engine as a side process, three views and the tray. The Mac app in
`app/Sources/Glance` still ships; the table at the end says what has moved.

```
desktop/
  src/engine/     the typed client for the engine's Studio API (no UI, no Tauri)
  src/app/        what the views read: the session, live screens, routes, words
  src/views/      Boards, first run, Agents, connect states, the tray popover
  src/theme/      the look ("Instrument"): tokens, fonts, painted parts
  src-tauri/      the Rust side: the engine process, the socket pipe, the tray
  scripts/        the engine test, the pixel check, screenshots, the side-binary step
  tests/          unit tests for the client; frames/ holds the mock-ups' frames for the pixel check
```

## Run it

Everything needs Node 22 or newer and `npm ci` in this folder first.

**Any OS, in a browser (no Rust needed).** Start an engine, then the dev server with its address:

```sh
glanced run --virtual 2 --cockpit sample --no-serial          # or your running Glance
GLANCE_ENGINE=http://127.0.0.1:47474 npm run dev
# open http://127.0.0.1:1420/#token=<the token from control.json>
```

Without an engine, `http://127.0.0.1:1420/?sample=boards` shows the built-in sample engine.

**macOS and Linux, the app.** Needs Rust (rustup) and Swift 6.

```sh
npm run sidecar        # builds glanced and glancectl (release) into src-tauri/binaries/
npm run tauri dev      # or: npm run tauri build
```

Linux also needs the WebKitGTK and tray packages. Debian and Ubuntu:
`libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev libxdo-dev libssl-dev patchelf build-essential pkg-config`.
Arch: `webkit2gtk-4.1 libayatana-appindicator librsvg xdotool`.

The app finds a running engine through `~/.config/glance/control.json` and uses it. When none runs it
starts the bundled `glanced` and stops that one, and only that one, when you quit (from the tray, or
with `kill`; on Linux also when the app is killed outright).

**Windows, the app.** Needs Rust (MSVC), the Visual Studio C++ build tools and WebView2 (part of
Windows 11).

```powershell
npm ci
npm run tauri build    # target\release\glance-desktop.exe, an .msi and a setup .exe
```

There is no engine for Windows (see below), so the Windows app is the window only and says so: it
connects to Glance on another computer (address and token), or shows the sample engine.

### Knobs

| Variable | Read by | What it does |
| --- | --- | --- |
| `GLANCE_ENGINE` | `npm run dev` | The engine the dev server forwards `/v1` and the socket to. |
| `GLANCE_CONTROL_CONFIG` | the app | Another `control.json` than the one in `~/.config/glance`. |
| `GLANCE_ENGINE_BIN` | the app | Another `glanced` than the bundled one. |
| `GLANCE_ENGINE_ARGS` | the app | Extra arguments for the engine it starts, for example `--virtual 2 --no-serial`. |
| `GLANCE_SWIFT_BUILD_PATH` | `npm run sidecar` | Where `swift build` puts its output (default `app/.build`). |
| `GLANCED`, `CHROME` | `npm run test:engine` | The engine binary and the browser to test with. |

## How it fits together

- **The web view does no networking.** The engine refuses a socket from another origin and sends no
  CORS headers, on purpose. So the Rust side opens the WebSocket (`src-tauri/src/pipe.rs`) and passes
  messages through; every bit of protocol lives in TypeScript (`src/engine/client.ts`), where it is
  tested. The same client runs over three carriers: that pipe, a browser WebSocket (dev server and
  tests) and the in-memory sample engine (`src/engine/demo.ts`).
- **States, in plain words.** `finding` → `starting` → `local`, or `remote`, `sample`, `none`; and on
  the connection `connecting`, `connected`, `unreachable` (engine not running), `refused` (no token, or
  a wrong one), `lost` (it was there; reconnecting with back-off). `src/views/Connect.tsx` has a screen
  for each.
- **Live screens.** The engine sends PNG patches per board; `src/app/surfaces.ts` paints them on one
  canvas per board, acknowledges each and asks for a whole picture when one goes missing.
- **The engine as a side process** (`src-tauri/src/engine.rs`). Bundled through Tauri's `externalBin`
  in `tauri.macos.conf.json` and `tauri.linux.conf.json`, with the engine's `Assets` as a resource.
  Windows has no such file, so nothing is bundled there.
- **The tray** (`src-tauri/src/tray.rs`). A menu everywhere: what needs you, each board with its
  pages, Open Glance, Quit. On macOS and Windows a left click opens the popover (`tray.html`), a small
  window of its own; Linux trays only do menus. Closing the window keeps the app in the tray.
- **UI library: Preact with signals.** About 4 kB, typed JSX with nothing but the bundler's own
  transform, and the model everybody knows from React, so the views stay close to the mock-up markup.
  No CSS framework: the look is two style sheets taken from the mock-ups.

## The look

Look B, "Instrument", from the UI mock-ups: its tokens, fonts and painted parts are in `src/theme` and
`src/assets`, and the views use the mock-up's class names so its markup ports nearly as is. The default
window is 1280 by 800, like the frames.

The sample engine holds exactly the mock-ups' data, and there is an address per frame:

| Frame | Address |
| --- | --- |
| `b-1-boards` | `index.html?sample=boards#/boards` |
| `b-2-first-run` | `index.html?sample=empty#/boards` |
| `b-3-agents` | `index.html?sample=boards#/agents` |
| `b-4-deck` | `index.html?sample=deck#/deck?page=2&key=3` |
| `b-5-tray` | `tray.html?sample=boards`, and `tray.html?sample=quiet` with nothing waiting |

**The pixel check.** `npm run test:pixels` (after `npm run build`) renders each of them in headless
Chromium at the frame's size and compares it with the frame in `tests/frames`. Per view it prints the
average difference per colour channel, the share of pixels that differ visibly, and that share again
without the board screens; it writes the result, the reference and a diff picture to
`test-out/pixels`, and fails when a view is over its budget. `--where` names the places that differ,
`--only b-3-agents` runs one view, `--scale 2` renders at twice the density (no budget there: the
frames are 1x). What is left after the exact pass:

| View | Mean | Visibly off | Without screens | What it is |
| --- | --- | --- | --- | --- |
| Boards | 0.05% | 0.10% | 0.00% | The three board screens: a live canvas here, a scaled `<img>` in the mock-up. |
| First run | 0.00% | 0.00% | 0.00% | Nothing. |
| Agents | 0.00% | 0.00% | 0.00% | Nothing above 8 of 255 in a channel. |
| Deck | 0.02% | 0.01% | 0.00% | The board screen. |
| Tray, a request waiting | 0.06% | 0.01% | 0.00% | The two board screens. |
| Tray, nothing waiting | 0.26% | 0.95% | 0.00% | The two board screens, larger in this state. |

The popover is compared inside its own box; the six pixels at each round corner are left out, since
the desktop shows through there. Three things the check taught, kept as rules: a sentence is one text
node (two nodes are shaped apart and land a fraction of a pixel off), a link inside a sentence is an
inline `<a>` (`TextLink`), not a button, and a board's picture is drawn into a canvas with one pixel
per screen pixel of its box.

Where the mock-up and the engine disagree the engine wins, and the sample follows the mock-up: the
mock-up's "Add a board" opens a line saying USB boards add themselves plus "Open a virtual one"; a
question is answered "on Desk, or open it in OpenCode" only when that agent has a page to open; the
deck editor's "Light up from the result" is a key whose check is its own command, and any other check
gets its own field.

## Tests

```sh
npm run typecheck      # tsc
npm test               # the client, the protocol and the sample engine (Vitest)
npm run build          # type check, then the bundle in dist/
npm run test:pixels    # every mock-up view against its frame (see "The pixel check")
npm run test:engine    # the built front end against a real glanced, in headless Chromium
```

`test:engine` starts `glanced` with two virtual boards and the sample agents on a throwaway config
(its `HOME` and config paths point into a temporary folder, no serial port is opened), then checks
that Boards lists them with live pictures, that a page pick, upside-down and a drag reach the engine,
that Allow answers a waiting permission, and that the app says so when the engine goes away.

CI builds the app on Linux (`.deb`) and macOS (`.app`), runs all of the above and checks that the
bundle carries `glanced` and `glancectl`: the `desktop-linux` and `desktop-macos` jobs.

## What has moved from the Mac app

| Mac app | Here | Status |
| --- | --- | --- |
| Boards: live mirrors, touch | Boards | Done: list, live picture, click and drag to touch, page picker, brightness, upside-down. Details (name, line, firmware, remove a virtual board) folded away. |
| Boards: drop a picture or video on a board | | Not yet. |
| Boards: auto-dim, night dim, identify | Boards, folded | Not yet (the engine reports them; no controls). |
| First run | Boards, when empty | Done: plug one in, a board that needs firmware, or open a virtual one. Flashing links to the web flasher. |
| Agents: what waits on you | Agents | Done, and new: allow and deny from the app (the Mac app only showed them). Questions go to a board. |
| Agents: sessions | Agents | Running and finished sessions, by machine. Reply, stop and start an agent: not yet. |
| Agents: hooks ("Reporting to Glance"), other machines, pairing | | Not yet. |
| Menu bar item | Tray | Done as a menu (all three systems) and a popover (macOS, Windows): boards, pages, what needs you, open, quit. Not checked on a Mac. |
| Wall | Wall | Not yet. |
| Wi-Fi | Boards | Not yet. Wi-Fi boards show as such; setting one up stays in the Mac app. |
| Make a page | Pages | Not yet. |
| Widgets | Pages | Not yet. |
| Deck | Deck | Not yet. |
| Flash | Flash | Not yet; first run links to the web flasher. |
| Agent access (control API, MCP, glancectl) | Settings | Not yet. |
| Settings: look, open at login, folders, control server, log | Settings | Not yet. |
| Screen mirror | | Not yet; needs screen capture on each system. |
| Self-test, automation (`--studio-shot`) | `scripts/shots.mjs`, `test:engine` | Replaced for the views that exist. |

Places that are not built are hidden from the rail, except in sample mode, where they show a "not
yet" page so every route exists.

## An engine for Windows

Not ported; this is what a port would take. The engine is about 64,000 lines of Swift outside the Mac
app. Swift itself runs on Windows and the pure parts (protocol, rendering, pages, the cockpit model)
should compile as they are, but 31 files import Glibc or Darwin directly, and five areas are POSIX all
the way down:

1. **Serial** (`GlanceSerial`, about 1,100 lines): termios, `open`/`read`/`poll`, discovery through
   IOKit and `/sys`. Windows needs `CreateFile`, `SetCommState`, overlapped I/O and SetupAPI.
2. **Sockets** (`GlanceControl/Sockets.swift`, `GlanceProtocol/Wireless/Sockets.swift`): BSD sockets
   with `poll`. Winsock is close, but every call and error path changes.
3. **Processes**: starting agents and widgets, pipes, signals, process groups (`ChildProcess`,
   `HostProcess`, `MakeAgents`). Windows has no `fork`, no signals; it needs `CreateProcess` and job
   objects.
4. **The widget sandbox**: `sandbox-exec` on macOS, `bwrap` on Linux. Windows has nothing equal that
   is as cheap; AppContainer is a project of its own.
5. **The desk**: now playing (MPRIS, AppleScript), system stats (`/proc`, Mach), desk actions, and
   the `~/.config` paths.

One try with Swift 6.4 on Windows 11 confirms the order of work: `swift build --product glanced` gets
through `GlanceControl` and `GlanceCore` and stops in `GlanceSerial`, the first module that needs
POSIX (`realpath`, termios).

A fair guess: two weeks for USB boards, agents and the control API; four to six for everything but
the widget sandbox. Until then a Windows machine can drive a board that hangs off a Mac or a Linux
box, or one on Wi-Fi through that engine.
