# Screens

The pages a board shows besides the agent cockpit. Each is a `Screen` in `app/Sources/GlanceScreens/Extras/`, registered in `ExtraScreens.swift` with gallery entries, so `glance-sim render <id>` draws it with sample data.

![All extra pages, Neon](img/screens/sheet-neon.png)

<details><summary>Amber and Matrix</summary>

![Amber](img/screens/sheet-amber.png)
![Matrix](img/screens/sheet-matrix.png)

</details>

Costs below are from `glance-sim cost` (a full repaint, Neon; the other themes are within 1 KB) and `glance-sim linkcost --seconds 20` (steady animation). The link carries about 90 KB/s; the budget is 45 KB a repaint and 30 KB/s of animation.

| Page | id | Gestures | Repaint | Animation |
|---|---|---|---|---|
| Clock | `clock` | tap: next face (remembered) | 27 KB | 1.8 KB/s at 1 fps (orbital 0.9 KB/s at 4 fps, night 0) |
| Burn | `burn` | none | 39 KB | only when the numbers change |
| Vitals | `vitals` | none | 36 KB | 4.7 KB/s at 1 fps |
| Matrix | `matrix` | tap: a burst of rain | 10 KB | 24.6 KB/s at 10 fps |
| Life | `life` | tap: reseed | 8 KB | 27 KB/s at 6 fps |
| Focus | `focus` | tap: start, pause, resume, log; hold: reset; swipe up/down: length | 21 KB | 0.7 KB/s running, 7.6 KB/s while the done ring flashes |
| Media | `media` | tap or swipe up: next; swipe down: back; hold: fit, fill, holo | photo 71 KB, holo 8 to 15 KB | GIFs paced to at most 30 KB/s |
| Radar | `radar` | tap a blip: read it out; tap elsewhere: next contact | 35 KB | 21 KB/s at 8 fps |
| Pulse | `pulse` | none | 20 KB | 5.2 KB/s at 12 fps |
| Plan limits | `limits` | tap: percent used or percent left (remembered) | 37 KB | 0.7 KB/s at 1 fps |
| Pet | `pet` | tap while an agent waits: its request, with Allow and Deny; tap at other times: a salute and the counts; hold: its card | 36 KB (39 KB while it needs you) | idle 1.4 KB/s, working 4.5, three agents 14, waving 13, at 8 fps; asleep 1.9 at 2 fps |
| Printer | `printer` | tap the header or a chip: the next printer (held for five minutes) | 39 KB (22 KB when a printer cannot be heard) | only when the numbers change |
| Overhead | `overhead` | tap an aircraft: read it out; tap elsewhere: the next one outwards; hold: range 10, 25, 50 NM | 36 KB (42 KB with forty aircraft) | 6 KB/s at 4 fps (11 with forty aircraft, 4 with an empty sky) |

## Clock

![Digital](img/screens/clock.png) ![Orbital](img/screens/clock-orbital.png)

Four faces, cycled by tap and remembered in `PageSettings`:

- **Digital**: the time in the 80 px numerals (digits sit in fixed slots, so nothing shifts as they tick), a breathing colon, a sixty-cell seconds rail, zone, day of the year, Unix time, and a one-line agent summary from the cockpit store (`2 NEED YOU · 6 RUNNING · $12.3/H`).
- **Orbital**: hours, minutes and seconds as concentric orbits with a satellite at each tip, sweeping smoothly at 4 fps.
- **Binary**: BCD columns for hours, minutes and seconds.
- **Night**: dim time and date only, drifting a few pixels once a minute.

## Burn

![Burn](img/screens/burn.png)

Burn rate now (`costPerHourNow`) on a gauge whose full scale rounds up to 1, 2, 2.5 or 5 times a power of ten; tokens per second with two minutes of history; the last hour's spend and the day's pace at the current rate; the last 60 minutes as bars with the peak; the top three spenders with subagent costs folded into their parent session. The maths is `BurnSummary`.

## Vitals

![Vitals](img/screens/vitals.png)

Hostname and uptime in the header; CPU overall, load and a segmented bar per core (machines with more than 32 cores average neighbours); download and upload on one shared scale with a minute of history; memory with its history; battery and charging, or mains; load per core. Samples once a second from a `SystemStatsSource`.

## Matrix

![Matrix](img/screens/matrix.png)

Mirrored glyph rain. Each cell has four brightness levels and changes only when a drop's head enters or leaves it or its trail ends, so a tick touches about three cells per drop, not whole trails. The middle row hides a message (the time and what the agents are doing); drops passing over it decode its letters, which stay lit for 14 seconds.

## Life

![Life](img/screens/life.png)

Conway's Game of Life on a torus, 64 by 48 cells. Newborns are hot, young cells `accent2`, settled ones `accent`, old structures dim; ages fall into four bands so a cell changes colour only a few times. Mostly random soups, one seed in four a classic (R-pentomino, acorn, diehard, Gosper gun). When the board dies out, freezes, cycles (any period up to 48) or keeps a flat population for 150 generations (lonely gliders), it says so and reseeds three seconds later.

## Focus

![Running](img/screens/focus-running.png) ![Done](img/screens/focus-done.png)

A pomodoro timer. The ring empties clockwise; minute ticks around it. Ready, running, paused (digits blink) and done (the ring flashes, overtime counts up) each have their own colour. Lengths step through 5 to 90 minutes and are remembered, as are today's finished sessions (shown as pips). A tap that comes after the time ran out logs the session instead of pausing it.

## Media

![Holo](img/screens/media-holo.png) ![Empty](img/screens/media-empty.png)

A slideshow of the PNG, QOI, GIF, JPEG and video files in the environment's media folder (`~/Pictures/Glance` when none is set), in natural order, rescanned every ten seconds. New pictures scan in from the top over the old one. Stills stay 15 s; animations play whole loops for at least 10 s.

- **Fit** letterboxes inside the painted frame, **fill** crops to the screen.
- **Holo** posterises into five theme colours cut at luminance quantiles (so dark photos still use the whole ramp), median-filtered, with a light scanline. It looks like the rest of the HUD.
- **Colour** pictures are marked as photos (`Canvas.markPhoto`), so boards with firmware 0.2+ get them as JPEG (protocol.md 4.1) and sharpened to quality 90 once they hold still; the caption stays exact. A photo that costs 71 to 127 KB exactly costs 8 to 12 KB (`glance-sim cost media`, `media-fill`, `media-noise`), against 8 to 15 KB in holo. Pixel art (a picture drawn at 1.5 times its size or more) is never sent as JPEG. Older boards, or `"link": {"jpeg": false}` (runtime.md), get everything exactly as before.
- **JPEG** files are decoded by the built-in baseline decoder (`JPEGDecoder`, the same one the virtual board uses); progressive JPEGs and other formats fall back to ffmpeg when it is installed.
- **Video** (`mp4`, `mov`, `mkv`, `webm` and other formats ffmpeg reads; ffmpeg must be installed, on `PATH` or as `$GLANCE_FFMPEG`) plays without sound, scaled to fit or fill. Videos of 10 s or more play once, shorter ones loop for at least 10 s. A background thread decodes a few frames ahead; the playback clock only runs while the page is drawn, so swiping away pauses the video and coming back resumes it (ffmpeg is stopped after a while away and restarted at the same point). At 921600 baud a video gets about 10 frames/s as JPEG against 1 to 2 exactly (`glance-sim linkcost --video FILE`). To play one on demand from a script, see `glancectl play` (agent-api.md).
- Animated GIFs are decoded by `GIFDecoder` (pure Swift: LZW, interlacing, local tables, transparency, all disposal methods; tested frame by frame against ImageMagick's `-coalesce`). When preparing a GIF the page estimates what each frame change costs on the link (as JPEG for colour GIFs that are not pixel art) and slows playback just enough to stay under 30 KB/s; the caption says so (`1.9X SLOWER FOR LINK`).

Sample media for the simulator is in `img/screens/sample-media/`.

## Radar (invented)

![Radar](img/screens/radar.png)

Every top-level agent session is a blip. Bearing is fixed per session (a hash), distance is how long ago it last did something on a log scale (rings at 1 minute, 10 minutes and an hour), colour is its state; running and waiting sessions sit in the inner zone, and waiting ones carry a blinking ring. A sweep circles every four seconds and lights blips as it passes. The side card reads out the selected contact: portrait, state, cost including subagents, title, current activity, host.

Why: with a handful of agents on several machines, the question on a glance is "who is busy, who is waiting, who went quiet", and a radar answers all three at once in a shape a geek wants on the desk.

## Pulse (invented)

![Pulse](img/screens/pulse.png)

A bedside patient monitor for the agents. The ECG trace is their heartbeat: with any agent running the rate starts at 48 BPM and rises with token throughput; with none it goes flat (`FLATLINE`). Below it, host CPU and download rate. Waiting agents raise a flashing alarm. Traces are written by a sweeping cursor with an erase bar ahead of it, exactly as real monitors draw, which is also why it costs only 5 KB/s at 12 fps.

Why: it turns "are my agents alive and working hard" into something you read from across the room, and it is the animation that suits this link best.

## Plan limits

![Claude Code and Codex](img/screens/limits.png) ![Nearly used up](img/screens/limits-hot.png)

How much of your Claude Code and Codex plan is used: one ring per limit window (five hours, the week), the time until it resets and the clock time of the reset. The tick across a ring is the pace: where the ring would stand if you used the window evenly. A ring past its tick runs out before the reset. A ring turns amber from 75% and red from 90%, and the panel turns red with it. Tap to switch every number between percent used and percent left; the ring then drains instead of fills.

![One agent](img/screens/limits-one.png) ![Old numbers](img/screens/limits-stale.png)

With one agent reporting, its two windows take the whole page. Numbers older than ten minutes say when they are from (`AS OF 09:16`): nothing arrives while no session is open, and the page does not pretend otherwise. A window whose reset time has passed shows as `RESET` and empty, which is what the plan does at that moment.

Where the numbers come from, and how to turn them on, is in [agents.md](agents.md#plan-limits): Claude Code hands them to its status line (`glancectl statusline install`), Codex is asked through its own `app-server`. No sign-in token is read and no undocumented address is called. The page is not on a board by default: add `limits` to the board's pages.

![Nothing reported yet](img/screens/limits-empty.png)

## Pet (invented)

![A day with the pet](img/screens/pet-day.gif)

A small armoured character that is the face of your agents. What it does is what they do:

![Idle](img/screens/pet.png) ![Three agents at work](img/screens/pet-busy-many.png)

- **Idle**: arms crossed, a look left and right, a blink now and then.
- **Working**: it taps on a tablet, faster with two agents; with three or more it works three floating panels at once.
- **Needs you**: the page turns amber and it stares at you, taps its wrist and points at the line below. After thirty seconds it knocks on the glass, three times, and the panel flashes with each knock. After two minutes it waves with both arms first.
- **Done**: two jumps and a salute, for eight seconds.
- **Trouble**: it reels when a run fails and puts a hand to its visor; it sways for as long as a session retries.
- **Asleep**: in the night hours of the configuration, after ten quiet minutes, and while there are no sessions at all. An agent that starts wakes it.

![It knocks](img/screens/pet-attention-knock.png) ![One tap: the request](img/screens/pet-request.png)

While an agent waits, one tap anywhere on the page opens its request with Allow and Deny, on this page; the answer brings you back to the pet, which thanks you. With several waiting, the one that waits longest comes first. A request that only the agent's own terminal can answer opens the session instead.

The line under the pet says in words what the agents do: `claude is editing Engine.swift`, `waiting on you: codex wants to run command: rm -rf build`, `codex failed: docker build exited with code 1`, `quiet since 12:25. last: Webhook retries on the job queue`. The three counters are how many need you, how many run, and how many runs ended well today (from midnight; subagents are not counted). A tap on the running counter opens the session that leads.

![Done](img/screens/pet-celebrate.png) ![A failed run](img/screens/pet-dizzy.png)

A tap when nothing waits earns a salute and the counts in one line. Hold a finger on it for its card:

![Asleep](img/screens/pet-sleep.png) ![Its card](img/screens/pet-card.png)

Its name and unit number come from a hash of the computer's name (the name itself is not shown), so your pet is the same one tomorrow and another one on another computer. It grows a level with the tokens your agents write: level 2 at 100K, 3 at 300K, 4 at 600K, each level 100K further than the one before. The bar under its boots is the way to the next level. Tokens, answered requests and today's count are remembered in the page settings (`pet.fed`, `pet.answered`, `pet.done`, `pet.day`).

The page is not on a board by default: add `pet` to the board's pages. The character is painted art (`art/jobs/pet.prompt`, 24 poses), tinted by the theme like every other picture; the code only picks a pose and moves it a few pixels, at eight looks a second, and a look that changes nothing costs nothing on the link.

Why: a list of sessions has to be read; a figure that stares at you and knocks on the glass does not.

## Printer

![Printing](img/screens/printer.png) ![Failed](img/screens/printer-failed.png)

A Bambu Lab 3D printer at a glance: percent and layer on the ring, time left in large digits with the clock time it will be done, nozzle, bed and chamber temperatures with their targets, and every filament slot in its own colour with the one in use marked. A pause says why, a failure shows the part, the severity and the printer's own code, and a printer that cannot be heard says what is wrong and which command sorts it out. With several printers the one that needs you or is printing is shown and the others are chips in the header.

![Paused](img/screens/printer-paused.png) ![Two printers](img/screens/printer-farm.png)

Glance connects to the printer itself over your network (MQTT over TLS, no cloud, no helper program) and only reads: it never sends a command that changes the printer. Setup is `glancectl printer add`, then `glancectl printer show`; how it works and what it trusts are in [printer.md](printer.md). The page is not on a board by default.

Why: a print takes hours and the printer is in another room; the board on your desk says when to go and get it.

## Overhead

![The sky over a harbour](img/screens/overhead.gif)

The aircraft in the sky around you on a scope with you in the middle, each drawn where it is and pointing where it flies. The readout is the nearest one, or the one you tap: callsign, type, where it comes from and goes to when that is known, altitude, speed, heading, distance, and where to look (`LOOK NE, 11° UP`). Hold for a range of 10, 25 or 50 nautical miles. An emergency code turns its aircraft red and is read out first; an empty sky says so and names the last aircraft seen.

![An emergency code](img/screens/overhead-emergency.png) ![A quiet sky](img/screens/overhead-empty.png)

The page is off until you set a location (`glancectl overhead set LAT LON`, then `glancectl overhead show`), because the location goes to a public service: [adsb.fi](https://adsb.fi) is asked every ten seconds while the page is on a board, with the location rounded to one decimal of a degree (a cell of about 11 by 7 km) and nothing else about you. Everything that is sent, to whom, how often, and how to turn parts of it off are in [overhead.md](overhead.md). The page is not on a board by default.

![Before a location is set](img/screens/overhead-setup.png) ![Old data](img/screens/overhead-stale.png)

Why: an aircraft passes over, you wonder what it is and where it is going, and the answer is on the desk before it is out of sight.

## Deck and Now playing

Two pages that act on the computer rather than only show things. They live in `app/Sources/GlanceScreens/Desk/` and are registered in `DeskScreens.swift`; both are in the default page set, after the cockpit pages.

![Deck and Now playing, Neon](img/screens/desk-sheet-neon.png)

<details><summary>Amber and Matrix</summary>

![Amber](img/screens/desk-sheet-amber.png)
![Matrix](img/screens/desk-sheet-matrix.png)

</details>

| Page | id | Gestures | Repaint | Animation |
|---|---|---|---|---|
| Deck | `deck` | tap a key: fire it; hold: its hold action; swipe up/down: deck pages; tap the header: the file's problems | 42 KB | 0.4 to 0.9 KB/s while keys run or show results; 0 when idle |
| Now playing | `playing` | play/pause, previous, next, volume keys; tap the bar: seek; swipe up/down: volume; tap the header: next player; hold the art: duotone or colour | 40 KB (colour art 43 KB) | 0.5 KB/s at 1 fps while playing |

### Deck

A programmable key deck configured in `~/.config/glance/deck.json`. See [deck.md](deck.md) for the file format, every action, live state and the trust rules. A key can also be a Home Assistant entity (`{ "entity": "light.desk_lamp" }`): it shows the entity's state and switches it, see [Home Assistant](deck.md#home-assistant).

### Now playing

![Playing, duotone](img/screens/playing.png) ![Playing, colour](img/screens/playing-color.png) ![Nothing playing](img/screens/playing-idle.png)

The track, artist and album, the artwork, elapsed and remaining time on an LCD, a seek bar, transport keys and a volume knob. The artwork is the centrepiece, in a bevelled bezel. It is shown in full colour by default (`playing-color` in the gallery): a board whose firmware decodes JPEG gets the cover as JPEG, an older one still fits it in one repaint. Long-press the art for the duotone look: five flat bands from the theme's magenta shadows to cyan highlights, cut at luminance quantiles so any cover spans the whole ramp, with a holo scanline; dimmed while paused. The choice is remembered.

- **Linux**: any MPRIS player (Spotify, browsers, mpv with mpv-mpris, VLC, Rhythmbox) through `busctl --user --json=short`. Only names already on the bus are asked (`ListNames`, never activatable names), so polling never starts a player. Artwork from `file://`, `http(s)://` and `data:` URLs (mpv-mpris sends the embedded cover as a `data:` URL); JPEG is decoded with `djpeg`, else `magick` or `ffmpeg` when installed.
- **Cover URLs are untrusted.** Any program on the session bus can call itself a player, and browsers pass on what a web page declares through the media controls, so the URL is treated as hostile: `http(s)` covers to loopback, private, link-local (cloud metadata) or `.local` addresses are refused, also after a redirect; a download stops at 8 MB or 10 seconds; `file://` covers must be regular files under 8 MB; a JPEG whose header claims more than 4096x4096 is refused before any decoder or `djpeg` sees it, and the built-in JPEG decoder refuses files over 36 megapixels. A host name that resolves to a private address is not caught (no DNS check), so a page on the web can still make Glance send a GET to a name it controls. Glance never shows what it fetched to anyone but the board.
- **macOS**: Music and Spotify through `osascript`. `pgrep -x` checks which app runs first, so a script never launches one. Music's artwork is written to a temporary file from `raw data of artwork 1`; Spotify's comes from its `artwork url`.
- **Windows**: every app that shows in the media controls of Windows (the panel beside the volume overlay): Spotify, Media Player, browsers, VLC and others. Glance reads them in-process through WinRT, so reading never starts an app. A cover comes from the app itself as an image and is kept in `%LOCALAPPDATA%\Glance\Cache\now-playing`; seeking works where the app allows it, and the volume knob turns the system volume.
- Polling runs only while the page is drawn (it stops 4 s after the page goes away): every second while playing, every 2.5 s otherwise, one `busctl` call per player plus one listing (on Windows one read of the media controls). The position moves on between polls by itself.
- Several players: the one playing wins, then paused ones; the header names the player (`SPOTIFY 1/2`); tap it to pick another.
- Controls update the page at once and are sent in the order tapped; a failure shows a banner. Seek uses `SetPosition` with the track id. Volume changes the player's own volume when it has one, else the system mixer.
- Idle states: `NO SIGNAL` with the clock on the LCD when nothing plays, `NO COVER` for tracks without art, `LIVE` for streams without a length.

## For the engine

- `makePlatformSystemStats()` returns the vitals source for this machine: `MacSystemStats` (Mach, sysctl, IOKit power sources) on macOS, `LinuxSystemStats` (`/proc`, `/sys`) on Linux, `WindowsSystemStats` (Windows' own counters) on Windows. Pass it as `ScreenEnvironment.system`.
- `ExtrasServices.settings` (`PageSettings`) is where the clock face, timer length and count, and media look are remembered. It defaults to `UserDefaults` (`glance.page.*`); replace it before building pages to store them elsewhere.
- `ExtrasServices.defaultMediaDirectory` is used when `ScreenEnvironment.mediaDirectory` is nil.
- `extraDefaultPages`: clock, radar, burn, vitals, pulse.
- `PetServices.night` is the window in which the pet sleeps, in minutes after local midnight; the engine sets it from `night` in the configuration. `PetServices.hostName` replaces the computer name its identity is derived from.
- `deskDefaultPages`: deck, playing. Their host access goes through `DeskServices.shared` (platform, command runner, HTTP, now-playing monitor, deck file, approvals); replace it before the engine builds pages to point them elsewhere. `ScreenEnvironment.showPage` lets a page switch pages on its own or another board (set by the engine).
