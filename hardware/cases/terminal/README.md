# Glance Terminal

A small video terminal for the agent cockpit: a deep head that narrows to the
back, the screen set in a dark mask, slits in the top, on a foot that leans
it back 8°. It holds one ESP32-2432S024. Part of the
[case family](../../README.md).

![The terminal on its foot](img/hero.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Side](img/side.jpg) |
| ![Back](img/back.jpg) | ![Exploded](img/exploded.jpg) |

The pictures are renders.

**The fit-test part of the family was printed and fits** (the Pod's, on a
Bambu X1C with one board: "snug and great fit"; the Terminal holds the board
with the same numbers). **The Terminal itself has not been printed yet.**

It is 106 × 76 mm at the front and 54 mm deep; on its foot it stands 96 mm
high on a 78 × 68 mm base.

## Parts

Everything is in [`print/`](print/), already turned the way it prints.

| Part | Files | Colours | Size on the bed (mm) | Notes |
|---|---|---|---|---|
| Fit test | `fit-test.ivory.stl` | any one | 80 × 49 × 11 | The seat only, with this case's thicker front. Print this first. |
| Head | `terminal-head.{ivory,brown,green}.stl` | 3 | 106 × 76 × 54 | Front down. The colours are only in the first 0.6 mm. |
| Light bar | `terminal-lightbar.clear.stl` | clear | 5 × 16 × 7 | Solid. Longer than the other cases' bars: not interchangeable. |
| Cover | `terminal-cover.brown.stl` | 1 | 76 × 45 × 6 | Holds the board. Outside down. |
| Back | `terminal-back.brown.stl` | 1 | 83 × 55 × 2 | Closes the head. Outside down. |
| Foot | `terminal-foot.brown.stl` | 1 | 78 × 68 × 22 | As it stands. |

Roughly 120 g of filament at 15 % infill, most of it the head.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour; not a slicer project).

## Colours

An ivory head, a dark brown screen mask, back and foot, "GLANCE" in brown
with a green block cursor after it. Beige and brown are the point; any light
shell with a dark mask keeps the idea. The cursor is the one spot of colour:
green or amber.

## Printing (Bambu Studio or OrcaSlicer)

- Import the three `terminal-head.*.stl` together, answer *Yes* to "load
  these files as a single object with multiple parts", and give each part its
  filament. The colours change in the first three layers only.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support:
  the head narrows as it goes up, the slits and the USB opening bridge at most
  6 mm, the rail under the head has 45° flanks.
- PLA or PETG; PETG for the cover and the back if PLA latches break.
- The head prints front down, so the plate decides the look of the front.
- Light bar: 100 % infill.

## Putting it together

1. Take the microSD card out of the board if there is one.
2. Push the light bar into its slot from the inside of the head.
3. Lay the head front down and lower the board through the open back onto the
   four pins, screen down, USB-C towards the side with the opening.
4. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.
5. Cable, one of two ways:
   - a **straight USB-C plug** through the opening in the left side of the
     head, after the board is in;
   - an **angled plug** inside the head (there are 11 mm beside the board's
     edge; plug it in before step 3), with the cable leaving through the notch
     at the bottom of the back.
6. Press the back in until its four latches click (two in the top, two in the
   bottom of the head).
7. Slide the head onto the foot's rail from the front until it stops.

To take the back off, push a pin into the four small windows in the top and
underside of the head. The cover's latches are released from inside the head
with a small screwdriver. BOOT and RST are reachable with the back off,
through the opening at the cover's bottom edge.

## What is unverified

- **Nothing of the Terminal has been printed.**
- **The foot's rail.** A dovetail with 0.2 mm of clearance, 43 mm long. It
  may need sanding or a drop of glue; it is the same joint as the Link's keys
  and equally untested.
- **Balance.** The head leans back 8° over a 78 × 68 mm base. That is stable
  in CAD; whether it stays put when you tap the screen has not been tried.
- **Tapping through the mask.** The front is 3.4 mm thick here (2.0 on the
  Pod), so the screen sits deeper behind its window. Whether the keys at the
  edge of the screen are still comfortable to reach with a finger is untested.
- **The back's latches** are the cover's latches in a 2.2 mm wall.
- **The light bar** is longer here and may pass less light.
- **The cover**, the shortened pins, the button opening, the connector
  positions (from a photo, about ±1.5 mm) and the height of the display: as
  for the [Pod](../pod/README.md#what-is-unverified).

## Changing it

[`terminal.py`](terminal.py) has the head's sizes, the lean and the height of
the foot at the top; the board and everything that touches it are in
[`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py terminal
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py terminal --check
```

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, `print/*.step` and `print/*.stl`. See
[../../LICENSE](../../LICENSE).
