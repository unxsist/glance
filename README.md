<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/banner.png">
    <img src="docs/img/readme/banner.png" width="100%" alt="GLANCE: desk displays for your coding agents. Five Glance cases on a dark desk, each with a live screen: a Terminal with a heartbeat trace, three Link frames showing one clock, a Console with a deck of keys, a Pod with the clock and a Radio playing a track.">
  </picture>
</p>

<p align="center">
  <b>Approve your agents by touch, and keep your keys, printer, music and home beside your keyboard,<br>on 2.4″ and 2.8″ ESP32 boards that cost a few euros.</b>
</p>

<p align="center">
  <a href="https://unxsist.github.io/glance/"><b>Website</b></a>&nbsp;&nbsp;·
  <a href="#the-desktop-app"><b>Install the app</b></a>&nbsp;&nbsp;·
  <a href="https://unxsist.github.io/glance/flash/"><b>Flash a board</b></a>&nbsp;&nbsp;·
  <a href="https://unxsist.github.io/glance/guide/"><b>Docs</b></a>&nbsp;&nbsp;·
  <a href="https://unxsist.github.io/glance/cases/"><b>Cases</b></a>
</p>

<p align="center">
  <a href="https://github.com/unxsist/glance/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/unxsist/glance/ci.yml?branch=main&style=flat-square&label=CI&labelColor=10151c" alt="CI"></a>
  <a href="https://github.com/unxsist/glance/releases/latest"><img src="https://img.shields.io/github/v/release/unxsist/glance?style=flat-square&label=release&color=4fd8ee&labelColor=10151c" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/code-MIT-4fd8ee?style=flat-square&labelColor=10151c" alt="Code: MIT"></a>
  <a href="hardware/LICENSE"><img src="https://img.shields.io/badge/cases-CC%20BY--NC%204.0-f0b94a?style=flat-square&labelColor=10151c" alt="Cases: CC BY-NC 4.0"></a>
  <img src="https://img.shields.io/badge/engine-macOS%20%C2%B7%20Linux%20%C2%B7%20Windows-8394a4?style=flat-square&labelColor=10151c" alt="Engine: macOS, Linux and Windows">
  <img src="https://img.shields.io/badge/app-macOS%20%C2%B7%20Linux%20%C2%B7%20Windows-8394a4?style=flat-square&labelColor=10151c" alt="Desktop app: macOS, Linux and Windows">
</p>

<p align="center">
  <img src="docs/img/readme/hero.gif" width="100%" alt="Three yellow boards side by side acting as one screen: digital rain, then a heartbeat trace and a clock running across all three. A Claude Code permission request to run git push takes the right-hand board, ALLOW is tapped, and the clock closes up again.">
</p>

Your computer draws every page and streams it to the board; the board sends touches back. One board is a cockpit for every agent you run. Three side by side are one screen.

- **Approve any coding agent by touch.** Claude Code, Codex and OpenCode in one list, with Allow and Deny on the board.
- **A desk that shows what matters.** A pet that acts out what your agents do, a deck of keys for your computer and your home, your printer, your plan limits, the sky overhead and what is playing.
- **Several boards as one screen.** Pages, clocks and video run across two to four boards, lined up across the bezels.
- **Pages made from a sentence.** Your own coding agent writes the page, Glance checks what it draws, and you approve the code.
- **Runs on macOS, Linux and Windows.** One desktop app carries the engine and the firmware on all three, and five printable cases come for both boards, with Bambu Studio projects.

<br>

## Every agent in one cockpit

<img src="docs/img/readme/show-agents.png" width="100%" alt="Two boards. Left: the agents page with six running, two needing you and the cost per hour; sessions to bump a firmware version, pick a chart library and speed up feature extraction. Right: a Claude Code permission request to run git push origin v0.9.0, with Allow, Always and Deny.">

Claude Code and Codex report to Glance through their hooks, OpenCode through its server, and T3 Code threads join the same list by themselves, to watch (their requests are answered in T3 Code). Every session lands in one list, most urgent first, with what it is doing and what it costs. A permission request opens on the board: tap **ALLOW** or **DENY** and the agent has its answer, or answer in the terminal as usual. Nothing is approved without a tap. &nbsp;[Agents →](https://unxsist.github.io/glance/guide/agents/)

```sh
glancectl hooks install claude      # shows the exact change to settings.json and asks first
```

## A pet that lives on your agents

<img src="docs/img/readme/show-pet.png" width="100%" alt="Two boards. Left: the pet, a small armoured character standing idle with its arms crossed, counters for needs you, running and done today, and the line: quiet since 09:09, last: Review the open pull request. Right: the pet's request page for a Claude Code session, with Allow and Deny.">

A small armoured character that does what your agents do: it taps on a tablet while they work, stares at you and knocks on the glass when one needs you, jumps and salutes when a run ends well, and sleeps at night. One tap anywhere opens the waiting request with Allow and Deny. &nbsp;[The pet →](https://unxsist.github.io/glance/guide/screens/#pet-invented)

## A deck of keys, and your home on it

<img src="docs/img/readme/show-deck.png" width="100%" alt="Two boards with Home deck pages. Left: keys for a desk lamp at 71%, the ceiling light, a movie scene, the office temperature of 21.4 degrees, the living room speaker playing and an offline printer plug. Right: twelve keys for blinds at 40%, a closed garage, a thermostat, locks, a back door, a water sensor, power use, a fan and a TV.">

Keys run commands, press key chords, call webhooks, switch pages or launch agents, and light up from live state: a lamp that is on, a passing build, a count of pull requests. Name a Home Assistant entity and the key shows its state and switches it. A key that runs code asks once on the board, showing exactly what it runs. &nbsp;[Deck →](https://unxsist.github.io/glance/guide/deck/)

```sh
glancectl home connect http://homeassistant.local:8123
glancectl home add light.desk_lamp scene.movie sensor.office_temperature
```

## Your printer, your plan limits, the sky, and what is playing

<img src="docs/img/readme/show-pages.png" width="100%" alt="Four boards. A 3D printer at 46% with 1:48 left, the nozzle, bed and chamber temperatures and eight filament slots. Plan limits for Claude and Codex, one ring per limit window with the time until it resets. Overhead: aircraft on a scope with the nearest one's route, altitude, speed and where to look. Now playing: cover art, track, time, seek bar, volume knob and transport keys.">

| Page | What it shows |
|---|---|
| **Printer** | A Bambu Lab printer's job, time left, temperatures and filament, read over your own network. [→](https://unxsist.github.io/glance/guide/printer/) |
| **Plan limits** | How much of your Claude Code and Codex plan is used, one ring per window, with the pace and the reset. [→](https://unxsist.github.io/glance/guide/screens/#plan-limits) |
| **Overhead** | The aircraft around you on a scope; tap one for its route, height and where to look. [→](https://unxsist.github.io/glance/guide/overhead/) |
| **Now playing** | Cover, track, seek bar, volume and transport keys, for any MPRIS player on Linux, Music or Spotify on a Mac, and whatever shows in the media controls on Windows. [→](https://unxsist.github.io/glance/guide/screens/#now-playing) |

Clocks, a pulse monitor, vitals, a focus timer, pictures, video and more are in [the desk pages](https://unxsist.github.io/glance/guide/screens/).

## The wall

<img src="docs/img/readme/show-wall.png" width="100%" alt="Three boards in a row showing one painted night street across all three screens.">

Two to four boards become one canvas, with what lies behind the bezels counted in, so a line leaving one board comes back on the next. Clocks, the pulse monitor, digital rain, pictures and video span the wall, and a permission request takes a free board while the rest carry on. Arrange the boards by tapping them in order. &nbsp;[The wall →](https://unxsist.github.io/glance/guide/wall/)

```sh
glancectl --board wall play clip.mp4 --fill   # any video of yours; playing it needs ffmpeg
```

## Make a page by describing it

<p align="center">
  <img src="docs/img/readme/feature-make.gif" width="640" alt="A board while a page is being made: the request in quotes, five steps lighting up, the agent's draft of a wireframe cube. Then Page ready with Install and Discard, the install sheet, and the finished page: a rotating cube above the time.">
</p>

Say what you want in a sentence. Your own Claude Code or Codex writes it as a widget and looks at its own renders; Glance runs it in a sandbox, checks what it draws (empty pages, overlaps, text off screen, the link budget) and sends problems back. Nothing runs as a page until you have seen what it does and approved that exact code. &nbsp;[Make a page →](https://unxsist.github.io/glance/guide/make/)

```sh
glancectl make "a slowly rotating wireframe cube with the time underneath"
```

## The desktop app

<img src="docs/img/readme/show-app.png" width="100%" alt="The Glance desktop app on its Agents page: a Claude Code request to run git push origin v0.9.0 with Allow, Deny and Always allow git push; an OpenCode question; the running sessions; and which agents report to Glance on which machines.">

One app for macOS, Linux and Windows: your boards with their live pictures, their own colours and pages, Wi-Fi and the wall; what your agents need with Allow and Deny, their hooks and your other machines; making a page and widgets; the deck editor, flashing a board, sharing your screen to a board, a self-test, the settings for every board and a tray icon. It carries the engine and the firmware on all three: [download it](https://github.com/unxsist/glance/releases/latest), open it and plug in a board.

**macOS** (Apple Silicon, macOS 26 or later): paste this into Terminal. It puts `Glance.app` in `~/Applications` and opens it.

```sh
curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
```

| System | Download | Install |
|---|---|---|
| **Windows** | [`Glance-desktop-windows-x64-setup.exe`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-windows-x64-setup.exe) or [`.msi`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-windows-x64.msi) | Run it. If Windows asks, choose **More info**, then **Run anyway**. Wi-Fi boards need Windows 11 or Windows Server 2022. |
| **Linux** | [`Glance-desktop-linux-amd64.deb`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-linux-amd64.deb) | `sudo apt install ./Glance-desktop-linux-amd64.deb`; your user needs to be in the `dialout` or `uucp` group. |
| **macOS**, by hand | [`Glance-desktop-macos.tar.gz`](https://github.com/unxsist/glance/releases/latest/download/Glance-desktop-macos.tar.gz) | Unpack it and move `Glance.app` to Applications. A browser download is quarantined: clear that once with `xattr -dr com.apple.quarantine /Applications/Glance.app`. |

On a Mac there is also the menu bar app, with the same name: `curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | GLANCE_APP=menu-bar bash` installs it in place of the desktop app ([guide](https://unxsist.github.io/glance/guide/mac-app/)). On any of the three systems, `glanced run` is the same engine without a window. &nbsp;[The desktop app →](https://unxsist.github.io/glance/guide/desktop-app/) &nbsp;[Runtime →](https://unxsist.github.io/glance/guide/runtime/)

## Five cases, both boards

<p align="center">
  <a href="https://unxsist.github.io/glance/cases/"><img src="hardware/img/family.jpg" width="560" alt="The five cases, each in both sizes, drawn to the same scale: Pod, Link, Terminal, Console and Radio, the 2.4-inch case on the left and the 2.8-inch on the right."></a>
</p>

Every case comes for the 2.4″ and the 2.8″ board, holds it the same way, closes without screws, prints without supports and has its graphics printed into the first layers of the front. The files are an STL per colour, STEP and 3MF, and a ready Bambu Studio project for the X1 Carbon with an AMS at both sizes, its filaments set and its plates named.

| Case | What it is |
|---|---|
| **[Pod](https://unxsist.github.io/glance/cases/pod/)** | The plain one: a slim shell round the board, with docks that lean one or two pods back on a desk. |
| **[Link](https://unxsist.github.io/glance/cases/link/)** | Frames that key together into a row or a grid of 2 to 6 boards, on feet or on the wall. |
| **[Terminal](https://unxsist.github.io/glance/cases/terminal/)** | A small video terminal on a foot. For the agent cockpit. |
| **[Console](https://unxsist.github.io/glance/cases/console/)** | A low control-desk wedge with write-on fields under the keys. For the key deck. |
| **[Radio](https://unxsist.github.io/glance/cases/radio/)** | A portable radio with a carrying bar and a real speaker behind the grille. For now playing. |

## The boards

Glance runs on two Cheap Yellow Display boards. Both have a 320x240 touchscreen, so every page and the protocol are the same on both.

- **ESP32-2432S024**, 2.4″, printed `ESP32-024` on the board: the C (capacitive touch), R (resistive) and N (no touch) variants, with an ILI9341 or an ST7789 panel. USB-C, with a cable that carries data.
- **ESP32-2432S028R**, 2.8″, the most common Cheap Yellow Display, with an ILI9341 or an ST7789 panel. Micro-USB; on the revision that also has a USB-C port, that port only works with a USB-A to USB-C cable.

Each board has its own firmware image: the two wire the backlight and the touch controller to different pins. In the browser flasher you pick your board; the apps and `glanced flash` read it from the firmware a board already runs, and let you choose when it runs something else.

## Get started

1. **Get a board.** Either of the two above; they cost a few euros.
2. **Flash it from the browser.** Open [the flasher](https://unxsist.github.io/glance/flash/) in desktop Chrome or Edge, pick your board and click Install. It writes firmware 0.5.1, the same release for both boards.
3. **Run Glance.** The [desktop app](#the-desktop-app) on macOS, Linux or Windows (on a Mac, one line in Terminal), or `glanced run` without a window. Plug the board in and it shows up by itself.

**Try it without a board.** Open the desktop app: its first screen has *Open a virtual one*, a board on screen that the engine drives like a real one. Or build it from source with a [Swift 6 toolchain](https://www.swift.org/install/) on macOS, Linux or Windows (on Linux also the headers of zlib and OpenSSL: `zlib1g-dev libssl-dev` on Debian and Ubuntu, `zlib-devel openssl-devel` on Fedora):

```sh
git clone https://github.com/unxsist/glance && cd glance/app
swift build -c release && .build/release/glanced demo --wall
```

Open the studio link it prints: three virtual boards as a wall, sample agents, and clicking or dragging on a board is touch.

<details>
<summary><b>On Linux, on Windows, on Wi-Fi, and from your own scripts</b></summary>

<br>

**On Linux** a board shows up as `/dev/ttyUSB0`; your user needs to be in the `dialout` or `uucp` group. Settings live in `~/.config/glance/config.json`. [Runtime](https://unxsist.github.io/glance/guide/runtime/), [Serial and flashing](https://unxsist.github.io/glance/guide/serial/)

**On Windows** a board shows up as a COM port (`glanced ports` lists them), and Glance keeps its settings in `%LOCALAPPDATA%\Glance`, readable by your account only. Agents, the deck, the wall, Wi-Fi boards, Home Assistant, printers, now playing, widgets, making a page and `glancectl mcp` are all there. [Runtime on Windows](https://unxsist.github.io/glance/guide/runtime/#on-windows)

**On Wi-Fi.** Set a board up once over USB; after that it runs from any USB charger on the same network and finds its host by itself. The board dials the host, both prove they hold a key that only ever travelled over the cable, and every byte after that is encrypted and authenticated. Encryption and authentication use Mbed TLS on the board and CryptoKit, OpenSSL or Windows CNG on the computer. USB needs none of it. [Wireless](https://unxsist.github.io/glance/guide/wireless/)

```sh
glancectl wifi setup --ssid YourNetwork
```

**From your own scripts and agents.** Notifications, progress, questions you answer by touch and drawings, through an MCP server (`glancectl mcp`), the `glancectl` CLI or HTTP. Any script that prints JSON draw commands is a page. [Agent API](https://unxsist.github.io/glance/guide/agent-api/), [Widgets](https://unxsist.github.io/glance/guide/widgets/)

</details>

<details>
<summary><b>How it works</b></summary>

<br>

```
 your computer (glanced, or an app that carries it)               2.4" or 2.8" board
┌──────────────────────────────────────────────────────────┐      ┌─────────────────┐
│ agents: hooks, OpenCode ─┐                               │ USB  │                 │
│ glancectl / MCP / HTTP ──┼─► engine ─► page ─► 320x240   │ or   │  thin client:   │
│ widgets, deck, media ────┤     ▲      diff, RLE565, JPEG ╪═════►│  draw, decode   │
│ wall layout ─────────────┘     └─────────── touches ◄════╪══════│  report touches │
└──────────────────────────────────────────────────────────┘ WiFi │  idle clock     │
                                                                  └─────────────────┘
```

Every page is drawn on the computer into a 320x240 bitmap by pure-Swift code with no platform graphics libraries, so the same renderer runs on macOS, Linux and Windows. Each frame is diffed against the last, flat UI goes exactly as RGB565 (run-length coded, or DEFLATE-compressed for firmware 0.4 and later), photos and video go as JPEG, and packets are CRC-checked; the board acknowledges each frame before the next goes out. The serial link carries about 90 KB/s at 921600 baud (a faster rate is negotiated when the cable allows), which is why the pages are flat colour and painted chrome that compress well. On Wi-Fi the same packets travel in an encrypted TCP connection the board opens to the host. A wall is drawn once on one canvas and cut into each board's part. The firmware never needs updating to get a new page. [Protocol](https://unxsist.github.io/glance/guide/protocol/)

</details>

<details>
<summary><b>Documentation</b></summary>

<br>

| Guide | What it covers |
|---|---|
| [Agents](https://unxsist.github.io/glance/guide/agents/) | Claude Code, Codex, OpenCode and other agents in the cockpit through hooks; the safety model |
| [Cockpit](https://unxsist.github.io/glance/guide/cockpit/) | The agent pages on the board: list, detail, permissions, questions, replies, launcher |
| [OpenCode](https://unxsist.github.io/glance/guide/opencode/) · [T3 Code](https://unxsist.github.io/glance/guide/t3/) | Following OpenCode servers and T3 Code threads, from this computer and linked machines |
| [Agent API](https://unxsist.github.io/glance/guide/agent-api/) | MCP tools, `glancectl`, the HTTP API, draw commands, video |
| [Make a page](https://unxsist.github.io/glance/guide/make/) · [Widgets](https://unxsist.github.io/glance/guide/widgets/) | Describing a page, the check and approving; any script as a page |
| [Deck](https://unxsist.github.io/glance/guide/deck/) | The key deck, `deck.json`, live state, Home Assistant, what needs approval |
| [Desk pages](https://unxsist.github.io/glance/guide/screens/) · [Printer](https://unxsist.github.io/glance/guide/printer/) · [Overhead](https://unxsist.github.io/glance/guide/overhead/) | Clocks, pulse, pet, plan limits, focus, media, now playing; the printer; the sky |
| [The wall](https://unxsist.github.io/glance/guide/wall/) | Several boards as one: arranging, pages and video across boards |
| [Wireless](https://unxsist.github.io/glance/guide/wireless/) | Boards on Wi-Fi: setup, discovery, the handshake, the threat model |
| [The desktop app](https://unxsist.github.io/glance/guide/desktop-app/) · [Mac menu bar app](https://unxsist.github.io/glance/guide/mac-app/) | Installing, every view and the tray; the Mac's menu bar app |
| [Runtime](https://unxsist.github.io/glance/guide/runtime/) · [Browser studio](https://unxsist.github.io/glance/guide/web-studio/) | The engine and its configuration; the studio in a browser |
| [Protocol](https://unxsist.github.io/glance/guide/protocol/) · [Serial and flashing](https://unxsist.github.io/glance/guide/serial/) | The bytes on the link; ports and flashing |

Everything, in reading order: [the guide](https://unxsist.github.io/glance/guide/). Changes per release: [Releases](https://github.com/unxsist/glance/releases).

</details>

## Build from source

```sh
cd app
swift build && swift test                 # macOS, Linux or Windows: every library, tool and test
.build/debug/glance-sim render cockpit --scale 3 --out /tmp/shots    # any page to PNG
cd ..
scripts/make-demo-media.sh                # the demo pictures and clips, from the real engine
```

The app is a Swift package (Swift 6, no third-party packages): platform-neutral libraries for graphics, protocol, cockpit, control API and serial, a macOS app on top, and command-line tools. The desktop app is in [`desktop/`](desktop/) (Tauri), the firmware in [`firmware/`](firmware/) (PlatformIO) and the printable cases in [`hardware/`](hardware/). [`CLAUDE.md`](CLAUDE.md) has the working notes for contributors and agents.

## License

Code: [MIT](LICENSE). Cases in `hardware/`: [CC BY-NC 4.0](hardware/LICENSE). The fonts in `art/fonts-src/` (Orbitron, Chakra Petch, Share Tech Mono, Spleen) keep their own open licences, included next to them.
