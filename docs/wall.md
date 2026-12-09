# A wall of boards

Two to four boards can act as one installation, a **wall**. A wall page is drawn once, across all the boards, with what lies behind the bezels counted in, so a line that leaves one board comes back on the next one where it physically should. The boards also work together on agent work: a session opens next to the list, a permission request takes a free board, the wall lights up when an agent needs you.

<img src="img/wall/clock.png" alt="Three boards in a row showing one clock: hours, minutes and seconds, with a seconds rail running across all three" width="880">

## Setting one up

With the boards on the desk in front of you:

```sh
glancectl wall arrange            # every board shows TAP
```

Tap the boards from left to right (top row first; add `--columns 2` for two rows). Each shows its number and place as you go; tap one again to undo. A board that sits upside down (USB socket on the right) gets **FLIP** before you tap it; the board turns its picture and the wall knows its margins are swapped. **DONE** ends early. When the last board is tapped the wall is saved and shows a test card:

<img src="img/wall/align-2x2.png" alt="Four boards, the top right one upside down, showing a test card of diagonal lines and a circle that cross the bezels" width="640">

Tap **−** and **+** until the diagonal lines run straight across the bezels. That is the spacing in millimetres between neighbouring boards' edges (0 is touching; negative means overlapping, as with boards tucked behind each other). **DONE** goes to the first wall page.

`glancectl wall identify` shows every board's name and place, big, for a few seconds.

The [desktop app](desktop-app.md)'s **Wall** view does all of this with buttons: **Arrange by tapping** or **Use this order**, **Identify**, the spacing slider with the **Test card**, the wall pages, and which boards are turned or pinned.

Without touching the boards:

```sh
glancectl wall set Desk Side Shelf            # one row, left to right (names or ids)
glancectl wall set A B C D --columns 2        # two rows of two
glancectl wall spacing 1.5                    # mm between boards' edges (X [Y])
glancectl wall pin Shelf                      # Shelf keeps its own pages (a deck, say)
glancectl wall pages split,wall-clock,wall-media
glancectl wall sync aligned                   # or barrier (below)
glancectl wall                                # what it is and how it runs
glancectl wall off                            # every board on its own again
```

### In the config

`config.json` keeps it under `wall`:

```json
"wall": {
  "rows": [["240ac4aaaaaa", "240ac4bbbbbb"], ["240ac4cccccc", null]],
  "spacing": { "x": 0, "y": 0 },
  "pages": ["split", "wall-clock", "wall-pulse", "wall-matrix", "wall-media"],
  "pinned": [],
  "together": { "companion": true, "prompts": true, "alert": true },
  "sync": "aligned"
}
```

`rows` go from the top, boards from the left; `null` is an empty place. Which way up a board is comes from its own `flipped` setting. Boards can only be turned over (0 or 180 degrees): the firmware rotates by 180 only and every page is landscape, so portrait boards would show the split pages on their side. Portrait was left out.

### Geometry

A board outline is 73 x 43.5 mm with 48.96 x 36.72 mm of glass, not centred: 13.1 mm of board on the USB side, 11.2 mm on the other. On the wall canvas a pixel is 0.153 mm, so two touching boards have a 159 px gap between their pictures (24.3 mm). A row of three is a 1277 x 240 canvas. Turning a board over swaps its left and right (and top and bottom) margins, which moves its picture 12.5 px; the geometry does this, which is why the wall is described by edge spacing and not by gaps between pictures.

## Pages

The wall has its own deck. `split` gives each board its own pages as usual (the default at start). The others span the wall:

| Page | What it is |
|---|---|
| `wall-clock` | Hours, minutes, seconds on the first three boards in big digits, a rail of 60 seconds running across all of them; a fourth board shows agents, date and facts |
| `wall-pulse` | The pulse monitor as one long strip: ECG (token throughput), CPU and network lanes run across every board |
| `wall-matrix` | Digital rain over the whole wall; the "needs you" message reads across the boards' glass, skipping the bezels |
| `wall-media` | Pictures, GIFs and videos from the media folder cropped to the wall's shape, scanning in from the top; travels as JPEG |
| `wall-video` | Appears while something plays across the wall (`glancectl --board wall play`) |
| `wall-align` | The spacing test card |

<img src="img/wall/pulse.gif" alt="The pulse monitor running across three boards" width="880">

<img src="img/wall/video-testcard.png" alt="A test video across three boards: the diagonal bar continues at the same slope across both bezels" width="880">

Video: `glancectl --board wall play movie.mp4 --fill` asks the wall for its size, scales frames to the whole canvas and sends them once; each board gets its part. The wall reports `linkFPS` as the slowest board's.

## Touch

- On a spanning page a touch on any board goes to the wall page, in wall coordinates. A horizontal swipe on any board is a swipe of the whole wall: next or previous wall page, going round at the ends. Vertical swipes and taps belong to the page (media: tap for the next picture).
- On `split`, each board swipes through its own pages; a swipe past a board's first or last page moves the whole wall to its next (or previous) wall page. So from anywhere, a few swipes reach the wall pages, and swiping on from the last wall page gets back to `split`.
- `glancectl wall page wall-clock|next|prev|split`, the studio and a deck key with target `wall` change what the whole wall shows.
- `glancectl --board wall tap X Y` taps at a point of the wall canvas; `--board wall swipe left` swipes it. Taps through the API on a wall board take the same path as a finger's.

## Boards working together

- **Companion.** Tapping a session on a board's cockpit list opens its detail on the nearest free neighbour that has the cockpit page; the list stays where it is. Going back (or the list board leaving) returns the neighbour to what it showed. A board that only resyncs for a moment after a missed reply (back within 5 seconds) keeps what it was lent for, and can take a session or a request meanwhile. Swiping the neighbour elsewhere keeps your choice.
- **A request takes a free board.** When a new permission request or question arrives, it opens on a board nobody has touched for 15 seconds, not pinned and not already lent out: the neighbour of the board touched last, else the far end of the wall. With none free just then, it takes the next board that frees up while it waits. One board shows requests at a time; answered, it shows the next waiting one or goes back. In span mode the wall closes up over the others.
- **The wall reacts.** A warning-coloured light runs along the top and bottom edges of every board outward from the board with the request, twice, in 1.6 s. It was chosen over flashing whole screens because it costs a few KB on each link.
- **Pinned boards** keep their own pages: they never span, are never lent out.
- **Boards come and go.** A board unplugged, pinned or lent out leaves a hole; the pages lay themselves out over the boards that remain. With fewer than two, the wall shows `split` and goes back to its page when a second board returns.

<img src="img/wall/prompt-2x2.png" alt="Four boards: three show the pulse wall page, the fourth shows a permission request" width="640">

Without a wall nothing of this happens: a single board, or boards that are not in a wall, behave exactly as before.

**Who can answer.** A request that moves goes to any board in the wall, wireless boards included, and in span mode a touch on one board can land on a request drawn across another. Every board in a wall can therefore answer every request, so only put boards in a wall that you would trust with ALLOW. To keep requests on one board, set `"together": {"prompts": false}` and give that board the cockpit page. A board's touches take the same path whether they come from a finger, the studio or the API. A wireless board must still prove its id in the handshake (see [wireless.md](wireless.md)).

## Rendering, cutting, keeping in step

Each render tick the wall draws its current page once on the wall canvas and cuts it into the boards' 320 x 240 parts (photo regions are carried over, so pictures still travel as JPEG). The parts go into each board's normal frame slot; each board's link then sends only what changed on that board.

Each board has its own link and acknowledges frames at its own pace. **Step-keeping (barrier):** the wall renders frame N+1 only when every board has drawn frame N (its ACK came, or its part did not change, or its link found nothing to send). No board is ever more than one wall frame ahead, and the wall runs at the pace of its slowest link. A board that does not answer within a second is left behind for that frame. **Aligned** (the default) also hands each faster board its part later by how much sooner it usually finishes (measured per board, up to 250 ms), so all boards finish drawing at about the same moment.

Measured on three virtual boards paced like real links (release build, `GLANCE_VIRTUAL_BAUD=921600,2000000,2000000`: one board at the base rate, two at 2 Mbaud), `wall-matrix`, skew between the first and last board finishing one frame:

| Mode | Median | 95th percentile | Max | Wall fps |
|---|---|---|---|---|
| barrier | 9.3 ms | 19.2 ms | 26.1 ms | 8.9 |
| aligned | 7.5 ms | 15.1 ms | 20.4 ms | 8.9 |

Across 125 frames no board was ever more than one wall frame apart, with no stragglers. Video across three boards at 921600 baud each: 14 frames/s sent, skew median 12 ms. A 60 Hz panel draws a frame in 17 ms, so a median under 10 ms is inside one refresh. `glancectl wall` prints these numbers live.

Link cost per board (`glance-sim wall cost all`, three boards, 921600 baud; budget 45 KB a repaint, 30 KB/s animating):

| Page | Repaint per board | Steady per board |
|---|---|---|
| wall-clock | 8 to 13 KB | 0.2 to 2.8 KB/s |
| wall-pulse | 10 to 14 KB | 1.6 KB/s |
| wall-matrix | 11 KB | 10 to 14 KB/s |
| wall-media | 4 to 12 KB with JPEG (48 to 66 KB exact) | 0 between pictures |
| wall-align | 21 to 24 KB | 0 |

## Trying it without boards

```sh
glanced demo --wall                          # three virtual boards as a wall, paced like serial links
glanced demo --wall --boards 4               # two rows of two
GLANCE_VIRTUAL_BAUD=921600,2000000 glanced run --virtual 3 --config /tmp/w/config.json --control-config /tmp/w/control.json
glance-sim wall render all --boards 3 --out /tmp/wall --scale 2          # every wall page as one image, in bezels
glance-sim wall render wall-clock --boards 4 --columns 2 --flip 2 --missing 3
glance-sim wall frames wall-pulse --fps 10 --seconds 3 --out /tmp/pulse  # frame sequence
glance-sim wall cost all                     # per-board link cost, in step
```

`GLANCE_VIRTUAL_BAUD` (a rate, or a comma list in the order the virtual boards were made) slows virtual boards to a serial line's speed; `GlanceEngine.Options.virtualLineRate` does the same in code.

## API

| Call | What it does |
|---|---|
| `GET /v1/wall` | `{"wall": {...}, "pages": [...]}`: mode (`split`, `span`, `arranging`, `identifying`), page, pages, canvas size, columns, rows, gap (px), every board with column, row, flipped, pinned, live, role (`wall`, `own`, `pinned`, `companion`, `prompt`, `missing`), page, rect and outline on the canvas; settings; sync stats (`fps`, `skewMedianMs`, `skew95Ms`, `skewMaxMs`, `framesApart`, `latencyMs`, `stragglers`) |
| `PUT /v1/wall` | `{"rows": [[...]]}` or `{"boards": [...], "columns": N}` plus settings |
| `PATCH /v1/wall` | `spacing`, `pages`, `pinned`, `together`, `sync` |
| `DELETE /v1/wall` | no wall |
| `POST /v1/wall/arrange`, `DELETE /v1/wall/arrange` | arrange by touch `{boards?, columns?}`; stop |
| `POST /v1/wall/identify` | `{seconds?}` |
| `POST /v1/wall/page` | `{"page": id or next, prev, split}` |
| `GET /v1/wall/screenshot` | PNG of the whole wall, `?scale=1..4&bezels=0|1&from=board` |
| `/v1/boards/wall/...` | `video/frame`, `video` (GET: `width`, `height`, `linkFPS`), `screenshot`, `page`, `touch` |

The studio's state carries the same `wall` object; the studio lays boards out in their rows and columns, turned-over boards turned.

In Swift (`GlanceRuntime`, for the apps): `engine.wall: WallSnapshot?`, `engine.wallPages`, `setWall(_:)`, `updateWall { $0.spacingX = 1 }`, `showWallPage(_:)`, `arrangeWall(boards:columns:)`, `cancelArranging()`, `identifyBoards(seconds:)`, `wallPicture(scale:bezels:fromBoards:)`, `showWallVideoFrame(_:)`, `wallVideoStatus()`, `stopWallVideo()`. Observe `.boards` for changes.

## Code

- `GlanceCore/UI/Wall/`: `WallGeometry` (outline, layout, canvas, cut, touch mapping), `WallScreen`, `WallPicture` (the wall in bezels).
- `GlanceScreens/Wall/`: the wall pages and `WallCatalog`.
- `GlanceRuntime/Wall/`: `WallSettings` (config), `WallSync` (step-keeping), `WallState`, `Engine+Wall` (deck, rendering, touch), `Engine+WallTogether` (companion, prompts, arranging, video, snapshot), `WallRoutes` (API).
- `GlanceProtocol/PacedTransport`: a line's speed on a virtual board.
