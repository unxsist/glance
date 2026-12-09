# Web studio

The studio is a web page served by the engine itself. It shows every board live inside its painted bezel, takes your mouse, finger or keyboard as touches on those boards, and exposes the engine: boards, pages, themes, brightness, the agents that need you, widgets and serial ports. It needs no CDN, no build step and no internet: everything is inside the `glanced` binary (which the desktop app carries) or the Mac app, so it works on a LAN with nothing else running.

![The studio on a desktop](img/web/desktop.png)

## Start it

```sh
cd app && swift build -c release --product glanced    # a debug build renders far too slowly for a smooth studio
.build/release/glanced demo                           # try it: two virtual boards and sample agents
.build/release/glanced run                            # use it: boards on USB, live OpenCode
.build/release/glanced studio                         # print the link again for an engine that is running
```

Each prints a box with the link:

```
  ┌───────────────────────────────────────────────────────────────────────────────────────────┐
  │ GLANCE STUDIO                                                                             │
  │                                                                                           │
  │ open   http://127.0.0.1:47474/studio/#token=9f2c…(64 hex digits)                          │
  │ (this machine only; add --lan to open it from your phone)                                 │
  │                                                                                           │
  │ The link carries the access token. Treat it like a password.                              │
  └───────────────────────────────────────────────────────────────────────────────────────────┘
```

- **`glanced demo`** never touches your config, your OpenCode or your serial ports. It keeps its own config and token in `~/.cache/glance/demo` (`--dir`, `--reset` to start over), makes two virtual boards (`--boards N`) named Desk and Side, runs the sample cockpit with animation, and puts a few cards on the agent feed, including a question that waits for an answer. It uses port 47474 or, when that is taken (a real `glanced run`, one of the apps), the first free port from 47475.
- **`glanced run`** is the engine with the studio on (`--no-studio` turns it off, `--no-control` turns off the API and the studio).
- **`--lan`** on either also listens on the network and prints a `phone` link per LAN address (Docker and VM bridges are left out).

The link form is `http://HOST:PORT/studio/#token=TOKEN`. `/` and `/studio` redirect to `/studio/`. Opened without a token, the page asks for one; the token is in `control.json` next to the config (`~/.config/glance/control.json` for `run`, the demo directory for `demo`), and `glanced studio` prints the link.

## What it does

- **Screens.** Each board is drawn in the bezel from `app/Support/bezel.png`, at a whole multiple of 320×240 so pixels stay square and sharp, with the screen's own glow spilling onto the desk behind it.
- **Touch.** Press, drag and release on a screen are sent as the board's own touch down, move and up, so the board's gestures do the rest: drag sideways to change pages, drag down for the quick settings, hold for a long press (a ring shows the hold time). Mouse wheel: vertical swipes. Keys: `←` `→` pages, `1`-`9` jump to a page, `B` BOOT, `A` open what needs you.
- **Under each board:** a tab per page (click to jump), PREV, BOOT (hold one second for a long press), NEXT and SETUP. The attention chip shows how many things wait for you; click it to open the oldest.
- **Agents panel:** totals, a NEED YOU button, sessions that wait (click one to open it on the selected board) and the hosts.
- **Setup panel** for the selected board: name, theme, brightness, flip, auto-dim, night dim, its pages (drag to reorder, × to remove, chips to add), the default pages for new boards, firmware and link figures, and removing a virtual board (two clicks).
- **Header:** totals, the global theme, the link LED with frames per second and bytes per second, and a lock button that forgets the token on this browser.
- **Add a virtual board** with the dashed tile after the last board.
- **Widgets** with their state and last error, and **Link**: serial ports, which look like boards, and the API address.
- **Make a page** in the right-hand column ([make.md](make.md)), and a picture or video dropped on a board shows on its canvas page.
- **Phone:** one column, boards as wide as the screen, panels below.

| A permission request, answered by pressing ALLOW on the screen | Amber theme, a third board and the setup panel | On a phone |
|---|---|---|
| ![Permission](img/web/permission.png) | ![Setup](img/web/setup-amber.png) | ![Phone](img/web/phone.png) |

Opened without the token, the page asks for it:

![Token screen](img/web/token.png)

## How frames and input travel

```
 browser                                             glanced
 GET /studio/  (page, app.js, app.css, art, fonts)   public, no data in them
 WS  /studio/socket ───── {"op":"auth","token"} ───► checks Origin, then the token (10 s to send it)
                    ◄──── hello, state ───────────── themes, bezel geometry, gesture timings; boards, cockpit…
                    ◄──── binary frame ───────────── only when the board's pixels changed
                    ───── {"op":"ack"} ────────────► one per frame
                    ───── {"op":"touch",…,"id":7} ─► same commands as POST /v1/studio/command
                    ◄──── {"reply":7,"ok":…} ─────── (successful touches are not answered)
                    ◄──── state ──────────────────── whenever boards, cockpit, widgets or settings change
```

- **Frames.** After each render the studio compares the board's frame with the last one it versioned; identical pixels make no new version, so a still page sends nothing. A client that already has the previous version gets only the changed rectangle when it covers less than half the screen, otherwise the whole frame. Each version is encoded once (PNG, `fast`) and shared by every client. Binary layout: `0x01`, id length, id, version (u32), base version (u32, 0 for a whole frame), x, y, w, h (u16), PNG; all big-endian.
- **Flow control.** A client may have two unacknowledged frames; after that the server holds back and, when the client catches up, sends the newest version rather than the backlog (a whole frame when it skipped a version). State works the same way: the newest replaces any unsent one. A slow phone gets fewer frames, never stale ones, and never slows other clients or the boards.
- **Input.** Pointer events become touches in board pixels (320×240, flipped boards included), at most one move per animation frame and none when the board pixel has not changed. A long press is the board's own: the touch simply stays down.
- **Keep-alive.** The page pings once a second (a few bytes); the server closes a socket it has not heard from for 45 s. The page reconnects by itself with back-off (up to 16 s), and shows a lost-connection veil meanwhile.
- `GET /v1/studio/state` and `POST /v1/studio/command` give the same state and commands over HTTP with the bearer token (handy for scripts and tests).

Commands (`op`): `touch` (`phase` down/move/up, `x`, `y`), `tap`, `swipe` (`direction`), `button` (`long`), `page`, `attention`, `session` (`host`, `session`), `rename`, `pages`, `resetPages`, `theme` (null for the global one), `globalTheme`, `brightness` (`value` 0...1), `flipped`, `autoDim`, `nightDim`, `attentionLED`, `awayDim` (`on` true/false), `addBoard` (`name`), `removeBoard` (virtual boards only), `permission` (`host`, `request`, `decision` once/always/reject). All but `globalTheme`, `addBoard` and `permission` take `board`.

The [desktop app](desktop-app.md) talks to the engine over this same socket and adds commands of its own, each listed where it is handled: `api` (one control API call, so its web view needs no network access of its own), `hookPlan` and `hookApply`, `picture`, `mirror` and `mirrorFrame`, `widgetsInfo`, `widgetExamples` and `widgetsRescan`, `folders`, `defaultPages`, `pair`, `doctor`, `toolsInfo` and `toolsLink` (`StudioDesktop.swift`), and `deckKey`, `deckClear`, `deckSwap`, `deckAddPage`, `deckAllow`, `flash`, `flashCancel`, `night` and `control` (`StudioApp.swift`).

Each board in the state says how it is attached (`transport`: usb, wifi or virtual; `kind` keeps its two older values). Each session in the state's `cockpit.list` carries its agent (`kind`, `kindName`), the other computer it runs on (`machine`, null for this one) and its `waiting` requests. A waiting permission has what a client needs to answer it without a board: `id` (what `permission` takes as `request`), `host`, `session`, `action`, `shown` (the request with every hidden character as `?`), `whole` (false when it hides characters) and `answers`, the decisions `permission` accepts for it. A request that hides characters can only be rejected this way, as in the apps.

## Security

**In three lines:** everything that shows or changes anything needs the same 64-hex-digit token as the control API; the page and its art are public and contain no data. The token travels in the link's `#fragment` (never sent to the server, never in logs or `Referer`), is kept in the browser's `localStorage` and removed from the address bar at once. The socket refuses other sites by their `Origin`, the page forbids framing and every script but its own, and LAN access is off unless you ask for it.

Details and the risks that remain:

- **Public:** `/studio/` and its script, styles, fonts and art: the minimum to show the "paste your token" screen. **Token required:** the WebSocket (first message, compared in constant time; nothing else is read until it passes), `/v1/studio/*` and the whole control API (`Authorization: Bearer`).
- **Cross-site requests.** A page on another site cannot read anything: the API needs the bearer header, which a browser only sends cross-site after a CORS preflight that the server never grants, and the server sends no CORS headers. WebSockets are not covered by CORS, so the socket checks that `Origin` matches `Host` (cross-site WebSocket hijacking); even past that, it needs the token.
- **DNS rebinding.** A hostile name that resolves to 127.0.0.1 makes its page same-origin with itself, so the Origin check passes, but that origin has no token (`localStorage` is per origin) and cannot get one. The token is the defence; keep it secret.
- **XSS.** Session titles, card text and widget errors come from agents and scripts, so the page shows engine data with `textContent` only, never as markup. The Content-Security-Policy (`default-src 'none'; script-src 'self'; style-src 'self'; connect-src` this host; `frame-ancestors 'none'`; `base-uri`, `form-action 'none'`) blocks inline script, other origins and framing (also `X-Frame-Options: DENY`). Responses also carry `Referrer-Policy: no-referrer`, `nosniff` and same-origin opener and resource policies.
- **Plain HTTP.** On `--lan` the token and the frames cross the network unencrypted, like the control API. Use it on a network you trust, or put a TLS proxy in front (the page uses `wss://` when loaded over `https://`).
- **Public art is bounded.** The art URLs need no token, so any web page can request them with `<img>`. Only known themes, tones (`accent`, `warn`, ... or `none`) and ramps (`neon`, `glyph`) are rendered and cached; anything else is a 404, so made-up query strings cannot grow the engine's memory. (Before 0.3 each made-up tone was cached for good.)
- **No connection limit.** The server runs one thread per connection and drops idle ones after 15 s. On `--lan` anyone on the network can slow it down by holding many connections open.
- **What the token gives.** Anyone with the full link can see your boards and agent sessions, answer agents' permission requests, press deck keys (which run commands as you) and change settings. A touch through the studio or `POST /v1/boards/{id}/touch` is the same as a finger on the board. On `--lan` the token crosses the network in clear text with every request, so anyone who can read your Wi-Fi traffic can do all of this. The lock button forgets it on that browser; to revoke it everywhere, stop the engine, delete `control.json` (a new token is made at the next start) and start it again.

## Embedded files

`Package.swift` has no resources, so the studio's files are Swift source in `app/Sources/GlanceRuntime/Studio/`:

- `StudioWeb.swift`: the page, script and styles as raw strings. Edit them there directly; there is no build step. The page keeps two rules: engine data only through `textContent`, and no inline `<script>`, `style=` or `on…=` attributes (the policy blocks them).
- `StudioEmbedded.swift` (generated, about 1 MB): base64 of the painted art from `art/src` at twice the board-size asset (so 9-slice insets are twice those in `app/Assets/img/art.json`), `app/Support/bezel.png` and its screen rectangle from `bezel.json`, a blurred backdrop made from `docs/img/hero.png`, and four fonts from `art/fonts-src` (OFL). Greyscale art is coloured per theme at request time through the boards' own ramps (`/studio/art/panel.png?theme=amber&tone=accent`), so the studio follows the theme exactly. No new art was made for the studio.

### Embedded art

To regenerate `StudioEmbedded.swift` after the art, bezel or fonts change, run this from the repository root with ImageMagick (`magick`) installed: `python3 embed.py`.

```python
#!/usr/bin/env python3
# Writes app/Sources/GlanceRuntime/Studio/StudioEmbedded.swift. Run from the repo root.
import base64, json, os, subprocess, tempfile, textwrap
OUT = 'app/Sources/GlanceRuntime/Studio/StudioEmbedded.swift'
tmp = tempfile.mkdtemp()
art = {  # name: (source, width, height) at 2x the runtime asset
    'panel': ('art/src/frames/panel.png', 256, 170), 'panel-hi': ('art/src/frames/panel_hi.png', 256, 170),
    'panel-alert': ('art/src/frames/panel_alert.png', 256, 170), 'button': ('art/src/frames/button.png', 360, 120),
    'button-pressed': ('art/src/frames/button_pressed.png', 360, 120), 'header': ('art/src/frames/header.png', 904, 44),
    'row': ('art/src/plates/row.png', 352, 88), 'chip': ('art/src/plates/chip.png', 78, 26),
    'sheet': ('art/src/plates/sheet.png', 480, 320), 'toast': ('art/src/plates/toast.png', 384, 72),
    'tab': ('art/src/plates/tab.png', 192, 72), 'tab-on': ('art/src/plates/tab_on.png', 192, 72),
    'footer': ('art/src/plates/footer.png', 384, 32), 'track': ('art/src/plates/track.png', 308, 32),
    'backplate': ('art/src/backplates/backplate.png', 640, 427),
}
files = {}
def run(*a): subprocess.run(a, check=True)
for name, (src, w, h) in art.items():
    out = f'{tmp}/{name}.png'
    run('magick', src, '-resize', f'{w}x{h}!', '-strip', '-define', 'png:compression-level=9', out)
    files[f'art/{name}.png'] = ('image/png', out)
for name, src, w in [('wordmark', 'art/src/brand/wordmark.png', 720), ('emblem', 'art/src/brand/emblem.png', 256)]:
    out = f'{tmp}/{name}.png'
    run('magick', src, '-trim', '+repage', '-resize', f'{w}x', '-colorspace', 'gray', '-strip', '-define', 'png:compression-level=9', out)
    files[f'art/{name}.png'] = ('image/png', out)
files['img/bezel.png'] = ('image/png', 'app/Support/bezel.png')
bg = f'{tmp}/backdrop.jpg'
run('magick', 'docs/img/hero.png', '-resize', '640x427', '(', '-size', '640x427', 'radial-gradient:black-white', '-evaluate', 'pow', '1.8',
    '-level', '0%,70%', ')', '-compose', 'multiply', '-composite', '-blur', '0x26', '-modulate', '85,150', '-resize', '1600x1068',
    '-quality', '62', '-strip', bg)
files['img/backdrop.jpg'] = ('image/jpeg', bg)
for f in ['Orbitron.ttf', 'ChakraPetch-Medium.ttf', 'ChakraPetch-Bold.ttf', 'ShareTechMono-Regular.ttf']:
    files['font/' + f] = ('font/ttf', 'art/fonts-src/' + f)
bezel = json.load(open('app/Support/bezel.json'))
lines = ['// Generated by the studio asset script (see docs/web-studio.md, "Embedded art"). Do not edit.',
         '// Painted art from art/src, the board bezel from app/Support and the fonts from art/fonts-src',
         '// (OFL; licences in art/fonts-src), embedded so the studio works offline from any binary.', '',
         'enum StudioEmbedded {',
         '    /// The bezel image size and its screen opening, from app/Support/bezel.json.',
         f'    static let bezel = (width: {bezel["width"]}, height: {bezel["height"]}, screenX: {bezel["screen"]["x"]}, screenY: {bezel["screen"]["y"]}, screenWidth: {bezel["screen"]["width"]}, screenHeight: {bezel["screen"]["height"]})', '',
         '    /// Every embedded file: path under /studio/ to (content type, base64).',
         '    static func file(_ path: String) -> (type: String, base64: String)? {', '        switch path {']
ident = {}
for i, path in enumerate(sorted(files)):
    ident[path] = 'f%d' % i
    lines.append(f'        case "{path}": return ("{files[path][0]}", {ident[path]})')
lines += ['        default: return nil', '        }', '    }', '',
          '    static let paths: [String] = [' + ', '.join(f'"{p}"' for p in sorted(files)) + ']', '']
for path in sorted(files):
    data = open(files[path][1], 'rb').read()
    lines.append(f'    // {path}: {len(data)} bytes')
    lines.append(f'    private static let {ident[path]} = """')
    lines += textwrap.wrap(base64.b64encode(data).decode(), 120)
    lines.append('"""')
lines.append('}')
open(OUT, 'w').write('\n'.join(lines) + '\n')
```

## Engine API

- `GlanceEngine.Options.studio` (default `true`): serve the studio on the control server. It needs `controlServer`.
- `engine.studioURLs(token: true) -> [URL]`: the loopback link, then one per LAN address when the control API listens on the LAN; `engine.studioURL` is the first. `GlanceEngine.lanAddresses()` lists the machine's IPv4 LAN addresses.
- `engine.openAttention(id) -> Bool`: what tapping the attention marker does. `engine.showSession(id, host:, session:) -> Bool`: show one OpenCode session on the board's cockpit page.
- The control server's `Options.routes` hook (in `GlanceControl`) lets the engine answer extra paths before the JSON API, and `HTTPResponse.upgrade` hands a connection over after a `101` reply; the studio uses both for its page and its WebSocket.

## Tests

`app/Tests/GlanceRuntimeTests/StudioTests.swift` runs an engine with a virtual board and talks to it over real sockets with a small WebSocket client: the page is public and the API is not; the socket wants the token first and refuses another site's `Origin`; a frame arrives whole, then as a crop, and nothing arrives while the page is still; a client that does not acknowledge gets the newest frame, not a backlog; a drag across the screen changes the page; taps and page jumps over HTTP; an agent's permission request answered by touching ALLOW on the virtual screen; settings commands land in the saved config; the link's form; and the WebSocket accept key and SHA-1 against the RFC examples.
