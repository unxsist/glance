# Changelog

## Unreleased

- **Firmware 0.5.2: a program on the board's port can no longer change its display driver.** It is the stable firmware for both boards, from the browser flasher, the desktop app's Flash view and **Update**, the Mac app's Flash tab and `glanced flash`. On Windows, SignalRGB, looking for LED strips on every COM port, could step a 2.4" board with an ST7789 panel to the ILI9341 driver: the picture came out mirrored, sideways, with red and blue swapped and a strip of noise, and stayed that way after unplugging. The board's BOOT button is wired to the USB bridge's DTR line too, so a program that opens the port can press it while the splash is up, and the choice stays in flash. The firmware now steps the driver only for a click of BOOT while nothing arrives on the port, and ignores a long press (turn the picture, forget the network) while a program other than Glance sends to it. To change the driver with BOOT, use a charger or quit Glance and such programs first: while a program talks to the port the LED goes out and the splash says SERIAL PORT IN USE. A board stuck this way is put right by stepping on to auto with BOOT, or with `CONFIG` key 1. Details: [docs/serial.md](docs/serial.md#boot-pressed-by-a-program).
- `firmware/tools/probe.py` no longer stops at the first `INFO` from a 2.4" board.

## 0.9.0

The desktop app's Boards view is redone around your boards and the pages each one goes through, the app's window wears the colours you pick, and Glance finds T3 Code when only its Mac app is installed. The covers of every case hold firmer.

- **The desktop app's Boards view, redone.** Your boards stand side by side along the top, each with its live picture, how it is connected, what it shows and what waits on it, with **Add a board** as the last place. The picked board stands large on a stage with its pages underneath in the order it goes through them: click one to show it, drag one to move it, take one off with its ×, and add one back from the shelf of pages not on the board, by a click or by dragging it into place. Beside it everything about that board on one panel: its name, brightness, upside-down and colours, its light, its USB or Wi-Fi line with Wi-Fi set-up, and its firmware with **Update** when the app carries a newer one. A paired board on Wi-Fi that is out of reach stays listed, so it can be unpaired. Nothing is folded away any more. Details: [docs/desktop-app.md](docs/desktop-app.md#boards).
- **The desktop app wears the colours you pick.** The colours in **Settings → General** (neon, amber or matrix) now colour the app's window and its tray as well as the boards, as the menu bar app did; in 0.8.0 the desktop app stayed neon whatever you picked. A board with colours of its own keeps them.
- **T3 Code found from its Mac app, and shown in the Agents view.** The T3 Code app keeps its `t3` command in `~/.t3/bin` and links it into `~/.local/bin` only when you install it in its settings; Glance looked only in the second place, so with the app alone it never signed in and no thread showed. It now also looks in `~/.t3/bin`, `/opt/homebrew/bin` and `/usr/local/bin`. The desktop app's **Agents → Reporting to Glance** has a row for T3 Code that says whether its threads are read, and if not, why: not running, signing in, or what is in the way. Checked against T3 Code 0.1.15, whose `t3 serve` runs the server in a child process. Details: [docs/t3.md](docs/t3.md).
- **Cases: covers that hold firmer.** The latches of every cover, and of the Terminal's and the Radio's backs, reach 1.0 mm into their windows instead of 0.6 mm, on springs 2.0 mm wide instead of 1.6 mm; the fixed tabs reach 1.0 mm too. On the 2.4" board the connectors stand taller than the other parts on its back, so the cover has pockets over them and no longer presses on them. The walls and their windows did not change: a new cover fits a case printed before, so reprint only the cover (and the back).
- **The firmware stays 0.5.1**, for both boards: a board that runs 0.8.0's firmware has nothing to flash.

## 0.8.0

Glance runs on Windows: the desktop app carries the engine and the firmware there as it does on macOS and Linux, so on every system you download it, open it and plug in a board, and the desktop app now does what the Mac app does, from the wall and Wi-Fi to making a page. Firmware 0.5.1 is the one firmware for both boards, the Wi-Fi link is encrypted by established libraries, and every case comes with a Bambu Studio project at both sizes.

- **Glance runs on Windows.** `glanced` and `glancectl` build and run there, and the Windows app carries them with the firmware: open it, plug in a board, or pick **Open a virtual one**. Boards are found on COM ports through SetupAPI and flash from the app or with `glanced flash COM3`. The hooks for Claude Code, Codex and OpenCode, T3 Code, the deck and the desk, the wall, Wi-Fi boards, Home Assistant, the studio, the control API (on loopback, with its token) and `glancectl mcp` work there as elsewhere. Glance keeps its files in `%LOCALAPPDATA%\Glance`, which only your account can read. Both installers, the `.msi` and the setup `.exe`, put the program in `C:\Program Files\Glance` and ask for an administrator once; installing, updating and uninstalling never touch `%LOCALAPPDATA%\Glance`. The Wi-Fi keys and the Home Assistant token get an access list of their own. Printers connect through Windows' own TLS (SChannel), now playing follows the media controls of Windows, and the built-in deck has keys of its own there (lock, brightness, CPU, free space, uptime, address). Widgets and making a page work too: a page being made runs in Glance's own Windows sandbox, at low integrity in a job object ([how it compares](docs/make.md#the-sandbox-on-each-system)). Details: [docs/runtime.md](docs/runtime.md#on-windows).
  - **Download:** `Glance-desktop-windows-x64-setup.exe` or `Glance-desktop-windows-x64.msi`. Run either. The app starts its engine when it opens and stops it when it quits; `glanced.exe`, `glancectl.exe` and the Microsoft C++ runtime files they use come with it.
  - **Wi-Fi boards** need Windows 11 or Windows Server 2022, whose CNG has the ChaCha20-Poly1305 the link uses.
  - **From 0.7.0:** the Windows app no longer needs Glance on another computer. It starts its own engine, also when 0.7.0 was connected to one elsewhere.
  - **From source:** Swift 6 for Windows and the Visual Studio C++ build tools, then `swift build -c release` in `app/`; for the app, `npm run sidecar` and `npm run tauri build` in `desktop/` ([desktop/README.md](desktop/README.md)).
- **The desktop app does what the Mac app does.** New in it: the **Wall** (its picture, spacing with the test card, arrange by tapping or in order, identify, the wall page, make one or take it apart); **Pages** (make a page with its steps, drafts, three themes and code analysis; widgets with their state, runtimes and the examples; a board's default pages); **Wi-Fi** in Boards (set a board up over USB, its signal, network and pairing, Forget and Unpair); a board's own colours, following the room's light, and its own pages; dropping a picture or video on a board; agent hooks that show their change as a diff before Install, Update or Remove; pairing another machine; **Agent access** (the token, `glancectl` and `glanced` linked into the PATH, MCP set-ups, a test card); the **screen mirror**; the **self-test**; open at login, the folders, the engine's log and restarting it. The tray also shows a page being made and machines not reached. Screen sharing uses the system's own picker on Linux and Windows (on Linux through the desktop portal and PipeWire) and shares the main display on macOS.
- **The desktop app is the app on a Mac too.** `curl -fsSL https://raw.githubusercontent.com/unxsist/glance/main/install.sh | bash` now installs the desktop app (Apple Silicon, macOS 26 or later): it puts `Glance.app` in `~/Applications`, or updates the copy in `/Applications`, re-signs it on your Mac and opens it. The menu bar app is installed with `GLANCE_APP=menu-bar` in front of `bash`. Both are `Glance.app` and run the same engine on the same files, so one replaces the other and your settings, deck and Wi-Fi pairings stay.
- **Release files without the version in their name**, so a link to the latest release always works: `Glance-desktop-macos.tar.gz`, `Glance-desktop-windows-x64-setup.exe`, `Glance-desktop-windows-x64.msi` and `Glance-desktop-linux-amd64.deb` (`sudo apt install ./Glance-desktop-linux-amd64.deb`; your user needs to be in the `dialout` or `uucp` group). The menu bar app stays `Glance.app.tar.gz`. The website's download buttons pick your system.
- **Firmware 0.5.1 is the stable firmware, for both boards.** The 2.4" and the 2.8" board get it from the browser flasher, the desktop app's Flash view, the Mac app's Flash tab and `glanced flash`. It brings the page slides scrolled by the panel (a sideways page change arrives a strip of columns at a time, about ten times as many positions in less time), DEFLATE565 drawn in one pass while it inflates, and the Wi-Fi link on Mbed TLS. There is one channel: the flasher has one Install button per board, and the apps show "Firmware 0.5.1" with no choice to make. If the slide runs the wrong way on your panel (the new page arrives in pieces at the wrong edge; the picture is right again afterwards), `glance-proto send PORT config 8 1` (`config 8 2` for a board that is turned 180 degrees) reverses it.
- **Wi-Fi encryption from established libraries.** Encryption and authentication use Mbed TLS on the board and CryptoKit, OpenSSL or Windows CNG on the computer, instead of Glance's own code. The bytes on the wire are unchanged, so boards on earlier firmware keep working. The libraries, their versions and the threat model are in [docs/wireless.md](docs/wireless.md).
- **Board and host say which one to update** when their Wi-Fi link versions differ: the board shows UPDATE NEEDED and the host's log names the side, once a minute.
- **Unpairing a board closes its Wi-Fi link at once**, and a pairing-keys file that others can read is made private again when Glance loads it. A computer whose crypto library cannot run the link does not listen for boards, and setup says why instead of making a key.
- **Bambu Studio projects for every case**, at both sizes, for the X1 Carbon with an AMS: multicolour parts as one object with their filaments set, and named plates that keep filament changes to the first layers. They are in each case's `bambu/` folder.
- **Cases: nothing prints in mid-air.** The Link foot is 9.6 mm across instead of 12, so the rail's lower flank starts on the plate, and the Console body's back wall keeps its thickness down to its foot. The filament amounts in the case READMEs now come from the sliced Bambu projects.
- **Fixed: a settings file with a byte order mark loads.** A `config.json` or `control.json` that starts with one, as Notepad and PowerShell can save it, was taken for a broken file and set aside as `config.json.bad`. Line ends from Notepad (CRLF) were already fine there and in decks and presets.
- **Fixed: album art downloads keep their time limit.** A cover server that kept sending could hold a download far past its 10 seconds, and outside macOS a download at its size cap waited for the network library to wind down the cancelled transfer. It now answers at the size cap and at the time limit, whatever the network library does.
- **Fixed: wall boards keep a request or a session through a resync.** A board that resynced for a moment after a missed reply gave up the request or session it was lent for, and a request that arrived when no board was free never reached the wall. Now a board that is back within 5 seconds, as after a resync, keeps its job (and can take a new one), and a waiting request takes the next board that frees up.

## 0.7.0

The desktop app is now a download for macOS, Linux and Windows, next to the menu bar app, and Glance runs on the 2.8" board.

- **The desktop app, as a download.** Each release now carries it for all three systems:
  - **macOS:** `Glance-desktop-macos.tar.gz`. Unpack it and move `Glance.app` to Applications. It has the same name as the menu bar app, so use one of the two. A browser download is quarantined; clear that once with `xattr -dr com.apple.quarantine /Applications/Glance.app`.
  - **Linux:** the `.deb`, installed with `sudo apt install ./Glance_0.7.0_amd64.deb`. Your user needs to be in the `dialout` or `uucp` group to open the board.
  - **Windows:** the `.msi` or the setup `.exe`. On Windows the app connects to Glance on another computer.

  On macOS and Linux the app carries the engine and the firmware: open it, plug in a board, or pick **Open a virtual one** on the first screen.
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

No new firmware: the stable image stays 0.4.0 and the preview 0.5.0.

- **A pet that is the face of your agents (`pet`).** A small armoured character on its own page: it works while agents run, sleeps at night and when all is quiet, jumps and salutes when a run ends well, and reels when one fails. When an agent waits for you it turns amber and stares; after thirty seconds it knocks on the glass, after two minutes it waves. One tap opens the request with Allow and Deny. A line under it says what the agents do, three counters show how many need you, run and are done today, and a long press shows its card: a name from your computer, a level that grows with the tokens your agents write. Not on a board by default: add `pet` to the board's pages.
- **A page for your 3D printer (`printer`).** A Bambu Lab printer at a glance: percent and layer, time left and the clock time it is done, nozzle, bed and chamber temperatures, and every filament slot in its own colour. A pause says why, a failure shows the printer's own code, and several printers share the page. Glance connects to the printer itself over your network (MQTT over TLS, built in: no cloud, no account, no helper program) and only reads; it never sends a command that changes the printer. `glancectl printer add` finds the printer, asks for its access code, remembers its certificate and refuses anything else at that address afterwards; `glancectl printer show` puts the page on a board. The access code lives in its own file, readable by you only. Building on Linux now also needs OpenSSL's headers (`libssl-dev`). Details: [docs/printer.md](docs/printer.md).
- **Plan limits page (`limits`).** Claude Code and Codex plan limits as rings, with the time to each reset and a pace tick; tap for percent left. Claude Code's numbers come through `glancectl statusline install` (your own status line keeps running), Codex's through its own `app-server`. No sign-in token is read. Also `GET /v1/agents/limits`.
- **The LED means "needs you".** `attentionLED` per board: amber while something waits, red for ten seconds after a failure. Off unless turned on.
- **Dim while you are away.** `awayDim` per board dims while the computer is locked or idle; `away.locked` chooses dim or off. A waiting request keeps the board lit. Off unless turned on.
- **A chime.** `"chime": {"needsYou": true, "done": true}` plays a short sound from the computer when an agent needs you or is done. Off unless turned on, quiet at night.
- **Overhead page (`overhead`).** The aircraft in the sky around you, with callsign, route, altitude, speed, heading, distance and bearing. Off until you set a location (`glancectl overhead set LAT LON`); the location is rounded to about 10 km before it goes to adsb.fi, every 10 s while the page shows, and nothing else about you is sent. See [docs/overhead.md](docs/overhead.md).
- **Home Assistant keys in the deck.** `{ "entity": "light.desk_lamp" }` shows an entity's state and switches it. `glancectl home connect / entities / add` sets it up; the token lives in its own file, and every new key asks once on the board before it sends anything. See [docs/deck.md](docs/deck.md#home-assistant).
- The deck editor writes `deck.json` with one key per line, and a key's name shrinks a step before it is cut off.
- **Fixed: a request that went to the terminal instead of the board.** An agent's request that arrived in the moment a board was finding its place on the line again after a lost frame was shown only in the agent's terminal; such a board now still counts for five seconds. A page that is slow to draw is no longer taken for a lost frame, which since 0.5.0 could set off exactly that on a busy computer.

## 0.5.0

Firmware 0.5.0 is in the flasher's preview channel; the stable image stays 0.4.0. Flash the preview to get the new page slides.

- **T3 Code threads in the cockpit.** When T3 Code runs on the computer that runs Glance, its threads show up by themselves, with nothing to install: those of this computer and of every machine its T3 server is linked to, each as the agent behind it (Claude Code, Codex) with its machine's name. A thread that waits for an approval or an answer lights the board and shows the request; the answer is given in T3 Code, because T3 lets other programs read but not approve. A thread that Glance's hooks also report shows once. To read the threads Glance signs in to T3 read-only by itself; T3 lists that sign-in as "Glance" under Sharing & access, where it can be revoked. `t3.json` lists servers that are not linked and turns the source off; `glance-watch t3` says what Glance found; `GET /v1/agents/sources` has the same for apps. Details: [docs/t3.md](docs/t3.md).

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
  turns it off. If the slide runs the wrong way on your panel (the new page
  arrives in pieces at the wrong edge; the picture is right again
  afterwards), `glance-proto send PORT config 8 1`
  (`config 8 2` for a board that is turned 180 degrees) reverses it.
- **Firmware 0.5.0 draws DEFLATE565 in one pass.** With firmware 0.4.0 a
  full screen cost 8.4 ms to check, 13.4 ms to inflate and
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
- **Firmware 0.4.0 is the stable image.** The flasher's stable channel moves from 0.1.1 to 0.4.0.
- **A family of printable cases.** Five cases with print files and source scripts in [`hardware/`](hardware/): Pod, Link, Terminal, Console and Radio, under CC BY-NC 4.0.
- **A cross-platform desktop app, in progress.** `desktop/` holds a Tauri app (Linux, macOS, and a window-only Windows build) in the new "Instrument" look. It is not part of this release; the Mac app is still the one to install.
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
  new code written for this (7.7 KB of RAM, no allocation), and the
  firmware logs its decode time every 100 draws.
  `"link": { "deflate": false }` in the config goes back to RLE565 without
  reflashing. Building on Linux now needs zlib's headers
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
  Written for OpenCode 2.4.5. Details: docs/agents.md.

## 0.3.5

- **Now Playing on a Mac, the actual bug:** with the permission given (0.3.4's
  question works), the query itself failed with "63:65: syntax error": the
  script called a variable `st`, a reserved word in AppleScript. Renamed, with
  a test that no script variable is a reserved word and, on a Mac, that the
  Music script compiles.

## 0.3.4

- **Now Playing on a Mac, second attempt:** 0.3.3 declared that Glance wants
  to ask Spotify and Music, but macOS could still show no question. The app now asks macOS for the permission itself, in its own
  process (`AEDeterminePermissionToAutomateTarget`), while a player runs, and
  writes the answer to the log as `automation: Spotify: allowed`, `refused` or
  an error number (Settings, Open log).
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
  Automation) instead of pretending nothing plays.
- **A faster line by default:** after the handshake the host now tries 2 Mbaud,
  then 1.5 Mbaud, and falls back by itself (`link.fasterLine`, was off). On a
  Mac stuck at 460800 this is up to four times the frame rate if the port
  carries it. Whether a port carries it is found out by trying, and
  `"link": { "fasterLine": false }` turns it off.

## 0.3.2

### Fixed

- **A board on a Mac stayed at "waiting for the board" although it was flashed.** The display link only spoke 921600 baud, and Apple's driver for the CH340 on these boards does not carry that speed (460800 and 115200 work). The app and the firmware now find a speed that works by themselves: the app says hello at 921600, 460800, 230400 and 115200 in turn, and the board follows it. This needs **firmware 0.3.2** (the preview in the flasher); older firmware only listens at 921600. At 460800 the picture updates about half as fast. ([protocol.md](docs/protocol.md#91-base-rate))
- A flash that fails resets the board out of the bootloader, so it runs the firmware it had instead of staying dark until RST is pressed.

## 0.3.1

### Fixed

- **Flashing from the Mac app failed with "The board stopped answering (SPI_ATTACH timed out)".** The flasher switched to 921600 baud without checking that the board could still be reached there; on a CH340 under macOS it could not. It now checks every speed it switches to and steps down by itself (460800, 230400, then 115200), also when a transfer fails halfway at a fast speed. The log shows which speed was used. Nothing was written in the failed attempts: press RST or replug and the board runs what it had.

## 0.3.0

The biggest release so far: Glance now follows every coding agent you run, plays video, runs boards over Wi-Fi, joins boards into one screen, and makes pages from a sentence.

### New

- **Claude Code and Codex in the cockpit.** `glancectl hooks install claude` and `glancectl hooks install codex` add Glance's hooks (they show the exact change and ask first; `uninstall` takes them out again). Their sessions appear next to OpenCode's, with a plate naming the agent. Approve or deny a permission request by tapping the board; Claude Code questions can be answered there too. Glance never decides on its own: when in doubt the hook steps aside and the agent asks in the terminal as before. Any other agent can report through `glancectl agent` or `/v1/agents`. ([agents.md](docs/agents.md))
- **Deck.** A page of programmable keys: commands, key chords, typed text, media and volume, webhooks, pages, agent launches. Keys light up and show values from live state. Keys from your `deck.json` that run code ask once on the board and show exactly what they run; changing a key asks again. ([deck.md](docs/deck.md))
- **Now playing.** The track, cover art, time, seek bar, volume and transport keys for any MPRIS player on Linux, and Music or Spotify on macOS. ([screens.md](docs/screens.md#now-playing))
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
- **The Wi-Fi cryptography** (HMAC-SHA256, HKDF, ChaCha20-Poly1305) was this project's own implementation, tested against the RFC vectors and OpenSSL. Since 0.8.0 it comes from Mbed TLS on the board and CryptoKit, OpenSSL or Windows CNG on the computer.
- Before release the new code was reviewed for security and twelve confirmed problems were fixed (among them: a page being made could approve itself, a crafted JPEG could take the engine down, one paired board could pose as another). What is known and not fixed is written in each feature's doc under its threat model.
