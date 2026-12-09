# Printable cases for Glance

Cases for both boards [Glance](../README.md) runs on: the ESP32-2432S024
(2.4") and the ESP32-2432S028 (2.8", the "Cheap Yellow Display", in its
micro-USB and its USB-C revision). One family of five, and every case comes in
both sizes. Every case holds the board the same way, closes without screws,
prints without supports and has its graphics printed into the first layers of
the front.

![The five cases, each in both sizes](img/family.jpg)

| | Case | What it is |
|---|---|---|
| [![Pod](cases/pod/img/hero.jpg)](cases/pod/) | **[Pod](cases/pod/)** | The plain one: a slim shell round the board, with docks that lean one or two pods back on a desk. |
| [![Link](cases/link/img/hero.jpg)](cases/link/) | **[Link](cases/link/)** | Frames that key together left-right and top-bottom into a row or a grid of 2 to 6 boards, on feet or on the wall. One frame for every position. |
| [![Terminal](cases/terminal/img/hero.jpg)](cases/terminal/) | **[Terminal](cases/terminal/)** | A small video terminal on a foot: deep head, the screen in a dark mask, slits in the top. For the agent cockpit. |
| [![Console](cases/console/img/hero.jpg)](cases/console/) | **[Console](cases/console/)** | A low control-desk wedge between two thick end cheeks, with write-on fields under the keys. For the key deck. |
| [![Radio](cases/radio/img/hero.jpg)](cases/radio/) | **[Radio](cases/radio/)** | A portable-radio block with a carrying bar, a real speaker behind the grille and room for a flat battery. For now playing. |

## Which board, which files

| Board | Print files | Pictures |
|---|---|---|
| **2.4"** ESP32-2432S024 | `cases/<case>/print/` | `cases/<case>/img/` |
| **2.8"** ESP32-2432S028, micro-USB only or USB-C and micro-USB | `cases/<case>/print/2.8in/` | `cases/<case>/img/2.8in/` |

Both folders hold the same parts under the same names, in the same colours
and on the same plates; only the sizes differ. A 2.8" case keeps the shape and
the proportions of its 2.4" one. Three things are different on the 2.8", all
because of the board:

- **The RGB LED is on the back of the 2.8" board.** Instead of the light bar
  through the front, a small clear light pipe goes through the board's cover,
  and the LED glows on the back of the case: on the back of a Pod or a Link,
  out of the Terminal's slits, under the Console, and through a pilot window
  in the Radio's back.
- **Two USB sockets.** The 2.8" board has a micro-USB socket, and the newer
  revision a USB-C socket beside it, both on the left edge. Every 2.8" case
  has one opening that takes a plug in either socket, on either revision.
- **The light sensor** sits at the right end of the 2.8" front and looks out
  through an upright slot.

## The two boards

All numbers are in [`cases/common/glance_case.py`](cases/common/glance_case.py),
each with its source. For the 2.8" those are the vendor's size drawing,
specification, display datasheet and schematic, and the community board
model, all kept in the
[ESP32-Cheap-Yellow-Display](https://github.com/witnessmenow/ESP32-Cheap-Yellow-Display)
repository (`OriginalDocumentation/`, `3dModels/`), and a vendor photo of the
back of the USB-C revision; the few numbers no drawing gives are marked there
as estimates.

| | 2.4" ESP32-2432S024 | 2.8" ESP32-2432S028 |
|---|---|---|
| PCB | 74.3 × 43.0 × 1.6 mm | 86.0 × 50.0 × 1.6 mm |
| Mounting holes | 68.0 × 36.8 mm apart, Ø 3.0 | 78.0 × 42.0 mm apart, Ø 3.2 |
| Lit screen | 48.96 × 36.72 mm, 2.65 mm right of centre | 57.6 × 43.2 mm, 2.75 mm right of centre |
| RGB LED | front, right of the screen | back |
| Light sensor | front, right of the screen | front, right end |
| USB | USB-C, left edge | micro-USB, or USB-C and micro-USB, left edge |
| BOOT, RST | back, bottom edge | back, bottom edge |
| Air round the PCB in every case | 0.35 mm | 0.35 mm |

Take the microSD card out before the board goes in: every case covers the
slot.

## Files

```
hardware/
  LICENSE              CC BY-NC 4.0 for everything in here
  img/family.jpg       the five cases in both sizes
  cases/
    build.py           builds, checks and prepares pictures for the family
    bambu.py           builds the Bambu Studio projects
    common/
      glance_case.py   the two boards and everything that touches them
      checks.py        the CAD checks
      render.py        the pictures (Blender)
    pod/  link/  terminal/  console/  radio/
      <name>.py        the case's own shape, for both boards
      print/           2.4": STL per colour, STEP and 3MF per part
      print/2.8in/     2.8": the same files
      img/             renders, 2.4"
      img/2.8in/       renders, 2.8"
      bambu/           Bambu Studio projects for the X1C with AMS, one per size
      README.md        parts, colours, print settings, assembly
```

Every case ships its source script, STEP files and STL files, as the
originals to remix from:

- `<part>.<colour>.stl`: one file per colour, already turned the way it
  prints, lowest point at z = 0.
- `<part>.step`: the same part with every colour as its own solid.
- `<part>.3mf`: the same again as a plain 3MF, one object per colour with its
  colour set. It carries no filament assignment, plate or print settings: a
  slicer takes it as a part with coloured pieces.

## How the family shares its parts

[`cases/common/glance_case.py`](cases/common/glance_case.py) holds each board
as one table of numbers (`Board`; `board("2432s028")` is the 2.8") and the
things every case needs round it:

| Block | What it makes |
|---|---|
| `Seat` | The inside all cases share: bezel, walls round the PCB, 0.35 mm of air. |
| `pads_and_pins` | Four pads the PCB rests on and a pin into each mounting hole. |
| `light_bar`, `bar_slot` | The clear bar that brings a front LED (2.4") to the front, and its slot. |
| `light_pipe`, `light_pipe_hole` | The clear pipe through the cover over a back LED (2.8"), and its hole. |
| `cover`, `latched`, `latch_windows` | The back that clicks in behind the board, and the windows it clicks into. |
| `pockets` | Recesses in the inside of the cover over the parts that stand taller than the rest (the connectors on the 2.4" board). |
| `lid_plate` | A second latched plate, for cases with a back of their own. |
| `usb_notch`, `usb_port`, `plug_opening` | Room for the USB plugs (one opening for both 2.8" sockets) and for the 4-pin plug below them. |
| `apply_inlays` | Flat graphics as separate solids in the first 0.6 mm, one per colour. |
| `fit_test`, `fit_frame` | The short one-colour test print. |
| `dovetail`, `key_sketch` | The one sliding joint: Link keys and feet, Terminal foot, Console cheeks. |
| `write` | STL, STEP and 3MF, turned the way they print. |

A case script draws only its own outside and calls these; its `SIZES` table
holds what changes with the board (outside sizes, where the graphics go). A
corrected measurement in `Board` reaches every case at the next build. A third
board is a third table in `BOARDS` and an entry in each case's `SIZES`.

## Building and checking

CAD needs [uv](https://docs.astral.sh/uv/) and nothing else installed:

```sh
# print files for every case and both boards (or name some: build.py link radio)
uv run --with build123d==0.14.0 python hardware/cases/build.py

# one board only
uv run --with build123d==0.14.0 python hardware/cases/build.py --board 2432s028

# the same, plus the checks
uv run --with build123d==0.14.0 --with trimesh --with rtree --with shapely --with networkx python hardware/cases/build.py --check
```

The checks, for every case and both boards:

| Check | How |
|---|---|
| Every part is one valid solid, and every colour of it meshes closed | OpenCascade; the 3MF writer refuses an open mesh. |
| Every part lies on the bed and fits 256 × 256 mm | Bounding box of the part as it prints. |
| Nothing starts in mid-air | Every part as it prints, sliced in the middle of every 0.2 mm layer the way Bambu Studio and OrcaSlicer look for floating regions: what is at least a line (0.42 mm) wide must touch what is kept of the layer below. |
| No wall thinner than 1.2 mm | Rays through the mesh between opposite faces. The 0.6 mm inlays, the 0.4 mm engraved lettering and the 0.8 mm floors of the cover's pockets are left out on purpose. |
| No part overlaps another part or the board | Boolean intersection of every pair, with the board as PCB, display and a box per connector, both revisions' connectors included. |
| The covers hold | Moved 0.8 mm outwards, a cover must collide with its shell. |
| Latches and tabs miss every connector, the card slot and the buttons | Distance between their places along the edges. |
| A plug fits every USB socket | A straight plug (USB-C 12.4 × 6.6 mm, micro-USB 11.0 × 6.4 mm, 24 mm long) in each socket of each revision may touch nothing. |
| The light sensor sees out | A 1.6 mm rod straight forwards from it may touch nothing. |
| BOOT and RST can be pressed | A 1 mm pin 12 mm straight back from each button may touch nothing, with only the parts off that the case's README names. |
| Pod: both pods in the two-pod dock take their plugs | As above, per pod. |
| Link: neighbours interlock in both directions; keys go in from behind only; feet are keyed; an angled plug fits a middle link's bay | 0.8 mm moves that must collide; a 10.5 mm plug. |
| Terminal: the foot is keyed under the head. Console: the cheeks come off downwards only, their rails stay inside the body, and the front and back walls keep their thickness down to the desk | The same; nothing of the body in the 6 mm inside the walls' faces. |
| Radio: room for the speaker, the cell and a straight plug in each socket | Boxes that may touch nothing. |

All of them pass on the files in this folder, for both boards.

## Bambu Studio projects

For a Bambu Lab X1 Carbon with a 0.4 mm nozzle and one AMS, these Bambu
Studio projects are ready to slice:

| Case | Project |
|---|---|
| Pod, 2.4" | [`cases/pod/bambu/pod-2.4in-x1c.3mf`](cases/pod/bambu/pod-2.4in-x1c.3mf) |
| Pod, 2.8" | [`cases/pod/bambu/pod-2.8in-x1c.3mf`](cases/pod/bambu/pod-2.8in-x1c.3mf) |
| Link, 2.4" | [`cases/link/bambu/link-2.4in-x1c.3mf`](cases/link/bambu/link-2.4in-x1c.3mf) |
| Link, 2.8" | [`cases/link/bambu/link-2.8in-x1c.3mf`](cases/link/bambu/link-2.8in-x1c.3mf) |
| Terminal, 2.4" | [`cases/terminal/bambu/terminal-2.4in-x1c.3mf`](cases/terminal/bambu/terminal-2.4in-x1c.3mf) |
| Terminal, 2.8" | [`cases/terminal/bambu/terminal-2.8in-x1c.3mf`](cases/terminal/bambu/terminal-2.8in-x1c.3mf) |
| Console, 2.4" | [`cases/console/bambu/console-2.4in-x1c.3mf`](cases/console/bambu/console-2.4in-x1c.3mf) |
| Console, 2.8" | [`cases/console/bambu/console-2.8in-x1c.3mf`](cases/console/bambu/console-2.8in-x1c.3mf) |
| Radio, 2.4" | [`cases/radio/bambu/radio-2.4in-x1c.3mf`](cases/radio/bambu/radio-2.4in-x1c.3mf) |
| Radio, 2.8" | [`cases/radio/bambu/radio-2.8in-x1c.3mf`](cases/radio/bambu/radio-2.8in-x1c.3mf) |

- Every multi-colour part is one object with a part per colour, each part on
  its filament, exactly where the STLs put it.
- The plates go by colour: none needs more than the AMS's four filaments,
  PLA and PETG never share a plate, and one-colour parts ride along on a
  multi-colour plate wherever that costs no extra filament changes (the
  colours change in the first layers only). Every plate has a name that says
  what is on it.
- Process: 0.20mm Standard @BBL X1C with 3 walls and 15 % infill, on the
  textured PEI plate. Light bars and light pipes print at 100 % infill.
- Filaments: Bambu PLA Basic, Bambu PLA Wood for the Console's cheeks, and
  Bambu PETG Translucent for the clear parts, in the colours nearest to the
  case's palette:

| Palette | Filament |
|---|---|
| black | Bambu PLA Basic, Black |
| white | Bambu PLA Basic, Jade White |
| cyan | Bambu PLA Basic, Turquoise |
| amber | Bambu PLA Basic, Sunflower Yellow |
| red | Bambu PLA Basic, Red |
| green | Bambu PLA Basic, Bambu Green |
| teal | Bambu PLA Basic, Turquoise |
| ivory, cream | Bambu PLA Basic, Beige |
| brown | Bambu PLA Basic, Cocoa Brown |
| wood | Bambu PLA Wood, Clay Brown |
| clear | Bambu PETG Translucent, Clear |

Bambu Studio matches the project's filaments to the AMS slots when you send a
plate; load the PLA colours of a case (four at most), and swap one slot (or
use the external spool) for the clear PETG plate.

[`cases/bambu.py`](cases/bambu.py) makes the projects from the print STLs
with Bambu Studio's own command line and the system presets that come with
it, then opens each project again, slices every plate and prints its time
and filament. A warning from the slicer on any plate (a floating region, a
cantilever, anything) fails the run:

```sh
python3 hardware/cases/bambu.py --studio /path/to/bambu-studio              # every case, both sizes
python3 hardware/cases/bambu.py pod --board 2432s024 --studio /path/to/...  # one
python3 hardware/cases/bambu.py --check --studio /path/to/...               # slice the projects as they are
```

`--studio` takes the program, the AppRun of an extracted AppImage, or the
folder holding either (or set `BAMBU_STUDIO`). Bambu Studio runs with a home
folder of its own, so your settings stay untouched. `build.py` leaves the
`bambu/` folders alone; run `bambu.py` after it when the print files change.

## Pictures

`build.py --scenes DIR` writes each case assembled, with a description of its
views: `DIR/<case>/` for the 2.4", `DIR/<case>-2.8in/` for the 2.8".
[`cases/common/render.py`](cases/common/render.py) turns that into the JPEGs
in `img/` and `img/2.8in/` with Blender 5.2 (Cycles):

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py --no-write --scenes ~/scenes
blender -b -P hardware/cases/common/render.py -- ~/scenes SCREENS ~/pictures [case[:view] ...] [--gpu NAME]
```

Cases are named as their scene folders (`pod`, `pod-2.8in`, ...). `SCREENS`
is a folder of 320 × 240 PNG screenshots of Glance pages, named as the views
ask for (`deck.png`, `playing.png`, `agent-canvas.png`, ...).

## Licence

The models, their scripts and what the scripts write (STL, STEP, 3MF), the
renders and the listing texts in this folder are
[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix them freely with credit, do not sell the files or prints. See
[LICENSE](LICENSE). The software elsewhere in the repository is MIT.
