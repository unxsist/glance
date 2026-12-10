# Glance desktop

One app for macOS, Linux and Windows, built with [Tauri 2](https://tauri.app). It is the window and the
tray icon; the engine (`glanced`, in `app/`) stays what it is and does the work. It does everything the
Mac app in `app/Sources/Glance` does: boards with their pages, looks and Wi-Fi, a picture or video
dropped on a board, agents with their hooks and other machines, the deck, making a page, widgets, the
wall, flashing, agent access, the screen mirror and the self-test, and a tray icon. The table at the
end maps the one onto the other. How to install and use it: [docs/desktop-app.md](../docs/desktop-app.md).

```
desktop/
  src/engine/     the typed client for the engine's Studio API (no UI, no Tauri)
  src/app/        what the views read: the session, live screens, routes, words, the screen mirror
  src/views/      Boards, first run, Agents, Deck, Pages, Wall, Flash, Settings, connect states, the tray popover
  src/theme/      the look ("Instrument"): tokens, fonts, painted parts, motion
  src-tauri/      the Rust side: the engine process, the socket pipe, the tray, folders, open at login, screen capture
  scripts/        the engine test, the pixel check, screenshots, the recorder, the side-binary step
  tests/          unit tests for the client; frames/ holds the frames for the pixel check
```

## Run it

Everything needs Node 22 or newer and `npm ci` in this folder first.

**Any OS, in a browser (no Rust needed).** Start an engine, then the dev server with its address:

```sh
glanced run --virtual 2 --cockpit sample --no-serial          # or your running Glance
GLANCE_ENGINE=http://127.0.0.1:47474 npm run dev
# open http://127.0.0.1:1420/#token=<the token from control.json>
```

Without an engine, `http://127.0.0.1:1420/?sample=boards` shows the built-in sample engine. It has more
states: `wall` (three boards hung as one), `make` (a page waiting to be installed), `refuse` (an engine
that turns widgets and made pages down, with its reason), `deck`, `flash`, `quiet` and `empty`.

**macOS and Linux, the app.** Needs Rust (rustup) and Swift 6.

```sh
npm run sidecar        # builds glanced and glancectl (release) into src-tauri/binaries/
npm run tauri dev      # or: npm run tauri build
```

Linux also needs the WebKitGTK and tray packages. Debian and Ubuntu:
`libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev libxdo-dev libssl-dev patchelf build-essential pkg-config`.
Arch: `webkit2gtk-4.1 libayatana-appindicator librsvg xdotool`.
Sharing a screen with the screen mirror goes through the desktop portal: `xdg-desktop-portal` with your
desktop's backend, PipeWire, and GStreamer's PipeWire element (`gstreamer1.0-pipewire` on Debian and
Ubuntu, `gst-plugin-pipewire` on Arch).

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

Both installers put the app in `C:\Program Files\Glance` for every account (the setup `.exe` has
`installMode` `perMachine` for that), never in `%LOCALAPPDATA%\Glance`, where the engine keeps its
files: installing, updating and uninstalling leave those alone.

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
| `GLANCE_WIDGETS` | the engine | The example widgets that Pages, Widgets, Install examples copies. The app sets it to its bundled `Widgets` folder. |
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
  `Assets`, the firmware images (`docs/flash`, as `Firmware`) and the example widgets (as `Widgets`)
  as resources; the app points the engine at them, and Settings can restart the engine it started.
  On Linux and Windows `npm run sidecar` links the Swift runtime into the two programs
  (`--static-swift-stdlib`), so they need no Swift libraries beside them. On Windows that runtime uses
  Microsoft's C++ runtime, so `msvcp140.dll` and `vcruntime140.dll` from Visual Studio's
  redistributable files go beside them in the installer.
- **The tray** (`src-tauri/src/tray.rs`). A menu everywhere: what needs you, each board with its
  pages, Open Glance, Quit. On macOS and Windows a left click opens the popover (`tray.html`), a small
  window of its own that takes the height of what it shows: what needs you, a page being made or
  waiting to be installed, machines that are not reached, and every board with its quick pages. Linux
  trays only do menus. Closing the window keeps the app in the tray.
- **Files, folders and open at login** (`src-tauri/src/system.rs`). Show in the file manager, a folder
  picker for the media and widget folders, and open at login: an autostart entry on Linux, a launch
  agent on macOS, the Run key on Windows. Started at login, the app waits in the tray.
- **The screen mirror** (`src/app/mirror.ts`). The engine's `screen-mirror` page shows what the app
  sends it: the app captures, fits the picture into 320 by 240 and sends it over the socket, at the
  chosen rate while a board shows the page and once a second otherwise. On Linux and Windows the web
  view captures, and the system asks what to share, the whole screen or one window: on Linux through
  the desktop portal and PipeWire (`src-tauri/src/system.rs` lets the web view ask for a screen and
  nothing else), on Windows through WebView2. The web view on macOS cannot capture the screen, so there
  the Rust side takes the main display through CoreGraphics (`src-tauri/src/capture.rs`), after the
  Screen Recording permission.
- **UI library: Preact with signals.** About 4 kB, typed JSX with nothing but the bundler's own
  transform, and the model everybody knows from React, so the views stay close to the mock-up markup.
  No CSS framework: the look is two style sheets taken from the mock-ups.

## The look

Look B, "Instrument", from the UI mock-ups: its tokens, fonts and painted parts are in `src/theme` and
`src/assets`, and the views use the mock-up's class names so its markup ports nearly as is. The default
window is 1280 by 800, like the frames.

The window wears the boards' global theme. Its colours are the `--p-*` tokens in `src/theme/palette.css`,
switched by `data-theme` on the document (`src/app/theme.ts`); the look's own names (`--acc`, `--soft`, ...)
stay on `.B` as those tokens. Neon is the mock-ups' look exactly; `scripts/themes.py` derives amber and
matrix from it (each colour's hue moved to the theme's, lightness and saturation kept) and recolours the
painted art into `art/b/<theme>/` the same way. Use a token, not a colour, in a style sheet or a view, and
run `uv run --with pillow python scripts/themes.py` after changing a colour or a picture in `art/b`.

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
frames are 1x). Boards' frame is the redesigned view's own still (the board on a stage, its pages
underneath, an inspector beside it), taken from this renderer; the others are the mock-ups' frames.
What is left after the exact pass:

| View | Mean | Visibly off | Without screens | What it is |
| --- | --- | --- | --- | --- |
| Boards | 0.00% | 0.00% | 0.00% | Nothing: the frame is this view's own still. |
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

Where the mock-up and the engine disagree the engine wins, and the sample follows the mock-up: a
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
(its `HOME`, the agents' settings folders, on Windows also `LOCALAPPDATA` and `APPDATA`, and config paths point into a temporary
folder, no serial port is opened), then checks
that Boards lists them with live pictures, that a page pick, upside-down, a rename and a drag reach
the engine, that a page dragged in its row moves on the board, comes off with its ×, goes back on from
the shelf and returns to the default list (an agent page has no ×),
that Allow answers a waiting permission, that a label typed in the Deck editor lands in `deck.json`,
that Settings changes the colours and the night, that Flash names the engine's firmware and refuses a
port that is not there, that Add a board shows this computer's Wi-Fi side, that two boards become a wall and its test
card goes up, that Pages lists the widget runtimes and installs the examples, that a hook's change
shows as a diff (the test never applies it), that Agent access shows the token and sends a test card,
that a shared screen reaches a board, that the self-test reports, and that the app says so when the
engine goes away. On Linux, Foundation takes the home folder from the user database, not from
`HOME`: an engine under test needs its `--control-config` (and `--config`) passed, or it writes
`control.json` into the real home.

CI builds the app on Linux (`.deb`), macOS (`.app`) and Windows (`.msi` and a setup `.exe`), runs all
of the above and checks that the bundle carries `glanced`, `glancectl` and the firmware: the
`desktop-linux`, `desktop-macos` and `desktop-windows` jobs.
On macOS the pixel check only reports (Chrome draws text with CoreText there); both jobs keep the
pictures as an artifact.

## The Mac app, here

| Mac app | Here | What it does |
| --- | --- | --- |
| Boards: live mirrors, touch, pages, Boot | Boards | Every board along the top with its live picture; the picked one large, click and drag to touch. Its pages underneath: show one, drag to reorder, take off, add from the shelf, back to the default list. Beside it: rename, brightness, upside-down, its own colours, the light, the line, the firmware with Update, the BOOT button of a virtual board, remove a virtual board. |
| Boards: drop a picture or video | Boards | Drop one on a board, or choose one: Colour or Holo, and Stop for a video. |
| + Virtual board | Boards, Add a board | USB, Wi-Fi or a virtual one. |
| First run | Boards, when empty | Plug one in, a board that needs firmware, or open a virtual one. |
| Wall | Wall | The wall as the boards draw it, spacing with the test card, Arrange by tapping or Use this order, Identify, the wall page, pinned boards, what happens when an agent needs you; without a wall, make one from the boards you pick. |
| Wi-Fi | Boards: a board's Connection, and Add a board | Set a board up over USB, a board on Wi-Fi with its signal, network, address and pairing, Refresh, Forget network, Unpair (also for a paired board that is away), and this computer's listener. |
| Agents: sessions, what waits on you | Agents | Running and finished sessions by machine, and Allow, Always allow and Deny from the app. Questions go to a board, or open in OpenCode. |
| Agents: hooks, other machines | Agents | Which agents report; Install, Update and Remove show the exact change as a diff first and keep a backup. Pair another machine with its address and code. |
| Make a page | Pages, Make | Describe it, with the agent, the board and the cost limit; its steps and drafts while it works; the page in all three themes, what its code does and the code itself; Install, Discard, Change. |
| Widgets | Pages, Widgets | Each widget with its state and last error, show it on a board, Reveal, the folder, the runtimes found, Install examples. An engine that does not run widgets says why. |
| Deck | Deck | Pages of keys, edit a key (label, colour, action, icon, a check that lights it), swap by dragging, add a page, Allow a new key from `deck.json`. |
| Flash | Flash | A board on USB, the firmware it gets, a confirm step, progress and the flasher's log. |
| Agent access | Settings, Agent access | The control API's address and token, `glancectl` and `glanced` linked into a folder on the PATH, MCP set-ups for OpenCode, Claude Code and Codex, Send a test card. |
| Settings | Settings, General | Colours for every board, the night, open at login, the media and widget folders, the network and port, the engine's log, restart the engine. |
| Screen mirror | Settings, Screen mirror | Share a screen or a window, Holo or Colour, the rate, and which boards show it. |
| Self-test | Settings, Self-test | The engine's checks, line by line: the system, config, assets, firmware, tools, serial ports, boards, Wi-Fi, the control API, agents and widgets, with Copy the report. |
| Menu bar item | Tray | A menu on all three systems and a popover on macOS and Windows: what needs you, a page being made, machines not reached, boards and their pages, open, quit. |

## The engine on Windows

The Windows app carries the same engine as on macOS and Linux, `glanced.exe` and `glancectl.exe`,
with small platform files where Windows works differently:

- **Folders.** Everything lives in `%LOCALAPPDATA%\Glance` (config, `control.json`, `hosts.json`),
  with `State\` and `Cache\` inside; only your account can read it. The program itself is in
  `C:\Program Files\Glance`. Agent hooks go where each agent reads them (`%USERPROFILE%\.claude`,
  `.codex`, `.config\opencode`), and T3 Code is found in `%USERPROFILE%\.t3`.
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
- **Printers, now playing, widgets and making a page** work as on the other systems: printers through
  Windows' own TLS, now playing from the media controls. While a page is being made, its code runs
  in Glance's own Windows sandbox, `glanced confine`: your account lowered to low integrity, in a job
  object ([how it compares](../docs/make.md#the-sandbox-on-each-system)).
