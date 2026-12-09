# Widgets

A widget is a page you write yourself, as a script. Every file in the widget folder becomes a page called `widget:<name>` on every board, and is reloaded when you save it. Widgets can be written in TypeScript, JavaScript, Python, shell, or anything executable, by you or by an agent. Widgets run on macOS, Linux and Windows.

Rather not write it yourself? [Describe the page](make.md) and your coding agent writes it, Glance checks it, and you install it. The [widget brief](widget-brief.md) is the short version of this page that the agent works from.

The folder is `~/.config/glance/widgets/` (on Windows `%LOCALAPPDATA%\Glance\widgets\`) unless `widgetFolder` in the [config](runtime.md#configuration) says otherwise (`glanced run --widgets DIR` overrides both). Examples ship in [`widgets/examples/`](../widgets/examples):

| | |
|---|---|
| ![CI](../widgets/examples/shots/github-actions.png) | ![Git](../widgets/examples/shots/git-status.png) |
| `github-actions.ts`: the latest GitHub Actions runs, via `gh`. | `git-status.ts`: branch, sync state, changes and recent commits. |
| ![World clock](../widgets/examples/shots/world-clock.png) | ![Radar](../widgets/examples/shots/load-radar.png) |
| `world-clock.ts`: local time and three cities; tap one to focus it. Long-running, one frame a second. | `load-radar.ts`: an animated radar sweep over the CPU cores (8 fps). Tap to switch to load averages. |

`disks.py` shows free disk space in plain Python, without the helper.

Three were [made by describing them](make.md) and kept unedited; each says at the top what it was made from:

| | | |
|---|---|---|
| ![Weather](../widgets/examples/shots/made-weather.png) | ![Cube](../widgets/examples/shots/made-cube-clock.png) | ![Pomodoro](../widgets/examples/shots/made-pomodoro.png) |
| `made-weather.ts` (Codex): Amsterdam's weather from Open-Meteo, no key. | `made-cube-clock.ts` (Claude Code): a rotating wireframe cube over the time, 4 fps. | `made-pomodoro.ts` (Claude Code): tap to start or pause, hold to reset. |

Copy them into your widget folder with **Install examples** in the [desktop app](desktop-app.md) (**Pages**, **Widgets**), or try them where they are: `glanced run --virtual 1 --cockpit sample --widgets widgets/examples`, or render them to PNG with `glanced shot --standalone --widgets widgets/examples --pages widget:git-status --out /tmp/shots`.

## The contract

A widget **prints one JSON document per line on stdout**. Each line is a list of draw commands (the same commands agents use, see [agent-api.md](agent-api.md#draw-commands)), either a bare array or `{"commands": [...]}`, and **replaces the whole page**. The page starts on the HUD background. Colours given as theme roles (`"accent"`, `"ok@0.3"`) follow each board's theme.

```sh
#!/bin/sh
# glance: interval=30 title="Uptime"
echo "[{\"op\":\"header\",\"title\":\"UPTIME\"},{\"op\":\"text\",\"text\":\"$(uptime -p)\",\"x\":12,\"y\":40,\"font\":\"label\"}]"
```

- **A script that exits** runs again `interval` seconds later (default 60).
- **A script that keeps running** can animate: print a new line whenever the page should change. Lines that arrive faster than the board can show them are skipped; only the newest counts.
- A line `{"error": "message"}` shows Glance's error page with your message (for example "gh is not signed in"). The next good line replaces it.
- Write logs to **stderr**. The last lines appear on the error page when something fails. Stdout is only for frames.

### Header

An optional comment in the first 30 lines, in any comment style (`//`, `#`, `--`, `/* */`):

```ts
// glance: interval=30 title="CI" timeout=20 runtime=deno
```

| Key | Meaning | Default |
|---|---|---|
| `interval` | Seconds between runs of a script that exits (`30`, `30s`, `5m`, `1h`). Declaring it also means the script must exit within `timeout`. | 60 |
| `title` | Page title in menus and on the error page. | file name |
| `timeout` | Seconds to the first frame; with `interval`, also the longest a run may take. | 30 |
| `runtime` | `bun`, `deno` or `node` for `.ts`/`.js`/`.mjs`. | first installed |

### How it is run

| File | Command |
|---|---|
| `.ts`, `.mts`, `.js`, `.mjs` | `bun run`, `deno run --allow-all`, or `node` (with `--experimental-strip-types` for TypeScript: Node 22.6 or later). The first one installed wins, in the order bun, node, deno; `widgetRuntime` in the config or `runtime=` in the header picks one. |
| `.py` | `python3 -u` (on Windows `python3` or `python`) |
| `.sh` | `sh` (on Windows the `sh` of Git for Windows) |
| anything else that is executable | run directly (use a shebang; on Windows a program, `.exe`) |

A widget runs as you, with your rights and unconfined. So, as ssh does with its config, Glance does not run a widget file that another user owns or that others may write, and runs nothing from a widget folder that another user owns or that others may write without the sticky bit (`chmod go-w` fixes either; on Windows the access list must not let other users write; the log says which file was refused). Note that support files in the folder (`_lib.ts`, `glance.ts`) are not checked one by one: keep the folder your own.

Not pages: files starting with `.` or `_`, `glance.ts`, `*.d.ts`, `README*`, data files (`.json`, `.md`, ...) and anything in subfolders. Put shared code in `_lib.ts` or a subfolder; a change to a non-page file in the folder restarts every widget.

Scripts run with the widget folder as working directory. Glance searches the usual install locations (`~/.bun/bin`, `~/.deno/bin`, mise shims, Homebrew, `/usr/local/bin`) as well as `PATH`, and gives the script that search path as its `PATH`, so tools like `gh` and `git` are found even when the app was started from the Dock or an app menu. On Windows the search path is `PATH` plus `~\.local\bin` and `~\.bun\bin`.

### Environment

| Variable | Value |
|---|---|
| `GLANCE_WIDTH`, `GLANCE_HEIGHT` | `320`, `240` |
| `GLANCE_THEME` | `neon`, `amber` or `matrix` (the global theme) |
| `GLANCE_COLOR_<ROLE>` | hex of each role: `BACKGROUND PANEL EDGE TEXT DIM ACCENT ACCENT2 OK WARN DANGER` |
| `GLANCE_THEME_JSON` | the same as one JSON object |
| `GLANCE_WIDGET` | the widget's name |
| `GLANCE_RUN` | 1 for the first run, then 2, 3, ... |
| `GLANCE_INTERVAL` | the interval in seconds |
| `GLANCE_TOUCH` | the touch that started this run (see below), as JSON |
| `GLANCE_STATE_DIR` | a folder for small state kept between runs |

The theme variables follow the global theme; a widget is restarted when it changes. A board with its own theme still draws role colours in its theme.

### Touches

Taps, long presses and vertical swipes on the page arrive on **stdin**, one JSON object per line:

```json
{"type":"tap","x":120,"y":88,"board":"240ac4123456","t":512.3}
{"type":"longpress","x":120,"y":88,"board":"240ac4123456","t":515.0}
{"type":"swipe","direction":"up","x":160,"y":200,"board":"240ac4123456","t":518.9}
```

Horizontal swipes change pages and never reach the widget. A long-running script reads stdin as it goes. A script that has exited is started at once by a tap, with the touch in `GLANCE_TOUCH` and on stdin, so "tap to refresh" works for every widget. On the error page a tap retries immediately.

## Errors

Anything that goes wrong shows on the page instead of taking anything else down:

| Problem | What you see |
|---|---|
| No interpreter for the file | "No JavaScript runtime found. Install bun, deno or node ..." |
| The script exits non-zero or crashes | "Exited with status 3." plus the last stderr lines |
| It exits without printing a frame | "Exited without printing a frame." |
| A line is not JSON, or has no valid command | "Line 2 is not JSON: ... It starts: ..." |
| No frame within `timeout`, or a run with `interval` still going after `timeout` | the timeout and what to change |
| More than 60 frames a second, more than 8 MB a second, or a line over 4 MB | "Printing more than 60 frames per second." |

Invalid individual commands are skipped and noted on stderr's list; the rest is drawn. After a failure Glance waits 2 s, then 4, 8, ... up to 5 minutes before retrying; a good run resets the delay. Saving the file retries at once.

## The TypeScript helper

[`widgets/glance.ts`](../widgets/glance.ts) types every draw command and adds a few conveniences. It uses only erasable TypeScript, so bun, deno and node run it without a build step. Import it with its extension (and `type` for types):

```ts
// glance: interval=30 title="Deploys"
import { draw, show, showError, run, ago, type Command } from "../glance.ts";

let deploys;
try {
  deploys = JSON.parse(run("kubectl", ["get", "deploy", "-o", "json"])).items;
} catch (e) {
  showError("kubectl failed: " + e.message);
  process.exit(0);
}
const page: Command[] = [draw.background(), draw.header("DEPLOYS", String(deploys.length))];
deploys.slice(0, 5).forEach((d, i) => {
  const ready = d.status.readyReplicas ?? 0, want = d.spec.replicas;
  page.push(
    draw.text(d.metadata.name, 12, 30 + i * 40, { font: "labelBold" }),
    draw.bar(12, 52 + i * 40, 296, 8, ready / want, { tone: ready === want ? "ok" : "warn" }),
  );
});
show(page);
```

| Export | What it does |
|---|---|
| `draw.*` | One builder per command: `background()`, `header(title, trailing?)`, `text(text, x, y, {font, color, align, maxWidth})`, `paragraph`, `rect`, `gradient`, `line`, `polyline`, `polygon`, `circle`, `ring`, `panel`, `button`, `bar`, `sparkline`, `gauge`, `badge`, `dot`, `stat`, `image`, `pixels`, `scanlines`, `clear`. |
| `show(commands)` | Prints one frame. |
| `showError(message)` | Shows the error page with a message. |
| `animate(ms, t => commands)` | Shows a frame every `ms`; exceptions become the error page. |
| `onTouch(handler)`, `hit(touch, x, y, w, h)` | Touches from stdin, and hit-testing. |
| `launchTouch` | The touch that started this run, or null. |
| `theme`, `screen`, `widgetName` | Theme colours as hex, the screen size, the widget's name. |
| `run(program, args)` | Runs a program, returns stdout, throws with stderr. |
| `state.load(fallback)`, `state.save(value)` | JSON kept between runs. |
| `ago(date)`, `duration(seconds)`, `short(text, max)`, `clamp01(v)` | Formatting. |
| `Command`, `Color`, `Tone`, `Font`, `Touch` | The types. |

## Tips

- The screen is 320x240 and 2.4" or 2.8" across. Use `labelBold` or bigger for anything that matters, `small` for detail, nothing smaller than `small` for text you need to read.
- The deck draws the page dots in the bottom 4 pixels and the "needs you" marker over the top-right 44x30; keep those clear (the header's `trailing` text sits under the marker only while agents wait).
- Every frame travels over a ~90 KB/s serial link. Flat colours are cheap. Animate small things (a sweep, a dot, a number) rather than the whole page, and keep long-running animations at 10 frames a second or less.
- Test a widget by running it: `node --experimental-strip-types my-widget.ts` prints its frames. Look at it on a virtual board with `glanced shot --standalone --widgets DIR --pages widget:my-widget`.
