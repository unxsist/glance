# Glance Console

A low control-desk wedge for the key deck: the screen lies back at 28° like a
section of a mixing desk, between two thick end cheeks, with four write-on
fields under the four columns of keys. It holds one board. Part of the
[case family](../../README.md).

It comes in two sizes, one for each board Glance runs on:

| Board | Print files | Pictures |
|---|---|---|
| 2.4" ESP32-2432S024 | [`print/`](print/) | [`img/`](img/) |
| 2.8" ESP32-2432S028 (micro-USB, or USB-C and micro-USB) | [`print/2.8in/`](print/2.8in/) | [`img/2.8in/`](img/2.8in/) |

![The 2.4" console](img/hero.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Side](img/side.jpg) |
| ![Back](img/back.jpg) | ![Exploded](img/exploded.jpg) |

![The 2.8" console](img/2.8in/hero.jpg)

| | 2.4" | 2.8" |
|---|---|---|
| Width, cheeks included | 123 mm | 137 mm |
| Depth | 75 mm | 88 mm |
| Height at the back | 44 mm | 52 mm |

On the 2.8" board the RGB LED is on the back, so the 2.8" console has a light
pipe through the board's cover instead of the light bar through the panel,
and the LED glows under the wedge, on the desk.

## Parts

The same files in both folders, already turned the way they print.

| Part | Files | Colours | Size on the bed, 2.4" (mm) | Size on the bed, 2.8" (mm) | Notes |
|---|---|---|---|---|---|
| Fit test | `fit-test.black.stl` | any one | 80 × 49 × 10 | 92 × 56 × 9 | The seat only, with this case's front. Print this first. |
| Body | `console-body.{black,white,amber}.stl` | 3 | 107 × 71 × 42 | 119 × 85 × 50 | Panel down. The colours are only in the first 0.6 mm. |
| Light bar (2.4") or light pipe (2.8") | `console-lightbar.clear.stl` | clear | 5 × 16 × 6 | 8 × 8 × 5 | Solid. The 2.4" bar has its own length: not interchangeable with other cases' bars. |
| Cover | `console-cover.black.stl` | 1 | 77 × 46 × 6 | 89 × 53 × 7 | Holds the board. Outside down. |
| Cheeks | `console-cheek-left.wood.stl`, `console-cheek-right.wood.stl` | 1 | 46 × 75 × 10 each | 53 × 89 × 11 each | Outside down. Wood-filled PLA, or any colour. |

About 73 g of filament at 15 % infill (2.8": about 97 g), plus about 3 g of
purge for its colours.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour).

## Colours

A black panel, white write-on fields, lettering and level marks, the last two
level marks in amber, and cheeks in wood-filled PLA. The white fields take a
pencil or a paint marker: write what your four columns of keys do. Walnut or
any brown works for the cheeks if you have no wood filament; black makes it a
plain rack unit.

## Printing (Bambu Studio or OrcaSlicer)

- **Bambu Studio project for the X1C with AMS:**
  [`bambu/console-2.4in-x1c.3mf`](bambu/console-2.4in-x1c.3mf) (2.4") and
  [`bambu/console-2.8in-x1c.3mf`](bambu/console-2.8in-x1c.3mf) (2.8").
  Four plates: the body in three colours with the cover, the cheeks in wood,
  the light bar or light pipe in clear PETG, and the `fit-test` part. Load
  Bambu PLA Basic in Black, Jade White and Sunflower Yellow, and Bambu PLA
  Wood in Clay Brown; the light bar or pipe wants Bambu PETG Translucent
  Clear. Textured PEI plate. See
  [Bambu Studio projects](../../README.md#bambu-studio-projects).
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
- Light bar or pipe: 100 % infill.

## Putting it together

1. Take the microSD card out of the board if there is one.
2. **2.4":** push the light bar into its slot from the inside of the body.
   **2.8":** push the light pipe through the round hole in the cover from the
   inside, until its flange lies flat on the cover.
3. Lay the body panel down and lower the board onto the four pins, screen
   down, the USB socket(s) towards the side with the opening.
4. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.
5. Cable, one of two ways:
   - a **straight plug** through the opening in the left cheek, after the
     cheeks are on (on the 2.8" board into either socket);
   - an **angled plug** inside (there are 11.5 mm beside the board's edge, in
     both sizes; plug it in before step 3), with the cable leaving through the
     notch under the back wall.
6. Push each cheek onto its side of the body from below: two rails on the
   cheek slide into two sockets in the body until they stop. The rails run at
   right angles to the panel, not straight up, so the cheek moves up and
   forwards. The console stands on its cheeks; the body hangs 0.6 mm above
   the desk between them, so its weight keeps it down on the rails. A drop of
   glue fixes a cheek for good.

To open it, pull the cheeks off the way they went on and release the cover's
latches from underneath with a small screwdriver. BOOT and RST are reachable
from underneath with a paper clip, through the opening at the cover's bottom
edge, without taking anything apart.

For a smooth desk, put stick-on rubber feet under the cheeks.

## Changing it

[`console.py`](console.py) has the tilt, and the sizes of the wedge and the
cheeks for each board (`SIZES`), at the top; the write-on fields and the level
marks are in `graphics()`. The boards and everything that touches them are in
[`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py console
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py console --check
```

Add `--board 2432s024` or `--board 2432s028` to build one size only. The
sockets for the cheeks' rails are 0.2 mm larger than the rails on every side
(the `rail(...)` cuts in `console.py`); wood filament may want a little more.

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, the `.step` and the `.stl` files. See
[../../LICENSE](../../LICENSE).
