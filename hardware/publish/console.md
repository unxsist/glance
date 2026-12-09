# Listing draft: Glance Console

For MakerWorld and Printables. See [README.md](README.md) for the steps.

> **NOT TEST-PRINTED.** Only the family's fit-test part has been printed (it
> fits). The Console has not, in either size. Do not publish a size until it
> has been printed and fitted with a board; then replace this block with what
> was printed.

## Title

Glance Console: a control-desk wedge with wood cheeks for the 2.4" and 2.8" CYD

## Summary (one line)

A low mixing-desk wedge for the 2.4" and 2.8" "Cheap Yellow Display" as a key deck: screen at 28°, wood end cheeks, write-on fields, no screws.

## Description

**What Glance is.** Glance turns ESP32-2432S024 and ESP32-2432S028 boards
(the 2.4" and the 2.8" "Cheap Yellow Display") into small touchscreens beside
your keyboard. Your computer draws
every page and streams it to the boards over USB or Wi-Fi; the boards send
touches back. One of its pages is a deck of keys that run shortcuts and
commands. It is open source: https://github.com/unxsist/glance

**What this is.** A case for a board that is mostly pressed: a low wedge like
one section of a studio desk. 123 mm wide, 75 mm deep, 44 mm high at the back;
for the 2.8" board 137 mm wide, 88 mm deep, 52 mm high.

- The screen lies back at 28°, like a desk you press down on.
- Two thick end cheeks slide on from below on dovetail rails. Print them in
  wood-filled PLA.
- Four white write-on fields under the four columns of keys, and a level
  ladder beside the name, printed into the first three layers.
- No screws, no glue, no supports.
- A straight USB plug enters through the left cheek; an angled one hides
  inside with the cable leaving under the back.
- BOOT and RST reachable from underneath. A light pipe for the board's RGB
  LED, and a one-colour fit test to print first.

The case works with any firmware for this board; it is not tied to Glance.

**Tested so far.** `[replace after the test print]` The family's fit-test part
was printed on a Bambu X1C and fits one ESP32-2432S024R: snug. The Console had
not been printed when this text was written. The pictures are renders.

**Fits.** Two sizes, each with its own files: ESP32-2432S024 (2.4", PCB
74.3 × 43.0 mm) and ESP32-2432S028 (2.8", PCB 86.0 × 50.0 mm; the micro-USB
and the USB-C revision). The microSD slot is covered.

### Parts and colours

The same parts for both sizes, under the same names: the 2.4" files in
`print/`, the 2.8" files in `print/2.8in/`.

| Part | Colours | Notes |
|---|---|---|
| `fit-test` | any | Print first. |
| `console-body` | black, white, amber | Panel down. |
| `console-lightbar` | clear | Solid. A bar in the panel (2.4"), a pipe through the cover (2.8"). |
| `console-cover` | black | Outside down. |
| `console-cheek-left`, `console-cheek-right` | wood | Outside down. |

Roughly 90 g of filament (2.8": about 125 g).

### Print settings

- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill, no supports.
- PLA or PETG for the body (PETG if the cover's latches break in PLA).
- Wood-filled PLA for the cheeks: a 0.6 mm or a hardened nozzle.
- Multicolour: import the three `console-body` STLs together and answer *Yes*
  to "load these files as a single object with multiple parts"; assign a
  filament to each. Colours change in the first three layers only.
- Body panel down on the plate: textured PEI for a matte panel.
- Light bar or pipe: clear PETG or PLA, 100 % infill.

### Assembly

1. 2.4": light bar into its slot from the inside of the body. 2.8": light
   pipe through the cover from the inside.
2. Board onto the four pins, screen down.
3. Cover: hook the two tabs in on the USB side, swing down until three latches
   click.
4. Push each cheek on from below, at right angles to the panel, until it
   stops.
5. Cable in through the left cheek, or angled inside and out under the back.

### Firmware

Flash a board from the browser (desktop Chrome or Edge, a USB cable that
carries data): https://unxsist.github.io/glance/flash/

### Source and licence

Parametric source (Python, build123d), STEP and STL:
https://github.com/unxsist/glance/tree/main/hardware/cases/console

Licence: CC BY-NC 4.0. Share and remix freely with credit; do not sell the
files or prints.

## Category

Electronics cases. From memory, not checked against the sites today:

- MakerWorld: Hobby & DIY > Electronics
- Printables: Hobby & Makers > Electronics

## Tags

esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.8 inch, case, enclosure, macro pad, key deck, control desk, wood, retro, snap fit, multicolor, touchscreen, glance

## Licence option to pick

- MakerWorld: **CC BY-NC**
- Printables: **Creative Commons — Attribution — Noncommercial**

## Pictures, in upload order

1. A photo of the printed console with a board running (to be taken)
2. `hardware/cases/console/img/hero.jpg` (render)
3. `hardware/cases/console/img/front.jpg` (render)
4. `hardware/cases/console/img/side.jpg` (render)
5. `hardware/cases/console/img/back.jpg` (render)
6. `hardware/cases/console/img/exploded.jpg` (render: the parts)
7. `hardware/cases/console/img/2.8in/hero.jpg` (render: the 2.8" console)
8. `hardware/img/family.jpg` (render: the five cases in both sizes)

## Files to upload

Everything in `hardware/cases/console/print/` (2.4") and
`hardware/cases/console/print/2.8in/` (2.8"): the `.stl` and `.step` files,
and a slicer project per size saved after the test print (see
[README.md](README.md)). Name the files so the size is clear, for example in a
folder per size.
