# Deck

A page of big painted keys, like a stream deck: tap a key to run a command, open something, press a key chord, change the volume, call a webhook, show another page or launch an agent. Keys can light up from live state (a lamp that is on, a muted microphone, a failing build) and show a short value (`45%`, `3 PRs`, `PASS`).

![The built-in deck](img/screens/deck.png) ![A developer's own deck](img/screens/deck-custom.png)

- Page id: `deck`. It is in the default page set, right after the cockpit pages.
- Configuration: `~/.config/glance/deck.json` (or `$XDG_CONFIG_HOME/glance/deck.json`). Without the file the board shows a built-in deck for the platform (see [deck-linux.json](deck/deck-linux.json) and [deck-macos.json](deck/deck-macos.json); copy one to start your own).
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
| *one action* | Exactly one of the action fields below. |
| `hold` | Another action, run on a long press: `"hold": { "open": "http://homeassistant.local:8123" }`. |
| `state` | Where the key's live state comes from (see State). A key may have only `state` and no action: it shows a value and a tap refreshes it. |
| `confirm` | `true` asks with a sheet every time, `"hold"` fires only on a long press (a tap says so), `false` never asks. Default: `false`, except `launch`. |

### Actions

| Field | Does | Options beside it |
|---|---|---|
| `run` | Runs a shell command with `/bin/sh -c`, as you, with your environment plus `GLANCE_KEY` (the label). Exit 0 is success; the last output line is shown. An array (`["notify-send", "hi there"]`) is quoted for you. | `cwd` (default: your home), `timeout` in seconds (default 30; the whole process group is killed) |
| `open` | Opens a URL, file or folder in its default app (`xdg-open`; `open` on macOS). `~` works. | |
| `app` | Starts an app. `terminal` and `browser` mean your default ones. Other names are desktop entries (`firefox`, `org.gnome.Nautilus`) or programs on Linux, app names (`Spotify`, `Visual Studio Code`) on macOS. | |
| `keys` | Presses a key chord in the focused window: `ctrl+shift+m`, `cmd+space`, `super+l`, `f5`, `ctrl++`. Modifiers: `ctrl`, `shift`, `alt` (`option`), `cmd` (`super`, `win`, `meta`). Keys: letters, digits, `enter`, `esc`, `tab`, `space`, `backspace`, `delete`, arrows (`up`), `home`, `end`, `pageup`, `f1` to `f12`, or an X keysym such as `XF86AudioMute`. | |
| `text` | Types text into the focused window. | |
| `media` | `play-pause`, `play`, `pause`, `next`, `previous`, `stop` go to the player on the Now playing page (MPRIS on Linux; Music or Spotify on macOS); with no player, the desktop's media key. `volume-up`, `volume-down`, `mute`, `mic-mute` change the system mixer (`wpctl`, else `pactl`; AppleScript on macOS, where mic mute sets the input volume to 0 and back). | |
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

- A string is a built-in probe (`muted`, `mic-muted`, `volume`, `playing`) or else a shell command.
- An object has one source: `run` (with `cwd`), `http` (a URL or an object like the action's, with `headers`) or `probe`.
- **Lit**: without `on`, lit means the command exited 0 (or the reply was 2xx). With `on`, a case-insensitive regular expression, lit means the output (or the `field`) contains a match and the command succeeded.
- `field`: a dotted path into JSON output (`state`, `attributes.brightness`, `items.0.name`); its value becomes the output.
- `show: true` puts the first line of the output (or the field) on the key, large, with the label below it.
- A script can drive the whole key by printing a JSON object with any of `lit`, `value`, `label`, `icon`, `tone`: `{"lit": true, "value": "PASS", "tone": "ok"}`.
- `interval` in seconds, default 10 (probes: 5); `timeout` default 5. State is polled only while the page is visible, and every key's state is read again right after any key is pressed (so a toggle shows its new state at once).
- The probes: `muted` (output muted; with `show`, the volume or `MUTED`), `mic-muted`, `volume` (lit unless muted, shows the level), `playing` (something plays on the Now playing page; costs nothing extra).

## Trust

![Approving a new key](img/screens/deck-approve.png)

A deck file can run anything as you, and boards will later be reachable over the network. So:

- **Keys from the file that run code ask once, on the board.** That means `run`, `http`, `app`, `keys`, `text`, `open` of anything but an `http(s)` URL, a `steps` list containing one of those, and `run` or `http` state. The first tap shows a sheet with everything the key does (the command, directory, timeout, URL, headers, state command, hold action). Long commands page; Allow works only after the last page has been shown. Allow and Cancel swap sides so that the button under your finger is never Allow.
- **The approval is the whole key.** Its label, action, hold action and state source together are its fingerprint. Change any of them (a different command, a new header) and the key asks again. Its icon, colour and position do not count.
- Approvals are stored in `~/.local/state/glance/deck-approved.json` (`$XDG_STATE_HOME`), outside the config folder and mode 0600, so a tool that may only write in the config folder (a sync client, an editor confined to it, a page Glance made, which cannot read the config folder at all) cannot approve its own keys by writing the approvals next to it. It is a list of plain fingerprints, not a signature: **any program running as you** (a shell, or a coding agent with one) can write both files, and then a new key runs on the first tap without asking. The approval protects you from a deck file you did not expect to change, not from code that already runs as you.
- **Unsafe files are locked.** If `deck.json` is owned by another user or writable by others, or its folder is writable by others (without the sticky bit) or owned by another user, every code-running key shows LOCKED and does not run (media, page and deck keys still work). `chmod go-w ~/.config/glance/deck.json` fixes it.
- Keys marked NEW are waiting for approval; their state commands do not run until then.
- `media`, `page`, `deck` and `launch` need no approval: they cannot run arbitrary code. `launch` asks every time by default, because it starts an agent that runs with your permissions.
- The built-in deck is trusted (it is part of Glance).
- `"confirm": true` adds a sheet every time (deploys); `"confirm": "hold"` makes a key fire only on a long press (lock screen, sleep), so a brush of the screen does nothing.

## Recipes

A desk lamp through Home Assistant: lit when it is on, toggled on tap, the HA page on a long press.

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

`play pause next previous volume mute mic mic-off camera camera-off music shuffle repeat record headphones lamp bulb power plug fan home browser git deploy code test bug keyboard monitor brightness timer folder coffee chat mail calendar` and the kit's `running idle needs-you done failed retrying shell edit read search web think task allow deny stop send launch back more cpu memory network disk clock usb bolt cost agent settings lock bell temperature battery link sparkle`. An unknown name is listed as a problem in the header (the key still works, without an icon). `glance-sim render kit-icons-deck` shows the deck icons.

## Built-in deck

| Page | Keys |
|---|---|
| Desk | Prev, Play (lit while playing), Next, Playing (the page), Vol -, Vol +, Mute (shows the volume), Mic (lit when muted), Terminal, Browser, Agents (cockpit), Lock (hold; `loginctl lock-session` on Linux, ctrl+cmd+Q on macOS) |
| System | Load, Free /, Uptime, IP (live values), Clock, Focus, Vitals, Launch (pages), Files / Finder (your home), then Bright + and Bright - (`brightnessctl`) on Linux, Sleep (hold) and Shot (cmd+shift+4) on macOS, and Deck (opens the config folder) |

Copied into `deck.json`, the System page's live values are code-running state and ask for approval once each.

## Platforms

Everything that touches the host goes through `DeskPlatform` (`app/Sources/GlanceScreens/Desk/Host/`):

- **Linux** (`LinuxDeskPlatform`): `xdg-open` (or `gio open`); desktop entries via `gtk-launch`; `xdg-terminal-exec`, `$TERMINAL` or a known terminal; `wtype` on Wayland or `xdotool` on X11 for keys and text; `wpctl` (PipeWire) or `pactl` (PulseAudio) for volume. A missing tool is reported on the key (`needs wtype`).
- **macOS** (`MacDeskPlatform`): `open`, `open -a`; `osascript` with System Events for keys and text (text is passed as an argument, never spliced into the script), and AppleScript `set volume` for volume. Keys and text need the Accessibility permission for Glance; macOS asks the first time. This implementation is compile-checked only; it has not been run on a Mac yet.
- Commands run through `HostProcess` (`posix_spawn`, own process group, output capped at 64 KB, the whole group killed on timeout; apps are started detached so they outlive Glance).

## Costs

A full repaint of the deck is 42 KB (budget 45 KB); key presses, results and value changes repaint only the keys involved (under 10 KB), and a running key's sweep averages under 1 KB/s.
