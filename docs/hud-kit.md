# HUD kit

Every Glance screen is built from `HUD` (in `app/Sources/GlanceCore/UI/`). The chrome is painted art: machined gunmetal frames with chamfered corners and inset light lines, glyph icons, and holographic agent portraits. All of it is greyscale and is re-coloured at draw time through a luminance ramp, so the three themes re-skin every frame, icon and face while keeping the painted shading.

Use the kit and you inherit the look. Do not draw chrome yourself, and do not hard-code colours: pass a `HUD.Tone` and the theme does the rest.

![Kit pages, Neon](img/kit-neon.png)

<details><summary>Amber and Matrix</summary>

![Kit pages, Amber](img/kit-amber.png)
![Kit pages, Matrix](img/kit-matrix.png)

</details>

Render these yourself: `glance-sim sheet --prefix kit --theme amber --scale 2 --out /tmp/kit.png`, or one page with `glance-sim render kit-rows --scale 3`. The gallery pages are `kit` (basics), `kit-rows`, `kit-sheet`, `kit-icons`, `kit-avatars`, `kit-brand` and `kit-cockpit` (an example page built only from the kit).

## Functions

All take `(canvas, context, ...)`, draw inside the rect they are given and read colours from `context.theme`. Each falls back to code-drawn chrome when its image is missing.

Screens and frames

| Function | What it draws |
|---|---|
| `background` | Flat dark fill plus the painted backplate's corner brackets. Call first. |
| `header(title:trailing:)` | 22 px title strip; returns the area below it. |
| `footer(hint:trailing:)` | 16 px hint strip at the bottom; returns the area above it. |
| `panel(rect, title:tone:highlighted:)` | Content panel; `highlighted` lights it, highlighted with `.warn`/`.danger` adds hazard marks. Returns the content rect. |
| `sheet(rect, title:tone:dim:)` | Modal sheet over a dimmed screen. Returns the content rect. |
| `backplate(idle:tone:)` | Full-screen frame for boot and idle pages. |
| `frame(name, rect, tone:)` | Any 9-slice frame by image name; returns its content rect, or nil if the art is missing. |

Controls and rows

| Function | What it draws |
|---|---|
| `button(rect, label:tone:pressed:enabled:)` | Touch key, 44 px tall or more; `pressed` lights the face. |
| `tabs(rect, labels:selected:tone:)` | Segmented control; returns each segment's rect for hit-testing. |
| `row(rect, title:subtitle:leading:trailing:tone:highlighted:)` | List row (`HUD.rowHeight` = 44) with `.icon(name)` or `.avatar(id)` at the left and a value at the right. |
| `toast(rect, text:icon:tone:)` | Banner with an icon well, about 30 to 36 px tall. |
| `badge(at:text:tone:)` | Small lit tag; returns its width. |
| `dot(center:tone:pulsing:)` | Status light. |
| `attentionMarker(count:)` | The "agents need you" chip the deck draws on every page. |

Data

| Function | What it draws |
|---|---|
| `bar(rect, value:tone:segments:)` | Segmented bar; 10 px or taller gets the painted recessed track. |
| `sparkline(rect, values:tone:maxValue:)` | Filled line chart, newest on the right. |
| `gauge(center:radius:value:tone:thickness:)` | 270 degree ring with a painted tick bezel. |
| `stat(at:label:value:tone:)` | Small label over a value. |
| `readout(at:value:unit:label:tone:size:align:)` | Big numeral (`.small` 24, `.medium` 36, `.large` 56, `.huge` 80 px) with unit and caption. `.large`/`.huge` faces have digits and `:.%$-+/` only. |

Art

| Function | What it draws |
|---|---|
| `icon(name, at:/center:, size:tone:)` | Glyph icon, 24 or 16 px. Names in `HUD.iconNames`. |
| `avatar(id:, rect, tone:)` | Agent portrait in a round bezel; the same id always gets the same face (`avatarIndex(for:)`) and tone (`avatarTone(for:)`). Best at 48 or 96 px. |
| `wordmark(rect, tone:)`, `emblem(rect, tone:)` | GLANCE logo and the eye emblem, fitted into the rect. |
| `art(context, name)`, `slice(context, name)`, `ramp(tone, theme)` | Lower level: an image or nil, its 9-slice metadata, the ramp for a tone. |

Icons: agent states `running idle needs-you done failed retrying`; tools `shell edit read search web think task`; actions `allow deny stop send launch back more`; system `cpu memory network disk clock usb bolt cost`; extras `agent settings lock bell temperature battery link sparkle`.

Colourising, in `Graphics/Colorize.swift`: `Ramp` maps luminance to colour (`Ramp.neon(color, theme:)` for chrome and portraits, `Ramp.glyph(color, theme:)` for icons); `Bitmap.colorized(_:)`; `Canvas.draw(_:at:ramp:)`, `Canvas.draw(_:in:ramp:)` and `Canvas.drawNineSlice(_:in:insets:insetsX:ramp:)`. Derived bitmaps (re-coloured, scaled, 9-sliced) are cached in `ArtCache.shared`, so chrome drawn every frame costs one blit.

## Budget

A full repaint goes over a ~90 KB/s link as RGB565 PackBits. Keep a screen under about 45 KB: `glance-sim cost [id]` prints the estimate. Flat dark areas cost almost nothing; painted art costs roughly 2 bytes per pixel. A 48 px avatar is about 3 KB, so a page with three rows of avatars, a gauge and two buttons lands near 42 KB. Prefer icons over avatars in dense lists, and redraw only what changed for live data.

## Art pipeline

All non-text art is generated with GPT image through Codex `$imagegen`.

- `art/jobs/_style.txt` is the style bible, sent with every job; `_frame_rules.txt` is added to 9-slice jobs. Prompts are `art/jobs/<job>.prompt` (items are lines like `3. name.png (1536x512): ...`), optional `<job>.refs` lists reference images copied into the job folder.
- `art/tools/jobs.sh <job> ...` runs jobs, at most 4 at a time, into `art/inbox/<job>/` (git-ignored) and relaunches a job that stops early; prompts skip files that already exist.
- `art/assets.json` picks which raw files are kept (`import`, copied to `art/src/`) and how each becomes runtime assets (`assets`: 9-slice frames with corner insets and content padding, trimmed images, icon sheets cut by grid, the bezel, the hero, the icns).
- `uv run --with pillow python scripts/build-assets.py [--import] [filter ...]` writes `app/Assets/img/*.qoi` plus `img/art.json` (9-slice metadata), `app/Support/Glance.icns`, `app/Support/bezel.png` + `bezel.json` and `docs/img/hero.png`. Previews of every output land in `art/work/preview/` (git-ignored).
- Mockups that set the direction are in `art/mockups/` (B, machined holo-hardware, was chosen; C's portraits and corner brackets were folded in).

To add an icon: add it to a sheet prompt (or a new sheet), run the job, add its name to the sheet's `names` in `art/assets.json` and to `HUD.iconNames`, rebuild, and look at `kit-icons` in all three themes.
