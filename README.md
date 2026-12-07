# Glance

Glance turns the ESP32-2432S024, a 2.4" touchscreen from the "Cheap Yellow Display" family, into a desk-side screen for your Mac and your AI coding agents.

A macOS menu bar app talks to one or more boards over USB-C. The boards show what your [OpenCode](https://opencode.ai) agents are doing and let you answer them by touch.

> **Status: walking skeleton (0.0.1).** The app starts, finds serial devices and connects to a local OpenCode 2 server. There is no firmware yet, so the boards still show their factory demo. Everything under [Roadmap](#roadmap) is planned, not built.

## What works today

- A menu bar item that shows how many OpenCode sessions are running.
- A studio window that lists serial devices (flagging likely boards) and your OpenCode sessions with cost and token use.
- `Glance --doctor`, which prints the same information as text for bug reports.

## Install

You need an Apple Silicon Mac on macOS 26 or later.

```sh
curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
```

The script downloads the latest release into `~/Applications`, signs it locally (ad hoc), prints a doctor report and starts the app. Glance is not notarized, which is why the script signs it on your machine.

To see what the app can see at any time:

```sh
~/Applications/Glance.app/Contents/MacOS/Glance --doctor
```

## Roadmap

Planned, in this order:

1. **Foundation.** Firmware for the board (LVGL, resistive and capacitive touch detected at boot), a USB serial protocol, flashing from the app, and a live mirror of each board in the studio window.
2. **OpenCode cockpit.** Sessions from this Mac and from other machines on your network, an on-screen marker when an agent needs you, approve or deny permission requests by touch, quick replies, interrupt, and launching agents from presets.
3. **Agent-drivable screen.** An MCP server and a CLI so any agent can draw on a board, show progress or ask you a question on it.
4. **Scriptable widgets.** Your own screens in TypeScript, running on the Mac and hot-reloading onto the board.
5. **Live canvas.** Images, GIFs and pixel art, mirroring a region of the Mac's screen, and a drag-and-drop face designer.

Design decisions so far:

- Boards connect by USB-C only. Each board can show any screen; you swipe between pages.
- The board UI has a cyberpunk HUD look. With no Mac attached, a board falls back to an idle clock face.
- Agent alerts are an on-screen indicator only: no sound, no LED, no screen takeover.

## Hardware

| | |
|---|---|
| Board | ESP32-2432S024 (silkscreen `ESP32-024`), variants R (resistive touch), C (capacitive) and N (no touch) |
| MCU | ESP32-WROOM-32, 4 MB flash, no PSRAM |
| Display | 2.4" 240x320, ILI9341 or ST7789 depending on the batch |
| USB | USB-C through a CH340 serial bridge |
| Extras | microSD slot, RGB LED, light sensor, speaker output |

## Build from source

The app is a Swift package in `app/`. `GlanceCore` holds the platform-neutral logic and is unit-tested on Linux and macOS.

```sh
cd app && swift test        # unit tests
./scripts/build-app.sh      # dist/Glance.app and dist/Glance.app.tar.gz
```

On a Mac, `build-app.sh` uses the installed Swift toolchain. On Linux it cross-compiles with a Darwin Swift SDK (the one [xtool](https://github.com/xtool-org/xtool) installs works) and signs with [rcodesign](https://github.com/indygreg/apple-platform-rs). Release builds are made on Linux this way.

## License

[MIT](LICENSE)
