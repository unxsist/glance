# Glance

**A desk cockpit for people who run AI coding agents, on a 2.4" touchscreen that costs a few euros.**

Glance turns the ESP32-2432S024, a board from the "Cheap Yellow Display" family, into a small screen beside your keyboard. It shows every OpenCode agent you have running, on any machine. When one needs permission or asks a question, you answer by touch. Between those moments it is a clock, a spend meter, a radar of your agents, or a screen your agents and scripts can draw on.

<p align="center">
  <img src="docs/img/readme/hero.gif" width="880" alt="A yellow ESP32 board on a dark desk cycling through Glance pages: agent cockpit, permission prompt, agent radar, pulse monitor, a question from an agent, digital rain, orbital clock, Game of Life">
</p>

<p align="center">
  <a href="https://unxsist.github.io/glance/">Website</a> ·
  <a href="https://unxsist.github.io/glance/flash/">Flash a board from your browser</a> ·
  <a href="#get-started">Get started</a> ·
  <a href="docs/README.md">Documentation</a>
</p>

Your Mac (or any Linux box, headless) draws every page in full colour and streams it to the board over USB-C. The board is a thin client: it shows pixels and sends touches back. So everything on the screen is ordinary Swift, scripts or JSON on your computer, and the firmware never needs updating to get a new page.

## Status: early, first board running

Be clear about what you are getting. Glance was built in a day on Linux; the first real board came up a day later.

- **Simulated and tested:** the renderer and every page; the wire protocol (the firmware's C decoder is checked against the Swift encoder); the OpenCode integration, against a real OpenCode 2.4.5 server; the agent control API, CLI and MCP server; the engine and daemon with virtual boards.
- **Run on one real board** (an ESP32-2432S024R with an ST7789 panel): the firmware, the serial link at 921600 baud (hundreds of frames, no errors), panel detection, landscape orientation and touch. The first firmware got this panel wrong; 0.1.1 fixes it. See [what the first board taught us](docs/serial.md#first-run-on-a-real-board-2026-12-08).
- **Not yet run on real hardware:** the Swift flasher against a real chip, a capacitive (C) board, an ILI9341 panel batch, the RGB LED and light sensor.
- **macOS app:** built, tested and screenshotted on a macOS 27 runner in CI (309 tests, the app's self-test, every studio tab), with virtual boards. Not yet used on a person's Mac with a real board; the screen mirror's permission prompt and launch at login are untested.

If you have a board and try it, please open an issue with what you see, even if it works. The [flasher page](https://unxsist.github.io/glance/flash/) and [docs/serial.md](docs/serial.md#trying-it-on-a-real-board) list what to check first.

## What it does

### Agent cockpit

<img src="docs/img/readme/cockpit.png" alt="Cockpit page listing agent sessions, and a permission prompt asking to run git push" width="880">

Every OpenCode 2 session on this machine and on paired machines, most urgent first: who needs you, who is running, what each is doing right now, what it costs. Tap a session for its live output. When an agent asks for permission, **ALLOW**, **ALWAYS** and **DENY** are big enough for a thumb; questions from agents become tiles you tap. Quick replies ("run the tests", "commit it"), stop a run, and launch agents from presets are on the board too. A marker in the corner of every page counts what is waiting for you. Claude Code and Codex sessions join through hooks (`glancectl hooks install claude|codex`), with approvals by touch. [docs/cockpit.md](docs/cockpit.md), [docs/opencode.md](docs/opencode.md), [docs/agents.md](docs/agents.md)

### A screen your agents can use

<img src="docs/img/readme/agents.png" alt="An agent asking 'Deploy api to production?' with four answer buttons, and a deploy pipeline drawn by an agent" width="880">

Any agent or script can put notifications, progress bars, metrics, images and drawings on the board, and ask you a question that you answer by touch while the agent waits. Three ways in: an MCP server for OpenCode, Claude Code, Codex and other clients; the `glancectl` CLI for scripts, git hooks and CI; and a small HTTP API. [docs/agent-api.md](docs/agent-api.md)

### Desk pages

<img src="docs/img/readme/desk.png" alt="Six boards: digital clock, orbital clock, agent radar, pulse monitor, burn rate, system vitals" width="880">

Four clock faces (digital, orbital, binary, a dim night face). **Burn**: what your agents cost per hour, with the last hour and the top spenders. **Vitals**: CPU per core, memory, network, battery. **Radar**: every agent as a blip, distance is how long since it last did something. **Pulse**: a patient monitor whose heartbeat is your agents' token throughput, flatlining when they stop. Also digital rain, Conway's Game of Life, a focus timer and a photo and GIF slideshow. **Deck**: big painted keys that run commands, call webhooks and light up from live state ([docs/deck.md](docs/deck.md)). **Now playing**: the track, its artwork and controls for any MPRIS player, or Music and Spotify on a Mac. [docs/screens.md](docs/screens.md)

### Widgets: any script is a page

<img src="docs/img/readme/widgets.png" alt="Two widget pages: a CPU load gauge from a 15-line Python script, and git status of this repository" width="880">

Drop a script in `~/.config/glance/widgets/` and it becomes a page on every board, reloaded when you save it. TypeScript, JavaScript, Python, shell or anything executable: it prints JSON draw commands, gets taps on stdin, and inherits the HUD look. The left one above is the complete example [below](#write-a-widget). [docs/widgets.md](docs/widgets.md)

Or describe it: `glancectl make "my open pull requests and whether their checks pass"` (or **Make a page** in the studio) has your own Claude Code or Codex write the widget, checks that it runs and draws something sensible, shows it on the board while it works, and installs it when you say so. [docs/make.md](docs/make.md)

### Three themes, one painted look

<img src="docs/img/readme/themes.png" alt="The same cockpit page in the Neon, Amber and Matrix themes" width="880">

The chrome is painted art (machined frames, glyph icons, holographic agent portraits), stored in greyscale and re-coloured per theme at draw time. Neon, Amber and Matrix, per board. [docs/hud-kit.md](docs/hud-kit.md)

### Two studios: a Mac app and a browser page

<img src="docs/img/mac/studio-boards.png" alt="The Glance Studio window on macOS: two boards mirrored live in their yellow bezels, with name, status, link statistics, theme and brightness controls" width="880">

The **Mac app** lives in the menu bar and opens a studio window: every board, real or virtual, mirrored live in its bezel (click and drag is touch), pages per board, themes, in-app flashing, agent hosts, widgets, and a page that mirrors a region of your Mac's screen to a board. [docs/mac-app.md](docs/mac-app.md)

<img src="docs/img/web/desktop.png" alt="The browser studio: two live boards in bezels beside a list of agent sessions" width="880">

The **browser studio** is the same thing served by the engine itself, on any machine, phone included. `glanced demo` starts it with two virtual boards and sample agents, so you can try all of Glance with no board and no Mac. [docs/web-studio.md](docs/web-studio.md)

**A wall of boards**: put two to four boards side by side, tap them in order, and one clock, pulse monitor, rain or video runs across all of them, lined up across the bezels; a permission request takes a free board while the rest carry on (`glanced demo --wall`). [docs/wall.md](docs/wall.md)

<details>
<summary>The whole range</summary>

<img src="docs/img/readme/wall.png" alt="Twelve boards showing cockpit, radar, pulse, clock, burn, a drawn deploy pipeline, digital rain, vitals, launcher, progress card, focus timer and orbital clock" width="880">

</details>

## Get started

### 1. Get a board

Search for **ESP32-2432S024** (AliExpress, Amazon and the usual electronics shops; the silkscreen says `ESP32-024`). It is a 2.4" 320x240 touchscreen with an ESP32-WROOM-32 and USB-C. It comes in three variants, all running the same firmware image:

| Variant | Touch | |
|---|---|---|
| ESP32-2432S024**C** | capacitive (CST820) | the nicer one to tap |
| ESP32-2432S024**R** | resistive (XPT2046) | works with a fingernail or stylus |
| ESP32-2432S024**N** | none | display only: cockpit and pages, no answering by touch |

Display panels vary by batch (ILI9341 or ST7789); the firmware detects which at boot. Other Cheap Yellow Display models (the 2.8" ESP32-2432S028, the 3.5" ones) use different pins and are not supported yet. You also need a USB-C cable that carries data, not only power.

### 2. Flash it

Easiest: open **[the browser flasher](https://unxsist.github.io/glance/flash/)** in desktop Chrome or Edge, plug the board in and click Install. The page also covers the "port does not show up" and "screen is garbled" cases.

From a terminal, with the daemon built (see [Run headless](#or-run-headless-on-linux-or-macos)):

```sh
glanced flash /dev/ttyUSB0 docs/flash/glance-esp32-2432s024.bin     # Linux; on a Mac: /dev/cu.usbserial-*
```

With no computer attached, a flashed board shows its own idle clock.

### 3. Install the Mac app

You need an Apple Silicon Mac on macOS 26 or later.

```sh
curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
```

The script downloads the latest release into `~/Applications`, signs it locally (ad hoc, Glance is not notarized), prints a doctor report and starts the app. Plug in the board; it is found by its USB serial bridge (CH340) and starts showing pages. If OpenCode runs on the Mac, the cockpit picks it up by itself. To see what the app sees:

```sh
~/Applications/Glance.app/Contents/MacOS/Glance --doctor
```

### Or run headless, on Linux or macOS

`glanced` is the same engine without a UI. It drives boards on serial ports, and virtual boards when you have none. It needs a [Swift 6 toolchain](https://www.swift.org/install/).

```sh
git clone https://github.com/unxsist/glance && cd glance/app
swift build -c release
.build/release/glanced demo      # two virtual boards, sample agents; prints the studio URL
```

Open the printed URL: the boards are live, and clicking and dragging on them is touch. Add `--lan` to open it from your phone. `glanced run` is the real thing: boards on USB, your OpenCode server, the same studio.

In a second terminal, talk to the boards:

```sh
.build/release/glancectl boards
.build/release/glancectl notify "Hello" "from the terminal" --tone ok
.build/release/glancectl screenshot --out board.png --scale 2
```

With `glanced run`, plug in a board: on Linux it shows up as `/dev/ttyUSB0` (your user needs to be in the `dialout` or `uucp` group). `glanced shot --standalone --pages all --out shots/` renders every page to PNG without running anything. Settings live in `~/.config/glance/config.json`: pages per board, theme, brightness, night dimming. [docs/runtime.md](docs/runtime.md)

### Other machines' agents

The cockpit reads the local OpenCode server by itself. To watch agents on other machines, pair them once (`glance-watch pair`, see [docs/opencode.md](docs/opencode.md#pairing-another-machine)). Presets for one-touch launches go in `~/.config/glance/presets.json`, quick replies in `replies.json`.

## Give your agents the screen

`glancectl mcp` is an MCP server over stdio. For **OpenCode**, in `opencode.json` or `~/.config/opencode/opencode.json`:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "glance": {
        "type": "local",
        "command": ["glancectl", "mcp"],
        "timeout": { "execution": 3600000 }
      }
    }
  }
}
```

The long `execution` timeout lets `glance_ask` wait for you. For Claude Code: `claude mcp add --transport stdio --scope user glance -- glancectl mcp`. For Codex: `codex mcp add glance -- glancectl mcp`. Agents get `glance_notify`, `glance_progress`, `glance_metric`, `glance_ask`, `glance_draw`, `glance_image`, `glance_screenshot` and a few more. To reach the screen from another machine, set `GLANCE_HOST` and `GLANCE_TOKEN` ([docs/agent-api.md](docs/agent-api.md#connecting)).

From scripts:

```sh
glancectl progress deploy 0 --title "Deploy api" --detail "building image"
glancectl progress deploy 45% --detail "pushing"
glancectl progress deploy --done
make test || glancectl notify "Tests failed" "$(tail -1 test.log)" --tone danger

answer=$(glancectl ask "Run migrations on prod?" Yes No --timeout 300) && [ "$answer" = Yes ] && ./migrate
```

`ask` prints the option you tapped; it exits 2 on timeout and 3 if you dismissed the question. `glancectl draw` takes a list of [draw commands](docs/agent-api.md#draw-commands) (shapes, text, gauges, sparklines, images, pixel art) for the canvas page.

The Mac app bundles `glancectl` and `glanced`; its Agent access tab links them into a folder on your `PATH`. Elsewhere, build them with `swift build -c release` in `app/`.

## Write a widget

Save this as `~/.config/glance/widgets/load.py`. It becomes a page called `widget:load` on every board as soon as it is saved, and runs again every 5 seconds:

```python
# glance: interval=5 title="Load"
import json, os

load1, load5, load15 = os.getloadavg()
cores = os.cpu_count()
busy = min(load1 / cores, 1.0)
tone = "danger" if busy > 0.9 else "warn" if busy > 0.6 else "ok"

print(json.dumps([
    {"op": "background"},
    {"op": "header", "title": "LOAD", "trailing": f"{cores} CORES"},
    {"op": "gauge", "center": [86, 130], "r": 62, "value": busy, "tone": tone, "label": f"{busy:.0%}"},
    {"op": "stat", "x": 184, "y": 44, "label": "1 MIN", "value": f"{load1:.2f}", "tone": tone},
    {"op": "stat", "x": 184, "y": 104, "label": "5 MIN", "value": f"{load5:.2f}"},
    {"op": "stat", "x": 184, "y": 164, "label": "15 MIN", "value": f"{load15:.2f}"},
]))
```

That is the whole contract: print one JSON list of draw commands per line. Colours are theme roles (`ok`, `warn`, `accent`), so the page follows each board's theme. A script that keeps running can animate by printing new lines, and taps arrive as JSON on stdin. Try it without a board: `glanced shot --standalone --widgets ~/.config/glance/widgets --pages widget:load --out /tmp/shots`. More examples, including GitHub Actions and git status in TypeScript, are in [`widgets/examples/`](widgets/examples). [docs/widgets.md](docs/widgets.md)

## How it works

```
 your computer (Mac app or glanced)                              ESP32-2432S024
┌───────────────────────────────────────────────────────┐       ┌─────────────────┐
│ OpenCode servers ─┐                                   │       │                 │
│ glancectl / MCP ──┼─► engine ─► page ─► 320x240 frame │ USB-C │  thin client:   │
│ widget scripts ───┤      ▲          diff + RLE565 ════╪══════►│  blit to panel  │
│ system stats ─────┘      └──────────── touches ◄══════╪═══════│  report touches │
└───────────────────────────────────────────────────────┘ 921600│  idle clock     │
                                                           baud └─────────────────┘
```

Every page is drawn on the computer into a 320x240 bitmap by pure-Swift code with no platform graphics libraries, so the same renderer runs on macOS and Linux. Each frame is diffed against the last one, run-length coded as RGB565 and sent in CRC-checked packets; the board acknowledges each frame before the next one goes out. The link carries about 90 KB/s, which is why the pages are built from flat colour and painted chrome that compress well, and animate small things rather than the whole screen. The firmware draws only its own idle clock and setup screens. [docs/protocol.md](docs/protocol.md)

## Documentation

| | |
|---|---|
| [Cockpit](docs/cockpit.md) | The agent pages: sessions, detail, permissions, questions, replies, launcher |
| [OpenCode engine](docs/opencode.md) | How Glance follows OpenCode servers; `hosts.json`, `presets.json`, `replies.json`; `glance-watch` |
| [Agent API](docs/agent-api.md) | MCP tools, `glancectl`, the HTTP API and the draw commands |
| [Widgets](docs/widgets.md) | Script pages: the contract, header, touches, the TypeScript helper |
| [Desk pages](docs/screens.md) | Clocks, burn, vitals, radar, pulse, matrix, life, focus, media, now playing |
| [Deck](docs/deck.md) | The key deck and its `deck.json` |
| [Runtime](docs/runtime.md) | The engine, `glanced`, virtual boards, the configuration file |
| [HUD kit](docs/hud-kit.md) | Building pages with the painted widget kit; the art pipeline |
| [Protocol](docs/protocol.md) | The bytes on the USB link, for firmware and host |
| [Serial and flashing](docs/serial.md) | Ports, auto-reset, the pure-Swift ESP32 flasher, hardware checks |

All of it is indexed in [docs/README.md](docs/README.md).

## Build from source

```sh
cd app
swift build && swift test                 # Linux or macOS: every library, tool and test
.build/debug/glance-sim render cockpit --scale 3 --out /tmp/shots    # any page to PNG
cd ..
scripts/build-app.sh                      # dist/Glance.app (cross-compiles on Linux)
scripts/build-firmware.sh                 # firmware, with PlatformIO; refreshes docs/flash/
scripts/make-demo-media.sh                # the pictures in this README, from the real renderer
```

The app is a Swift package (Swift 6, no third-party packages): platform-neutral libraries for graphics, protocol, cockpit, control API and serial, a macOS app on top, and command-line tools. `CLAUDE.md` has the working notes for contributors and agents. Release builds are made on Linux with a Darwin Swift SDK; see `scripts/build-app.sh`.

## Roadmap

1. **Real hardware.** Bring the firmware up on all three board variants: pin map, display detection, touch calibration, the link at 921600 baud, flashing from the app and the browser.
2. **More boards.** Other Cheap Yellow Display sizes.
3. **A face designer.** Arrange your own pages by drag and drop instead of writing a widget.
4. **Packaged tools.** Prebuilt `glanced` and `glancectl` for Linux, and a notarized Mac app.

Design rules that stay: boards connect by USB only; alerts are an on-screen marker, never a sound or a screen takeover; with no computer attached a board shows its own clock.

## License

[MIT](LICENSE). The fonts in `art/fonts-src/` (Orbitron, Chakra Petch, Share Tech Mono, Spleen) keep their own open licences, included next to them.
