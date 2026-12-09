# Listing draft: Glance Link

For MakerWorld and Printables. See [README.md](README.md) for the steps.

> **NOT TEST-PRINTED.** Only the family's fit-test part has been printed (it
> fits). No link, key or foot has, and nothing of the 2.8" version. Do not
> publish a size until at least two links of it have been printed, keyed
> together and fitted with boards; then replace this block with what was
> printed.

## Title

Glance Link: keyed frames for a row or wall of 2.4" or 2.8" CYD screens

## Summary (one line)

One frame for every position: bow-tie keys join 2 to 6 "Cheap Yellow Displays" (2.4" or 2.8") left-right and top-bottom, on feet or on the wall, with a cable bay.

## Description

**What Glance is.** Glance turns ESP32-2432S024 and ESP32-2432S028 boards
(the 2.4" and the 2.8" "Cheap Yellow Display") into small touchscreens beside
your keyboard. Your computer draws
every page and streams it to the boards over USB or Wi-Fi; the boards send
touches back. One board is a cockpit for your AI coding agents; several side
by side act as one screen, with clocks, graphs and video running across the
bezels. It is open source: https://github.com/unxsist/glance

**What this is.** The frame for that wall of screens.

- One frame part for every position. Loose bow-tie keys slide in from behind
  and lock neighbours left-right and top-bottom; three key fits are included.
- A constant, known gap: links are 93.2 × 51.5 mm (2.8": 104.9 × 58.5 mm),
  and Glance wants to hear `glancectl wall spacing 20 8` (2.8": `16 6.2`) to
  draw straight across them.
- A cable bay down the USB side of every link, for an angled USB plug and
  for a power jumper to the next board. In a column the bays line up into one
  duct.
- On a desk: four feet lean a row back 18°.
- On the wall: one screw per link behind two rails, or adhesive strips on the
  flat back.
- No screws in the case itself, no supports. Hairlines printed into the first
  three layers run from link to link.
- The same snap-in back, light pipe and fit test as the Glance Pod.

The frames work with any firmware for this board; the spacing numbers are for
Glance.

**Tested so far.** `[replace after the test print]` The family's fit-test part
was printed on a Bambu X1C and fits one ESP32-2432S024R: snug. The links, keys
and feet had not been printed when this text was written. The pictures are
renders.

**Good to know.**

- Links in the middle of a row need an **angled USB plug** (USB-C, or on the
  2.8" micro-USB as well) with a head no deeper than about 10.5 mm. A
  straight plug only fits the leftmost link.
- Keep every link the same way up (USB on the left).
- Two sizes, each with its own files: ESP32-2432S024 (2.4", PCB 74.3 × 43.0
  mm) and ESP32-2432S028 (2.8", PCB 86.0 × 50.0 mm, the micro-USB and the
  USB-C revision). A wall is all one size: the two do not key together.
- The microSD slot is covered.

### Parts and colours

The same parts for both sizes, under the same names: the 2.4" files in
`print/`, the 2.8" files in `print/2.8in/`. `link-lightbar` is a bar in the
frame on the 2.4" and a pipe through the cover on the 2.8".

| Part | Colours | How many |
|---|---|---|
| `fit-test` | any | 1, first |
| `link-frame` | black, cyan, white | 1 per board |
| `link-lightbar` | clear | 1 per board |
| `link-cover` | black | 1 per board |
| `link-key` (or `-tight`, `-loose`) | black | 2 per joint: 4 for a row of three, 8 for 2 × 2 |
| `link-foot` | black | 4 for a row on a desk |

### Print settings

- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill, no supports.
- PLA or PETG (PETG if the cover's latches break in PLA).
- Multicolour: import the three `link-frame` STLs together and answer *Yes* to
  "load these files as a single object with multiple parts"; assign a filament
  to each. Colours change in the first three layers only.
- Keys print standing, several at once; a brim helps.
- Light bar or pipe: clear PETG or PLA, 100 % infill.

### Assembly

1. 2.4": light bar into its slot from the inside of the frame. 2.8": light
   pipe through the cover from the inside.
2. Angled plug into the board, then the board onto the four pins, screen down,
   the plug in the bay.
3. Cover: hook the two tabs in on the USB side, swing down until three latches
   click.
4. Lay the links face down next to each other and push two keys into every
   joint from behind.
5. Desk: a foot into each bottom socket of the first and last link. Wall: one
   screw per link (head up to 8 mm, shank up to 4 mm, about 3 mm proud),
   7.9 mm in from the link's left edge and 9 mm below its top edge.
6. In Glance: `glancectl wall arrange`, then `glancectl wall spacing 20 8`
   (2.8": `glancectl wall spacing 16 6.2`).

### Firmware

Flash a board from the browser (desktop Chrome or Edge, a USB cable that
carries data): https://unxsist.github.io/glance/flash/

### Source and licence

Parametric source (Python, build123d), STEP and STL:
https://github.com/unxsist/glance/tree/main/hardware/cases/link

Licence: CC BY-NC 4.0. Share and remix freely with credit; do not sell the
files or prints.

## Category

Electronics cases. From memory, not checked against the sites today:

- MakerWorld: Hobby & DIY > Electronics
- Printables: Hobby & Makers > Electronics

## Tags

esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.8 inch, case, modular, video wall, wall mount, daisy chain, interlocking, snap fit, multicolor, touchscreen, desk, glance

## Licence option to pick

- MakerWorld: **CC BY-NC**
- Printables: **Creative Commons — Attribution — Noncommercial**

## Pictures, in upload order

1. A photo of printed links with boards running (to be taken)
2. `hardware/cases/link/img/hero.jpg` (render: a row of three on its feet)
3. `hardware/cases/link/img/grid-2x2.jpg` (render: four on a wall)
4. `hardware/cases/link/img/row-3x1.jpg` (render: the row from the front)
5. `hardware/cases/link/img/back.jpg` (render: keys, feet and covers from behind)
6. `hardware/cases/link/img/bay.jpg` (render: the cable bay)
7. `hardware/cases/link/img/exploded.jpg` (render: the parts)
8. `hardware/cases/link/img/front.jpg` (render: one link)
9. `hardware/cases/link/img/2.8in/hero.jpg` (render: a row of three 2.8" links)
10. `hardware/img/family.jpg` (render: the five cases in both sizes)

## Files to upload

Everything in `hardware/cases/link/print/` (2.4") and
`hardware/cases/link/print/2.8in/` (2.8"): the `.stl` and `.step` files, and a
slicer project per size saved after the test print (see [README.md](README.md)).
Name the files so the size is clear, for example in a folder per size.
