# Glance Console

A low control-desk wedge for the key deck: the screen lies back at 28° like a
section of a mixing desk, between two thick end cheeks, with four write-on
fields under the four columns of keys. It holds one ESP32-2432S024. Part of
the [case family](../../README.md).

![The console](img/hero.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Side](img/side.jpg) |
| ![Back](img/back.jpg) | ![Exploded](img/exploded.jpg) |

The pictures are renders.

**The fit-test part of the family was printed and fits** (the Pod's, on a
Bambu X1C with one board: "snug and great fit"; the Console holds the board
with the same numbers). **The Console itself has not been printed yet.**

It is 123 mm wide, 75 mm deep and 44 mm high at the back.

## Parts

Everything is in [`print/`](print/), already turned the way it prints.

| Part | Files | Colours | Size on the bed (mm) | Notes |
|---|---|---|---|---|
| Fit test | `fit-test.black.stl` | any one | 80 × 49 × 10 | The seat only, with this case's front. Print this first. |
| Body | `console-body.{black,white,amber}.stl` | 3 | 107 × 71 × 42 | Panel down. The colours are only in the first 0.6 mm. |
| Light bar | `console-lightbar.clear.stl` | clear | 5 × 16 × 6 | Solid. Its own length: not interchangeable with other cases' bars. |
| Cover | `console-cover.black.stl` | 1 | 76 × 45 × 6 | Holds the board. Outside down. |
| Cheeks | `console-cheek-left.wood.stl`, `console-cheek-right.wood.stl` | 1 | 46 × 75 × 10 each | Outside down. Wood-filled PLA, or any colour. |

Roughly 90 g of filament at 15 % infill.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour; not a slicer project).

## Colours

A black panel, white write-on fields, lettering and level marks, the last two
level marks in amber, and cheeks in wood-filled PLA. The white fields take a
pencil or a paint marker: write what your four columns of keys do. Walnut or
any brown works for the cheeks if you have no wood filament; black makes it a
plain rack unit.

## Printing (Bambu Studio or OrcaSlicer)

- Import the three `console-body.*.stl` together, answer *Yes* to "load these
  files as a single object with multiple parts", and give each part its
  filament. The colours change in the first three layers only.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support:
  the body is open underneath and prints panel down, its front and back walls
  lean at most 28° from upright, and the rails have 45° flanks.
- Wood-filled filament wants a 0.6 mm nozzle on many printers, or at least a
  hardened 0.4; the cheeks are simple enough for either.
- The body prints panel down, so the plate decides the look of the panel:
  textured PEI gives a matte desk surface.
- Light bar: 100 % infill.

## Putting it together

1. Take the microSD card out of the board if there is one.
2. Push the light bar into its slot from the inside of the body.
3. Lay the body panel down and lower the board onto the four pins, screen
   down, USB-C towards the side with the opening.
4. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.
5. Cable, one of two ways:
   - a **straight USB-C plug** through the opening in the left cheek, after
     the cheeks are on;
   - an **angled plug** inside (there are 11.5 mm beside the board's edge; plug
     it in before step 3), with the cable leaving through the notch under the
     back wall.
6. Push each cheek onto its side of the body from below: two rails on the
   cheek slide into two sockets in the body until they stop. The rails run at
   right angles to the panel, not straight up, so the cheek moves up and
   forwards. The console stands on its cheeks; the body hangs 0.6 mm above
   the desk between them, so its weight keeps it down on the rails.

To open it, pull the cheeks off the way they went on and release the cover's latches from
underneath with a small screwdriver. BOOT and RST are reachable from
underneath with a paper clip, through the opening at the cover's bottom edge,
without taking anything apart.

## What is unverified

- **Nothing of the Console has been printed.**
- **The cheeks' rails.** Dovetails with 0.2 mm of clearance, two per cheek,
  about 17 and 37 mm long. Whether both slide at once, and whether the cheeks stay on
  when you pick the console up, is untested: they are held by friction and
  come off the way they went on. A drop of glue settles it for good.
- **Wood-filled filament** shrinks and swells differently from plain PLA; the
  rails may need the 0.2 mm changed for it.
- **Writing on the white fields** depends on the filament and the plate.
- **Tapping at 28°.** The wedge is 75 mm deep and low, and stick-on feet are
  not drawn in; whether it slides on a smooth desk when tapped is untried.
- **The angled plug**: 11.5 mm of room, no plug tried.
- **The cover**, the shortened pins, the button opening, the connector
  positions (from a photo, about ±1.5 mm) and the height of the display: as
  for the [Pod](../pod/README.md#what-is-unverified).

## Changing it

[`console.py`](console.py) has the tilt, the sizes of the wedge and the cheeks
at the top; the write-on fields and the level marks are in `graphics()`. The
board and everything that touches it are in
[`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py console
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py console --check
```

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, `print/*.step` and `print/*.stl`. See
[../../LICENSE](../../LICENSE).
