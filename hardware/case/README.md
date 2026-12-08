# Glance pod and dock

A printable case for the ESP32-2432S024, drawn for Glance: a slim pod around
the board with the graphics printed into its face, a clear bar that carries the
board's RGB LED to the front, a back that clicks on without screws, and a dock
that leans one or two pods back at 40°.

![One pod in its dock](img/hero.jpg)

![Two pods side by side](img/duo.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Exploded](img/exploded.jpg) |

**Not printed or fitted yet.** The model is checked in CAD (every part is one
valid solid, nothing overlaps the board, the latches reach behind the rim), but
nobody has put a board in it. Print `fit-test` first: about 20 minutes and 6 g.

## Parts

Everything is in [`print/`](print/), already turned the way it prints.

| Part | Files | Colours | Notes |
|---|---|---|---|
| Fit test | `fit-test.black.stl` | any | The front of the face only. Print this first. |
| Face | `pod-face.{black,cyan,white,amber}.stl` | 4 | Front down. The colours are only in the first 0.6 mm. |
| Face, upside down | `pod-face-flipped.*.stl` | 4 | For the right-hand pod of a two-pod dock. |
| Light bar | `pod-lightbar.clear.stl` | clear | Clear or natural PETG or PLA, solid. |
| Cover | `pod-cover.black.stl` | 1 | Outside down. |
| Dock | `dock-1.black.stl` or `dock-2.black.stl` | 1 | As it stands. No support. |
| Name plate | `name-*.{cyan,white}.stl` | 2 | Lettering down. Presses into the front of the dock. |

Each part also comes as one `.step` with every colour as its own solid.

## Printing (Bambu Studio)

- **Multi-colour parts:** import all STLs of one part in one go (select the four
  `pod-face.*.stl` together) and answer *Yes* to "load these files as a single
  object with multiple parts". Then give each part its filament in the object
  list. The file name says which.
- 0.4 mm nozzle, 0.2 mm layers, nothing special. No part needs support.
- The face prints front down, so the plate decides how the front looks:
  textured PEI gives a matte face, a smooth plate a glossy one.
- The colours change only in the first three layers of the face and of the name
  plates, so the purge tower stays small.
- Light bar: 100 % infill. Thinner layers make it a little clearer.
- The dock takes four 10 mm stick-on feet in the recesses underneath.

## Putting it together

1. Push the light bar into its slot from the inside of the face (it only fits
   one way, and cannot fall out forwards). A drop of glue if it is loose.
2. Lay the face front down and lower the board onto the four pins, screen down,
   USB-C at the notch.
3. Press the cover on until the four latches click. To open it again, push a
   pin into the small windows in the long sides while lifting the cover at the
   USB notch.
4. Stand the pod in the dock. The USB cable leaves on the left.

In the two-pod dock the right pod stands upside down, so both cables leave
outwards: print `pod-face-flipped` for it and turn on **Upside down** for that
board in Glance (Boards tab).

## What the numbers are based on

No calipers were used. The board's outline, hole positions, screen position and
the places of the USB-C socket, LED and light sensor were measured from a case
known to fit this board, and checked against two photos of the board.

| Number | Value | How sure |
|---|---|---|
| PCB outline | 74.3 × 43.0 × 1.6 mm | Good: the known case has a 75.0 × 43.6 cavity. |
| Mounting holes | 68.0 × 36.8 mm apart, Ø 3 | Good. |
| Screen centre | 2.65 mm right of the PCB centre | Good. |
| RGB LED, light sensor | front, right edge, 12.6 mm above and 12.9 mm below centre | Good. |
| USB-C | left edge, 2.5 mm above centre | Good. |
| PCB front to touch surface (`stack`) | 5.4 mm | **Guess** for the resistive board; 5.2 fits the capacitive one. |
| Tallest part on the back | 3.3 mm | From the known case (3.05 mm of room). |
| BOOT and RST buttons | none in the cover | Positions not confirmed; see `Board.buttons`. |

If the fit test shows the screen pressed against the bezel, raise `stack`; if it
sits deep behind it, lower it. If the board is tight or loose in the frame,
change `Pod.fit` (0.35 mm of air all round).

## Changing it

The whole case is one script, [`case.py`](case.py), with the board and the case
as two tables of numbers at the top.

```sh
uv run --with build123d==0.14.0 python hardware/case/case.py hardware/case/print
```

The name plates are made in `main()`: add your own text to the list there.
`tools/render.py` makes the pictures with Blender from the same output.
