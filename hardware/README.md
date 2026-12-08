# Printable cases for Glance

Cases for the ESP32-2432S024 (the 2.4" "Cheap Yellow Display") that
[Glance](../README.md) runs on. One family: every case holds the board the
same way, closes without screws, prints without supports and has its graphics
printed into the first layers of the front.

| | Case | What it is |
|---|---|---|
| [![Pod](cases/pod/img/hero.jpg)](cases/pod/) | **[Pod](cases/pod/)** | The plain one: a slim shell round the board, with docks that lean one or two pods back on a desk. |
| [![Link](cases/link/img/hero.jpg)](cases/link/) | **[Link](cases/link/)** | Frames that key together left-right and top-bottom into a row or a grid of 2 to 6 boards, on feet or on the wall. One frame for every position. |
| [![Terminal](cases/terminal/img/hero.jpg)](cases/terminal/) | **[Terminal](cases/terminal/)** | A small video terminal on a foot: deep head, the screen in a dark mask, slits in the top. For the agent cockpit. |
| [![Console](cases/console/img/hero.jpg)](cases/console/) | **[Console](cases/console/)** | A low control-desk wedge between two thick end cheeks, with write-on fields under the keys. For the key deck. |
| [![Radio](cases/radio/img/hero.jpg)](cases/radio/) | **[Radio](cases/radio/)** | A portable-radio block with a carrying bar, a real speaker behind the grille and room for a flat battery. For now playing. |

The pictures are renders, not photos.

## What has been tried, and what has not

- **Printed and fitted: the fit test only.** The owner printed the Pod's
  `fit-test` part on a Bambu X1C and put his board in it: "snug and great
  fit". That confirms the board's outline, its four holes and the 0.35 mm of
  air round it, by one print on one board. Every case uses exactly those
  numbers, from one shared table.
- **Not printed yet: every complete case.** No cover, latch, dock, key, foot,
  cheek or back plate has been printed. They are checked in CAD only (see
  below). Print a case's own `fit-test` first, then the cover, before you spend
  filament on the rest.
- **The cover changed after the fit test.** It now tilts in (two fixed tabs on
  the USB side, three sprung latches on the other sides) so that no latch sits
  over a connector, and it has an opening over the BOOT and RST buttons. The
  pins that go into the board's holes were shortened; they are in the same
  place and as thick as on the printed fit test.
- **The back of the board comes from a photo.** Where the connectors, the
  card slot and the buttons are was read from one photo taken at an angle:
  good to about 1.5 mm. Openings over them are that much larger.
- **The height of the display** (`stack`, PCB front to touch surface, 5.4 mm)
  is still an estimate. The fit test did not show a problem with it.

Each case's README lists what else is unverified for that case.

## Files

```
hardware/
  LICENSE              CC BY-NC 4.0 for everything in here
  cases/
    build.py           builds, checks and prepares pictures for the family
    common/
      glance_case.py   the board and everything that touches it
      checks.py        the CAD checks
      render.py        the pictures (Blender)
    pod/  link/  terminal/  console/  radio/
      <name>.py        the case's own shape
      print/           STL per colour, STEP and 3MF per part
      img/             renders
      README.md        parts, colours, print settings, assembly
  publish/             listing drafts for MakerWorld and Printables
```

Every case ships its source script, a STEP file and STL files, as the
originals to remix from:

- `print/<part>.<colour>.stl`: one file per colour, already turned the way it
  prints, lowest point at z = 0.
- `print/<part>.step`: the same part with every colour as its own solid.
- `print/<part>.3mf`: the same again as a plain 3MF, one object per colour
  with its colour set. It is **not** a Bambu Studio or OrcaSlicer project (no
  filament assignment, no plate, no print settings), and it has not been
  opened in either yet.

## How the family shares its parts

[`cases/common/glance_case.py`](cases/common/glance_case.py) holds the board
as one table of numbers (`Board`) and the things every case needs round it:

| Block | What it makes |
|---|---|
| `Seat` | The inside all cases share: bezel, walls round the PCB, 0.35 mm of air. |
| `pads_and_pins` | Four pads the PCB rests on and a pin into each mounting hole. |
| `light_bar`, `bar_slot` | The clear bar that brings the RGB LED to the front, and its slot. |
| `cover`, `latched`, `latch_windows` | The back that clicks in behind the board, and the windows it clicks into. |
| `lid_plate` | A second latched plate, for cases with a back of their own. |
| `usb_notch`, `usb_port`, `plug_opening` | Room for the USB-C plug and for the 4-pin plug below it. |
| `apply_inlays` | Flat graphics as separate solids in the first 0.6 mm, one per colour. |
| `fit_test`, `fit_frame` | The short one-colour test print. |
| `dovetail`, `key_sketch` | The one sliding joint: Link keys and feet, Terminal foot, Console cheeks. |
| `write` | STL, STEP and 3MF, turned the way they print. |

A case script draws only its own outside and calls these. A corrected
measurement in `Board` reaches every case at the next build. Another board is
another `Board`-like table (outline, holes, screen, LED, sensor, USB, what is
on the back); nothing has been designed for other boards.

## Building and checking

CAD needs [uv](https://docs.astral.sh/uv/) and nothing else installed:

```sh
# print files for every case (or name some: build.py link radio)
uv run --with build123d==0.14.0 python hardware/cases/build.py

# the same, plus the checks
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py --check
```

The checks, for every case:

| Check | How |
|---|---|
| Every part is one valid solid | OpenCascade. |
| Every part lies on the bed and fits 256 × 256 mm | Bounding box of the part as it prints. |
| No wall thinner than 1.2 mm | Rays through the mesh between opposite faces. The 0.6 mm inlays and 0.4 mm engraved lettering are left out on purpose. |
| No part overlaps another part or the board | Boolean intersection of every pair, with the board as PCB, display and a box per connector. |
| The covers hold | Moved 0.8 mm outwards, a cover must collide with its shell. |
| Latches and tabs miss every connector, the card slot and the buttons | Distance between their places along the edges. |
| Link: neighbours interlock in both directions; keys go in from behind only; feet are keyed | 0.8 mm moves that must collide. |
| Terminal: the foot is keyed under the head. Console: the cheeks come off downwards only | The same. |
| Radio: room for the speaker, the cell and a straight USB-C plug | The three as boxes that may touch nothing. |

All of them pass on the files in this folder. They say the model is consistent;
they do not say a latch is springy enough or a key slides. Only a print can.

## Pictures

`build.py --scenes DIR` writes each case assembled, with a description of its
views; [`cases/common/render.py`](cases/common/render.py) turns that into the
JPEGs in `img/` with Blender 5.2 (Cycles):

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py --no-write --scenes /tmp/scenes
blender -b -P hardware/cases/common/render.py -- /tmp/scenes SCREENS /tmp/pictures [case[:view] ...] [--gpu NAME]
```

`SCREENS` is a folder of 320 × 240 PNG screenshots of Glance pages, named as
the views ask for (`cockpit.png`, `deck.png`, `playing.png`, ...).

## Licence

The models, their scripts and what the scripts write (STL, STEP, 3MF), the
renders and the listing texts in this folder are
[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix them freely with credit, do not sell the files or prints. See
[LICENSE](LICENSE). The software elsewhere in the repository is MIT.
