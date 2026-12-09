# Glance

**Desk screens for your computer and your AI coding agents, on 2.4" and 2.8" touchscreens that cost a few euros.**

Glance turns ESP32-2432S024 (2.4") and ESP32-2432S028 (2.8") boards, the "Cheap Yellow Display", into small screens beside your keyboard. Your computer draws every page in a painted sci-fi HUD style and streams it to the boards; the boards send touches back. One board is a cockpit for every agent you run. Three of them side by side are one screen.

<p align="center">
  <img src="docs/img/readme/hero.gif" width="900" alt="Three yellow boards side by side acting as one screen: digital rain, then a heartbeat trace and a clock running across all three. A Claude Code permission request to run git push takes the right-hand board, ALLOW is tapped, and the clock closes up again.">
</p>

<p align="center">
  <a href="https://unxsist.github.io/glance/">Website</a> ·
  <a href="https://unxsist.github.io/glance/flash/">Flash a board from your browser</a> ·
  <a href="#try-it-without-a-board">Try it without a board</a> ·
  <a href="#status">Status</a> ·
  <a href="docs/README.md">Documentation</a>
</p>

Above: three boards as one wall, filmed from the real engine driving virtual boards paced like the USB cable. A Claude Code session asks to run `git push`; the request takes the board nobody is using, and a tap on ALLOW answers Claude Code.

What you will not find elsewhere for these boards:

- **Approve any coding agent by touch.** Claude Code, Codex and OpenCode sessions in one list; permission requests and questions answered on the board.
- **Several boards as one screen.** Pages, clocks and video run across two to four boards, lined up across the bezels.
- **Pages made from a sentence.** Your own coding agent writes the page, Glance runs it in a sandbox and checks what it draws, and you approve the code.

> **Status, briefly:** one real board runs the stable firmware (0.4.0) from a Mac over USB at 2 Mbaud, with the Mac app. The 0.5.0 preview firmware (page slides scrolled by the panel), Wi-Fi and video have not run on a real board yet, and the wall has only run on virtual boards. Everything on this page can be tried without hardware. [Details](#status).

## What it does

### Every agent in one cockpit

<img src="docs/img/readme/feature-agents.png" width="880" alt="Two boards. Left: the agent list with an OpenCode session asking a question, a Codex session asking to run npm test, and Claude Code sessions running, each with a plate naming its agent. Right: the Codex permission prompt with Allow and Deny and a 56 second countdown.">

Claude Code and Codex report to Glance through their hooks; OpenCode through its server, or from a plain `opencode` in any terminal through a small plugin. T3 Code threads join the same list by themselves, from this computer and the machines its T3 server is linked to; those are watch-only, and a request is answered in T3 Code ([docs/t3.md](docs/t3.md)). All of them land in one list, most urgent first, with what each is doing and what it costs. A permission request opens on the board: tap ALLOW or DENY and the agent gets the answer, or answer in the terminal as usual. Nothing is ever approved without a tap. [docs/agents.md](docs/agents.md)

```sh
glancectl hooks install claude      # shows the exact change to settings.json and asks first
```

### A deck of keys, and what is playing

<img src="docs/img/readme/feature-deck.png" width="880" alt="Two boards. Left: a deck of twelve painted keys, a lamp key lit amber, a build key showing PASS, a key showing 3 PRs. Right: now playing, with the cover art, track, time, seek bar, volume knob and transport keys.">

Keys run commands, press key chords, call webhooks, switch pages or launch agents, and light up from live state (a lamp that is on, a passing build, a count of pull requests). A key from your `deck.json` that runs code asks once on the board, showing exactly what it runs. Next to it, now playing shows the cover and the controls of any MPRIS player on Linux. [docs/deck.md](docs/deck.md), [docs/screens.md](docs/screens.md#now-playing)

```sh
glancectl page deck
```

### Video over the same cable

<img src="docs/img/readme/feature-video.png" width="880" alt="Left: a frame of a painted night street from a video file. Right: the same frame on a board, slightly softer, as the board received it.">

Photos and video travel as JPEG regions in the wire protocol, while text and HUD stay pixel-exact. At 921600 baud a video plays at about 10 frames a second where it managed about 1 before. The picture on the right is the virtual board's own pixels after the JPEG link. [docs/protocol.md](docs/protocol.md#41-jpeg), [docs/agent-api.md](docs/agent-api.md#video)

```sh
glancectl play clip.mp4
```

### Wireless

<img src="docs/img/readme/feature-wireless.png" width="880" alt="A board showing the agent cockpit, next to a terminal: glancectl wifi setup pairs the board, and glancectl wifi shows it online over Wi-Fi.">

Set a board up once over USB; after that it runs from any USB charger on the same network and finds its host by itself. The board dials the host, both prove they hold a key that only ever travelled over the cable, and every byte after that is encrypted and authenticated (HMAC-SHA256, HKDF, ChaCha20-Poly1305). The output above is from the firmware's network code built as a desktop stand-in, against the real host. [docs/wireless.md](docs/wireless.md)

```sh
glancectl wifi setup --ssid YourNetwork
```

### The wall

<img src="docs/img/readme/feature-wall.png" width="880" alt="Three boards in a row playing one panoramic video of a night street across all three screens.">

Two to four boards become one canvas, with what lies behind the bezels counted in, so a line leaving one board comes back on the next. Clocks, the pulse monitor, digital rain, pictures and video span the wall, and the boards help each other: the session you tap opens on the board next door, and a permission request takes a free board while the rest carry on. Arrange them by tapping them in order. [docs/wall.md](docs/wall.md)

```sh
glanced demo --wall
```

### Make a page by describing it

<img src="docs/img/readme/feature-make.gif" width="720" alt="A board while a page is being made: the request in quotes, five steps lighting up, the agent's draft of a wireframe cube. Then Page ready with Install and Discard, the install sheet, and the finished page: a rotating cube above the time.">

Say what you want in a sentence. Your own Claude Code or Codex writes it as a widget, runs it and looks at its own renders; Glance then runs it in a sandbox and checks what it draws (empty pages, overlaps, text off screen, link budget) and sends problems back. Nothing runs as a page until you have seen what it does and approved that exact code. In 19 real runs, 16 gave working pages and 2 were honest refusals. The clip replays one of those runs: the agent's steps are replayed, the rest is the real engine. [docs/make.md](docs/make.md)

```sh
glancectl make "a slowly rotating wireframe cube with the time underneath"
```

## Get going

### Try it without a board

You need a [Swift 6 toolchain](https://www.swift.org/install/) on Linux or macOS, and on Linux the headers of zlib and OpenSSL (`zlib1g-dev libssl-dev` on Debian and Ubuntu, `zlib-devel openssl-devel` on Fedora; macOS needs neither). Then:

```sh
git clone https://github.com/unxsist/glance && cd glance/app
swift build -c release && .build/release/glanced demo --wall
```

Open the studio link it prints: three virtual boards as a wall, sample agents, and clicking or dragging on a board is touch. Without `--wall` you get two boards on their own. From a second terminal, in `glance/app`, the boards take commands (`clip.mp4` is any video of yours; playing it needs ffmpeg):

```sh
export GLANCE_CONTROL_CONFIG=~/.cache/glance/demo/control.json
.build/release/glancectl notify "Hello" "from the terminal" --tone ok
.build/release/glancectl --board wall play clip.mp4 --fill
```

### Flash a board

Glance runs on two boards. Both have a 320x240 screen, so every page and the protocol are the same on both:

| Board | Screen | Variants | Cable |
|---|---|---|---|
| **ESP32-2432S024** (silkscreen `ESP32-024`) | 2.4" | C (capacitive touch), R (resistive), N (no touch); ILI9341 and ST7789 panels | USB-C, one that carries data |
| **ESP32-2432S028R**, the most common Cheap Yellow Display | 2.8" | ILI9341 and ST7789 panels, including the revision with a micro-USB and a USB-C port | micro-USB; the second revision's USB-C port only works with a USB-A to USB-C cable |

Each board has its own firmware image: the two wire the backlight and the touch controller to different pins. Open **[the browser flasher](https://unxsist.github.io/glance/flash/)** in desktop Chrome or Edge, pick your board and click Install. It offers the stable firmware (0.4.0), which finds a serial speed your computer can do by itself, and a preview channel for the newest build. The Mac app and `glanced flash` read which board is plugged in from the firmware it already runs, and let you choose when it runs something else.

### On a Mac

An Apple Silicon Mac on macOS 26 or later can run the menu bar app: it finds boards on USB, mirrors every board in a studio window where clicking is touch, flashes boards, and links `glancectl` and `glanced` onto your PATH. Install it with the one line in [docs/mac-app.md](docs/mac-app.md#install). It is built, tested and screenshotted on a macOS runner in CI, and one person uses it on a Mac with a real board.

### The desktop app (preview)

`desktop/` is one app for macOS, Linux and Windows (Tauri): your boards with live pictures, what your agents need, the deck, flashing a board and the settings for every board, plus a tray icon. On macOS and Linux it carries the engine; on Windows it connects to Glance on another computer. [desktop/README.md](desktop/README.md)

### Headless, on Linux or macOS

`glanced run` is the same engine without a window: boards on USB (and on Wi-Fi once paired), your local OpenCode server, hooks from Claude Code, Codex and OpenCode, widgets, and the browser studio. On Linux a board shows up as `/dev/ttyUSB0`; your user needs to be in the `dialout` or `uucp` group. Settings live in `~/.config/glance/config.json`. [docs/runtime.md](docs/runtime.md)

```sh
.build/release/glanced run
```

Agents and scripts can also use the screen directly: notifications, progress, questions you answer by touch, drawings, through an MCP server (`glancectl mcp`), the `glancectl` CLI or HTTP. Any script that prints JSON draw commands is a page. [docs/agent-api.md](docs/agent-api.md), [docs/widgets.md](docs/widgets.md)

## Status

What has run on real hardware, and what has not:

- **Real board:** one ESP32-2432S024R with an ST7789 panel. It first ran firmware 0.1.1 over USB at 921600 baud: display, touch, hundreds of frames without an error. That is all the real hardware so far. [What the first board taught us](docs/serial.md#first-run-on-a-real-board-2026-12-08).
- **Firmware 0.3.2** (JPEG, faster line, Wi-Fi, a search for a serial speed the host can do) ran on the real board from a Mac: that Mac's driver cannot do 921600 baud, the board was found at 460800 and the line then ran at 2 Mbaud without a fallback. Its JPEG, Wi-Fi and video paths have not been used on the board.
- **Firmware 0.4.0** adds DEFLATE565 frames. It runs on the real board from the Mac app at 2 Mbaud, with pages changing clearly faster than on 0.3.2, and is the stable image since 2026-12-08. How long the board takes to unpack a frame has not been measured yet. Its JPEG, Wi-Fi and video paths have still not been used on the board.
- **Firmware 0.5.0** (preview channel) lets the panel scroll page changes and draws DEFLATE565 in one pass. It passes the conformance tests and fuzzing on the desktop and **has not run on a real board yet**; which way the panel scrolls is the open question, and there is a switch for it.
- **The wall** has only run on virtual boards.
- **The printer page** has only talked to a stand-in printer in tests; no real printer yet, and its macOS side has only run in CI. **The pet, the plan limits page, the overhead page and the Home Assistant keys** have run in the simulator and tests only; no real Home Assistant yet.
- **The Wi-Fi cryptography** is implemented in this project (C on the board, Swift on the host), tested against the RFC vectors and OpenSSL, and **not audited**. [Threat model](docs/wireless.md#threat-model).
- **Run for real on Linux:** the engine, virtual boards, the browser studio, the agent hooks against the real Claude Code and Codex CLIs and the real OpenCode (with a stub model), the deck, and making pages with both CLIs.
- **The Mac app** is built, tested and screenshotted in macOS CI, and one person uses it on a Mac with the real board: finding the board, flashing, the agents page, and Now Playing with Spotify. Nothing else in it has been confirmed on a Mac.
- Not yet tried on hardware at all: a capacitive (C) board, an ILI9341 panel, the Swift flasher against a real chip.

If you have a board, please try it and open an issue with what you see, even if it works. [docs/serial.md](docs/serial.md#trying-it-on-a-real-board) lists what to check first; [docs/wireless.md](docs/wireless.md#first-real-board-checklist) has the checklist for Wi-Fi.

## How it works

```
 your computer (Mac app or glanced)                                 2.4" or 2.8" board
┌──────────────────────────────────────────────────────────┐      ┌─────────────────┐
│ agents: hooks, OpenCode ─┐                               │ USB  │                 │
│ glancectl / MCP / HTTP ──┼─► engine ─► page ─► 320x240   │ or   │  thin client:   │
│ widgets, deck, media ────┤     ▲      diff, RLE565, JPEG ╪═════►│  draw, decode   │
│ wall layout ─────────────┘     └─────────── touches ◄════╪══════│  report touches │
└──────────────────────────────────────────────────────────┘ WiFi │  idle clock     │
                                                                  └─────────────────┘
```

Every page is drawn on the computer into a 320x240 bitmap by pure-Swift code with no platform graphics libraries, so the same renderer runs on macOS and Linux. Each frame is diffed against the last, flat UI goes exactly as RGB565 (run-length coded, or DEFLATE-compressed for firmware 0.4 and later), photos and video go as JPEG, and packets are CRC-checked; the board acknowledges each frame before the next goes out. The serial link carries about 90 KB/s at 921600 baud (a faster rate is negotiated when the cable allows), which is why the pages are flat colour and painted chrome that compress well: a full repaint is 27 to 59 KB run-length coded and 9 to 27 KB with DEFLATE, a small animation 2 KB a frame. On Wi-Fi the same packets travel in an encrypted TCP connection the board opens to the host. A wall is drawn once on one canvas and cut into each board's part. The firmware never needs updating to get a new page. [docs/protocol.md](docs/protocol.md)

## Documentation

| | |
|---|---|
| [Agents](docs/agents.md) | Claude Code, Codex, OpenCode and other agents in the cockpit through hooks; the safety model |
| [Cockpit](docs/cockpit.md) | The agent pages on the board: list, detail, permissions, questions, replies, launcher |
| [OpenCode](docs/opencode.md) | Following OpenCode servers; pairing other machines; presets and replies |
| [T3 Code](docs/t3.md) | T3 Code threads in the cockpit, from this computer and linked machines; what is read and how |
| [Agent API](docs/agent-api.md) | MCP tools, `glancectl`, the HTTP API, draw commands, video |
| [Make a page](docs/make.md) | Describing a page; how the agent is confined; the check; approving |
| [Widgets](docs/widgets.md) | Any script as a page: the contract, touches, the TypeScript helper |
| [Deck](docs/deck.md) | The key deck, `deck.json`, live state, what needs approval |
| [Desk pages](docs/screens.md) | Clocks, burn, vitals, radar, pulse, pet, plan limits, overhead, rain, life, focus, media, now playing |
| [Printer](docs/printer.md) | A Bambu Lab printer's job, temperatures and filament; setup, what Glance trusts, what is not verified |
| [The wall](docs/wall.md) | Several boards as one: arranging, pages and video across boards, keeping in step |
| [Wireless](docs/wireless.md) | Boards on Wi-Fi: setup, discovery, the handshake, threat model, troubleshooting |
| [Runtime](docs/runtime.md) | The engine, `glanced`, virtual boards, the configuration file |
| [Mac app](docs/mac-app.md) / [Browser studio](docs/web-studio.md) | The two studios |
| [Protocol](docs/protocol.md) / [Serial and flashing](docs/serial.md) | The bytes on the link; ports, flashing, trying a real board |

Everything, in reading order: [docs/README.md](docs/README.md). Changes per release: [CHANGELOG.md](CHANGELOG.md).

## Build from source

```sh
cd app
swift build && swift test                 # Linux or macOS: every library, tool and test
.build/debug/glance-sim render cockpit --scale 3 --out /tmp/shots    # any page to PNG
cd ..
scripts/make-demo-media.sh                # every picture and clip in this README, from the real engine
```

The app is a Swift package (Swift 6, no third-party packages): platform-neutral libraries for graphics, protocol, cockpit, control API and serial, a macOS app on top, and command-line tools. The firmware is in `firmware/` (PlatformIO). `CLAUDE.md` has the working notes for contributors and agents. Printable cases for the board (multi-colour, no screws: a pod with docks, frames that key into a wall, and three more; the fit test was printed and fits, the full cases have not been printed yet) are in [`hardware/`](hardware/README.md).

## License

[MIT](LICENSE). The fonts in `art/fonts-src/` (Orbitron, Chakra Petch, Share Tech Mono, Spleen) keep their own open licences, included next to them.
