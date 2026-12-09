# Runtime

`GlanceRuntime` is the headless core of Glance. It ties the pieces together: boards on serial ports and virtual boards, one deck of pages per board, the OpenCode cockpit, the control API for agents (`glancectl`, MCP), the [web studio](web-studio.md), [widgets](widgets.md), backlight and the configuration file. `glanced` runs it without a window, on macOS, Linux and Windows. The [desktop app](desktop-app.md) starts that same `glanced` and is a window onto it; the [Mac menu bar app](mac-app.md) runs the engine inside itself.

```
 serial ports ──PortWatcher──► BoardSession ─┐
 VirtualBoard ───────────────────────────────┤
                                             ▼
 CockpitStore ─┐                  ┌─ BoardController ─ Deck (pages) ─► frames
 SystemStats ──┼─► GlanceEngine ──┼─ BoardController ─ Deck ...
 ControlCenter ┤   (one queue)    └─ ...
 WidgetManager ┘          ▲
                          └── UI / glanced: boards, frames, touches, settings, observe()
```

## Using the engine

```swift
import GlanceRuntime

let engine = GlanceEngine()                 // live cockpit, ~/.config/glance/config.json
engine.start()
let id = engine.addVirtualBoard(name: "Desk")
let token = engine.observe { changes in     // on .main, coalesced
    if changes.contains(.frame(id)) { image = engine.frame(of: id) }
    if changes.contains(.boards) { list = engine.boards }
}
engine.tap(id, at: Point(160, 120))
engine.setPages(id, ["cockpit", "clock", "widget:git-status"])
```

### Threading

One private serial queue owns every board, deck, screen and protocol session. Every public method is safe from any thread: reads hop onto the queue (inline when already on it) and changes are applied asynchronously. Observers get batches of `EngineChange` on the queue they ask for, merged over `coalesceInterval` (1/30 s), and stay registered while the returned `EngineObservation` is alive (or until `cancel()`).

### API

| Area | Members |
|---|---|
| Lifetime | `init(options:)`, `start()`, `stop()` (closes sessions, stops widgets, the control server and a live cockpit, saves) |
| Boards | `boards: [BoardSnapshot]`, `board(id)`, `frame(of:) -> Bitmap?`, `serialPorts`, `addVirtualBoard(name:) -> String`, `removeVirtualBoard(_:)` |
| Input | `touch(id, phase, at:)`, `tap(id, at:)`, `swipe(id, direction)`, `pressButton(id, long:)` (BOOT: short = next page), `showPage(id, page:) -> Bool`, `openAttention(id) -> Bool` (as tapping the attention marker), `showSession(id, host:, session:) -> Bool` (one OpenCode session on the cockpit page) |
| Settings | `rename`, `setPages`, `resetPages`, `setTheme`, `setBrightness`, `setFlipped`, `setAutoDim`, `setNightDim`, `updateBoard(id) { $0... }`, `updateConfiguration { $0... }`, `configuration`, `saveNow()` |
| Pages | `availablePages: [PageInfo]` (catalog, agent and widget pages) |
| Other state | `cockpitSummary`, `widgets: [WidgetSnapshot]`, `controlServerStatus` (url, token, error), `flashStatus`, `cockpit`, `system`, `control` (`ControlCenter`), `widgetManager` |
| Studio | `studioURLs(token:) -> [URL]` (loopback, then LAN addresses when the API listens there; the token in the `#fragment`), `studioURL`, `GlanceEngine.lanAddresses()` |
| Observing | `observe(on:_:) -> EngineObservation`; changes `.boards`, `.frame(id)`, `.cockpit`, `.widgets`, `.settings`, `.flash`, `.control` |
| Flashing | `flash(port:image:offset:options:callbackQueue:progress:log:completion:) -> FlashJob` |

`BoardSnapshot` carries id, name, kind (`.serial(path:)` or `.virtual`), status (`connecting`, `live`, `unplugged`, `flashing(progress)`, `failed(reason)`), firmware (version, protocol, chip, panel, flash size), link statistics (frames/s, bytes/s, ACK round trip, retries, drops), the current page and page list, settings, theme, backlight, last light reading and the attention count.

`Options` choose what runs: `configURL`, `saveConfig`, an injected `cockpit` (else `CockpitStore.live()`, which the engine starts and stops), `system`, `serial` and `portLister` (fakes for tests), `controlServer`, `studio` (serve the [web studio](web-studio.md) on the control server; default on), `controlPort` (0 picks a free one), `controlConfigURL` (where `glancectl` finds host and token), `controlToken`, `widgetFolder`, `widgets`, `openURL`, `log`, `logRequests`, `clock`, `date`, `renderInterval` (1/50 s).

### Boards

- **Serial boards** are found by the port watcher (every second; likely boards first, the CH340 `1a86:7523` of the CYD) and identified by the `INFO` reply. Settings are kept by the board's unique id (its MAC as 12 hex digits), so a board keeps its name, pages and current page when unplugged and replugged, in any socket. An unplugged board stays listed as `unplugged`; a port that fails is retried every 5 seconds.
- **Virtual boards** run the real firmware model (`VirtualBoard`) over an in-memory link, so they behave like hardware down to the protocol. Their ids start `02676c` (a locally administered MAC) and are kept in the config, so they come back at the next start.

Each board has a `Deck`: the configured catalog pages (`ScreenCatalog`), then the agent feed and canvas (unless placed in the list), then widget pages not listed or hidden. A frame is rendered only when the deck says it needs one (animation, transitions, a change) and the board has acknowledged the previous one; `frame(of:)` returns the last rendered frame.

### Attention

`Deck.attention` is the cockpit's "needs you" count plus questions agents are waiting on through the control API. The deck draws the marker in the top-right corner. Tapping it shows the `cockpit` page and opens the oldest request (`CockpitScreen.showNextAttention()`); with nothing pending in the cockpit it opens the agent feed.

### Backlight

`brightness` (0...1, 0 is off) is multiplied by optional factors, of which the lowest wins:

- **autoDim**: the board's light sensor, smoothed, mapped through `lightSensor` from raw reading to 0 (dark) ... 1 (bright), then to `minimum` ... 1.
- **nightDim**: `night.level` between `night.start` and `night.end` (local time; the window may wrap midnight).
- **awayDim**: `night.level` while the computer's screen is locked or its session is idle; with `"away": { "locked": "off" }` a locked screen turns the backlight off instead. A board on which something waits for you is not dimmed for this: it stays lit until the request is answered. The engine asks the host every five seconds, and only while a board has the switch on. On Linux it runs `loginctl show-session <id> -p LockedHint -p IdleHint` (its own session, or the user's display session when it runs as a service); whether those hints are set is up to the desktop's lock and idle programs, and when logind says nothing the board is left alone. On macOS it reads `ioreg` (the console's lock state, and ten minutes without input as idle). On Windows it asks Windows itself: whether the session is locked, and ten minutes without input as idle.

The level is sent only when it moves by more than a few steps, so the screen does not flicker.

### Chime

With `"chime": { "needsYou": true, "done": true }` the computer plays a short sound when an agent starts waiting for you (a request, a question, a wait in its own terminal) and when a run finishes well. Both are off unless turned on. Nothing sounds during the `night` hours, and at most one sound plays in ten seconds, so five agents finishing together are one chime; needing you wins over being done. The sound comes from the computer, not the board: `pw-play`, `paplay` or `aplay` on Linux (the first that is installed), `afplay` on macOS, Windows' own player on Windows, at the system's volume. The two sounds are in `app/Assets/sounds/` and are made from sine tones by `scripts/build-sounds.py`.

### The LED as a "needs you" light

With `attentionLED` on for a board, its LED is dim amber while something waits for you (the same count as the marker), red for ten seconds after a run failed, and off otherwise. It is off unless you turn it on: the LED is bare and bright, and not everyone wants a light on the desk. The engine turns it off when it stops. A board whose computer goes to sleep or loses power keeps the LED as it was, until firmware turns it off by itself when the host goes quiet. The levels are `AttentionLED` in `BoardController.swift`.

## Configuration

One JSON file, by default `~/.config/glance/config.json` (`$GLANCE_CONFIG`, or `$XDG_CONFIG_HOME/glance/config.json`); on Windows `%LOCALAPPDATA%\Glance\config.json`. The engine writes it atomically whenever a setting changes, with sorted keys and two-space indents so it stays easy to edit by hand. Edit it while nothing runs, or the next change overwrites your edit.

```json
{
  "version": 1,
  "theme": "neon",
  "defaultPages": ["cockpit", "launch", "clock"],
  "boards": {
    "240ac4123456": {
      "name": "Left",
      "pages": ["cockpit", "clock", "widget:github-actions"],
      "hiddenPages": ["widget:disks"],
      "theme": "amber",
      "brightness": 0.8,
      "flipped": false,
      "autoDim": true,
      "nightDim": true
    }
  },
  "virtualBoards": ["02676c8a41f0"],
  "control": { "enabled": true, "port": 47474, "lan": false },
  "widgetFolder": "~/.config/glance/widgets",
  "mediaFolder": "~/Pictures/Glance",
  "widgetRuntime": "bun",
  "night": { "start": "22:00", "end": "07:00", "level": 0.25 },
  "lightSensor": { "dark": 1500, "bright": 50, "minimum": 0.15 },
  "link": { "jpeg": true, "deflate": true, "fasterLine": true, "slide": true }
}
```

| Key | Meaning | Default |
|---|---|---|
| `theme` | Global theme: `neon`, `amber`, `matrix`. | `neon` |
| `defaultPages` | Pages for boards without their own `pages`. | the catalog's defaults (`glanced pages`) |
| `boards.<id>.name` | Name in UIs and for `glancectl --board`. | `Board`/`Virtual` + last 4 hex digits |
| `boards.<id>.pages` | Page ids in order. Missing: follow `defaultPages`. The agent feed and canvas are added at the end unless listed. | |
| `boards.<id>.hiddenPages` | Widget pages not to add to this board. New widgets appear on every board unless hidden. | `[]` |
| `boards.<id>.theme` | This board's theme. | global |
| `boards.<id>.brightness` | 0...1. | 1 |
| `boards.<id>.flipped` | Picture turned 180°. Missing: leave the board's own setting. | |
| `boards.<id>.autoDim`, `nightDim` | See Backlight. | false |
| `boards.<id>.awayDim` | Dim while the computer is locked or idle (see Backlight). Written only when on. | false |
| `boards.<id>.attentionLED` | The LED as a "needs you" light: amber while something waits, red for ten seconds after a failure. Written only when on. | false |
| `virtualBoards` | Virtual board ids to recreate (strings, or `{"id", "name"}`). | `[]` |
| `control` | The control API: on/off, port, listen on the LAN (token still required). | on, 47474, local |
| `widgetFolder` | Where widget scripts live. | `~/.config/glance/widgets` |
| `mediaFolder` | Images for the media page. | |
| `widgetRuntime` | `bun`, `deno` or `node` for `.ts`/`.js` widgets. | first installed |
| `night` | Night window (`"HH:MM"`) and brightness factor. | 22:00-07:00, 0.25 |
| `chime.needsYou`, `chime.done` | A sound from the computer when an agent needs you, or is done (see Chime). Written only when one is on. | false |
| `away.locked` | What a board with `awayDim` does while the screen is locked: `dim` (the night level) or `off`. Written only when not the default. | `dim` |
| `limits.codex` | Ask the installed Codex for its plan limits, for the limits page (agents.md, "Plan limits"). `false` never starts `codex` for this. Written only when not the default. | `true` |
| `overhead` | Where you are and how the overhead page shows the sky: `latitude`, `longitude`, `rangeNm`, `units`, `ground`, `source`, `routes` ([overhead.md](overhead.md)). Written by `glancectl overhead`. Without a location the page is off and asks no service anything. | absent |
| `link.jpeg` | Send photos and video as JPEG to boards that decode it (firmware 0.2+); flat UI is always exact. Written only when not the default. Applies on the next connection. | `true` |
| `link.deflate` | Send exact pixels as DEFLATE565 to boards that decode it (firmware 0.4+), wherever that is smaller than RLE565: about a third of the bytes for a full screen (protocol.md, section 4.2). `false` keeps every board on RLE565. Written only when not the default. Applies on the next connection. | `true` |
| `link.fasterLine` | Try 2 Mbaud, then 1.5 Mbaud after the handshake, falling back to the base rate by itself (serial.md, "A faster line"). On by default since 0.3.3; a rate that never carried anything on a port is not tried there again while the program runs. `false` keeps every board at its base rate. | `true` |
| `link.slide` | Let boards with firmware 0.5+ scroll a sideways page change on the panel itself: some 40 positions in a quarter of a second at 2 Mbaud instead of the three or four whole screens the line carries (protocol.md, section 5.1). `false` keeps the slide the host renders. Written only when not the default. Applies on the next connection. | `true` |
| `lightSensor` | Raw readings (0-4095) in the dark and in bright light, and the lowest auto-dim factor. | 1500, 50, 0.15 |

### On Windows

Glance keeps everything in `%LOCALAPPDATA%\Glance`, which only your account can read: `config.json`, `control.json` (the control API's address and token) and `hosts.json` at the top, what it remembers between runs (plan limits, deck approvals, Wi-Fi board keys, status line stamps) in `State\`, and what it can rebuild in `Cache\` (the demo, widget scratch space). The Wi-Fi board keys have an access list of their own (your account, SYSTEM and Administrators), so a copied or restored keys file is made private again. `$GLANCE_CONFIG` and `--config` still name another file. Boards are on COM ports (`glanced ports` lists them), and the agent hooks go where each agent reads them on Windows too: `%USERPROFILE%\.claude`, `%USERPROFILE%\.codex` and `%USERPROFILE%\.config\opencode`. T3 Code is found in `%USERPROFILE%\.t3`.

Widgets, [making a page](make.md), printers (through Windows' own TLS) and now playing (whatever shows in the media controls of Windows) work as on the other systems, and the built-in [deck](deck.md) has keys of its own for Windows. While a page is being made, its code runs in Glance's own Windows sandbox, `glanced confine`: your account lowered to low integrity, in a job object ([how it compares](make.md#the-sandbox-on-each-system)). The sandbox marks `%LOCALAPPDATA%\Glance` as unreadable from low integrity, which changes nothing for your own programs. The Home Assistant token file gets the same private access list as the Wi-Fi keys. Wi-Fi boards need Windows 11 or Windows Server 2022, whose CNG has the ChaCha20-Poly1305 the link uses ([wireless.md](wireless.md)).

The installers, the `.msi` and the setup `.exe`, both put the program in `C:\Program Files\Glance` for every account on the computer, so each asks for an administrator once. Neither touches `%LOCALAPPDATA%\Glance`: installing, updating and uninstalling leave your settings, keys and state as they are. The uninstaller's option to delete the app's data removes only the window's own browser data (`%LOCALAPPDATA%\io.github.unxsist.glance.desktop`); to remove Glance's files as well, delete `%LOCALAPPDATA%\Glance`.

Reading is tolerant: a missing file or missing keys give defaults, values of the wrong type are ignored, and unknown keys (top level and per board) are kept and written back. A file that is not JSON at all is left alone at start (the engine runs on defaults and logs it); on the first save it is moved to `config.json.bad` first, so nothing is lost.

## glanced

```
glanced demo [--boards N] [--wall] [--lan] [--port P] [--dir DIR] [--reset] [--theme NAME] [--widgets DIR]
             [--quiet|--verbose]
glanced run [--virtual N] [--cockpit live|sample|none] [--opencode URL --password P] [--t3 on|off] [--animate]
            [--no-serial] [--board PATH] [--port P] [--no-control] [--no-studio] [--lan] [--config PATH]
            [--control-config PATH] [--widgets DIR] [--theme NAME] [--no-save] [--stop-on-eof]
            [--quiet|--verbose]
glanced studio [--control-config PATH]                    # print the studio link of a running engine
glanced shot [--board B] [--out FILE] [--scale N] [--host H:P] [--token T]   # from a running engine
glanced shot --standalone [--pages all|deck|ID,ID] [--out DIR] [--scale N] [--cockpit sample|none]
             [--widgets DIR] [--wait S] [--theme NAME]     # one throwaway virtual board, a PNG per page
glanced flash PORT [--board 2432s024|2432s028] [--firmware DIR] [--channel NAME]   # Glance for that board
glanced flash PORT IMAGE [--offset 0x0] [--compress] [--baud N]                     # any image
glanced widget-check FILE [--out DIR] [--scale N] [--themes neon,amber,matrix] [--json] [--no-touch]
glanced pages | glanced ports
```

Build it with `swift build -c release --product glanced`: a debug build renders slowly enough to make the studio stutter (it says so when it starts).

`demo` is the quickest look: two virtual boards, the animated sample cockpit, a few cards on the agent feed (one a question that waits) and the [web studio](web-studio.md), whose link it prints. It keeps its own config and token in `~/.cache/glance/demo` (on Windows `%LOCALAPPDATA%\Glance\Cache\demo`; `--dir`; `--reset` starts over), never opens serial ports and never reads your OpenCode or config. It takes port 47474, or the first free one from 47475 when something already runs there.

`run` logs board, cockpit and widget events, prints the studio link, and stops cleanly on Ctrl-C or SIGTERM (on Windows: Ctrl-C, Ctrl-Break, or its console closing). With `--stop-on-eof` it also stops when its standard input ends: an app that starts it keeps a pipe open and closes it to stop the engine, which also happens when the app itself dies. `--virtual N` makes sure at least N virtual boards exist (they are saved, so the next run has them anyway). The control API writes its address and token to `~/.config/glance/control.json` (on Windows `%LOCALAPPDATA%\Glance\control.json`), where `glancectl` and `glanced studio` find them, so with `glanced run` going every `glancectl` command works against its boards:

```sh
glanced run --virtual 2 --cockpit sample --animate &
glancectl boards
glancectl ask "Deploy now?" Yes Later
glancectl screenshot --out board.png
```

`shot --standalone` is the quickest way to look at pages and widgets: `glanced shot --standalone --pages all --widgets widgets/examples --out /tmp/shots` renders every page there is.

## Flashing

`glanced flash /dev/ttyUSB0` (`glanced flash COM3` on Windows) writes Glance for the board on that port: it asks the firmware there which board it is (`INFO`), takes that board's stable image and writes it at offset 0 (bootloader, partitions and app in one merged image). `--board 2432s024` (the 2.4" ESP32-2432S024) or `--board 2432s028` (the 2.8" ESP32-2432S028) says it instead, for a board that runs something else. Images come from `--firmware DIR`, `$GLANCE_FIRMWARE`, the app's bundled `Firmware/` folder or the checkout's `docs/flash/`, laid out as `docs/flash/` is (the 2.8" image in a `2432s028/` folder). That is the firmware, 0.5.1 for both boards. `--channel NAME` is for images that hold more than one channel; asked for one that is not there, it says what there is. `glanced flash /dev/ttyUSB0 IMAGE` writes any image you name. When an engine is running, use its `flash(port:image:...)` instead of a second process: it closes that board's session, shows `flashing(progress)` in the board's status, and reconnects when the job ends. `FlashJob.cancel()` stops between packets; the board then stays in its bootloader until flashed again or reset.
