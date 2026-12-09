# The widget brief

How to write a good Glance page as a widget script. This is the brief Glance gives a coding agent when you ask it to [make a page](make.md), and it works just as well for a person: it is the short version of [widgets.md](widgets.md) and the [draw commands](agent-api.md#draw-commands), plus what makes a page look like it belongs. When the agent runs, the request, facts about the machine and the files in its folder are added after it.

## What a page is for

A Glance board is a 2.4" or 2.8" screen, 320x240 pixels, next to a keyboard, about 60 cm from the eyes. People look at it for a second, between other things. A good page answers one question at a glance ("is CI green?", "how long until Friday 17:00?") and gives detail only to someone who keeps looking.

- **One headline.** Decide what the single most important value or state is and make it the biggest thing on the page. Everything else is smaller and dimmer.
- **Few things, large.** Five list rows at most. Short words. Uppercase labels read best in the HUD fonts.
- **Real data only.** Every value comes from the machine or a real service, at run time. Never invent numbers, sample rows or an API that might exist. If the data cannot be had, the page says so plainly (see "When data is missing").
- **Looks like Glance.** Start with the header, use the HUD components and the theme roles, leave the corners and the bottom strip free. Then it sits naturally next to the built-in pages in all three themes.

## The contract in one minute

A widget is a script. It prints one JSON list of draw commands per line on stdout; each line replaces the whole page. A script that exits runs again after `interval` seconds; a script that keeps running can print a new line whenever the page should change. Taps arrive as JSON lines on stdin. Logs go to stderr, never stdout.

The first comment line declares how it runs:

```ts
// glance: interval=60 title="CI" timeout=20
```

- `interval`: seconds between runs of a script that exits (`30`, `5m`). Leave it out for a script that keeps running (clocks, countdowns, animations).
- `title`: the page's name in menus. Short.
- `timeout`: seconds to the first frame (default 30). With `interval`, also the longest one run may take.

Write **TypeScript with the helper** `glance.ts` when a JavaScript runtime is installed (bun, node 22.6+ or deno); otherwise Python 3 (print `json.dumps(page)`); shell only for something tiny. Use only what ships with the runtime: `node:` modules, global `fetch`, the Python standard library. Never install packages.

```ts
// glance: interval=10 title="Memory"
import os from "node:os";
import { draw, show, type Command } from "./glance.ts";

const total = os.totalmem(), free = os.freemem();
const used = 1 - free / total;
const tone = used > 0.9 ? "danger" : used > 0.75 ? "warn" : "ok";
const page: Command[] = [draw.background(), draw.header("MEMORY", `${(total / 2 ** 30).toFixed(0)} GB`)];
page.push(
  draw.text(`${Math.round(used * 100)}%`, 160, 44, { font: "numeral", color: tone, align: "center" }),
  draw.text("IN USE", 160, 122, { font: "labelBold", color: "dim", align: "center" }),
  draw.bar(16, 170, 288, 14, used, { tone }),
  draw.text(`${(free / 2 ** 30).toFixed(1)} GB FREE`, 16, 194, { font: "small", color: "dim" }),
);
show(page);
```

## The screen

```
 0,0 ┌───────────────────────── header, 22 px ──────────────┬─ marker ─┐
     │ TITLE                                          TRAIL │  44x30   │
  22 ├──────────────────────────────────────────────────────┴──────────┤
     │                                                                 │
     │   content: x 8...312, y 26...232                                │
     │                                                                 │
 236 ├──────────────────────── page dots, 4 px ────────────────────────┤
 240 └─────────────────────────────────────────────────────────────────┘ 320
```

- Origin top left. `text` takes the **top** of the line as `y`.
- The header is 22 px tall. Its `trailing` text sits at the right; keep it under about 16 characters.
- While an agent waits for the user, a "needs you" marker covers the **top-right 44x30**. Only the header may be there.
- The deck draws page dots in the **bottom 4 px**. Keep content above y=236.
- Leave 8 px margins at the sides. Nothing may run off the screen: measure text (below) before you place it.

### Fonts

Line heights and average widths at 1x. Width × characters tells you whether a string fits; text with `maxWidth` is cut with "…".

| Font | Height | Width per character | Use it for |
|---|---|---|---|
| `numeralHuge` | 101 | digits 61 | one huge number (2 to 4 digits). **Digits and `:.%$-+/` only** |
| `numeral` | 71 | digits 42 | the headline number, a clock. **Digits and `:.%$-+/` only** |
| `displayLarge` | 46 | caps 29, digits 27 | a one-word headline |
| `display` | 31 | caps 20, digits 18 | a big word or value |
| `titleLarge` | 24 | caps 15, digits 14 | values in rows, a secondary headline |
| `heading` | 24 | caps 12, digits 10 | `stat` values |
| `title` | 19 | caps 12 | header titles |
| `labelBold` | 19 | caps 9, lower 7.5 | row titles, button labels |
| `label` | 19 | caps 9, lower 7.3 | normal text |
| `labelSmall` | 16 | caps 7.6, lower 6.3 | secondary text |
| `small` | 12 | 6 | detail, times, captions (pixel font) |
| `mono` | 14 | 6 | ids, hashes, paths |
| `tiny` | 8 | 5 | only units and `stat` labels; too small for anything you must read |

At 320 px wide: about 32 caps in `labelBold`, 50 characters in `small`, 15 caps in `display`, 7 digits in `numeral`. A four-digit `numeralHuge` number is 240 px wide.

### Layouts that work

- **Big number.** Header; one value in `numeral` or `numeralHuge`, centred around y 40 to 70; a caption in `labelBold` `dim` under it; optionally a `bar` or `sparkline` across the bottom (y 190 to 225).
- **List.** Header; up to five rows of about 40 px from y 26: title in `labelBold` `text` at y+4, detail in `small` `dim` at y+24, a `badge` or a value at the right edge (`align: "right"` at x 308). Alternate rows with a faint `rect` (`panel@0.6`) and a 3 px tone stripe at the left for state.
- **Gauge and stats.** A `gauge` (r 55 to 65) on the left half, two or three `stat`s stacked on the right.
- **Tiles.** Two by two `panel`s (about 150x100 each) with a title and one value each.

Look at the examples in `reference/examples/` (or `widgets/examples/`): they are the standard.

### Colour and themes

Every board has a theme: Neon (cyan on near-black), Amber (orange), Matrix (green). Give colours as **theme roles** and the page follows the board's theme; hard-coded hex colours look wrong in two of the three.

| Role | Meaning |
|---|---|
| `text` | normal text |
| `dim` | secondary text, captions, empty states |
| `accent` | the headline, neutral highlights |
| `accent2` | a second highlight (magenta in Neon) |
| `ok` | good, passing, done |
| `warn` | needs attention, running, soon |
| `danger` | failing, broken, overdue |
| `panel`, `edge`, `background` | surfaces and lines |

Add `@alpha` for a tint: `"ok@0.15"` behind a passing row, `"panel@0.6"` for a row stripe. HUD components take a `tone` (`accent`, `accent2`, `ok`, `warn`, `danger`, `dim`).

### The HUD components

Painted chrome, coloured by the theme. Use them instead of drawing frames yourself.

| Command | What it is |
|---|---|
| `background` | the dark backdrop with corner brackets. First command of every page |
| `header` | the title strip, with `trailing` text at the right |
| `panel` | a framed box with an optional title on its edge; `highlighted` lights it |
| `button` | a key that looks pressable (you handle the tap). **At least 44 px tall** |
| `bar` | a segmented bar, `value` 0..1; 10 px or taller gets the recessed track |
| `sparkline` | a filled line chart, newest on the right |
| `gauge` | a 270° ring with ticks, `value` 0..1, `label` in the middle |
| `badge` | a small lit tag (`PASS`, `3 NEW`) |
| `dot` | a status light; `pulsing` for "live" |
| `stat` | a tiny label over a big value |

Plus plain shapes: `rect` (with `chamfer` for the HUD's cut corners), `line`, `polyline`, `polygon`, `circle`, `ring` (arcs), `text`, `paragraph` (wrapped), `pixels` (pixel art), `image` (a PNG), `scanlines`. The full list with every field is in `reference/draw-commands.md`.

### The link budget

Every frame goes to the board over a serial link of about 90 KB/s.

- A full repaint must stay **under 45 KB**. Flat colour costs almost nothing; painted panels and gauges cost about 2 bytes a pixel; gradients over large areas, images and noise are expensive. A page of text, rows, a few badges and one gauge is about 20 KB.
- Animation must stay **under 30 KB/s**: animate something small (a dot, a sweep, a number), at **10 frames a second or less**. A clock needs one frame a second.
- Only animate when the request asks for motion. A page that does not change should print once and exit (with `interval`) or print only when something changes.

## Data

### Finding real data

1. Read "This machine" further down: which tools are installed and signed in.
2. Prefer what the user already has: CLIs they are signed in to (`gh`, `git`, `kubectl`, `docker`, `aws`), local files and commands (`df`, `uptime`, `/proc`, `sysctl`, `ps`), then public HTTP APIs that need no key.
3. **Try it before you use it.** Run the real command or request with `./try` and read the real output, so the parsing matches reality: `./try gh pr list --json number,title,statusCheckRollup --limit 3`, `./try curl -s 'https://api.open-meteo.com/v1/forecast?latitude=52.37&longitude=4.89&current=temperature_2m'`.
4. Keyless HTTP APIs that are reliable: Open-Meteo (weather, `api.open-meteo.com`), `ipapi.co/json` or `ipwho.is` (rough location from the IP), CoinGecko (`api.coingecko.com/api/v3/simple/price`), the Hacker News API (`hacker-news.firebaseio.com/v0`), GitHub's public API (60 requests an hour without a token; use `gh api` when gh is signed in), `worldtimeapi.org`, Frankfurter (`api.frankfurter.app`, exchange rates).
5. Never put a secret into the script. If a service needs a token, read it at run time from an environment variable or a file the user names, and show how to provide it when it is missing.

### When data is missing

The page must say clearly what is wrong and how to fix it, and never pretend: no sample data, no zeros that look real.

- Something the user can fix (gh not signed in, no repository, a missing token): draw a calm page with the header, a big dim word (`NOT SIGNED IN`, `NO REPO`) and one `small` line with the fix (`run gh auth login`). Or use `showError("gh is not signed in. Run gh auth login.")`, which shows Glance's error page with that sentence.
- A temporary failure (network down, a 500): keep showing the last good data from `state.save`, marked `UPDATED 12M AGO` in `warn`, or say `OFFLINE`.
- Wrap every command and request in `try`/`catch` with a timeout: `run(..., { timeout: 15000 })`, `fetch(url, { signal: AbortSignal.timeout(8000) })`, `urllib.request.urlopen(url, timeout=8)`. An exception must become a clear page, never a crash.

### How often

| Data | Refresh |
|---|---|
| a clock, a countdown, a timer | keep running, one frame a second (or a minute when only minutes show) |
| local system values | 5 to 15 s |
| CI, pull requests, issues, deploys | 60 to 120 s |
| weather, prices, news | 5 to 15 minutes |

Public APIs have rate limits: stay at or above these intervals and cache with `state.save` when in doubt.

## Touch

The page must be useful without touching it; touch adds detail or a choice.

- A tap anywhere refreshes a widget that exits (it is started again with the tap in `GLANCE_TOUCH`). For a page that exits, that is often all the touch you need.
- A long-running script gets taps on stdin: `onTouch(t => ...)` and `hit(t, x, y, w, h)` in the helper. Redraw at once after a tap, so the user sees it worked.
- Draw a `button` for anything that looks tappable, **at least 44 px tall**, and hit-test its full rectangle.
- Horizontal swipes change pages and never arrive. Vertical swipes (`type: "swipe"`, `direction: "up"`/`"down"`) can page through a list.
- Keep state between runs with `state.load(fallback)` and `state.save(value)` (which row is selected, which city is big).

## Look at it, then fix it

Run `./preview` after every change. It runs the widget exactly the way a board does, in all three themes, saves `previews/neon.png`, `previews/amber.png` and `previews/matrix.png` (at 2x), taps it once, and lists problems: crashes, a blank page, overlapping or clipped text, glyphs a font does not have, small touch targets, a repaint over budget.

**Open the pictures and look at them.** A clean report is not enough: check that the headline is the biggest thing, that nothing touches or overlaps, that rows line up, that the page is balanced and not crammed into a corner, and that it reads in all three themes. Fix and run `./preview` again until both the report and the pictures are right.

## When it cannot be done

If the request cannot be met with real data on this machine (it needs an account or device that is not there, or a service with no API), do not write a fake page. Write `manifest.json` with `"feasible": false` and a `reason` of one or two plain sentences that say what is missing and what would make it possible, and stop.

## What to hand in

In your folder:

1. The widget: `widget.ts` (or `widget.py`, `widget.sh`), with the `// glance:` header on its first line.
2. `manifest.json`:

```json
{
  "feasible": true,
  "name": "open-prs",
  "title": "PRs",
  "summary": "My open pull requests and whether their checks pass.",
  "data": ["gh pr list / gh search prs (GitHub CLI, signed in as the user)"],
  "refresh": "every 120 s",
  "touch": "tap to refresh",
  "notes": "Shows NOT SIGNED IN when gh has no login."
}
```

`name` becomes the file name (lowercase, dashes). `title` is at most 12 characters.

## Checklist

- [ ] First line `// glance: ...` with `title` and either `interval` or a long-running loop.
- [ ] `background` and `header` first; the headline is the biggest thing.
- [ ] Every value is real; failures and missing data show a clear, designed state.
- [ ] Nothing overlaps, nothing runs off the screen, nothing in the bottom 4 px or under the top-right marker.
- [ ] Theme roles, not hex. Fonts no smaller than `small` for anything that matters.
- [ ] Touch targets 44 px or taller; the page works without touch.
- [ ] `./preview` passes and you have looked at all three pictures.
- [ ] `manifest.json` written.
