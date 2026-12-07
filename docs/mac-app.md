# The Mac app

`Glance.app` is a menu bar app with a studio window, built on the same engine as `glanced` (`GlanceEngine`). The engine starts with the app and runs until you quit. It finds boards on USB, drives their pages, serves the control API that `glancectl` and the MCP server use, and runs your widgets. The app adds a window onto all of that.

It needs an Apple Silicon Mac running macOS 26 or later.

![The studio, Boards tab](img/mac/studio-boards.png)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash
```

The script downloads the latest release to `~/Applications`, signs it on your Mac (ad hoc), runs the self-test, prints the result and starts the app. Glance is not notarized; signing it locally is what lets it run.

## Menu bar

The icon shows how many agents are running. When an agent is waiting on you (a permission or a question), it changes to a bell with that count. Click the icon to open the panel:

- running agents, agents that need you, and what each one is waiting for;
- hosts that are not reachable;
- every board with its page (pick one to jump to it) and its brightness;
- **Studio**, **+ Virtual board** and **Quit**.

![The menu bar panel](img/mac/menubar.png)

## The studio

Open it from the menu bar. It has six tabs.

**Boards.** Each board is a live mirror inside the board's bezel. Click a mirror to touch the board, and drag across it to swipe. Prev, Next and the page menu change pages, and Boot restarts the board. Select a board to open its inspector, where you can:

- rename it;
- choose its pages: add, remove or reorder them, or reset the list;
- set its theme and brightness;
- turn it upside down;
- turn on auto-dim from the light sensor.

**+ Virtual board** adds an on-screen board that behaves like a real one, which is handy for trying pages and widgets.

**Agents.** Shows the OpenCode hosts (this Mac and any paired machines), every session, and a **Needs you** list. From that list you can allow, always allow or deny a permission, or open a question in OpenCode. To pair another machine, start OpenCode there with `opencode service set hostname 0.0.0.0`, get a code with `glance-watch pair-code`, and enter the address and code here.

| | |
|---|---|
| ![Agents](img/mac/studio-agents.png) | ![Agents, amber theme](img/mac/studio-agents-amber.png) |

**Flash.** Puts the Glance firmware on a new board. Pick the serial port (the CYD's CH340 shows up as `/dev/cu.usbserial-…` or `/dev/cu.wchusbserial…`) and press **Flash Glance firmware**. The firmware is bundled with the app. The tab shows progress and the full flasher log. If the board does not connect, hold BOOT, tap RST, release BOOT and try again.

**Agent access.** Covers three things:

- The control API's address and token. `glancectl` and the MCP server read both from `~/.config/glance/control.json`, so local agents need no setup.
- The bundled `glancectl` and `glanced`, which you can link into a folder on your PATH (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` or `~/bin`). The links point into the app, so they keep working after an update.
- Ready-to-copy MCP configuration for OpenCode, Claude Code and Codex, and a **Send a test card** button.

![Agent access](img/mac/studio-access.png)

**Widgets.** Lists each widget with its state and its last error (with the script's stderr). You can show a widget on a board or reveal its file. The tab also shows the folder (with **Open folder**), the runtimes it found (bun, node, deno, python3), and the widget contract. **Install examples** copies the bundled examples into your folder. See [widgets.md](widgets.md).

![Widgets](img/mac/studio-widgets.png)

**Settings.** Covers:

- the theme (neon, amber or matrix) for the window and for every board that has none of its own;
- open at login;
- the media and widget folders;
- the control server (on or off, LAN access, port);
- night dimming;
- the screen mirror;
- version and log location.

![Settings](img/mac/studio-settings.png)

## Screen mirror

`screen-mirror` is a page that shows part of your Mac's screen on a board. Set it up in **Settings › Screen mirror**:

- pick the display;
- drag the region (it stays 4:3, the board's shape);
- choose **Holo**, which posterises to the theme's colours and keeps up at several frames per second over USB, or **Colour**, a full-colour picture at about one frame per second;
- set the frame rate.

Then add the page to a board under **Boards › Pages**, or press **Show on a board**. Tapping the page on the board switches between the two looks.

The page needs the Screen Recording permission. Until you grant it, the board shows a message instead of a picture. The settings panel has a button that asks for the permission and one that opens System Settings. Because the app is signed ad hoc, macOS treats every update as a new app and may drop the permission. If the page asks again after an update, turn Glance off and on in **System Settings › Privacy & Security › Screen & System Audio Recording**, or reset it with `tccutil reset ScreenCapture io.github.unxsist.glance` and allow it again.

Capture only runs while a board is showing the page, and it stops a few seconds after the last frame is needed.

## Self-test

```sh
~/Applications/Glance.app/Contents/MacOS/Glance --doctor [--doctor-out DIR]
```

Each check prints one line, marked `ok`, `info`, `warn` or `FAIL`. It checks:

- the app's version, commit and signature, and the system;
- the bundled assets, fonts, firmware and widget examples;
- whether `glancectl` and `glanced` are on your PATH;
- the config;
- serial devices;
- the local OpenCode server and each paired host (each probed with a timeout);
- the control API;
- the widgets and their runtimes;
- the Screen Recording permission and the login item.

It then runs the engine for real: a virtual board must go live, send frames and change page on a swipe, and the control API must accept a card and return a screenshot. The board's frame is saved as `doctor-board.png` (in DIR, or the temp folder). The command exits with status 1 if anything failed. The app's log is `~/Library/Logs/Glance/glance.log`.

Other flags:

- `--demo` runs on sample agents with two virtual boards and a throwaway config.
- `--studio TAB` opens the studio at launch.
- `--version` prints the version.

## Building

```sh
scripts/build-app.sh        # dist/Glance.app and dist/Glance.app.tar.gz
```

On a Mac this uses the local toolchain. On Linux it cross-compiles with a Darwin Swift SDK and signs with `rcodesign`. The bundle holds:

- `Contents/MacOS`: `Glance`, `glancectl` and `glanced`;
- `Contents/Resources`: the runtime assets, the studio's fonts and bezel, the firmware (`Firmware/`) and the example widgets (`Widgets/`).

CI (`.github/workflows/ci.yml`) runs on every push:

- Linux: builds, runs the tests and the protocol conformance test.
- macOS (the newest runner image): builds and tests natively, builds the bundle, verifies its signature, runs `--doctor`, then launches the app with `--demo --capture` to screenshot every studio tab and the menu bar panel. The screenshots (`macos-screens`) and the bundle (`Glance.app`) are uploaded as artifacts.

## Releasing

1. Bump `VERSION` and merge to `main`.
2. Tag the commit and push the tag:

   ```sh
   git tag v0.2.0 && git push origin v0.2.0
   ```

3. CI runs both jobs on the tag. If they pass, the `release` job publishes the bundle the macOS job built and tested as the release for that tag, and `install.sh` picks it up as the latest release.

To release by hand instead, download the `Glance.app` artifact from a green run (`gh run download <run> -n Glance.app`), or build it with `scripts/build-app.sh`. Then publish it:

```sh
gh release create v0.2.0 Glance.app.tar.gz
```

## Screenshots

The images on this page come from CI. The macOS job launches the bundle with `--demo --capture DIR`, which uses sample agents, two virtual boards (Desk and Shelf) and a throwaway config. At each step the app saves AppKit's own rendering of the window, and `.github/scripts/capture.sh` takes a real `screencapture` of the runner's 1024x768 display next to it. A status item click sent from inside the app does not open the menu bar panel on the runner, so `menubar.png` is the same panel drawn in an offscreen window.
