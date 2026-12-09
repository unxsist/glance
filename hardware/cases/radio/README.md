# Glance Radio

A portable-radio block for the now-playing page: grille and screen side by
side under a carrying bar, a tuning scale above the screen. Behind the grille
there is a pocket for a small speaker on the board's speaker connector, and
behind the board room for a flat LiPo cell. It holds one board. Part of the
[case family](../../README.md).

It comes in two sizes, one for each board Glance runs on:

| Board | Print files | Pictures |
|---|---|---|
| 2.4" ESP32-2432S024 | [`print/`](print/) | [`img/`](img/) |
| 2.8" ESP32-2432S028 (micro-USB, or USB-C and micro-USB) | [`print/2.8in/`](print/2.8in/) | [`img/2.8in/`](img/2.8in/) |

![The 2.4" radio](img/hero.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Back](img/back.jpg) |
| ![Inside, back off](img/inside.jpg) | ![Exploded](img/exploded.jpg) |

The black block behind the grille is the speaker, the grey one in the
exploded view the cell.

![The 2.8" radio](img/2.8in/hero.jpg)

| | 2.4" | 2.8" |
|---|---|---|
| Width × height | 113 × 68 mm | 129 × 80 mm |
| Height with the carrying bar | 83 mm | 97 mm |
| Depth | 25.5 mm | 26.5 mm |

It stands on its bottom edge.

On the 2.8" board the RGB LED is on the back, so the 2.8" radio has a light
pipe through the board's cover instead of the light bar through the front,
and the LED shows as a pilot light through a small round window in the back.

## What goes inside

| | | Notes |
|---|---|---|
| Speaker | 30 × 20 mm, at most 7 mm thick, 8 Ω, with a 2-pin JST 1.25 plug | Sold as a "2030" cavity speaker, 1 to 2 W. It lies wide behind the grille, in both sizes. Optional. |
| Cell (2.4" only) | 603450 LiPo: 50 × 34 × 6 mm, 3.7 V, about 1000 mAh, with protection circuit and a 2-pin JST 1.25 plug | Optional. See the battery notes below. |
| USB plug | straight, up to 24 mm long from the board's edge | The cable bends inside and leaves through the back. On the 2.8" board, into either socket. |

The pocket for the cell is 53.5 × 35.5 mm between four corners, with 7.6 mm
between the back and the board's cover; a thinner or smaller cell wants a
piece of foam.

The 2.8" board has no battery connector, so the 2.8" radio runs from USB and
its cell pocket stays empty.

**Battery notes (2.4" board):**

- The board has a 2-pin connector with BAT printed next to it, nearer the
  USB corner; the speaker connector is nearer the middle of the bottom edge.
  Check the markings on your own board, and its documentation for whether
  it charges a cell.
- **Polarity.** Cells with a JST 1.25 plug come wired both ways round. Compare
  the plug with the + and − on the board before it goes in; the wrong way can
  destroy the board or the cell.
- Use a cell with a protection circuit, do not squeeze it into the pocket, and
  do not leave a home-built battery device charging unattended.

## Parts

The same files in both folders, already turned the way they print.

| Part | Files | Colours | Size on the bed, 2.4" (mm) | Size on the bed, 2.8" (mm) | Notes |
|---|---|---|---|---|---|
| Fit test | `fit-test.teal.stl` | any one | 80 × 49 × 10 | 92 × 56 × 8 | The seat only. Print this first. |
| Body | `radio-body.{teal,red,cream}.stl` | 3 | 113 × 83 × 26 | 129 × 97 × 27 | Front down. The colours are only in the first 0.6 mm. |
| Light bar (2.4") or light pipe (2.8") | `radio-lightbar.clear.stl` | clear | 5 × 16 × 6 | 8 × 8 × 5 | Solid. |
| Cover | `radio-cover.teal.stl` | 1 | 76 × 45 × 6 | 88 × 52 × 7 | Holds the board. Outside down. |
| Back | `radio-back.teal.stl` | 1 | 108 × 64 × 15 | 124 × 76 × 16 | Outside down. Carries the speaker's post and the cell's corners. |

Roughly 75 g of filament at 15 % infill (2.8": about 100 g).

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour).

## Colours

A teal body with a cream face plate; the tuning scale and "GLANCE" are the
body's teal showing through the cream, and the needle is red. Cream and one
strong body colour is the idea: orange, red or olive do as well as teal.

## Printing (Bambu Studio or OrcaSlicer)

- **Bambu Studio project for the X1C with AMS:**
  [`bambu/radio-2.4in-x1c.3mf`](bambu/radio-2.4in-x1c.3mf) (2.4") and
  [`bambu/radio-2.8in-x1c.3mf`](bambu/radio-2.8in-x1c.3mf) (2.8"). Three
  plates: the body in three colours with the back and the cover, the light
  bar or light pipe in clear PETG, and the `fit-test` part. Load Bambu PLA
  Basic in Turquoise, Beige and Red; the light bar or pipe wants Bambu PETG
  Translucent Clear. Textured PEI plate. See
  [Bambu Studio projects](../../README.md#bambu-studio-projects).
- Import the three `radio-body.*.stl` together, answer *Yes* to "load these
  files as a single object with multiple parts", and give each part its
  filament. The colours change in the first three layers only. The cream
  plate covers most of the front, so this is the case with the most purging.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support.
- PLA or PETG; PETG for the cover and the back if PLA latches break.
- The body prints front down, so the plate decides the look of the front.
- Light bar or pipe: 100 % infill.

## Putting it together

1. Take the microSD card out of the board if there is one.
2. **2.4":** push the light bar into its slot from the inside of the body.
   **2.8":** push the light pipe through the round hole in the cover from the
   inside, until its flange lies flat on the cover.
3. Lay the body front down. Lay the speaker between the two ribs behind the
   grille, cone towards the grille.
4. Lower the board onto the four pins, screen down, the USB socket(s) towards
   the grille.
5. Plug the speaker into the speaker connector at the board's bottom edge (and,
   on the 2.4" board, the cell into the battery connector, if you use one).
   The wall under the connectors is cut away for the plugs.
6. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.
7. Plug in the USB cable and lead it down behind the grille side.
8. Lay the cell on the cover if you use one, wires towards the bottom. Press
   the back in until its four latches click (two in the top, two in the
   bottom), with the cable in the notch at its bottom edge. The post on the
   back holds the speaker against the grille; its four corners hold the cell.

To take the back off, push a pin into the four small windows in the top and
bottom of the body. BOOT and RST are reachable with a paper clip through the
slot in the back, without opening anything.

The carrying bar is printed with the body and is there for the look.

Glance's firmware leaves the board's speaker output alone; the pocket is
there for firmware that drives it.

## Changing it

[`radio.py`](radio.py) has the speaker's and the cell's sizes at the top
(`SPEAKER`, `CELL`) and the sizes for each board (`SIZES`): change them for
the parts you have, and the checks tell you whether they still fit. The boards
and everything that touches them are in
[`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py radio
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py radio --check
```

Add `--board 2432s024` or `--board 2432s028` to build one size only.

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, the `.step` and the `.stl` files. See
[../../LICENSE](../../LICENSE).
