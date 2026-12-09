# The Mac menu bar app

On a Mac, Glance comes two ways: the [desktop app](../README.md#the-desktop-app), the same app as on Linux and Windows, and this menu bar app. Both are called `Glance.app` and run the same engine on the same files, so you use one of the two and can switch at any time.

This `Glance.app` is a menu bar app with a studio window, built on the same engine as `glanced` (`GlanceEngine`). The engine starts with the app and runs until you quit. It finds boards on USB, drives their pages, serves the control API that `glancectl` and the MCP server use, and runs your widgets. The app adds a window onto all of that.

It needs an Apple Silicon Mac running macOS 26 or later, as the desktop app does. The desktop app has every tab below, the screen mirror and the self-test, with a tray icon for the menu bar panel.

![The studio, Boards tab](img/mac/studio-boards.png)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | GLANCE_APP=menu-bar bash
```

The script downloads the latest release of the menu bar app to `~/Applications` (or updates the copy in `/Applications`), signs it on your Mac (ad hoc), runs the self-test, prints the result and starts the app. Glance is not notarized; signing it locally is what lets it run. Run the same line again to update.

The same line without `GLANCE_APP=menu-bar` installs the desktop app instead, in the same place: your settings, deck and Wi-Fi pairings stay as they are.

## Menu bar

The icon shows how many agents are running. When an agent is waiting on you (a permission or a question), it changes to a bell with that count; while a page is being made it shows a wand. Click the icon to open the panel:

- running agents, agents that need you (with which agent: OpenCode, Claude Code or Codex), and what each one is waiting for;
- a page being made, with its progress, or **Ready to install** when it waits for you;
- hosts that are not reachable;
- every board with its page (pick one to jump to it) and its brightness;
- **Studio**, **+ Virtual board** and **Quit**.

![The menu bar panel](img/mac/menubar.png)

## The studio

Open it from the menu bar. Its tabs:

**Boards.** Each board is a live mirror inside the board's bezel. Click a mirror to touch the board, and drag across it to swipe. Prev, Next and the page menu change pages, and Boot restarts the board. Select a board to open its inspector, where you can:

- rename it;
- choose its pages: add, remove or reorder them, or reset the list;
- set its theme and brightness;
- turn it upside down;
- turn on auto-dim from the light sensor.

Drop a picture (PNG, JPEG, HEIC, GIF, ...) or a video (MP4, MOV) on a mirror to show it on that board's canvas page. **Colour** sends it as it is (as JPEG to boards with firmware 0.2 or later, about 10 KB a picture); **Holo** posterises it into the board's theme colours, which is cheaper still and matches the other pages. Videos are decoded by macOS and paced to what the board's link carries; **Stop** or a swipe on the board ends them.

**+ Virtual board** adds an on-screen board that behaves like a real one, which is handy for trying pages and widgets.

| | |
|---|---|
| ![Boards](img/mac/studio-boards.png) | ![A photo dropped on a board](img/mac/studio-boards-picture.png) |

**Wall.** Boards hung next to each other act as one screen ([wall.md](wall.md)). The tab shows the wall as the boards draw it, each in its bezel and the right way up. Move the spacing slider while the **Test card** is up until its lines run straight across the bezels. **Arrange by tapping** makes every board show TAP: tap them left to right, top row first. **Identify** shows each board's name and place. Pick the wall page (each board its own, panoramic clock, wall pulse, wall rain, wall media), turn boards over, pin a board so it keeps its own pages, and choose what happens when an agent needs you. Without a wall, the tab offers to make one from the boards you pick.

| | |
|---|---|
| ![A wall of three showing the wall pulse](img/mac/studio-wall-span.png) | ![Arranging by tapping](img/mac/studio-wall-arrange.png) |

**Wi-Fi.** Boards with the Glance firmware can run from any charger ([wireless.md](wireless.md)). Plug one in, type the network name and password, and press **Send to board**: the password goes over the USB cable to the board and nowhere else (the app does not keep, log or save it, and the field empties as soon as it is sent). The tab lists the boards on Wi-Fi with their signal, state, network, address and pairing, and lets you **Forget network** (the board turns Wi-Fi off) or **Unpair** a lost board (this Mac stops accepting it).

![Wi-Fi](img/mac/studio-wifi.png)

**Agents.** Shows every session from OpenCode, Claude Code and Codex (each marked with its agent), the hosts, and a **Needs you** list. From that list you can allow, always allow or deny a permission, or open a question in OpenCode. The whole request is shown; one that hides characters (bidi overrides, zero-width or control characters, shown as `?`) can only be denied here, as on the board. **Agent hooks** shows whether the `claude` and `codex` CLIs are installed and whether Glance's hooks are in their settings; **Install…** and **Remove…** show the exact change to `~/.claude/settings.json` or `~/.codex` as a diff before writing it, keep the rest of your settings and leave a backup next to each file. To pair another machine, start OpenCode there with `opencode service set hostname 0.0.0.0`, get a code with `glance-watch pair-code`, and enter the address and code here.

| | |
|---|---|
| ![Agents](img/mac/studio-agents.png) | ![Agents, amber theme](img/mac/studio-agents-amber.png) |

**Make a page.** Describe a page and your own coding agent (Claude Code or Codex, with your own sign-in) writes it as a widget ([make.md](make.md)). The cost limit and what it will cost at most are shown before you start. While it works you see its steps and drafts; when it is done you see the page in all three themes, what the code does (the programs it runs, the hosts it talks to, what it writes) and the code itself. Nothing runs as a page until you press **Install**, which approves exactly that code (by its hash); code that needs care asks you to tick that you read it. **Change** on a made page starts a refinement.

![A made page waiting for approval](img/mac/studio-make-ready.png)

**Deck.** The keys of the deck page as they look on the board, with a live mirror of a board that shows it. Select a key to change its label, icon, colour and what it does (a page, a URL, an app, a key chord, typed text, a media key, a command), move it, or add pages; changes are written to `deck.json` and show on the boards at once. Keys that run something on your Mac wait for approval: the **Waiting for your approval** list shows exactly what each one runs, and **Allow** approves it (approvals are kept outside the config folder). **Open the file** opens `deck.json` in your editor.

![Editing a deck key](img/mac/studio-deck-edit.png)

**Flash.** Puts the Glance firmware on a new board. Pick the serial port (the CYD's CH340 shows up as `/dev/cu.usbserial-…` or `/dev/cu.wchusbserial…`) and the board, and press **Flash**. A board that already runs Glance says which board it is, and the tab picks that one; otherwise choose the 2.4" ESP32-2432S024 or the 2.8" ESP32-2432S028 (the screen tells them apart: about 61 mm corner to corner on the 2.4", 71 mm on the 2.8"). The firmware for both boards, 0.5.1, is bundled with the app; the tab shows its version, then progress and the full flasher log. If the board does not connect, hold BOOT, tap RST, release BOOT and try again.

![Flash](img/mac/studio-flash.png)

**Agent access.** Covers three things:

- The control API's address and token. `glancectl` and the MCP server read both from `~/.config/glance/control.json`, so local agents need no setup.
- The bundled `glancectl` and `glanced`, which you can link into a folder on your PATH (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` or `~/bin`). The links point into the app, so they keep working after an update.
- Ready-to-copy MCP configuration for OpenCode, Claude Code and Codex, and a **Send a test card** button.

![Agent access](img/mac/studio-access.png)

**Widgets.** Lists each widget with its state and its last error (with the script's stderr); a script that other users can write to does not run and says so. You can show a widget on a board or reveal its file. The tab also shows the folder (with **Open folder**), the runtimes it found (bun, node, deno, python3), and the widget contract. **Install examples** copies the bundled examples into your folder. See [widgets.md](widgets.md).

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
~/Applications/Glance.app/Contents/MacOS/Glance --doctor [--doctor-out DIR] [--doctor-live]
```

Each check prints one line, marked `ok`, `info`, `warn` or `FAIL`. It checks:

- the app's version, commit and signature, and the system;
- the bundled assets, fonts, the firmware image for each board (with its version) and widget examples;
- whether `glancectl` and `glanced` are on your PATH, and that the bundled copies run;
- the config;
- serial devices;
- the local OpenCode server and each paired host (each probed with a timeout);
- the control API;
- the widgets and their runtimes;
- the Screen Recording permission and the login item;
- the widget sandbox (`sandbox-exec`): a confined script may write its own folder, may not write elsewhere and can read; then `glanced widget-check` on a bundled example;
- the hook installer on throwaway copies of Claude Code and Codex settings: install, detect, idempotent, your own settings kept, backup, remove;
- pictures through ImageIO (a JPEG and a HEIC it writes and reads back, colours checked);
- the desk actions' AppleScript (text and key names reach `osascript` as one argument) and the volume probe the deck's volume key reads;
- the now-playing poll, and that it did not start Music or Spotify.

It then runs the engine for real: a virtual board must go live, send frames and change page on a swipe, and the control API must accept a card and return a screenshot. With that engine it also checks the bundled `glancectl` as an agent runs it (`hooks install` into a throwaway settings file, `hook claude` with a session start and a prompt, the session listed, `hooks uninstall`), a photo dropped on the board (in colour it must arrive as JPEG; in holo), a short video it writes with AVFoundation and plays back, and a board on Wi-Fi: a stand-in (the firmware's model on the real wireless code) finds the listener, passes the pairing handshake and receives encrypted frames. The board's frame is saved as `doctor-board.png` (in DIR, or the log folder). The command exits with status 1 if anything failed. Nothing touches your agent settings, your config or your players.

`--doctor-live` adds the checks that change something for a moment and put it back: the volume key (down, then restored), the mute key (twice), opening an app and a file (both quit again), a key press through System Events (needs the Accessibility permission), and Wi-Fi discovery by broadcast with the listener on every interface. CI runs it on every push.

The app's log is `~/Library/Logs/Glance/glance.log`.

Other flags:

- `--demo` runs on sample agents with virtual boards (three as a wall, one on Wi-Fi), a sample deck, a page being made by a scripted agent, and a throwaway config.
- `--studio TAB` opens the studio at launch (boards, wall, wifi, agents, make, deck, widgets, flash, access, settings).
- `--version` prints the version.

## Building

```sh
scripts/build-app.sh        # dist/Glance.app and dist/Glance.app.tar.gz
```

On a Mac this uses the local toolchain. On Linux it cross-compiles with a Darwin Swift SDK and signs with `rcodesign`. The bundle holds:

- `Contents/MacOS`: `Glance`, `glancectl` and `glanced`;
- `Contents/Resources`: the runtime assets, the studio's fonts and bezel, the firmware (`Firmware/`, laid out as `docs/flash/`), the example widgets (`Widgets/`) and the demo's photo (`Demo/`).

CI (`.github/workflows/ci.yml`) runs on every push:

- Linux: builds, runs the tests and the protocol conformance test.
- macOS (the newest runner image): builds and tests natively, builds the bundle, verifies its signature, runs `--doctor --doctor-live`, then launches the app with `--demo --capture` to screenshot every studio tab, the states above (a wall spanning a page and being arranged, a page waiting for approval, a deck key being edited, a dropped photo) and the menu bar panel. The screenshots (`macos-screens`) and the bundle (`Glance.app`) are uploaded as artifacts.

## Releasing

1. Bump `VERSION` and merge to `main`.
2. Tag the commit and push the tag:

   ```sh
   git tag v0.2.0 && git push origin v0.2.0
   ```

3. CI runs every job on the tag. If they pass, the `release` job publishes the bundle the macOS job built and tested as the release for that tag, and `desktop-release` attaches the desktop app for all three systems. `install.sh` picks both up as the latest release: the desktop app by default, this app with `GLANCE_APP=menu-bar`.

To release by hand instead, download the `Glance.app` artifact from a green run (`gh run download <run> -n Glance.app`), or build it with `scripts/build-app.sh`. Then publish it:

```sh
gh release create v0.2.0 Glance.app.tar.gz
```

## Screenshots

The images on this page come from CI. The macOS job launches the bundle with `--demo --capture DIR`, which uses sample agents, three virtual boards hung as a wall (Desk, Shelf, Side), a board on Wi-Fi (Kitchen, a stand-in on the real wireless code over loopback), a sample deck, pages made by a scripted agent through the real check and approval, and a throwaway config. At each step the app saves AppKit's own rendering of the window, and `.github/scripts/capture.sh` takes a real `screencapture` of the runner's 1024x768 display next to it. A status item click sent from inside the app does not open the menu bar panel on the runner, so `menubar.png` is the same panel drawn in an offscreen window.
