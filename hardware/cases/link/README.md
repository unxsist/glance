# Glance Link

Frames for a [wall of boards](../../../docs/wall.md): each link holds one
board, and loose bow-tie keys join it to its neighbours left-right and
top-bottom. A row of 2 to 6 stands on two pairs of feet; a row or a grid
hangs on the wall. One frame serves every position. Part of the
[case family](../../README.md).

It comes in two sizes, one for each board Glance runs on:

| Board | Print files | Pictures |
|---|---|---|
| 2.4" ESP32-2432S024 | [`print/`](print/) | [`img/`](img/) |
| 2.8" ESP32-2432S028 (micro-USB, or USB-C and micro-USB) | [`print/2.8in/`](print/2.8in/) | [`img/2.8in/`](img/2.8in/) |

A wall is all one size: links of the two sizes do not key together.

![Three 2.4" links in a row on their feet](img/hero.jpg)

| | |
|---|---|
| ![A row of three from the front](img/row-3x1.jpg) | ![A 2 × 2 grid on a wall](img/grid-2x2.jpg) |
| ![One link from the front](img/front.jpg) | ![The row from behind](img/back.jpg) |
| ![The cable bay](img/bay.jpg) | ![Exploded](img/exploded.jpg) |

![Three 2.8" links in a row on their feet](img/2.8in/hero.jpg)

On the 2.8" board the RGB LED is on the back, so a 2.8" link has a light pipe
through its cover instead of the light bar through the front, and the LED
glows behind the link.

## The numbers for the wall setup

Links touch, so the pitch of a wall is the size of one link.

| | 2.4": across (X) | 2.4": up (Y) | 2.8": across (X) | 2.8": up (Y) |
|---|---|---|---|---|
| Pitch: one link, centre to centre of neighbours | **93.2 mm** | **51.5 mm** | **104.9 mm** | **58.5 mm** |
| Spacing to give Glance | **20 mm** | **8 mm** | **16 mm** | **6.2 mm** |
| The same, exactly | 19.99 mm | 7.97 mm | 15.96 mm | 6.20 mm |
| Gap between the PCBs' edges | 18.9 mm | 8.5 mm | 18.9 mm | 8.5 mm |
| Gap between the pictures (lit glass to lit glass) | 44.2 mm | 14.8 mm | 47.3 mm | 15.3 mm |

```sh
glancectl wall set A B C              # or: A B C D --columns 2
glancectl wall spacing 20 8           # 2.4" links
glancectl wall spacing 16 6.2         # 2.8" links
```

Glance counts spacing from its own outline of the board, drawn at the 2.4"
board's size and pixel pitch, which is why the number to type is not the gap
between the PCBs. For 2.8" links, 16 × 6.2 puts the pictures 47.3 × 15.3 mm
apart on the wall canvas, as they are on the wall.

**Keep every link the same way up**, USB sockets on the left. The picture is
not in the middle of a link (the cable bay is on one side), so a link turned
upside down moves its picture by more than Glance's FLIP accounts for, and no
single spacing number is right any more.

The constant gap is the price of one part for every position: 18.9 mm across
is the cable bay plus two walls. The sockets are drawn for two to six links.

## Parts

The same files in both folders, already turned the way they print.

| Part | Files | Colours | Size on the bed, 2.4" (mm) | Size on the bed, 2.8" (mm) | How many |
|---|---|---|---|---|---|
| Fit test | `fit-test.black.stl` | any one | 93 × 52 × 10 | 105 × 59 × 8 | 1, first |
| Frame | `link-frame.{black,cyan,white}.stl` | 3 | 93 × 52 × 16 | 105 × 59 × 16 | 1 per board. Front down. |
| Light bar (2.4") or light pipe (2.8") | `link-lightbar.clear.stl` | clear | 5 × 16 × 6 | 8 × 8 × 5 | 1 per board. Solid. |
| Cover | `link-cover.black.stl` | 1 | 76 × 45 × 6 | 88 × 52 × 7 | 1 per board. Outside down. |
| Key | `link-key.black.stl` | 1 | 8 × 4 × 13 | 8 × 4 × 13 | 2 per joint. Standing. |
| Key, tighter and looser | `link-key-tight.black.stl`, `link-key-loose.black.stl` | 1 | | | Instead of the key, if it rattles or will not go in. |
| Foot | `link-foot.black.stl` | 1 | 61 × 24 × 10 | 61 × 24 × 10 | 4 for a row on a desk. On its side. |

Keys: a row of n links has n − 1 joints, so 2 (n − 1) keys. A grid of r rows
and c columns needs 2 (r (c − 1) + c (r − 1)): 8 for 2 × 2, 14 for 3 × 2.

A link with its cover is about 31 g of filament at 15 % infill, its share of
keys and feet included (2.8": about 37 g). A row of three comes to about 97 g
with the purge for its colours (2.8": about 114 g).

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour).

## Colours

A black frame, cyan hairlines with a scale along the bay, "GLANCE" in white:
the look of the app ("Instrument": blue-black, one cyan accent, hairlines).
The two cyan lines run off the edges on purpose, so they carry on from link to
link across a wall.

## Printing (Bambu Studio or OrcaSlicer)

- **Bambu Studio project for the X1C with AMS:**
  [`bambu/link-2.4in-x1c.3mf`](bambu/link-2.4in-x1c.3mf) (2.4") and
  [`bambu/link-2.8in-x1c.3mf`](bambu/link-2.8in-x1c.3mf) (2.8"). A row of
  three (frames in three colours, covers, keys and feet: one plate at 2.4",
  two at 2.8"), the light bars or light pipes in clear PETG, tighter and
  looser keys, and the `fit-test` part. Load Bambu PLA Basic in Black, Jade
  White and Turquoise; the light bars and pipes want Bambu PETG Translucent
  Clear. Textured PEI plate. See
  [Bambu Studio projects](../../README.md#bambu-studio-projects).
- Import the three `link-frame.*.stl` together, answer *Yes* to "load these
  files as a single object with multiple parts", and give each part its
  filament. The colours are in the first three layers only.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support.
- PLA or PETG; PETG for the covers if PLA latches break.
- Keys: print a handful at once, standing as they come, with a brim if they
  let go of the plate. They are drawn 0.2 mm smaller than their sockets on
  every side. `link-key-tight` is 0.08 mm larger all round, `link-key-loose`
  0.1 mm smaller.
- Light bar or pipe: 100 % infill.

## Putting one link together

1. Take the microSD card out of the board if there is one.
2. **2.4":** push the light bar into its slot from the inside of the frame.
   **2.8":** push the light pipe through the round hole in the cover from the
   inside, until its flange lies flat on the cover.
3. **Plug the cable in first if it has an angled plug** (see below), then lay
   the frame front down and lower the board onto the four pins with the plug
   going into the bay.
4. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.

To open a link, push a pin into the latch windows in its top, bottom and right
sides. In a wall those sides are against the neighbours, so take the link out
of the wall first.

## Cables

The 10.8 mm wide bay down the USB side of every link is where plugs and cables
live. It is open to the board where the USB sockets and the 4-pin connector
are. On the 2.8" board a cable goes into either socket: the micro-USB, or the
USB-C on the revision that has one.

- **An angled plug** (cable leaving up or down) fits in the bay if its head
  is no more than about 10.5 mm deep, measured from the board's edge
  outwards. This is what links in the middle of a row need.
- **A straight plug** leaves through a notch in the outer wall. That works for
  the leftmost link of a row only, since every other link has a neighbour
  there.
- The cable leaves the bay through a notch at its top or bottom. In a column
  the bays line up into one duct, so cables run hidden from link to link (past
  the hanging screws, which is tight). In a row each cable drops out under its
  own link.
- **A power jumper** between the 4-pin connectors (5 V, TX, RX, GND; JST 1.25)
  of neighbouring boards can run through the bays in the same way: hidden in a
  column, under the row from notch to notch (one pitch apart) in a row. A
  board fed that way has no USB data and talks to Glance over Wi-Fi.

## A row on a desk

Push two keys into each joint from behind until they stop against the front.
Slide a foot into each bottom socket of the first and of the last link, also
from behind. The row leans back 18° and the feet reach 45 mm behind it.

## On the wall

- **A screw per link.** Drive a screw with a head of at most 8 mm and a shank
  of at most 4 mm into the wall and leave about 3 mm between the wall and
  the underside of its head. Put the link over the screw with the head in the
  open lower half of the bay and let the link down: the head passes behind
  two rails until the shank rests against the bar across the top of the bay.
  Seen from the front, the screw sits 7.9 mm in from the link's left edge and
  about 9 mm below its top edge, in both sizes, so screws repeat at the pitch:
  every 93.2 mm across and 51.5 mm down (2.8": 104.9 and 58.5 mm).
- **Adhesive strips.** The back is flat: the rim of the frame lies against the
  wall and the cover sits 1.4 mm inside it. A foam strip on the cover has to
  bridge that 1.4 mm; a strip on the 3.7 mm wide rim does not.
- Key the links together flat on a table first (keys go in from behind and
  cannot fall out forwards; against a wall they cannot fall out at all), then
  hang the whole group.

## Changing it

[`link.py`](link.py) has the pitch of each size, the key clearance, the lean
and the tail of the feet at the top; the boards and everything that touches
them are in [`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py link
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py link --check
```

Add `--board 2432s024` or `--board 2432s028` to build one size only.

If you change the pitch, the spacing for Glance is:

- 2.4": the new pitch minus 73.21 × 43.53 mm;
- 2.8": (pitch − 57.6) × 0.85 − 24.25 across and (pitch − 43.2) × 0.85 − 6.81
  up, which turns the 2.8" picture gap into Glance's 2.4" outline.

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, the `.step` and the `.stl` files. See
[../../LICENSE](../../LICENSE).
