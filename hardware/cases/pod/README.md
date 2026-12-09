# Glance Pod and dock

The plain case of the [family](../../README.md): a slim shell round the board
with the graphics printed into its face, a clear part that carries the board's
RGB LED to the outside, a back that clicks in without screws, and a dock that
leans one or two pods back at 40°.

It comes in two sizes, one for each board Glance runs on:

| Board | Print files | Pictures |
|---|---|---|
| 2.4" ESP32-2432S024 | [`print/`](print/) | [`img/`](img/) |
| 2.8" ESP32-2432S028 (micro-USB, or USB-C and micro-USB) | [`print/2.8in/`](print/2.8in/) | [`img/2.8in/`](img/2.8in/) |

![One 2.4" pod in its dock](img/hero.jpg)

![Two 2.4" pods side by side](img/duo.jpg)

| | | |
|---|---|---|
| ![Front](img/front.jpg) | ![Back](img/back.jpg) | ![Exploded](img/exploded.jpg) |

The 2.8" pod:

| | |
|---|---|
| ![One 2.8" pod in its dock](img/2.8in/hero.jpg) | ![The 2.8" pod from behind, the LED glowing through the cover](img/2.8in/back.jpg) |

On the 2.8" board the RGB LED is on the back, so the 2.8" pod has a light
pipe through its cover instead of the light bar through the face, and the LED
glows on the pod's back. Its light sensor looks out through the upright slot
at the right end of the face, marked in amber.

## Parts

The same files in both folders, already turned the way they print.

| Part | Files | Colours | Size on the bed, 2.4" (mm) | Size on the bed, 2.8" (mm) | Notes |
|---|---|---|---|---|---|
| Fit test | `fit-test.black.stl` | any one | 80 × 49 × 10 | 92 × 56 × 8 | The front of the face only. Print this first. |
| Face | `pod-face.{black,cyan,white,amber}.stl` | 4 | 80 × 49 × 16 | 92 × 56 × 16 | Front down. The colours are only in the first 0.6 mm. |
| Face, upside down | `pod-face-flipped.*.stl` | 4 | 80 × 49 × 16 | 92 × 56 × 16 | For the right-hand pod of a two-pod dock. |
| Light bar (2.4") or light pipe (2.8") | `pod-lightbar.clear.stl` | clear | 5 × 16 × 6 | 8 × 8 × 5 | Clear or natural PETG or PLA, solid. |
| Cover | `pod-cover.black.stl` | 1 | 76 × 45 × 6 | 88 × 52 × 7 | Outside down. |
| Dock | `dock-1.black.stl` or `dock-2.black.stl` | 1 | 88 × 60 × 28 or 168 × 60 × 28 | 99 × 60 × 31 or 191 × 60 × 31 | As it stands. |
| Name plate | `name-*.{cyan,white}.stl` | 2 | 62 × 4 × 2 | 62 × 4 × 2 | Lettering down. Presses into the front of the dock. |

A pod without its dock is about 21 g of filament at 15 % infill (2.8": about
26 g); the single dock is about 34 g (2.8": about 41 g) and the wide dock
about 63 g (2.8": about 76 g). The colours add a few grams of purge.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour).

## Colours

As drawn: a black shell, cyan brackets and hairlines, white lettering, amber
marks beside the light bar and the light sensor. That is the look of the Glance app
("Instrument": blue-black, one cyan accent, hairlines) with amber as a second
accent. For one accent only, give the `amber` file the cyan or the white
filament. Any dark shell colour works; the inlays need contrast.

## Printing (Bambu Studio or OrcaSlicer)

- **Bambu Studio project for the X1C with AMS:**
  [`bambu/pod-2.4in-x1c.3mf`](bambu/pod-2.4in-x1c.3mf) (2.4") and
  [`bambu/pod-2.8in-x1c.3mf`](bambu/pod-2.8in-x1c.3mf) (2.8"). Four plates:
  one pod with its dock and name plate in four colours, the light bars or
  light pipes for two pods in clear PETG, two pods with the wide dock and two
  name plates, and the `fit-test` part. Load Bambu PLA Basic in Black, Jade
  White, Turquoise and Sunflower Yellow; the light bars and pipes want Bambu
  PETG Translucent Clear. Textured PEI plate. See
  [Bambu Studio projects](../../README.md#bambu-studio-projects).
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
- Light bar or pipe: 100 % infill. Thinner layers make it a little clearer.
- The dock takes four 10 mm stick-on feet in the recesses underneath.

## Putting it together

1. Take the microSD card out of the board if there is one: the slot is covered
   once the board is in.
2. **2.4":** push the light bar into its slot from the inside of the face (it
   only fits one way, and cannot fall out forwards). A drop of glue if it is
   loose.
   **2.8":** push the light pipe through the round hole in the cover from the
   inside, until its flange lies flat on the cover.
3. Lay the face front down and lower the board onto the four pins, screen
   down, the USB socket(s) at the notch.
4. The cover tilts in. Hook its two fixed tabs into the windows on the USB
   side first, then swing the other side down until the three latches click
   (one in each long side, one in the short side opposite the USB sockets).
5. Stand the pod in the dock. The USB cable leaves on the left; on the 2.8"
   board it goes into either socket.

To open it, push a pin into the window of the latch in the short side while
lifting that end of the cover, then the two in the long sides.

BOOT and RST are reachable with a paper clip through the opening at the
cover's bottom edge, with the pod out of its dock.

In the two-pod dock the right pod stands upside down, so both cables leave
outwards: print `pod-face-flipped` for it and turn on **Upside down** for that
board in Glance (Boards tab).

Each pod has its own USB cable. The [Link](../link/) frames have a cable bay
for chaining power from board to board.

## Changing it

The pod's own shape is [`pod.py`](pod.py), with what differs between the two
sizes in `LOOK` and `DOCK`; the boards and everything that touches them are in
[`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py pod
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py pod --check
```

Add `--board 2432s024` or `--board 2432s028` to build one size only.

If the screen sits too deep behind the bezel or presses against it, change
the board's `stack` (PCB front to touch surface) in `glance_case.py`. The name
plates come from the `NAMES` list in `pod.py`: add your own text there.

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, the `.step` and the `.stl` files. See
[../../LICENSE](../../LICENSE).
