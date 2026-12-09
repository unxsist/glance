# Glance desktop

One app for macOS, Linux and Windows, built with [Tauri 2](https://tauri.app). It is the window and the
tray icon; the engine (`glanced`, in `app/`) stays what it is and does the work. This folder is the
foundation: the engine client, the engine as a side process, Boards, Agents, Deck, Flash, Settings
and the tray. The Mac app in
`app/Sources/Glance` still ships; the table at the end says what has moved.

```
desktop/
  src/engine/     the typed client for the engine's Studio API (no UI, no Tauri)
  src/app/        what the views read: the session, live screens, routes, words
  src/views/      Boards, first run, Agents, Deck, Flash, Settings, connect states, the tray popover
  src/theme/      the look ("Instrument"): tokens, fonts, painted parts, motion
  src-tauri/      the Rust side: the engine process, the socket pipe, the tray
  scripts/        the engine test, the pixel check, screenshots, the recorder, the side-binary step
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

**Windows, the app.** Needs Rust (MSVC), the Visual Studio C++ build tools, Swift 6 for Windows and
WebView2 (part of Windows 11).

```powershell
npm ci
npm run sidecar        # glanced.exe and glancectl.exe (release) into src-tauri\binaries\
npm run tauri build    # target\release\glance-desktop.exe, an .msi and a setup .exe
```

On Windows the app looks for `%LOCALAPPDATA%\Glance\control.json` and otherwise starts its bundled
`glanced.exe` the same way, without a console window. That engine stops when the app quits or dies:
it holds a pipe from the app and stops cleanly when the pipe closes (`--stop-on-eof`).

### Knobs

| Variable | Read by | What it does |
| --- | --- | --- |
| `GLANCE_ENGINE` | `npm run dev` | The engine the dev server forwards `/v1` and the socket to. |
| `GLANCE_CONTROL_CONFIG` | the app | Another `control.json` than the one in `~/.config/glance` (`%LOCALAPPDATA%\Glance` on Windows). |
| `GLANCE_ENGINE_BIN` | the app | Another `glanced` than the bundled one. |
| `GLANCE_ENGINE_ARGS` | the app | Extra arguments for the engine it starts, for example `--virtual 2 --no-serial`. |
| `GLANCE_FIRMWARE` | the engine | The firmware Flash offers (laid out as `docs/flash`). The app sets it to its bundled `Firmware` folder. |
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
  in `tauri.macos.conf.json`, `tauri.linux.conf.json` and `tauri.windows.conf.json`, with the engine's
  `Assets` and the firmware images (`docs/flash`, as `Firmware`) as resources; the app points the
  engine at both. On Linux and Windows `npm run sidecar` links the Swift runtime into the two programs
  (`--static-swift-stdlib`), so they need no Swift libraries beside them. On Windows that runtime uses
  Microsoft's C++ runtime, so `msvcp140.dll` and `vcruntime140.dll` from Visual Studio's
  redistributable files go beside them in the installer.
- **The tray** (`src-tauri/src/tray.rs`). A menu everywhere: what needs you, each board with its
  pages, Open Glance, Quit. On macOS and Windows a left click opens the popover (`tray.html`), a small
  window of its own that takes the height of what it shows; Linux trays only do menus. Closing the
  window keeps the app in the tray.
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

## Motion

Six durations and three curves, transform and opacity only; everything at rest looks exactly like the
stills, and the pixel check runs with motion off. `MOTION.md` lists what moves, where and why.
`npm run record` films the scenes in `scripts/scenes.mjs` (headless, a frame at a time on an in-page
clock, encoded in the browser to WebM): `--only flash,settings`, `--out dir`.

## Tests

```sh
npm run typecheck      # tsc
npm test               # the client, the protocol and the sample engine (Vitest)
npm run build          # type check, then the bundle in dist/
npm run test:pixels    # every mock-up view against its frame (see "The pixel check")
npm run test:engine    # the built front end against a real glanced, in headless Chromium
```

`test:engine` starts `glanced` with two virtual boards and the sample agents on a throwaway config
(its `HOME`, on Windows also `LOCALAPPDATA` and `APPDATA`, and config paths point into a temporary
folder, no serial port is opened), then checks
that Boards lists them with live pictures, that a page pick, upside-down and a drag reach the engine,
that Allow answers a waiting permission, that a label typed in the Deck editor lands in `deck.json`,
that Settings changes the colours and the night, that Flash names the engine's firmware and refuses a
port that is not there, and that the app says so when the engine goes away. On Linux, Foundation takes
the home folder from the user database, not from `HOME`: an engine under test needs its
`--control-config` (and `--config`) passed, or it writes `control.json` into the real home.

CI builds the app on Linux (`.deb`), macOS (`.app`) and Windows (`.msi` and a setup `.exe`), runs all
of the above and checks that the bundle carries `glanced`, `glancectl` and the firmware: the
`desktop-linux`, `desktop-macos` and `desktop-windows` jobs.
On macOS the pixel check only reports (Chrome draws text with CoreText there); both jobs keep the
pictures as an artifact.

## What has moved from the Mac app

| Mac app | Here | Status |
| --- | --- | --- |
| Boards: live mirrors, touch | Boards | Done: list, live picture, click and drag to touch, page picker, brightness, upside-down. Details (name, line, firmware, remove a virtual board) folded away. |
| Boards: drop a picture or video on a board | | Not yet. |
| Boards: auto-dim, night dim, identify | Boards, folded; Settings | Night dim per board in Settings. Auto-dim and identify: not yet. |
| First run | Boards, when empty | Done: plug one in, a board that needs firmware, or open a virtual one. |
| Agents: what waits on you | Agents | Done, and new: allow and deny from the app (the Mac app only showed them). Questions go to a board. |
| Agents: sessions | Agents | Running and finished sessions, by machine. Reply, stop and start an agent: not yet. |
| Agents: hooks ("Reporting to Glance"), other machines | Agents | Done: which agents report, Install for one that does not, and the machines with their sessions. Pairing: not yet. |
| Menu bar item | Tray | Done as a menu (all three systems) and a popover (macOS, Windows): boards, pages, what needs you, open, quit. |
| Wall | Wall | Not yet. |
| Wi-Fi | Boards | Not yet. Wi-Fi boards show as such; setting one up is `glancectl wifi setup`, or the Mac app. |
| Make a page | Pages | Not yet. |
| Widgets | Pages | Not yet. |
| Deck | Deck | Done: pages of keys, edit a key (label, colour, action, icon, a check that lights it), swap by dragging, add a page, Allow a new key from `deck.json`. |
| Flash | Flash | Done: a board on USB, the firmware it gets (a choice only when the engine has more than one channel), a confirm step, progress and the flasher's log. |
| Agent access (control API, MCP, glancectl) | Settings | Open to the network, with the addresses. The token itself and MCP: not yet. |
| Settings: look, open at login, folders, control server, log | Settings | Colours for every board and the night (times, brightness, which boards). Open at login, folders, log: not yet. |
| Screen mirror | | Not yet; needs screen capture on each system. |
| Self-test, automation (`--studio-shot`) | `scripts/shots.mjs`, `test:engine` | Replaced for the views that exist. |

Places that are not built (Pages, Wall) are hidden from the rail, except in sample mode, where they
show a "not yet" page so the rail matches the mock-ups.

## The engine on Windows

The Windows app carries the same engine as on macOS and Linux, `glanced.exe` and `glancectl.exe`,
with small platform files where Windows works differently:

- **Folders.** Everything lives in `%LOCALAPPDATA%\Glance` (config, `control.json`, `hosts.json`),
  with `State\` and `Cache\` inside; only your account can read it. Agent hooks go where each agent
  reads them (`%USERPROFILE%\.claude`, `.codex`, `.config\opencode`), and T3 Code is found in
  `%USERPROFILE%\.t3`.
- **Boards on USB.** COM ports are found through SetupAPI, by the same USB ids as elsewhere, and
  opened with `CreateFile` and `SetCommState`. Windows changes DTR and RTS one at a time, which the
  usual reset into the loader cannot use, so for flashing Glance asks the firmware on the board to
  restart into its loader (docs/serial.md). `glanced ports` lists them, and `glanced flash COM3`
  writes the firmware.
- **The control API and the studio** listen on Winsock, on loopback only unless `--lan` (or the
  setting) says otherwise, and always with the token.
- **Programs Glance starts** (agents, desk actions, Codex for its plan limits) run in a job object,
  so stopping one stops everything it started. A shell command from the deck runs in `cmd.exe`; the
  status line Glance wraps for Claude Code runs where Claude Code would run it, in Git Bash or
  PowerShell.
- **The desk.** System stats come from Windows' own counters; keys, typing, media keys and opening
  apps or links go through `SendInput` and the shell.
- **Secrets.** The Wi-Fi board keys and the Home Assistant token get an access list of their own
  (your account, SYSTEM and Administrators), and a copied file that others could read is made
  private again.
- **Wi-Fi boards** need Windows 11 or Windows Server 2022: the link's ChaCha20-Poly1305 comes from
  CNG, which has it from those versions on.
- **`glancectl mcp`** speaks MCP over stdio as elsewhere, with binary stdin and stdout.
- **Not on Windows yet:** printers, now playing, widgets and making a page. Widgets and making pages
  run code Glance did not write, so they run only in a sandbox (bubblewrap on Linux, the Seatbelt on
  macOS), and Windows has none that Glance uses; there both are off and say why. Every page that
  comes with Glance works.
