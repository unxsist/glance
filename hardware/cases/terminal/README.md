# Glance Terminal

A small video terminal for the agent cockpit: a deep head that narrows to the
back, the screen set in a dark mask, slits in the top, on a foot that leans
it back 8°. It holds one board. Part of the [case family](../../README.md).

It comes in two sizes, one for each board Glance runs on:

| Board | Print files | Pictures |
|---|---|---|
| 2.4" ESP32-2432S024 | [`print/`](print/) | [`img/`](img/) |
| 2.8" ESP32-2432S028 (micro-USB, or USB-C and micro-USB) | [`print/2.8in/`](print/2.8in/) | [`img/2.8in/`](img/2.8in/) |

![The 2.4" terminal on its foot](img/hero.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Side](img/side.jpg) |
| ![Back](img/back.jpg) | ![Exploded](img/exploded.jpg) |

![The 2.8" terminal on its foot](img/2.8in/hero.jpg)

| | 2.4" | 2.8" |
|---|---|---|
| Front of the head | 106 × 76 mm | 121 × 87 mm |
| Depth of the head | 54 mm | 62 mm |
| Height on its foot | 96 mm | 108 mm |
| Foot | 78 × 68 mm | 90 × 78 mm |

On the 2.8" board the RGB LED is on the back, so the 2.8" terminal has a light
pipe through the board's cover instead of the light bar through the front,
and the LED glows inside the head, out of the slits in the top.

## Parts

The same files in both folders, already turned the way they print.

| Part | Files | Colours | Size on the bed, 2.4" (mm) | Size on the bed, 2.8" (mm) | Notes |
|---|---|---|---|---|---|
| Fit test | `fit-test.ivory.stl` | any one | 80 × 49 × 11 | 92 × 56 × 10 | The seat only, with this case's thicker front. Print this first. |
| Head | `terminal-head.{ivory,brown,green}.stl` | 3 | 106 × 76 × 54 | 121 × 87 × 62 | Front down. The colours are only in the first 0.6 mm. |
| Light bar (2.4") or light pipe (2.8") | `terminal-lightbar.clear.stl` | clear | 5 × 16 × 7 | 8 × 8 × 5 | Solid. The 2.4" bar is longer than the other cases' bars: not interchangeable. |
| Cover | `terminal-cover.brown.stl` | 1 | 77 × 46 × 6 | 89 × 53 × 7 | Holds the board. Outside down. |
| Back | `terminal-back.brown.stl` | 1 | 83 × 56 × 2 | 96 × 65 × 2 | Closes the head. Outside down. |
| Foot | `terminal-foot.brown.stl` | 1 | 78 × 68 × 22 | 90 × 78 × 23 | As it stands. |

About 103 g of filament at 15 % infill (2.8": about 134 g), most of it the
head, plus about 3 g of purge for its colours.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour).

## Colours

An ivory head, a dark brown screen mask, back and foot, "GLANCE" in brown
with a green block cursor after it. Beige and brown are the point; any light
shell with a dark mask keeps the idea. The cursor is the one spot of colour:
green or amber.

## Printing (Bambu Studio or OrcaSlicer)

- **Bambu Studio project for the X1C with AMS:**
  [`bambu/terminal-2.4in-x1c.3mf`](bambu/terminal-2.4in-x1c.3mf) (2.4") and
  [`bambu/terminal-2.8in-x1c.3mf`](bambu/terminal-2.8in-x1c.3mf) (2.8").
  Four plates: the head in three colours, the cover, back and foot in brown,
  the light bar or light pipe in clear PETG, and the `fit-test` part. Load
  Bambu PLA Basic in Beige, Cocoa Brown and Bambu Green; the light bar or
  pipe wants Bambu PETG Translucent Clear. Textured PEI plate. See
  [Bambu Studio projects](../../README.md#bambu-studio-projects).
- Import the three `terminal-head.*.stl` together, answer *Yes* to "load
  these files as a single object with multiple parts", and give each part its
  filament. The colours change in the first three layers only.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support:
  the head narrows as it goes up, the slits bridge 2.2 mm, the flat roof of
  the USB opening bridges its width (14 mm on the 2.4", 25 mm on the 2.8"),
  and the rail under the head has 45° flanks.
- PLA or PETG; PETG for the cover and the back if PLA latches break.
- The head prints front down, so the plate decides the look of the front.
- Light bar or pipe: 100 % infill.

## Putting it together

1. Take the microSD card out of the board if there is one.
2. **2.4":** push the light bar into its slot from the inside of the head.
   **2.8":** push the light pipe through the round hole in the cover from the
   inside, until its flange lies flat on the cover.
3. Lay the head front down and lower the board through the open back onto the
   four pins, screen down, the USB socket(s) towards the side with the
   opening.
4. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.
5. Cable, one of two ways:
   - a **straight plug** through the opening in the left side of the head,
     after the board is in (on the 2.8" board into either socket);
   - an **angled plug** inside the head (there are 11 mm beside the board's
     edge, 12.5 mm in the 2.8"; plug it in before step 3), with the cable
     leaving through the notch at the bottom of the back.
6. Press the back in until its four latches click (two in the top, two in the
   bottom of the head).
7. Slide the head onto the foot's rail from the front until it stops.

To take the back off, push a pin into the four small windows in the top and
underside of the head. The cover's latches are released from inside the head
with a small screwdriver. BOOT and RST are reachable with the back off,
through the opening at the cover's bottom edge.

The front is 3.4 mm thick here (2.0 on the Pod), so the screen sits a little
deeper behind its window: that, and the mask round it, is the terminal look.

## Changing it

[`terminal.py`](terminal.py) has the head's sizes for each board (`SIZES`),
the lean and the height of the foot at the top; the boards and everything that
touches them are in [`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py terminal
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py terminal --check
```

Add `--board 2432s024` or `--board 2432s028` to build one size only.

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, the `.step` and the `.stl` files. See
[../../LICENSE](../../LICENSE).
