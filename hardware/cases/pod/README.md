# Glance Pod and dock

The plain case of the [family](../../README.md): a slim shell round the
ESP32-2432S024 with the graphics printed into its face, a clear bar that
carries the board's RGB LED to the front, a back that clicks in without
screws, and a dock that leans one or two pods back at 40°.

![One pod in its dock](img/hero.jpg)

![Two pods side by side](img/duo.jpg)

| | | |
|---|---|---|
| ![Front](img/front.jpg) | ![Back](img/back.jpg) | ![Exploded](img/exploded.jpg) |

The pictures are renders.

**The fit-test part was printed and fits** (Bambu X1C, one board: "snug and
great fit"). **The complete pod and its dock have not been printed yet.** The
cover and the latches are checked in CAD only, and both changed after that
fit test (see [what is unverified](#what-is-unverified)).

## Parts

Everything is in [`print/`](print/), already turned the way it prints.

| Part | Files | Colours | Size on the bed (mm) | Notes |
|---|---|---|---|---|
| Fit test | `fit-test.black.stl` | any one | 80 × 49 × 10 | The front of the face only, about 20 minutes. Print this first. |
| Face | `pod-face.{black,cyan,white,amber}.stl` | 4 | 80 × 49 × 16 | Front down. The colours are only in the first 0.6 mm. |
| Face, upside down | `pod-face-flipped.*.stl` | 4 | 80 × 49 × 16 | For the right-hand pod of a two-pod dock. |
| Light bar | `pod-lightbar.clear.stl` | clear | 5 × 16 × 6 | Clear or natural PETG or PLA, solid. |
| Cover | `pod-cover.black.stl` | 1 | 76 × 45 × 6 | Outside down. |
| Dock | `dock-1.black.stl` or `dock-2.black.stl` | 1 | 88 × 60 × 28 or 168 × 60 × 28 | As it stands. |
| Name plate | `name-*.{cyan,white}.stl` | 2 | 62 × 4 × 2 | Lettering down. Presses into the front of the dock. |

A pod without its dock is about 20 g of filament; the single dock is up to
90 g printed solid, far less with normal infill.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour; not a slicer project).

## Colours

As drawn: a black shell, cyan brackets and hairlines, white lettering, amber
marks at the light bar and the light sensor. That is the look of the Glance
app ("Instrument": blue-black, one cyan accent, hairlines) with amber as a
second accent. For one accent only, give the `amber` file the cyan or the
white filament. Any dark shell colour works; the inlays need contrast.

## Printing (Bambu Studio or OrcaSlicer)

- **Multi-colour parts:** import all STLs of one part in one go (select the
  four `pod-face.*.stl` together) and answer *Yes* to "load these files as a
  single object with multiple parts". Then give each part its filament in the
  object list. The file name says which.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support.
- PLA or PETG. The cover's latches are thin springs: PETG forgives more.
- The face prints front down, so the plate decides how the front looks:
  textured PEI gives a matte face, a smooth plate a glossy one.
- The colours change only in the first three layers of the face and of the
  name plates, so the purge tower stays small.
- Light bar: 100 % infill. Thinner layers make it a little clearer.
- The dock takes four 10 mm stick-on feet in the recesses underneath.

## Putting it together

1. Take the microSD card out of the board if there is one: the slot is covered
   once the board is in.
2. Push the light bar into its slot from the inside of the face (it only fits
   one way, and cannot fall out forwards). A drop of glue if it is loose.
3. Lay the face front down and lower the board onto the four pins, screen
   down, USB-C at the notch.
4. The cover tilts in. Hook its two fixed tabs into the windows on the USB
   side first, then swing the other side down until the three latches click
   (one in each long side, one in the short side opposite the USB socket).
5. Stand the pod in the dock. The USB cable leaves on the left.

To open it, push a pin into the window of the latch in the short side while
lifting that end of the cover, then the two in the long sides.

BOOT and RST stay reachable with a paper clip through the opening at the
cover's bottom edge.

In the two-pod dock the right pod stands upside down, so both cables leave
outwards: print `pod-face-flipped` for it and turn on **Upside down** for that
board in Glance (Boards tab).

## What is unverified

- **Everything but the fit test.** No cover, complete face, light bar, dock or
  name plate has been printed.
- **The cover.** The fit test predates it. It used to have four latches, placed
  before anyone knew where the connectors are; it now has three latches and
  two fixed tabs, clear of every connector by at least 0.8 mm in CAD. Whether the 1.6 mm
  beams spring far enough without breaking (about 1 % strain as drawn) is
  untested. Print the cover and the fit test together before the full face.
- **The pins.** They now stop 0.4 mm inside the PCB's holes instead of
  standing through; same place, same diameter as on the printed fit test.
- **The button opening.** BOOT and RST were placed from a photo of the back
  taken at an angle (about ±1.5 mm), so the cover has one opening over both
  that reaches 2.3 mm beyond the two button centres on every side.
- **The height of the display** (`stack`, 5.4 mm): an estimate. If the screen
  is pressed against the bezel, raise it; if it sits deep, lower it.
- **The dock.** How well a pod stays in it, and whether the name plates press
  in or need glue.
- **No power jumper in the two-pod dock.** Each pod has its own USB cable. The
  [Link](../link/) frames have a cable bay for chaining power.

## What the numbers are based on

The board's outline, hole positions, screen position and the places of the
USB-C socket, LED and light sensor were measured from a case known to fit this
board and checked against photos; the fit test then confirmed outline, holes
and fit on a real board.

| Number | Value | How sure |
|---|---|---|
| PCB outline | 74.3 × 43.0 × 1.6 mm | Confirmed by the printed fit test. |
| Mounting holes | 68.0 × 36.8 mm apart, Ø 3 | Confirmed by the printed fit test. |
| Air round the PCB (`Seat.fit`) | 0.35 mm | Confirmed: "snug". |
| Screen centre | 2.65 mm right of the PCB centre | Good. |
| RGB LED, light sensor | front, right edge, 12.6 mm above and 12.9 mm below centre | Good. |
| USB-C | left edge, 2.5 mm above centre | Good. |
| PCB front to touch surface (`stack`) | 5.4 mm | **Estimate** for the resistive board; 5.2 fits the capacitive one. |
| Tallest part on the back | 3.3 mm | From the known case (3.05 mm of room). |
| Connectors, card slot, BOOT and RST on the back | see `Board.back` | From one photo, about ±1.5 mm. |

## Changing it

The pod's own shape is [`pod.py`](pod.py); the board and everything that
touches it are in [`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py pod
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py pod --check
```

The name plates come from the `NAMES` list in `pod.py`: add your own text
there.

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, `print/*.step` and `print/*.stl`. See
[../../LICENSE](../../LICENSE).
