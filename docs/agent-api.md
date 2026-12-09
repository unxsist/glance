# Agent API

Any AI agent or script can put things on the Glance desk screens and ask the user questions on them. There are three ways in:

- **MCP**: `glancectl mcp` is a Model Context Protocol server over stdio. Use it to hook up OpenCode, Claude Code, Codex or any other MCP client.
- **CLI**: `glancectl notify|progress|metric|ask|draw|image|screenshot|...`. Use it from shell scripts, git hooks and CI jobs.
- **HTTP**: a small JSON API, bearer-token protected, served by the engine (`glanced`, the desktop app or the Mac app; or `glancectl serve --sim`). Both of the above are built on it.

The screen is 320x240 pixels, a 2.4" or 2.8" touch panel that sits beside the keyboard. The user glances at it while working. Keep text short and use it for things worth a glance: a task finished or failed, live progress, a decision you can wait for, or a small picture.

## What agents can put up

| | |
|---|---|
| ![notification](img/agent-api/agent-feed.png) | ![question](img/agent-api/agent-feed-question.png) |
| **Notification**: title, body, tone, source label and an optional icon. | **Question**: a prompt plus up to 4 options, answered by tap. Times out. |
| ![progress](img/agent-api/agent-feed-progress.png) | ![metric](img/agent-api/agent-feed-metric.png) |
| **Progress**: 0..1 or indeterminate, updated in place by id. | **Metric**: the latest value large, with a line or bar chart. |
| ![image](img/agent-api/agent-feed-image.png) | ![drawing](img/agent-api/agent-canvas.png) |
| **Image**: any PNG, scaled to fit. | **Drawing**: a list of draw commands on the canvas page. |
| ![pixel art](img/agent-api/agent-canvas-pixels.png) | ![architecture](img/agent-api/draw-architecture.png) |
| Pixel art, gradients and lines ([source](../app/Sources/GlanceControl/ControlGallery.swift)). | A diagram drawn with `glancectl draw` ([architecture.json](img/agent-api/architecture.json)). |

Cards go to the **agent feed** page. The newest card is shown large with the rest of the stack behind it. Swipe up for older cards and down for newer ones. Tap a card or long-press it to dismiss it. On a question, tap an option to answer; a long press dismisses it unanswered. Drawings go to the **canvas** page. Horizontal swipes change pages, as everywhere on Glance.

An open question raises the "needs you" marker in the top-right corner of every page (see `ask-live.png` below). Tapping the marker jumps to the feed. Agents never switch pages on their own unless they pass `focus: true`. The MCP `glance_ask` and `glance_draw` tools do that by default, because an unseen question is useless.

![a live question on a simulated board](img/agent-api/ask-live.png)

## Connecting

The engine runs the control server on `127.0.0.1:47474` and writes its address and token to `~/.config/glance/control.json` (mode 0600; on Windows `%LOCALAPPDATA%\Glance\control.json`, readable by your account only):

```json
{"host":"127.0.0.1","pid":4242,"port":47474,"token":"6f1c…","url":"http://127.0.0.1:47474"}
```

`glancectl` on the same computer reads that file, so nothing needs configuring. To reach it from another machine on your LAN, the server must bind `0.0.0.0` (`ControlServer.Options.host`; `glancectl serve --sim --lan` does the same). The token still guards every request, but it travels in clear text over plain HTTP: anyone who can read your network traffic can take it and then do everything the token allows, including answering agents' permission requests and pressing deck keys that run commands. Open it only on a network you trust. Then give the client the host and token in either of these ways:

```sh
glancectl --host mac.local:47474 --token 6f1c… notify "Hello"
# or
export GLANCE_HOST=mac.local:47474 GLANCE_TOKEN=6f1c…
```

The client looks in this order: `--host`/`--token`, then `$GLANCE_HOST`/`$GLANCE_TOKEN`, then the config file. `$GLANCE_CONTROL_CONFIG` overrides the config file's path. A restart keeps the token, so remote agents stay configured.

**No board?** `glancectl serve --sim` runs the same server against virtual boards in memory, on any system. Screenshots show what a board would display.

```sh
glancectl serve --sim --boards 2 [--port 47474] [--lan] [--demo] [--config PATH] [--token T]
glancectl tap 232 189          # inject a touch, as if the board had been tapped
glancectl swipe up
```

## MCP setup

`glancectl mcp` speaks MCP over stdio. It supports the stateless 2026-07-28 revision (`server/discover`) and also the `initialize` handshake of 2025-11-25 and earlier, which most clients still send. To reach Glance on another machine, add `GLANCE_HOST` and `GLANCE_TOKEN` to the environment. It runs on macOS, Linux and Windows.

**OpenCode** (v2 config format, servers under `mcp.servers`) in `opencode.json` or `~/.config/opencode/opencode.json`:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "glance": {
        "type": "local",
        "command": ["glancectl", "mcp"],
        "environment": { "GLANCE_HOST": "mac.local:47474", "GLANCE_TOKEN": "{env:GLANCE_TOKEN}" },
        "timeout": { "execution": 3600000 }
      }
    }
  }
}
```

Or run `opencode mcp add glance --global -- glancectl mcp`. Leave out `environment` when the agent runs on the computer that runs Glance. Raise `execution` so that a long `glance_ask` is not cut off.

**Claude Code**:

```sh
claude mcp add --transport stdio --scope user glance -- glancectl mcp
# from another machine:
claude mcp add --transport stdio --scope user --env GLANCE_HOST=mac.local:47474 --env GLANCE_TOKEN=6f1c… glance -- glancectl mcp
```

Or check a `.mcp.json` into a project:

```json
{ "mcpServers": { "glance": { "type": "stdio", "command": "glancectl", "args": ["mcp"],
  "env": { "GLANCE_HOST": "${GLANCE_HOST:-127.0.0.1:47474}", "GLANCE_TOKEN": "${GLANCE_TOKEN:-}" } } } }
```

If `GLANCE_TOKEN` is empty, `glancectl` falls back to the config file. Keep at least one option between `--env` and the server name, or the CLI reads the name as another `KEY=value`.

**Codex CLI** in `~/.codex/config.toml`:

```toml
[mcp_servers.glance]
command = "glancectl"
args = ["mcp"]
env_vars = ["GLANCE_HOST", "GLANCE_TOKEN"]   # forwarded when set
tool_timeout_sec = 3600                       # glance_ask waits for the user
```

Or run `codex mcp add glance -- glancectl mcp`.

The [desktop app](desktop-app.md) shows these set-ups ready to copy under **Settings**, **Agent access**, links `glancectl` into a folder on your PATH, and sends a test card.

### Tools

| Tool | What it does |
|---|---|
| `glance_notify` | Push a notification card (title, body, tone, source, icon, id to replace, focus). |
| `glance_progress` | Create or update a progress card by `id`. `value` is 0..1, or null for indeterminate. `remove` takes it down. |
| `glance_metric` | Metric card: `values` (or `append`), `unit`, `chart` set to line or bars. |
| `glance_ask` | Ask a question with up to 4 options. **Blocks** until the user taps, dismisses or the timeout (default 120 s) passes. A cancelled call takes the card down. |
| `glance_draw` | Run draw commands on the canvas page. Returns the problems it found, per command. |
| `glance_image` | Show a PNG from a `path` on the agent's machine or from base64 `png`, as a card or full screen (`target: canvas`). |
| `glance_screenshot` | Returns an `image` content block: what the board shows now, at `scale` 1-4 (default 2). |
| `glance_boards` | Boards, their pages, card counts and waiting questions. |
| `glance_page` | Switch a board to `feed`, `canvas` or any page id. |
| `glance_dismiss` | Remove a card by id. |

Tool failures (a bad board name, an unreadable file, an engine out of reach) come back as results with `isError: true` and a sentence the model can act on.

## CLI

```text
glancectl [--host HOST[:PORT]] [--token TOKEN] [--board BOARD] <command>

boards                                list boards, pages and waiting questions
notify TITLE [BODY] [--tone T] [--source S] [--icon NAME] [--id ID] [--focus]
progress ID [VALUE] [--title T] [--detail D] [--tone T] [--indeterminate] [--done] [--remove]
metric TITLE 12,15,11 [--unit ms] [--chart bars] [--id ID] [--append]
ask PROMPT [OPTION ...] [--detail D] [--timeout S] [--no-focus] [--json]
draw [FILE|-] [--no-focus]
image FILE [--title T] [--caption C] [--canvas] [--fit contain|cover|stretch|none]
screenshot [--out FILE] [--scale N]
page PAGE        tap X Y [--long]        swipe DIR        dismiss ID        clear
play FILE|- [--fps N] [--fill] [--loop] [--seconds S] [--keep] [--capture DIR [--every S]]
serve --sim ...  mcp                     gallery [--out DIR] [--scale N]
```

`ask` prints the chosen option and exits 0. It exits 2 on timeout, 3 if the user dismissed the question, 4 if Glance cannot be reached, and 1 on any other error. `draw` prints notes about problems on stderr and still draws everything that was valid. Examples:

```sh
glancectl progress deploy 0 --title "Deploy api" --detail "building image"
glancectl progress deploy 45% --detail "pushing"
glancectl progress deploy --done
answer=$(glancectl ask "Run migrations on prod?" Yes No --timeout 300) && [ "$answer" = Yes ] && ./migrate
make test || glancectl notify "Tests failed" "$(tail -1 test.log)" --tone danger --source "ci · $(basename $PWD)"
```

## HTTP API

Every endpoint lives under `/v1` and takes `Authorization: Bearer <token>`. The one exception is `GET /v1/health`. Bodies are JSON. Errors come back as `{"error": "...", ...}` with a 4xx status. Any request can name a `board` (an id, a name, or a 1-based number); without one it goes to the first board. Each connection carries one request (`Connection: close`).

| Method and path | Body or query | Reply |
|---|---|---|
| `GET /v1/health` | | `{"ok": true}` (no auth) |
| `GET /v1/boards` | | `{"boards": [{id, name, connected, width, height, page, pages: [{id, title}], cards, pendingQuestions}]}` |
| `POST /v1/notify` | card fields | `{"board", "card", "issues"?}` |
| `POST /v1/progress` | card fields; `value` 0..1 (or 0..100), `null` for indeterminate | same |
| `POST /v1/metric` | `values` or `append`, `unit`, `chart` | same |
| `POST /v1/cards` | card fields plus `kind` | same; an existing `id` is updated in place |
| `PATCH /v1/cards/{id}` | fields to change | same |
| `GET /v1/cards?board=` | | `{"board", "cards": [...]}`, newest first |
| `DELETE /v1/cards/{id}` | | `{"dismissed": id}` |
| `DELETE /v1/cards?board=` | | clears the feed (waiting questions resolve as dismissed) |
| `POST /v1/image` | `png` (base64), `title`, `caption`, `target` card or canvas, `fit`; or a raw `image/png` body with fields in the query | card reply, or draw reply |
| `POST /v1/draw` | `{"commands": [...], "focus"?: bool, "source"?}` | `{"board", "drawn", "ok", "issues": [{index, op, message}]}` |
| `POST /v1/ask` | `prompt`, `options` (default Yes/No, at most 4), `body`, `timeout` s (default 120, max 3600), `id`, `wait` (default true), `focus` | `{"id", "status": "answered"/"dismissed"/"timeout"/"pending", "answer"?, "index"?, "options", "expires"}` |
| `GET /v1/ask/{id}?wait=S` | | the same status, waiting up to S seconds for it to change |
| `POST /v1/ask/{id}/answer` | `{"index": n}` | answers from another surface |
| `GET /v1/boards/{id}/screenshot?scale=N` | | `image/png`, 320x240 times N (1-4) |
| `POST /v1/boards/{id}/page` | `{"page": "feed"/"canvas"/id}` | `{"page"}`; 404 lists the pages |
| `POST /v1/boards/{id}/touch` | `{"gesture": "tap"/"long"/"swipe", "x", "y", "direction"}` | `{"page"}`; injects touch events exactly as a board reports them |
| `POST /v1/boards/{id}/video/frame?w=W&h=H&format=rgb24\|rgba[&focus=1]` | raw pixels, row by row (W, H up to 1920; shown fitted on the canvas page) | `{"board", "visible", "linkFPS", "frames"}`, see Video |
| `GET /v1/boards/{id}/video` | | the same, without sending a frame |
| `DELETE /v1/boards/{id}/video` | | `{"board", "stopped": true}`; the canvas shows its drawing again |
| `GET /v1/boards/{id}/screenshot?from=board&scale=N` | | `image/png` of the board's own pixels, what the link delivered, JPEG artefacts included (virtual boards only; 404 otherwise) |

**Card fields**: `title` (required for a new card), `body`, `tone` (`accent`, `accent2`, `ok`, `warn`, `danger`, `dim`; synonyms like `success`, `error` and `info` work too), `source` (e.g. `"claude · api"`), `icon` (an asset name; unknown names show the initial letter), `id`, `detail`, `value`, `values`, `append`, `unit`, `chart`, `focus`. Wrong fields are reported in `issues` and the rest is applied. A board keeps at most 32 cards; the oldest ones that are not questions drop off first.

**Asking without holding a connection**: `POST /v1/ask` with `"wait": false` returns `{"id", "status": "pending"}` straight away. Then poll `GET /v1/ask/{id}?wait=30`. Outcomes are kept for 10 minutes.

```sh
TOKEN=$(jq -r .token ~/.config/glance/control.json)
curl -s -H "Authorization: Bearer $TOKEN" -d '{"title":"Hello","tone":"ok"}' localhost:47474/v1/notify
curl -s -H "Authorization: Bearer $TOKEN" -d '{"prompt":"Deploy?","options":["Go","Wait"],"timeout":60}' localhost:47474/v1/ask
curl -s -H "Authorization: Bearer $TOKEN" localhost:47474/v1/boards/default/screenshot?scale=2 -o shot.png
```

### Video

`glancectl play` plays a video file on the canvas page. ffmpeg (on `PATH`, or
`$GLANCE_FFMPEG`) decodes and scales it to fit 320x240 (`--fill` crops
instead), and the frames go up as raw RGB to `POST .../video/frame`. The
engine sends them to the board as JPEG (firmware 0.2+; exactly to older
boards, slowly), lowering JPEG quality to keep about 10 frames/s.

```sh
glancectl play ~/Movies/clip.mp4                  # until the end, then the canvas drawing returns
glancectl play clip.mp4 --loop --fill --fps 12    # cropped to the screen, looping, at most 12 frames/s
ffmpeg -i in.mkv -f matroska - | glancectl play - # anything ffmpeg can read, through stdin
glancectl --board Left play clip.mp4 --seconds 30 --keep   # leave the last frame up
glancectl play clip.mp4 --capture /tmp/cap --every 1        # virtual board: board vs source PNGs, PSNR
```

Pacing: frames are due at their time in the video, by the wall clock. A
frame is skipped when the upload is behind, or when it would come sooner
than the link can carry: every reply carries `linkFPS`, the frames per
second the board's link has been delivering for frames of this size (null
until measured). When someone swipes away from the canvas page, replies say
`"visible": false` and `play` pauses (the video's clock stops too), resuming
where it was when the page is back; `focus=1` on the first frame brings the
page up. Ctrl-C stops and clears the video (unless `--keep`). The summary
line gives frames sent, skipped, pauses and the link rate.

Other clients can do the same with the three routes above: send frames no
faster than `linkFPS`, stop while `visible` is false, `DELETE` at the end.

## Draw commands

A drawing is `{"commands": [...]}` (or a bare array). It paints the canvas page on top of the HUD background, in order. The origin is the top left; x runs 0-319 and y runs 0-239. Every command is an object with an `op`:

| op | fields (defaults) |
|---|---|
| `clear` | `color` (`background`) |
| `background` | none: the standard dark grid backdrop |
| `header` | `title`, `trailing`: the title strip used on every page (22 px tall) |
| `rect` | `x y w h` or `rect: [x,y,w,h]`; `color` (`accent`), `fill` (true), `width` (1), `radius`, `chamfer` |
| `gradient` | `x y w h`, `from`, `to` (`clear`), `horizontal` (false) |
| `line` | `from: [x,y]`, `to: [x,y]` (or `x1 y1 x2 y2`), `color`, `width` (1, max 32) |
| `polyline` | `points: [[x,y], ...]` (or flat `[x0,y0,x1,y1,...]` or `[{x,y}]`), `color`, `width`, `closed` |
| `polygon` | `points`, `color`, `fill` (true), `width` |
| `circle` | `center: [x,y]` (or `x y`), `r`, `color`, `fill` (true), `width` |
| `ring` | `center`, `r`, `thickness` (4), `start`, `end` (degrees clockwise from 12 o'clock), `color` |
| `text` | `text`, `x`, `y` (top of the line), `font` (`body`), `color` (`text`), `align` left/center/right, `maxWidth` (adds "…") |
| `paragraph` | `text`, `x y w h`, `font` (`label`), `color`, `align`, `lineSpacing`, `maxLines`; word-wrapped and clipped |
| `panel` | `x y w h`, `title`, `tone`, `highlighted`: the HUD panel frame |
| `button` | `x y w h`, `label`, `tone`: looks like a button; drawings are not interactive |
| `bar` | `x y w h`, `value` 0..1, `tone`, `segments` (20) |
| `sparkline` | `x y w h`, `values`, `tone`, `max` |
| `gauge` | `center`, `r`, `value` 0..1, `tone`, `thickness` (5), `label` (drawn in the middle) |
| `badge` | `x y`, `text`, `tone` |
| `dot` | `x y`, `tone`, `pulsing` |
| `stat` | `x y`, `label`, `value`, `tone`: a small label over a big value |
| `image` | `png` (base64, or a `data:` URL), optional `x y w h`, `fit` contain/cover/stretch/none |
| `pixels` | `x y`, `scale` (4), `rows: ["..##..", ...]`, `palette: {"#": "accent", "o": "#ffcc00"}`; characters missing from the palette are transparent |
| `scanlines` | optional `x y w h`, `opacity` (0.18) |

**Colours** are hex (`#rgb`, `#rrggbb`, `#rrggbbaa`) or theme roles: `background`, `panel`, `edge`, `text`, `dim`, `accent`, `accent2`, `ok`, `warn`, `danger`, `white`, `black`, `clear`. Add `@alpha` to any of them: `accent@0.3`. Roles follow the user's theme, so prefer them.

**Fonts** (line heights at 1x): `tiny` 8 px, `small` 12, `body` 16, `large` 24 (pixel fonts, crisp); `mono` 14; `label` 19, `labelSmall` 16, `labelBold` 19, `heading` 24; `title` 19, `titleLarge` 24, `display` 31, `displayLarge` 46 (wide techno face); `numeral` 71 and `numeralHuge` 101 (digits and `:.%$-+/` only). Anything smaller than `small` is hard to read on the panel.

**Safety**: bad input never crashes and never stalls the renderer. Each command is validated on its own. An unknown op, a missing field or an unknown field is reported as `{index, op, message}`. Out-of-range numbers are clamped (coordinates to ±2000, radii to 400) and reported. Lists are capped at 1000 commands, 512 points per shape, 500 characters per text (2000 per paragraph), 8 images and 240x320 pixel-art cells. Off-screen shapes are clipped before they are drawn, and the whole drawing has a pixel-operation budget; if it runs out, the response says where drawing stopped. A request whose commands are all invalid gets a 400 with the list of issues.

Example:

```json
{"commands": [
  {"op": "header", "title": "Deploy api", "trailing": "v2.4.0"},
  {"op": "rect", "x": 10, "y": 42, "w": 42, "h": 40, "color": "ok@0.15", "chamfer": 5},
  {"op": "text", "text": "OK", "x": 31, "y": 60, "font": "labelBold", "align": "center"},
  {"op": "line", "from": [52, 62], "to": [96, 62], "color": "ok", "width": 2},
  {"op": "gauge", "center": [204, 150], "r": 30, "value": 0.64, "tone": "warn", "label": "64"},
  {"op": "pixels", "x": 260, "y": 30, "scale": 4, "palette": {"#": "accent"}, "rows": [".##.", "####", "#..#"]}
]}
```

The full examples behind the gallery images are `ControlGallery.sampleDrawing`, `ControlGallery.samplePixelArt` and [architecture.json](img/agent-api/architecture.json).

## PNG support

`Bitmap(png:)` is a pure-Swift decoder (inflate included). It reads greyscale, greyscale+alpha, RGB, RGBA and palette PNGs at 1, 2, 4, 8 and 16 bits per sample, with `tRNS` transparency. Interlaced PNGs are refused with a clear error; re-save the image without interlacing. Images above 4096x4096 are refused before any decoding. Larger images are scaled down to fit the screen when they arrive, and the scaling averages pixels.

## Embedding the server: `ControlHub`

The control layer reaches the rest of the program only through this protocol (`app/Sources/GlanceControl/ControlHub.swift`):

```swift
public protocol ControlHub: AnyObject {
    func boards() -> [BoardInfo]                                   // stable order; first is the default
    func withDeck<T>(_ board: String, _ body: (Deck) throws -> T) rethrows -> T?
    func requestRedraw(_ board: String)
    func currentFrame(_ board: String) -> Bitmap?                  // the frame last sent / that would be sent
    var time: Double { get }                                       // the RenderContext.time clock
    func pendingQuestionsChanged(_ board: String, count: Int)      // optional, fold into Deck.attention
}
```

To embed the server, make `ControlCenter(hub: yourHub)` and start `ControlServer(center:options:)`. Everything is called from server threads. `withDeck` and `currentFrame` must hop to whatever thread owns the decks, for example with `DispatchQueue.main.sync`. `pendingQuestionsChanged` is always called asynchronously, never from inside `withDeck`. The agent pages are installed into a deck the first time an agent uses that board. The app can also place them itself, using `center.screens(for: boardID).screens`. The engine (`GlanceEngine`) implements it over its real and virtual boards; `InMemoryHub` is the small reference implementation and also drives `serve --sim`.
