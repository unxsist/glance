# Glance documentation

Start with the [project README](../README.md) for what Glance is and how to get going. The project site is [unxsist.github.io/glance](https://unxsist.github.io/glance/), and the firmware installer is at [unxsist.github.io/glance/flash](https://unxsist.github.io/glance/flash/).

## Using Glance

| Document | What it covers |
|---|---|
| [cockpit.md](cockpit.md) | The agent pages on the board: the session list, session detail, permission and question prompts, quick replies, stop, the launcher |
| [opencode.md](opencode.md) | How Glance follows OpenCode 2 servers; `hosts.json` and pairing other machines, `presets.json`, `replies.json`; the `glance-watch` terminal tool |
| [agents.md](agents.md) | Claude Code, Codex and any other agent in the cockpit through hooks: what each can do from the board, `glancectl hooks install`, the safety model, the `/v1/agents` API |
| [agent-api.md](agent-api.md) | Letting agents and scripts use the screen: MCP setup for OpenCode, Claude Code and Codex, `glancectl`, the HTTP API, draw commands |
| [widgets.md](widgets.md) | Writing your own pages as scripts: the output contract, the header, touches, environment, the TypeScript helper |
| [make.md](make.md) | Making a page by describing it: your coding agent writes the widget, Glance checks it, you install it; trust, settings, the `/v1/make` API |
| [widget-brief.md](widget-brief.md) | The short guide to writing a good page that the agent works from (and people can too) |
| [screens.md](screens.md) | The desk pages: clock faces, burn, vitals, matrix, life, focus, media, radar, pulse |
| [deck.md](deck.md) | The key deck: `deck.json`, every action, live key state, what needs approval and why, recipes |
| [runtime.md](runtime.md) | The engine, the `glanced` daemon, virtual boards, the configuration file, backlight and dimming |
| [mac-app.md](mac-app.md) | The macOS menu bar app and studio window |
| [web-studio.md](web-studio.md) | The browser studio served by the daemon |
| [wall.md](wall.md) | Several boards as one wall: arranging them by touch, pages and video across the boards, boards working together, keeping them in step |

## Building on Glance

| Document | What it covers |
|---|---|
| [hud-kit.md](hud-kit.md) | The painted HUD widget kit every page is built from, the three themes, and the art pipeline |
| [protocol.md](protocol.md) | The USB serial wire protocol between host and board, byte by byte |
| [serial.md](serial.md) | Serial ports, auto-reset, discovery, the pure-Swift ESP32 flasher, and how to test on a real board |
| [wireless.md](wireless.md) | Boards on Wi-Fi: setting one up over USB, discovery, pairing and encryption, the threat model, troubleshooting |

## Pictures

- `img/readme/`: the README and social media pictures, made by `scripts/make-demo-media.sh` from the real renderer.
- `img/cockpit/`, `img/screens/`, `img/agent-api/`: per-page renders used in the documents above.
- `site/`: assets of the project site (`index.html`).
- `flash/`: the browser flasher and the firmware image it installs.
