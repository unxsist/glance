# Deck

A page of big painted keys, like a stream deck: tap a key to run a command, open something, press a key chord, change the volume, call a webhook, show another page or launch an agent. Keys can light up from live state (a lamp that is on, a muted microphone, a failing build) and show a short value (`45%`, `3 PRs`, `PASS`). A key can also be a thing in your home: name a [Home Assistant](#home-assistant) entity and the key shows its state and switches it.

![The built-in deck](img/screens/deck.png) ![A developer's own deck](img/screens/deck-custom.png)

- Page id: `deck`. It is in the default page set, right after the cockpit pages.
- Configuration: `~/.config/glance/deck.json` (or `$XDG_CONFIG_HOME/glance/deck.json`; on Windows `%LOCALAPPDATA%\Glance\deck.json`). Without the file the board shows a built-in deck for the platform (see [deck-linux.json](deck/deck-linux.json), [deck-macos.json](deck/deck-macos.json) and [deck-windows.json](deck/deck-windows.json); copy one to start your own).
- The file is checked every two seconds and reloaded when it changes. A file that is not valid JSON keeps the last good deck on screen, and the header shows a warning badge. Tap the header to read the problems. A single bad key is drawn as a red broken key with its reason. The rest of the deck still works.
- Touch: tap a key to fire it. Long-press runs the key's `hold` action, or fires keys marked `"confirm": "hold"`. Swipe up or down for the next or previous deck page.
![A failed key and its banner](img/screens/deck-failed.png)

- While an action runs the key shows a sweep, then a green check (and the command's last output line) or a red cross with a short reason (`exit 2: no rule to make target`, `timed out`, `HTTP 500`, `cannot reach 10.0.0.40`). A failure also shows a banner; tap it to dismiss it. Nothing blocks drawing: actions and state commands run in the background.

## The file

```json
{
  "columns": 4,
  "rows": 3,
  "pages": [
    { "name": "Desk", "keys": [
      { "label": "Mute", "icon": "mute", "media": "mute", "state": "muted" },
      { "label": "Build", "icon": "code", "tone": "ok", "run": "make -j8", "cwd": "~/src/app", "timeout": 600 },
      null,
      { "label": "Docs", "open": "https://developer.apple.com/documentation" }
    ] },
    { "name": "Home", "columns": 3, "rows": 2, "keys": [ ... ] }
  ]
}
```

- `columns` (1 to 5) and `rows` (1 to 4) set the grid, for the whole file or per page. The default is 4 × 3. At 4 × 3 each key is about 75 × 67 px; at 5 × 4 about 59 × 49 px, still finger-sized.
- Keys fill the grid in reading order. `null` or `{}` leaves a gap. Keys beyond one page's slots continue on more pages with the same name (`Desk 1`, `Desk 2`).
- `{"keys": [...]}` or a bare array is a one-page deck.
- Unknown fields are ignored, so comments can go in a `"note"` field.

### A key

| Field | Meaning |
|---|---|
| `label` | Text on the key. Keep it short (about 8 characters at 4 columns). Defaults to something from the action. |
| `icon` | An icon name (list below). |
| `iconLit` | The icon while the key is lit, e.g. `mic-off` on a microphone key. |
| `tone` | `accent` (cyan, default), `accent2` (magenta), `ok` (green), `warn` (yellow), `danger` (red), `dim` (grey). The theme decides the actual colours. |
| *one action* | Exactly one of the action fields below, or `entity` (see [Home Assistant](#home-assistant)). |
| `hold` | Another action, run on a long press: `"hold": { "open": "http://homeassistant.local:8123" }`. |
| `state` | Where the key's live state comes from (see State). A key may have only `state` and no action: it shows a value and a tap refreshes it. |
| `confirm` | `true` asks with a sheet every time, `"hold"` fires only on a long press (a tap says so), `false` never asks. Default: `false`, except `launch`. |

### Actions

| Field | Does | Options beside it |
|---|---|---|
| `run` | Runs a shell command with `/bin/sh -c` (`cmd.exe /d /s /c` on Windows), as you, with your environment plus `GLANCE_KEY` (the label). Exit 0 is success; the last output line is shown. An array (`["notify-send", "hi there"]`) is quoted for you. | `cwd` (default: your home), `timeout` in seconds (default 30; the whole process group is killed) |
| `open` | Opens a URL, file or folder in its default app (`xdg-open`; `open` on macOS; the shell on Windows). `~` works. | |
| `app` | Starts an app. `terminal` and `browser` mean your default ones. Other names are desktop entries (`firefox`, `org.gnome.Nautilus`) or programs on Linux, app names (`Spotify`, `Visual Studio Code`) on macOS, and programs on the path or names Windows knows (`notepad`, `chrome`) on Windows. | |
| `keys` | Presses a key chord in the focused window: `ctrl+shift+m`, `cmd+space`, `super+l`, `f5`, `ctrl++`. Modifiers: `ctrl`, `shift`, `alt` (`option`), `cmd` (`super`, `win`, `meta`). Keys: letters, digits, `enter`, `esc`, `tab`, `space`, `backspace`, `delete`, arrows (`up`), `home`, `end`, `pageup`, `f1` to `f12`, or an X keysym such as `XF86AudioMute`. | |
| `text` | Types text into the focused window. | |
| `media` | `play-pause`, `play`, `pause`, `next`, `previous`, `stop` go to the player on the Now playing page (MPRIS on Linux; Music or Spotify on macOS; the media controls on Windows); with no player, the desktop's media key. `volume-up`, `volume-down`, `mute`, `mic-mute` change the system mixer (`wpctl`, else `pactl`; AppleScript on macOS, where mic mute sets the input volume to 0 and back; on Windows the keyboard's volume keys, and Core Audio for the microphone). `brightness-up` and `brightness-down` change the display's brightness by 10% (`brightnessctl` on Linux, the brightness keys on macOS; on Windows a laptop's own panel, or a monitor with DDC/CI turned on). | |
| `http` | Sends a request. A string is the URL; an object has `url`, `method`, `headers`, `body`. Success is a 2xx reply. A JSON `body` is sent as JSON. Without a body it is a GET, with one a POST. | `method`, `headers`, `body`, `timeout` (default 10) |
| `page` | Shows another Glance page (`playing`, `clock`, `focus`, `cockpit`, `launch`, a widget id). | `board`: show it on another board instead, by name or id (`"board": "left"`). |
| `deck` | Shows another page of this deck, by name or number (`"deck": 2`). | |
| `launch` | Starts an agent from a preset in `presets.json` (see [opencode.md](opencode.md)), by name. Asks first unless `"confirm": false`. | |
| `steps` | Several actions in order; stops at the first failure (`step 2: exit 1`). `[{ "media": "pause" }, { "app": "terminal" }]` | `delay` in seconds between steps |

`${NAME}`, `${env:NAME}` and `${file:~/.config/glance/ha-token}` in `http` URLs, headers and bodies are replaced when the request is sent, so tokens can stay out of the deck file. In `run` commands use the shell's own `$NAME`.

### State

```json
"state": "muted"
"state": "systemctl --user is-active syncthing"
"state": { "run": "gh pr list --json number --jq length", "show": true, "interval": 60, "cwd": "~/src/app" }
"state": { "http": "http://homeassistant.local:8123/api/states/light.desk",
           "headers": { "Authorization": "Bearer ${file:~/.config/glance/ha-token}" },
           "field": "state", "on": "^on$" }
```

- A string is a built-in probe (`muted`, `mic-muted`, `volume`, `playing`, `load`, `disk-free`, `uptime`, `ip`) or else a shell command.
- An object has one source: `run` (with `cwd`), `http` (a URL or an object like the action's, with `headers`) or `probe`.
- **Lit**: without `on`, lit means the command exited 0 (or the reply was 2xx). With `on`, a case-insensitive regular expression, lit means the output (or the `field`) contains a match and the command succeeded.
- `field`: a dotted path into JSON output (`state`, `attributes.brightness`, `items.0.name`); its value becomes the output.
- `show: true` puts the first line of the output (or the field) on the key, large, with the label below it.
- A script can drive the whole key by printing a JSON object with any of `lit`, `value`, `label`, `icon`, `tone`: `{"lit": true, "value": "PASS", "tone": "ok"}`.
- `interval` in seconds, default 10 (probes: 5); `timeout` default 5. State is polled only while the page is visible, and every key's state is read again right after any key is pressed (so a toggle shows its new state at once).
- The probes: `muted` (output muted; with `show`, the volume or `MUTED`), `mic-muted`, `volume` (lit unless muted, shows the level), `playing` (something plays on the Now playing page; costs nothing extra). Four show a live value with `show`: `load` (the one-minute load average; on Windows, which has none, how busy the processors are), `disk-free` (free space on `/` or the Windows drive, `112G`), `uptime` (`3d 4h`) and `ip` (the IPv4 address this computer reaches the internet from).

## Home Assistant

![A home on the deck](img/screens/deck-home.png) ![Every other kind of entity](img/screens/deck-home-kinds.png)

A key for something in your home is one line: the entity's id.

```json
{
  "homeAssistant": { "url": "http://homeassistant.local:8123", "token": "${file:~/.config/glance/ha-token}" },
  "pages": [
    { "name": "Home", "columns": 3, "rows": 2, "keys": [
      { "entity": "light.desk_lamp" },
      { "entity": "light.ceiling" },
      { "entity": "scene.movie" },
      { "entity": "sensor.office_temperature" },
      { "entity": "media_player.living_room" },
      { "entity": "switch.printer_plug" }
    ] }
  ]
}
```

The key takes the entity's name from Home Assistant, an icon from its kind, and its state from Home Assistant every three seconds while the key is on screen. A tap does the obvious thing:

| Entity | The key shows | A tap |
|---|---|---|
| `light`, `switch`, `fan`, `input_boolean` (and `siren`, `humidifier`, `automation`, `remote`) | lit when on; a dimmed lamp's brightness, a fan's speed | toggles it |
| `scene`, `script`, `button`, `input_button` | its name (a script is lit while it runs) | turns it on, or presses it |
| `cover` | `OPEN`, `CLOSED`, or how far open (`40%`); lit unless closed | toggles it |
| `media_player` | `PLAYING`, `PAUSED`, `IDLE`; lit while playing | play or pause |
| `sensor` | the number, large, with its unit small beside it | nothing (a tap asks again) |
| `binary_sensor` | a word for its kind: `OPEN`/`CLOSED` for a door, `MOTION`/`CLEAR`, `WET`/`DRY`, `ALERT`/`OK` for smoke and the like, else `ON`/`OFF`; lit when on, amber when on is bad news (a leak, smoke) | nothing |
| `climate` | the room's temperature, the target small (`SET 21.0`); lit while it heats or cools | nothing in this version |
| `lock` | `LOCKED`, `UNLOCKED`, `JAMMED`; lit when not locked | **only on a hold**: unlocks when locked, locks otherwise |
| `alarm_control_panel` | `DISARMED`, `HOME`, `AWAY`, `TRIGGERED`; lit when armed | **only on a hold**: arms (away) when disarmed, disarms otherwise |
| `person`, `device_tracker` | `HOME`, `AWAY`, or the zone | nothing |
| anything else | its state as text | nothing, unless the key names a `service` |

Beside `entity` a key takes the usual `label`, `icon`, `tone`, `hold` and `confirm`, and two fields of its own:

| Field | Meaning |
|---|---|
| `entity` | The entity id, as Home Assistant shows it: `light.desk_lamp`. |
| `label`, `icon` | Your own name and icon instead of the entity's. |
| `service` | What a tap calls instead of the default: `"turn_on"` (the entity's own kind) or `"light.turn_on"`. This is how a key gets a tap for a kind that has none: `{ "entity": "vacuum.robot", "service": "start" }`. |
| `data` | Service data sent beside the entity id: `"data": { "brightness": 180 }`. A code for an alarm goes here as a file reference, `"data": { "code": "${file:~/.config/glance/alarm-code}" }`, never as the code itself. |
| `confirm` | A lock or an alarm acts only on a one-second hold (`"confirm": "hold"`) unless the key says `true` (a sheet asks) or `false` (a tap acts). Other entities act on a tap unless the key says otherwise. |
| `hold` | A second action on a long press, any action: `"hold": { "deck": "Lights" }`. |

An entity key has no `run`, `http` or `state` of its own.

### Setting it up

```sh
glancectl home connect http://homeassistant.local:8123
glancectl home entities light
glancectl home add light.desk_lamp scene.movie sensor.office_temperature
```

- **`connect`** asks for a long-lived access token (in Home Assistant: your profile, Security, Long-lived access tokens, Create token). You paste it and it is not shown. Glance asks the address whether the token is right (`GET /api/`), and only then writes the token to `~/.config/glance/ha-token`, readable by you alone (mode 0600), and the `homeAssistant` object to `deck.json`. The token is never an argument, is never printed, and is not in `deck.json`: that names the file. For a script, `--token-file FILE` or `--token-stdin`.
- **`entities`** lists what the instance has, with the state and name of each; a word after it narrows the list to ids and names that contain it.
- **`add`** writes one key per entity to the deck page `Home`, at the end (`--page NAME` for another page). An entity that already has a key gets no second one. It asks the instance whether each entity exists first; `--no-check` skips that.
- **`glancectl home`** by itself says which instance the deck uses, whether its token is still accepted, and which entities have a key.

If there was no `deck.json` yet, `connect` starts it from the built-in deck, so the keys the board had are still there. The board picks the file up within two seconds. The Home page is the last one: swipe up on the deck, or give a key `"deck": "Home"`.

The address is the one you open Home Assistant at, with its port. Glance does not look for the instance on your network.

### The first press

![The board asks before a key's first use](img/screens/deck-home-approve.png) ![Keys in trouble](img/screens/deck-home-trouble.png)

A new entity key is marked `NEW`, and until you have tapped it once and allowed it on the board it sends nothing, not even the request for its state. The sheet shows the four things the permission is tied to: the address the token goes to, the file the token comes from, what a press calls, and which entity is read. Change any of them in the file and the key asks again. This is the same rule as for `http` keys, and for the same reason: whoever can write `deck.json` could otherwise point your token at another address, or send another file in its place.

It does mean one tap and one Allow for every key you add.

### When something is wrong

| On the key | What it means |
|---|---|
| dimmed, `OFFLINE` or `--` | Home Assistant says the entity is `unavailable`: it cannot reach the device. |
| dimmed, `TOKEN?` | Home Assistant answered and refused the token (it was deleted, or the file is gone). Run `glancectl home connect` again. |
| dimmed, `NO REPLY` | Home Assistant did not answer. The key keeps showing the last state it knew, dimmed, and asks again every three seconds. |
| dimmed, `NO ENTITY` | Home Assistant has no entity of that id (it was renamed or removed). |
| a red cross and a banner after a press | The call failed; the banner says why (`Home Assistant refused the token`, `Home Assistant: HTTP 400`). |
| a red broken key | The key cannot be read: tap it, or the header, for the reason (no `homeAssistant` object, an id that is not one, a token written into the file). |

A token written into `deck.json` itself is refused: `"token"` has to be a `${file:…}` (or `${env:…}`) reference.

### What a key does, in full

An entity key is two requests of Home Assistant's [REST API](https://developers.home-assistant.io/docs/api/rest/), both with `Authorization: Bearer <token>`:

- its state: `GET <url>/api/states/<entity_id>`, every three seconds while its deck page is on screen. Only the keys you can see ask, each for itself; the whole list of states is never fetched.
- its action: `POST <url>/api/services/<domain>/<service>` with `{"entity_id": "…"}` and your `data`. A third of a second later the key asks for its state again and shows that, so a lamp's key ends in the lamp's new state. A lock or an alarm is asked for its state first and gets the opposite.

Written out by hand with the deck's general `http` action and `http` state, the lamp above is this key, which still works and is what to reach for when a hub is not Home Assistant:

```json
{ "label": "Lamp", "icon": "lamp", "iconLit": "bulb", "tone": "warn",
  "http": "http://homeassistant.local:8123/api/services/light/toggle",
  "headers": { "Authorization": "Bearer ${file:~/.config/glance/ha-token}" },
  "body": { "entity_id": "light.desk_lamp" },
  "state": { "http": "http://homeassistant.local:8123/api/states/light.desk_lamp",
             "headers": { "Authorization": "Bearer ${file:~/.config/glance/ha-token}" },
             "field": "state", "on": "^on$", "interval": 5 },
  "hold": { "open": "http://homeassistant.local:8123" } }
```

### Good to know

- A device that takes longer than a third of a second to change shows its old state on the key for up to three seconds.
- The state words in the table are those of Home Assistant's documentation; an integration that reports something else is shown as it reports it.
- `https://` instances with a certificate your computer does not trust (a self-signed one): the request is refused and the key says `NO REPLY`. A certificate your computer trusts, or `http://` on your own network, works.
- Alarms: many need a code to disarm, and some to arm. Without `data.code` such a call fails and the banner says so.
- The deck editors of the [desktop app](desktop-app.md) and the Mac app keep entity keys and the `homeAssistant` object through an edit, but they show such a key's action as text and do not edit it.
- With the computer asleep the keys are dead: the engine that asks Home Assistant runs on your computer, not on the board.

## Trust

![Approving a new key](img/screens/deck-approve.png)

A deck file can run anything as you, and boards and the studio can be reached over the network. So:

- **Keys from the file that run code ask once, on the board.** That means `run`, `http`, `entity`, `app`, `keys`, `text`, `open` of anything but an `http(s)` URL, a `steps` list containing one of those, and `run` or `http` state. The first tap shows a sheet with everything the key does (the command, directory, timeout, URL, headers, state command, hold action). Long commands page; Allow works only after the last page has been shown. Allow and Cancel swap sides so that the button under your finger is never Allow.
- **The approval is the whole key.** Its label, action, hold action and state source together are its fingerprint. Change any of them (a different command, a new header) and the key asks again. Its icon, colour and position do not count.
- Approvals are stored in `~/.local/state/glance/deck-approved.json` (`$XDG_STATE_HOME`; on Windows `%LOCALAPPDATA%\Glance\State\deck-approved.json`), outside the config folder and readable by you only, so a tool that may only write in the config folder (a sync client, an editor confined to it, a page Glance made, which cannot read the config folder at all) cannot approve its own keys by writing the approvals next to it. It is a list of plain fingerprints, not a signature: **any program running as you** (a shell, or a coding agent with one) can write both files, and then a new key runs on the first tap without asking. The approval protects you from a deck file you did not expect to change, not from code that already runs as you.
- **Unsafe files are locked.** If `deck.json` is owned by another user or writable by others, or its folder is writable by others (without the sticky bit) or owned by another user, every code-running key shows LOCKED and does not run (media, page and deck keys still work). `chmod go-w ~/.config/glance/deck.json` fixes it.
- Keys marked NEW are waiting for approval; their state commands do not run until then.
- `media`, `page`, `deck` and `launch` need no approval: they cannot run arbitrary code. `launch` asks every time by default, because it starts an agent that runs with your permissions.
- The built-in deck is trusted (it is part of Glance).
- `"confirm": true` adds a sheet every time (deploys); `"confirm": "hold"` makes a key fire only on a long press (lock screen, sleep), so a brush of the screen does nothing.

## Recipes

A desk lamp through Home Assistant: lit when it is on, toggled on tap, the Home Assistant page on a long press. The address and the token are in the `homeAssistant` object at the top of the file ([Home Assistant](#home-assistant) has the rest, and the same key written out as requests).

```json
{ "entity": "light.desk_lamp", "hold": { "open": "http://homeassistant.local:8123" } }
```

A lamp that always comes on at a third of its brightness, and a robot vacuum, which has no tap of its own:

```json
{ "entity": "light.desk_lamp", "service": "turn_on", "data": { "brightness_pct": 33 } }
{ "entity": "vacuum.robot", "label": "Clean", "service": "start" }
```

A lamp on a smart plug with a local HTTP API (a Shelly here) needs no token. Note the `on`: without it the key would be lit whenever the plug answers.

```json
{ "label": "Lamp", "icon": "lamp", "iconLit": "bulb", "tone": "warn",
  "http": "http://10.0.0.40/relay/0?turn=toggle",
  "state": { "http": "http://10.0.0.40/relay/0", "field": "ison", "on": "^true$" } }
```

A lamp you switch with a command:

```json
{ "label": "Lamp", "icon": "lamp", "iconLit": "bulb", "tone": "warn",
  "run": "~/bin/lamp toggle", "state": { "run": "~/bin/lamp status", "on": "on" } }
```

More:

```json
{ "label": "Tests", "icon": "test", "run": "swift test 2>&1 | tail -1", "cwd": "~/src/app", "timeout": 900 },
{ "label": "CI", "icon": "test", "state": { "run": "gh run list -L1 --json conclusion --jq '.[0].conclusion'", "cwd": "~/src/app", "on": "^success$", "show": true, "interval": 120 } },
{ "label": "PRs", "icon": "git", "state": { "run": "gh pr list --json number --jq length", "cwd": "~/src/app", "show": true, "interval": 120 },
  "hold": { "open": "https://github.com/me/app/pulls" } },
{ "label": "Deploy", "icon": "deploy", "tone": "danger", "run": "./deploy.sh production", "cwd": "~/src/app", "confirm": true, "timeout": 600 },
{ "label": "Fix CI", "icon": "agent", "tone": "accent2", "launch": "fix-ci" },
{ "label": "Standup", "icon": "calendar", "steps": [{ "media": "pause" }, { "open": "https://meet.example.com/standup" }], "delay": 1 },
{ "label": "Camera", "icon": "camera", "iconLit": "camera-off", "keys": "ctrl+shift+o" },
{ "label": "Music", "icon": "music", "page": "playing", "board": "left" },
{ "label": "Syncthing", "icon": "link", "run": "systemctl --user restart syncthing",
  "state": "systemctl --user is-active syncthing" }
```

## Icons

`play pause next previous volume mute mic mic-off camera camera-off music shuffle repeat record headphones lamp bulb power plug fan home browser git deploy code test bug keyboard monitor brightness timer folder coffee chat mail calendar` and the kit's `running idle needs-you done failed retrying shell edit read search web think task allow deny stop send launch back more cpu memory network disk clock usb bolt cost agent settings lock bell temperature battery link sparkle`, and for the home `blinds garage thermostat unlock shield door motion drop tv`. An unknown name is listed as a problem in the header (the key still works, without an icon). `glance-sim render kit-icons-deck` shows the deck icons.

## Built-in deck

| Page | Keys |
|---|---|
| Desk | Prev, Play (lit while playing), Next, Playing (the page), Vol -, Vol +, Mute (shows the volume), Mic (lit when muted), Terminal, Browser, Agents (cockpit), Lock (hold; `loginctl lock-session` on Linux, ctrl+cmd+Q on macOS, `LockWorkStation` on Windows) |
| System | Load, Free /, Uptime, IP (live values), Clock, Focus, Vitals, Launch (pages), Files / Finder (your home), then Bright + and Bright - on Linux (`brightnessctl`) and Windows, Sleep (hold) and Shot (cmd+shift+4) on macOS, and Deck (opens the config folder). On Windows the first key is CPU (how busy the processors are) and the second Free C:. |

Copied into `deck.json`, the System page's live values on Linux and macOS are commands, so they ask for approval once each; on Windows they are built-in probes and need none.

## Platforms

Everything that touches the host goes through `DeskPlatform` (`app/Sources/GlanceScreens/Desk/Host/`):

- **Linux** (`LinuxDeskPlatform`): `xdg-open` (or `gio open`); desktop entries via `gtk-launch`; `xdg-terminal-exec`, `$TERMINAL` or a known terminal; `wtype` on Wayland or `xdotool` on X11 for keys and text; `wpctl` (PipeWire) or `pactl` (PulseAudio) for volume. A missing tool is reported on the key (`needs wtype`).
- **macOS** (`MacDeskPlatform`): `open`, `open -a`; `osascript` with System Events for keys and text (text is passed as an argument, never spliced into the script), and AppleScript `set volume` for volume. Keys and text need the Accessibility permission for Glance; macOS asks the first time.
- **Windows** (`WindowsDeskPlatform`): the engine's own `desk-input` presses keys and types text with `SendInput` and opens files, links and apps with `ShellExecute`, so nothing needs installing and nothing passes through a shell. The same helper reads the volume and mutes the microphone through Core Audio, sets the brightness through WMI (a laptop's panel) or DDC/CI (monitors), and answers the live-value probes itself; `open` expands `%VARIABLES%`. `terminal` is Windows Terminal when it is installed, else `cmd.exe`. Commands from `run` run in `cmd.exe`, in a job object, so stopping one stops everything it started. A deck file or folder that others may write is locked, read from its access list.
- On macOS and Linux commands run through `HostProcess` (`posix_spawn`, own process group, output capped at 64 KB, the whole group killed on timeout; apps are started detached so they outlive Glance).

## Costs

A full repaint of the deck is 42 KB (budget 45 KB); key presses, results and value changes repaint only the keys involved (under 10 KB), and a running key's sweep averages under 1 KB/s. A page of six Home Assistant keys is 32 KB. Twelve of them with seven lit, each with an icon, a value and a name, is 47 KB as RLE (`glance-sim cost deck-home-kinds`): 2 KB over the budget on boards with firmware before 0.4, and 14 KB on the others, which take DEFLATE.
