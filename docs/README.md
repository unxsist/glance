# Glance documentation

Start with the [desktop app](desktop-app.md) to try a virtual board. If you have a display, [install the firmware](https://unxsist.github.io/glance/flash/) and [connect your agents](agents.md). See the [project overview](../README.md) and [release notes](../CHANGELOG.md).

## Running Glance

| Document | What it covers |
|---|---|
| [desktop-app.md](desktop-app.md) | The desktop app for macOS, Linux and Windows: installing and updating it, boards, the wall, agents, making pages, the deck, flashing, settings and the tray |
| [runtime.md](runtime.md) | The engine on macOS, Linux and Windows, the `glanced` daemon (`run`, `demo`, `shot`, `flash`), virtual boards, the configuration file, backlight and dimming |
| [web-studio.md](web-studio.md) | The browser studio served by the engine: live boards, touch by mouse, the demo, security |
| [mac-app.md](mac-app.md) | The macOS menu bar app and studio window, the self-test, building and releasing |
| [serial.md](serial.md) | The two boards (2.4" and 2.8") and their pins, serial ports, auto-reset, discovery, the pure-Swift ESP32 flasher, a faster line, and how to test on a real board |
| [wireless.md](wireless.md) | Boards on Wi-Fi: setting one up over USB, discovery, pairing and encryption, the threat model, troubleshooting, the first-board checklist |
| [wall.md](wall.md) | Several boards as one wall: arranging them by touch, pages and video across the boards, boards working together, keeping them in step |

## Agents

| Document | What it covers |
|---|---|
| [cockpit.md](cockpit.md) | The agent pages on the board: the session list, session detail, permission and question prompts, quick replies, stop, the launcher |
| [agents.md](agents.md) | Claude Code, Codex, OpenCode (through its plugin) and any other agent in the cockpit through hooks: what each can do from the board, `glancectl hooks install`, the safety model, the `/v1/agents` API |
| [opencode.md](opencode.md) | How Glance follows OpenCode 2 servers; `hosts.json` and pairing other machines, `presets.json`, `replies.json`; the `glance-watch` terminal tool |
| [t3.md](t3.md) | T3 Code's threads in the cockpit, from this computer and the machines its T3 server is linked to: what shows, why requests are answered in T3 Code, `t3.json`, `glance-watch t3`, how T3 is read |
| [agent-api.md](agent-api.md) | Letting agents and scripts use the screen: MCP setup for OpenCode, Claude Code and Codex, `glancectl`, the HTTP API, draw commands, video |

## Pages

| Document | What it covers |
|---|---|
| [screens.md](screens.md) | The desk pages: clock faces, burn, vitals, matrix, life, focus, media (photos and video), radar, pulse, deck and now playing |
| [deck.md](deck.md) | The key deck: `deck.json`, every action, live key state, Home Assistant keys, what needs approval and why, recipes |
| [printer.md](printer.md) | The printer page: a Bambu Lab printer's job, temperatures and filament; `glancectl printer`, how Glance connects and what it trusts, the `/v1/printers` API |
| [printlet.md](printlet.md) | Build a miniature printer, design a removable insert and follow a real print |
| [printlet-firmware.md](printlet-firmware.md) | Flash the standalone animation and visual timer, or restore the idle clock |
| [overhead.md](overhead.md) | The overhead page: the aircraft in the sky around you; `glancectl overhead`, what is sent to which service and how often, how the location is rounded, the `/v1/overhead` API |
| [widgets.md](widgets.md) | Writing your own pages as scripts: the output contract, the header, touches, environment, the TypeScript helper |
| [make.md](make.md) | Making a page by describing it: your coding agent writes the widget, Glance checks it, you install it; trust, settings, the `/v1/make` API, results |
| [widget-brief.md](widget-brief.md) | The short guide to writing a good page that the agent works from (and people can too) |
| [hud-kit.md](hud-kit.md) | The painted HUD widget kit every page is built from, the three themes, and the art pipeline |

## The link

| Document | What it covers |
|---|---|
| [protocol.md](protocol.md) | The wire protocol between host and board, byte by byte: framing, messages, RLE565, DEFLATE565 and JPEG, flow control, touch, line speed, sizes |

## Pictures

- `img/readme/`: the README pictures and the social card. `scripts/make-demo-media.sh` makes all of them: the stills from the simulator, and the hero and `feature-*` media by filming the real engine with virtual boards (`scripts/media/showcase.sh`).
- `img/cockpit/`, `img/agents/`, `img/screens/`, `img/agent-api/`, `img/make/`, `img/wall/`, `img/web/`, `img/mac/`, `img/desktop/`: renders and screenshots used in the documents above.
- `site/` contains the project site’s shared design, fonts and media. See `site/tools/README.md` for instructions on regenerating pages and updating artwork. The Art section of `CLAUDE.md` covers painting new scenes with GPT Image. The original city scene in `../art/src/scenes/city.jpg` and `site/media/desk-wide.jpg` come from `art/jobs/showcase.prompt`.
- `flash/`: the browser flasher and the firmware images it installs, one per board (`flash/2432s028/` for the 2.8").
