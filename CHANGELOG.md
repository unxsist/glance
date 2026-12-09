# Changelog

## Unreleased

- **The 2.8" board (ESP32-2432S028, the "Cheap Yellow Display").** Glance now runs on the larger sibling of the 2.4" board too, with its ILI9341 and ST7789 panels and touch calibration. It has its own firmware image in both channels (stable 0.4.0, preview 0.5.0, built from the same source as the 2.4" images), and its firmware tells the host which board it is. The browser flasher, the Mac app and `glanced flash --board 2432s028` pick the right image, the Mac app and the studio name the board, and on the board the BOOT step on the splash also inverts the colours.

### Desktop app (desktop/)
- The Instrument look, matched to the mock-ups pixel for pixel (`npm run test:pixels`, also in CI).
- Light and motion: a slowly drifting backdrop, lit keys and status lights, and a small motion system (six durations, three curves) that never changes the resting picture. See [desktop/MOTION.md](desktop/MOTION.md).
- Deck: edit keys, drag to swap, add a page, allow a new key from `deck.json`.
- Flash: pick the board on USB, 2.4" or 2.8" when the board cannot say, stable or preview, with progress and the flasher's log. The firmware ships inside the app.
- Settings: colours for every board, the night (times, brightness, which boards dim), and whether other computers on the network may connect.
- The tray popover takes the height of what it shows (macOS, Windows).
- Studio API: `deck`, `hookCheck`/`hookInstall`, `flash`/`flashCancel`, `night`, `control`.

## 0.6.0

No new firmware: the stable image stays 0.4.0 and the preview 0.5.0. Everything here is new since 0.5.0 and has run in tests and the simulator only: none of it has been on a real board, and the printer page has not talked to a real printer.

- **A pet that is the face of your agents (`pet`).** A small armoured character on its own page: it works while agents run, sleeps at night and when all is quiet, jumps and salutes when a run ends well, and reels when one fails. When an agent waits for you it turns amber and stares; after thirty seconds it knocks on the glass, after two minutes it waves. One tap opens the request with Allow and Deny. A line under it says what the agents do, three counters show how many need you, run and are done today, and a long press shows its card: a name from your computer, a level that grows with the tokens your agents write. Not on a board by default: add `pet` to the board's pages.
- **A page for your 3D printer (`printer`).** A Bambu Lab printer at a glance: percent and layer, time left and the clock time it is done, nozzle, bed and chamber temperatures, and every filament slot in its own colour. A pause says why, a failure shows the printer's own code, and several printers share the page. Glance connects to the printer itself over your network (MQTT over TLS, built in: no cloud, no account, no helper program) and only reads; it never sends a command that changes the printer. `glancectl printer add` finds the printer, asks for its access code, remembers its certificate and refuses anything else at that address afterwards; `glancectl printer show` puts the page on a board. The access code lives in its own file, readable by you only. **Not yet tried on a real printer**, and the macOS side has only run in CI. Building on Linux now also needs OpenSSL's headers (`libssl-dev`). Details: [docs/printer.md](docs/printer.md).
- **Plan limits page (`limits`).** Claude Code and Codex plan limits as rings, with the time to each reset and a pace tick; tap for percent left. Claude Code's numbers come through `glancectl statusline install` (your own status line keeps running), Codex's through its own `app-server`. No sign-in token is read. Also `GET /v1/agents/limits`.
- **The LED means "needs you".** `attentionLED` per board: amber while something waits, red for ten seconds after a failure. Off unless turned on.
- **Dim while you are away.** `awayDim` per board dims while the computer is locked or idle; `away.locked` chooses dim or off. A waiting request keeps the board lit. Off unless turned on.
- **A chime.** `"chime": {"needsYou": true, "done": true}` plays a short sound from the computer when an agent needs you or is done. Off unless turned on, quiet at night.
- **Overhead page (`overhead`).** The aircraft in the sky around you, with callsign, route, altitude, speed, heading, distance and bearing. Off until you set a location (`glancectl overhead set LAT LON`); the location is rounded to about 10 km before it goes to adsb.fi, every 10 s while the page shows, and nothing else about you is sent. See [docs/overhead.md](docs/overhead.md).
- **Home Assistant keys in the deck.** `{ "entity": "light.desk_lamp" }` shows an entity's state and switches it. `glancectl home connect / entities / add` sets it up; the token lives in its own file, and every new key asks once on the board before it sends anything. Not yet tried against a real Home Assistant. See [docs/deck.md](docs/deck.md#home-assistant).
- The deck editor writes `deck.json` with one key per line, and a key's name shrinks a step before it is cut off.
- **Fixed: a request that went to the terminal instead of the board.** An agent's request that arrived in the moment a board was finding its place on the line again after a lost frame was shown only in the agent's terminal; such a board now still counts for five seconds. A page that is slow to draw is no longer taken for a lost frame, which since 0.5.0 could set off exactly that on a busy computer.

## 0.5.0

Firmware 0.5.0 is in the flasher's preview channel and **has not run on a real board yet**; the stable image stays 0.4.0. Flash the preview to get the new page slides.

- **T3 Code threads in the cockpit.** When T3 Code runs on the computer that runs Glance, its threads show up by themselves, with nothing to install: those of this computer and of every machine its T3 server is linked to, each as the agent behind it (Claude Code, Codex) with its machine's name. A thread that waits for an approval or an answer lights the board and shows the request; the answer is given in T3 Code, because T3 lets other programs read but not approve. A thread that Glance's hooks also report shows once. To read the threads Glance signs in to T3 read-only by itself; T3 lists that sign-in as "Glance" under Sharing & access, where it can be revoked. `t3.json` lists servers that are not linked and turns the source off; `glance-watch t3` says what Glance found; `GET /v1/agents/sources` has the same for apps. Tested on Linux against T3 Code 0.1.8-nightly; **not yet run on a Mac** ([docs/t3.md](docs/t3.md)).

- **Page slides scrolled by the panel (firmware 0.5.0, preview channel).** A
  sideways page change used to be a row of full screens, and at 2 Mbaud the
  line carries two or three of them in the time a slide lasts. Both panel
  controllers can show their picture shifted sideways for the price of one
  small command, so a board with firmware 0.5 now gets the new page a strip
  of columns at a time with the scroll offset right behind it (a new
  `SCROLL` packet, protocol.md section 5.1). On the modelled link
  (`glance-proto timeline`, 2 Mbaud): **4 positions in 413 ms before, 40
  positions in 238 ms now**, and the longest moment the picture stands still
  falls from 112 ms to 20 ms. The mirror in the app and the simulator show
  the slide as the panel does. Boards with older firmware, vertical slides
  and walls keep the slide the computer renders; `"link": { "slide": false }`
  turns it off. **Not yet seen on a real panel:** if the slide runs the wrong
  way on yours (the new page arrives in pieces at the wrong edge; the
  picture is right again afterwards), `glance-proto send PORT config 8 1`
  (`config 8 2` for a board that is turned 180 degrees) reverses it.
- **Firmware 0.5.0 draws DEFLATE565 in one pass.** Measured on a real board
  with 0.4.0, a full screen cost 8.4 ms to check, 13.4 ms to inflate and
  31.9 ms to push to the panel. The check pass is gone (the link's CRC
  already keeps damaged packets away from the decoder; a wrong stream is
  now drawn up to its fault, reported, and repainted by the computer), and
  the decoder no longer rebuilds DEFLATE's fixed tables for every small
  rectangle, which was most of the 0.75 ms each one cost. The computer now
  also counts the board's decode time when it chooses between DEFLATE565
  and run-length coding for a rectangle.
- **Less waiting between frames.** The engine renders a frame when the line
  is free instead of 50 times a second, and sends it at once after a touch:
  a small change reaches the panel about 16 ms sooner (6.6 ms instead of
  22.4 ms on the modelled link). A slide the computer still renders is
  drawn for the moment each frame lands and ends about 100 ms sooner.
- **`glancectl panel-clock 80`**, an experiment: the panel's SPI clock is
  the largest cost on the board (0.415 us a pixel at 40 MHz). Firmware 0.5
  applies a new clock at once; `glancectl panel-clock default` goes back,
  also when the picture is unreadable. The default stays 40 MHz. See
  serial.md, "A faster panel clock".
- **Firmware 0.4.0 is the stable image.** It runs on a real board from the Mac app at 2 Mbaud, so the flasher's stable channel moves from 0.1.1 to 0.4.0. Now Playing with Spotify on macOS is confirmed too. Still not run on a real board: Wi-Fi, JPEG pictures and video.
- **A family of printable cases.** Five cases with print files, source scripts and listing drafts in [`hardware/`](hardware/): Pod, Link, Terminal, Console and Radio, under CC BY-NC 4.0. Only the Pod's fit-test part has been printed (it fits); no complete case has.
- **A cross-platform desktop app, in progress.** `desktop/` holds a Tauri app (Linux, macOS, and a window-only Windows build) in the new "Instrument" look. It is built and tested in CI and is not part of this release; the Mac app is still the one to install.
- **Firmware images no longer carry build paths.** The published images contained the folder paths of the machine that built them. Both channels are rebuilt without them; the stable image is the same 0.4.0 source and therefore not byte-identical to the one first published.

## 0.4.1

- **Agent hooks panel:** the OpenCode row is gone again. OpenCode 2 is found
  by itself through its background service, which does everything the plugin
  does and more, so a second way to "install" it only confused. The plugin
  stays as a fallback for a server Glance cannot reach:
  `glancectl hooks install opencode`.

## 0.4.0

- **Full screens in a third of the bytes (firmware 0.4.0):** a new exact
  pixel encoding, DEFLATE565: the same RGB565 pixels as before, compressed
  with DEFLATE (zlib level 9 on the computer, a 4 KB window) instead of
  run-length coding. Over the gallery a full repaint shrinks from 27-59 KB to
  9-27 KB (2.9 times smaller on average), so a page change at 2 Mbaud spends
  0.02 to 0.14 s on the link instead of 0.15 to 0.3 s; small animations gain a
  quarter. The board announces the encoding in `INFO`, so older firmware keeps
  getting RLE565 and nothing changes for it until it is flashed; every
  rectangle goes in whichever form is smaller. The decoder on the board is
  new code written for this (7.7 KB of RAM, no allocation), tested against
  zlib and fuzzed on the computer. **It has not run on a real board yet:**
  the decode time on the ESP32 is an estimate (20 to 50 ms for a full
  screen), and the firmware logs the real figure every 100 draws. If it
  misbehaves, `"link": { "deflate": false }` in the config goes back to
  RLE565 without reflashing. Building on Linux now needs zlib's headers
  (`zlib1g-dev`). Details and numbers: docs/protocol.md, sections 4.2 and 10.

- **OpenCode in a plain terminal, like Claude Code and Codex:** `glancectl
  hooks install opencode` (or Install under Agent hooks in the app) writes one
  small plugin file into OpenCode's `plugins` folder; nothing else of
  OpenCode's is changed, and removing deletes that file. From then on every
  session of that OpenCode shows up in the app and on the boards with its
  title, project, model, what it is doing and what it costs (dollars and
  tokens, OpenCode's own count). Permission requests open on the board with
  ALLOW, ALWAYS (when OpenCode offers a pattern) and DENY, questions with
  their choices; OpenCode's own dialog stays up and the first answer wins.
  This reaches sessions the server path does not: OpenCode on another
  machine, or a server Glance did not find. A session that Glance already
  follows through OpenCode's server still shows once and keeps reply, stop
  and open, which sessions known only through the plugin do not have.
  Checked against OpenCode 2.4.5 with a stub model, including a test that
  drives the real `opencode`. **Not yet tried with a logged-in OpenCode
  session, on a Mac or on a real board.** Details: docs/agents.md.

## 0.3.5

- **Now Playing on a Mac, the actual bug:** with the permission given (0.3.4's
  question works), the query itself failed with "63:65: syntax error": the
  script called a variable `st`, a reserved word in AppleScript. Renamed, with
  a test that no script variable is a reserved word and, on a Mac, that the
  Music script compiles.

## 0.3.4

- **Now Playing on a Mac, second attempt:** 0.3.3 declared that Glance wants
  to ask Spotify and Music, but on the one Mac that tried it macOS still showed
  no question. The app now asks macOS for the permission itself, in its own
  process (`AEDeterminePermissionToAutomateTarget`), while a player runs, and
  writes the answer to the log as `automation: Spotify: allowed`, `refused` or
  an error number (Settings, Open log). Not yet seen working on a Mac.
- A serial port that closes while its device is still listed (a driver hiccup,
  or a new device that took the same name between two scans) is opened again
  after half a second instead of staying closed until it is unplugged.

## 0.3.3

- **Now Playing on a Mac:** the app never told macOS that it wants to ask
  Spotify and Music what is playing, so macOS refused without asking and the
  page stayed on "Nothing playing". The app now declares it
  (`NSAppleEventsUsageDescription`), macOS asks once per player, and the first
  question is no longer cut off after four seconds. When macOS still refuses,
  the page says so and where to allow it (System Settings, Privacy & Security,
  Automation) instead of pretending nothing plays. Not yet seen working on a
  Mac.
- **A faster line by default:** after the handshake the host now tries 2 Mbaud,
  then 1.5 Mbaud, and falls back by itself (`link.fasterLine`, was off). On a
  Mac stuck at 460800 this is up to four times the frame rate if the port
  carries it. Simulated only; whether a real port carries it is found out by
  trying, and `"link": { "fasterLine": false }` turns it off.

## 0.3.2

### Fixed

- **A board on a Mac stayed at "waiting for the board" although it was flashed.** The display link only spoke 921600 baud, and Apple's driver for the CH340 on these boards does not carry that speed (460800 and 115200 work). The app and the firmware now find a speed that works by themselves: the app says hello at 921600, 460800, 230400 and 115200 in turn, and the board follows it. This needs **firmware 0.3.2** (the preview in the flasher); older firmware only listens at 921600. At 460800 the picture updates about half as fast. ([protocol.md](docs/protocol.md#91-base-rate))
- A flash that fails resets the board out of the bootloader, so it runs the firmware it had instead of staying dark until RST is pressed.

The speed search has run against the virtual board and the firmware's own tests. Firmware 0.3.2 has not yet run on a real board.

## 0.3.1

### Fixed

- **Flashing from the Mac app failed with "The board stopped answering (SPI_ATTACH timed out)".** The flasher switched to 921600 baud without checking that the board could still be reached there; on a CH340 under macOS it could not. It now checks every speed it switches to and steps down by itself (460800, 230400, then 115200), also when a transfer fails halfway at a fast speed. The log shows which speed was used. Nothing was written in the failed attempts: press RST or replug and the board runs what it had.

## 0.3.0

The biggest release so far: Glance now follows every coding agent you run, plays video, runs boards over Wi-Fi, joins boards into one screen, and makes pages from a sentence. Please read [what has and has not run on real hardware](#what-has-run-on-real-hardware) before you flash.

### New

- **Claude Code and Codex in the cockpit.** `glancectl hooks install claude` and `glancectl hooks install codex` add Glance's hooks (they show the exact change and ask first; `uninstall` takes them out again). Their sessions appear next to OpenCode's, with a plate naming the agent. Approve or deny a permission request by tapping the board; Claude Code questions can be answered there too. Glance never decides on its own: when in doubt the hook steps aside and the agent asks in the terminal as before. Any other agent can report through `glancectl agent` or `/v1/agents`. ([agents.md](docs/agents.md))
- **Deck.** A page of programmable keys: commands, key chords, typed text, media and volume, webhooks, pages, agent launches. Keys light up and show values from live state. Keys from your `deck.json` that run code ask once on the board and show exactly what they run; changing a key asks again. ([deck.md](docs/deck.md))
- **Now playing.** The track, cover art, time, seek bar, volume and transport keys for any MPRIS player on Linux, and Music or Spotify on macOS (not yet tried on a Mac). ([screens.md](docs/screens.md#now-playing))
- **Photos and video as JPEG.** Photographic regions travel as JPEG while text and HUD stay exact, so video plays at about 10 frames a second over the 921600 baud cable instead of about 1. `glancectl play clip.mp4` plays any file ffmpeg reads; the media page plays videos from its folder. A faster line (up to 2 Mbaud) is negotiated when the cable allows it, with automatic fallback; it is off unless you turn it on. Needs firmware 0.3.0. ([protocol.md](docs/protocol.md#41-jpeg), [agent-api.md](docs/agent-api.md#video))
- **Wi-Fi.** Set a board up once over USB with `glancectl wifi setup --ssid NAME`; then it runs from any USB charger on the same network and finds its host. The link is authenticated and encrypted with a key that only travels over the cable. Plug the cable back in and the board moves to USB within a second. Needs firmware 0.3.0 and a 2.4 GHz network. ([wireless.md](docs/wireless.md))
- **The wall.** Two to four boards act as one canvas: `glancectl wall arrange`, then tap the boards in order. Wall pages (clock, pulse monitor, digital rain, pictures, video) span the boards with the bezels counted in. Tapping a session opens it on the neighbouring board; a permission request takes a free board while the others carry on. Try it with `glanced demo --wall`. ([wall.md](docs/wall.md))
- **Make a page.** `glancectl make "what you want"` (or **Make a page** in the studio) has your own Claude Code or Codex write a widget. It runs its drafts and looks at them; Glance runs the result in a sandbox, checks what it draws and sends problems back; you see what the code does and approve that exact code before it runs as a page. Three pages made this way are in `widgets/examples/made-*.ts`. ([make.md](docs/make.md))
- **Web flasher channels.** The flasher offers the stable firmware and the 0.3.0 preview side by side.

### Changed

- The README and website were rewritten around these features, with media filmed from the real engine (`scripts/make-demo-media.sh` regenerates all of it).

### Security

This release lets a touch run commands and approve what an agent does, so read this once.

- **The control token is full authority.** Any program running as you can read it, and so can anyone on the network if you start the engine with `--lan`, which is plain HTTP. Whoever holds it can press deck keys and answer your agents' permission requests. Keep `--lan` for networks you trust.
- **Treat a paired wireless board like a key.** Its key is stored on the board; unpair a lost board with `glancectl wifi unpair`.
- **A made page runs as you once you approve it.** It is confined while it is being written and checked, not afterwards. Read the code you are shown.
- On the board, ALLOW is offered only when the whole request fits on the screen and contains no hidden characters; otherwise the board sends you to the terminal and offers only DENY.
- Before release the new code was reviewed for security and twelve confirmed problems were fixed (among them: a page being made could approve itself, a crafted JPEG could take the engine down, one paired board could pose as another). What is known and not fixed is written in each feature's doc under its threat model.

### What has run on real hardware

- One real board (ESP32-2432S024R, ST7789 panel) has run the **stable firmware 0.1.1** over USB at 921600 baud: display, touch, hundreds of frames without errors. That is all the real hardware so far.
- **Firmware 0.3.0 has not run on a real board yet.** It builds, and its JPEG decoding, networking and cryptography code is exercised on the desktop against the real engine (conformance tests, fuzzing, a stand-in board over loopback). That is why the flasher calls it a preview. If it misbehaves, flash the stable image again; a board cannot be bricked this way.
- **The wall has only run on virtual boards.**
- **The Wi-Fi cryptography** (HMAC-SHA256, HKDF, ChaCha20-Poly1305) is this project's own implementation, tested against the RFC vectors and OpenSSL. **It has not been audited.**
- On Linux, everything above runs for real: the engine, virtual boards, the studio, the hooks against the real Claude Code and Codex CLIs, the deck, and making pages with both CLIs.
- The Mac app is built, tested and screenshotted in macOS CI; it has not been used on a person's Mac with a real board.

If you try any of this on a board, an issue with what you saw helps a lot, whether it worked or not.
