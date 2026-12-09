# Glance: notes for agents

Glance turns ESP32-2432S024 (2.4") and ESP32-2432S028 (2.8") touch boards (320x240, USB serial) into desk-side screens for a computer (macOS, Linux or Windows) and for AI coding agents. Read `README.md` for the product; this file is how to work in the repo.

## How it fits together

- **The computer renders, the board displays.** Every screen is drawn on the computer into a 320x240 bitmap by pure-Swift code, diffed, compressed and streamed to the board over USB serial. The board sends touches back. The firmware is a thin client; it only draws its own idle clock.
- The Swift package in `app/` is split into platform-neutral libraries (Foundation only: no AppKit, SwiftUI or CoreGraphics), each with its own test target; they build and test on Linux, macOS and Windows:
  - `GlanceCore`: `Graphics/` (`Canvas`, `Bitmap` + QOI, `Font`, `Assets`, `PNG`), `UI/` (`Screen` protocol, `Deck` for pages and swipes, `Theme`, `HUD` widget kit, `Gallery` of every screen with sample data), `ByteTransport`.
  - `GlanceProtocol`: the wire protocol to the boards (framing, frame encoder, virtual board, session state machine).
  - `GlanceCockpit`: OpenCode 2 client, live event stream, cockpit state store; `Agents/` holds hook-reported sessions (Claude Code, Codex, others).
  - `GlanceControl`: what agents use to drive a board (cards, draw commands, HTTP API, MCP); `AgentHooks/` is `glancectl hook`/`hooks` (see `docs/agents.md`). Never test hooks against the real `~/.claude`, `~/.codex` or `~/.config/opencode`: use `--settings`, `--codex-home`, `--opencode-config` and `CLAUDE_CONFIG_DIR`/`CODEX_HOME`/`XDG_CONFIG_HOME` scratch copies, and run `opencode` itself only with a temporary `HOME` and `XDG_*` (and `GLANCE_CONTROL_CONFIG`, which glancectl does not take from `HOME`).
  - `GlanceSerial`: serial ports, discovery and the ESP32 flasher.
  - `GlanceScreens`: the pages a board shows (cockpit, desk pages, deck, now playing, the wall's pages), each area with its catalog and gallery entries.
  - `GlancePrinters`: the printer page's connection (Glance's own MQTT over the system's TLS).
  - `GlanceRuntime`: the engine (`GlanceEngine`): boards, decks, the control API and studio, widgets, Wi-Fi, the wall, making a page. `glanced` and the apps run it.
- `app/Sources/GlanceRuntime/Make/`: making a page by describing it (`docs/make.md`): the brief (`docs/widget-brief.md`, embedded by `scripts/embed-make.py`; rerun it after changing the brief, `docs/widgets.md`, `widgets/glance.ts` or the examples), the Claude Code and Codex runners, the widget check (`glanced widget-check`), jobs, storage and `/v1/make`. Test it with a fake `MakeAgentDriver`; real agent runs cost money.
- `app/Sources/Glance`: the macOS app (SwiftUI). Wrapped in `#if canImport(AppKit)`; on Linux it compiles to a stub.
- Windows: `glanced` and `glancectl` build there too. Platform code sits behind `#if os(Windows)`, mostly in `*Windows.swift` files and `GlanceCore/Platform/`; macOS and Linux keep their own paths. Printers (SChannel), now playing (the media controls, through WinRT), widgets and making a page (the `glanced confine` sandbox) work there too; the Win32 and WinRT calls Swift's WinSDK module lacks are in the C target `CGlanceWin`. The `windows` CI job builds and tests it.
- `desktop/`: the desktop app for all three systems (Tauri 2, Preact), with the engine as a side binary; `desktop/README.md` has how it fits together.
- Several boards as one wall: `docs/wall.md`; code in `*/Wall/` folders, `glance-sim wall ...` renders it.
- Tools: `glance-sim` (renders screens to PNG on any OS), `glance-proto`, `glance-watch`, `glancectl`.
- `app/Assets`: runtime assets. `fonts/*.gfont` are built by `scripts/build-fonts.py`; `img/*.qoi` are images.
- `firmware/`: the ESP32 firmware, one PlatformIO env and image per board (`esp32-2432s024`, `esp32-2432s028`; `src/config.h` says why). `docs/`: protocol and other specs.

## Build, test, look

```sh
source ~/.local/share/swiftly/env.sh        # puts swift on PATH on the Linux dev box
cd app
swift build && swift test                   # Linux: all libraries, tests and tools
.build/debug/glance-sim list
.build/debug/glance-sim render <id|all> --out /tmp/x --scale 3    # then open the PNG and look at it
.build/debug/glance-sim frames <id> --out /tmp/x --fps 10 --seconds 3
../scripts/build-app.sh                     # cross-compiles dist/Glance.app for macOS (arm64)
```

**Look at what you draw.** Any change to a screen or to `HUD` is verified by rendering it with `glance-sim` and reading the PNG. A screen that has not been looked at is not done. Check: nothing overlaps or is cut off, text is readable at 1x (the panel is 2.4"), touch targets are at least 44 px tall.

The macOS app cannot be run on the dev box, only compiled. Keep app code thin and push logic into the libraries, where it can be tested. Say plainly in your report what was only compiled and never run.

## Screens

- A screen is a class conforming to `Screen`: it paints all 320x240 pixels in `draw(_:_:)` and may handle `Gesture`s. Start with `HUD.background`, compose `HUD` widgets, use `context.theme` colours and `context.fonts` roles; do not hard-code colours or font names.
- Register each page in its area's list in `GlanceScreens` (`ScreenCatalog.all` for the page, `ScreensGallery.all` for its sample data, both in `Catalog.swift`), so boards can show it and the simulator can render it. HUD kit samples go in `Gallery.all` in `GlanceCore`.
- Animation comes from `context.time`; set `framesPerSecond` only as high as the motion needs (the serial link carries about 90 KB/s, and flat colour compresses far better than gradients or noise).
- Horizontal swipes belong to the deck (page change). Screens get taps, long presses and vertical swipes.

## Art

Every 2D asset that is not text (frames, plates, icons, backgrounds, portraits, logos, the app icon) is generated with GPT image through the Codex CLI, never hand-drawn in code or SVG. Fonts are fine for text; the chrome around them should be painted art. Run Codex directly from the folder that should receive the files:

```sh
cd art/inbox/<job> && codex exec --skip-git-repo-check --sandbox workspace-write -C "$PWD" "$(cat ../../jobs/<job>.prompt)"
```

Prompts live in `art/jobs/*.prompt` and say `$imagegen`. Jobs can stop early on usage limits: prompts must skip files that already exist so a job can be relaunched. Raw outputs go to `art/inbox/` (not committed); processed assets go to `app/Assets/img/*.qoi`.

## Conventions

- Swift 6 toolchain, language mode 5. No third-party Swift packages without asking.
- Comments explain why, not what. Public API gets a doc comment.
- Tests live in `app/Tests/<Library>Tests`. Run the whole suite before you finish.
- Do not weaken or delete a failing test to get green; fix the cause or report it.
- User-facing text is plain and short; the HUD shows uppercase labels, so write labels that read well in caps.

## Link budget

`glance-sim cost <id>` estimates a full repaint; `glance-sim linkcost <id> --fps N` runs an animated screen through the real frame encoder and reports bytes per second. The serial link carries about 90 KB/s. Keep a full repaint under roughly 45 KB and steady animation under roughly 30 KB/s, or the board visibly lags.
