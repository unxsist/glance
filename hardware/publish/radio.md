# Listing draft: Glance Radio

For MakerWorld and Printables. See [README.md](README.md) for the steps.

> **NOT TEST-PRINTED.** Only the family's fit-test part has been printed (it
> fits). The Radio has not, in either size, and no speaker or cell has been
> tried in it. Do not publish a size until it has been printed and fitted with
> a board and a speaker;
> then replace this block with what was printed. Keep the battery warnings
> unless charging has been confirmed on a real board.

## Title

Glance Radio: a portable-radio case with speaker pocket for the 2.4" and 2.8" CYD

## Summary (one line)

A little portable radio for the 2.4" and 2.8" "Cheap Yellow Display": grille with a real speaker pocket, tuning scale, carrying bar, room for a flat LiPo on the 2.4", no screws.

## Description

**What Glance is.** Glance turns ESP32-2432S024 and ESP32-2432S028 boards
(the 2.4" and the 2.8" "Cheap Yellow Display") into small touchscreens beside
your keyboard. Your computer draws
every page and streams it to the boards over USB or Wi-Fi; the boards send
touches back. One of its pages shows what is playing, with the cover art and
the controls. It is open source: https://github.com/unxsist/glance

**What this is.** A case for that page: a portable radio 113 × 68 mm, 83 mm
with its carrying bar, 25.5 mm deep; for the 2.8" board 129 × 80 mm, 97 mm
with the bar, 26.5 mm deep.

- Grille and screen side by side under a carrying bar; a tuning scale with a
  red needle above the screen, printed into the first three layers.
- Behind the grille, a pocket for a 30 × 20 mm speaker (up to 7 mm thick) that
  plugs into the board's 2-pin speaker connector.
- Behind the 2.4" board, room for a flat 603450 LiPo cell (50 × 34 × 6 mm).
  The 2.8" board has no battery connector: its radio runs from USB.
- A straight USB plug fits inside; the cable leaves at the back.
- No screws, no glue, no supports: the board's cover and the back click in.
- BOOT and RST reachable through a slot in the back. A light pipe for the
  board's RGB LED, and a one-colour fit test to print first.

The case works with any firmware for this board; it is not tied to Glance.
Glance's own firmware does not drive the speaker output yet.

**Battery: read before you buy one.** Whether the 2.4" board charges a cell
is **not confirmed**: it has a connector marked BAT, and nobody on this project
has plugged a cell in. Cells with this plug come wired both ways round: check
polarity against the board before connecting. Use a cell with a protection
circuit. The speaker and the cell are both optional.

**Tested so far.** `[replace after the test print]` The family's fit-test part
was printed on a Bambu X1C and fits one ESP32-2432S024R: snug. The Radio had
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
| `radio-body` | teal, cream, red | Front down. |
| `radio-lightbar` | clear | Solid. A bar in the front (2.4"), a pipe through the cover (2.8") that shows through a window in the back. |
| `radio-cover` | teal | Outside down. |
| `radio-back` | teal | Outside down. |

Roughly 75 g of filament (2.8": about 100 g). Also needed, both optional: a
"2030" 8 Ω speaker with a 2-pin JST 1.25 plug; a 603450 LiPo cell with
protection circuit and a 2-pin JST 1.25 plug (2.4" only).

### Print settings

- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill, no supports.
- PLA or PETG (PETG if the latches break in PLA).
- Multicolour: import the three `radio-body` STLs together and answer *Yes* to
  "load these files as a single object with multiple parts"; assign a filament
  to each. Colours change in the first three layers only.
- Body front down on the plate: textured PEI for a matte front.
- Light bar or pipe: clear PETG or PLA, 100 % infill.

### Assembly

1. 2.4": light bar into its slot from the inside of the body. 2.8": light
   pipe through the cover from the inside.
2. Speaker between the two ribs behind the grille, cone towards the grille.
3. Board onto the four pins, screen down, USB socket(s) towards the grille.
   Plug the speaker in at the board's bottom edge.
4. Cover: hook the two tabs in on the USB side, swing down until three latches
   click.
5. USB cable in, led down behind the grille.
6. Cell on the cover if you use one (2.4"); back on (four latches), cable in its
   notch.

### Firmware

Flash a board from the browser (desktop Chrome or Edge, a USB cable that
carries data): https://unxsist.github.io/glance/flash/

### Source and licence

Parametric source (Python, build123d), STEP and STL:
https://github.com/unxsist/glance/tree/main/hardware/cases/radio

Licence: CC BY-NC 4.0. Share and remix freely with credit; do not sell the
files or prints.

## Category

Electronics cases. From memory, not checked against the sites today:

- MakerWorld: Hobby & DIY > Electronics
- Printables: Hobby & Makers > Electronics

## Tags

esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.8 inch, case, enclosure, retro, radio, speaker, battery, now playing, snap fit, multicolor, touchscreen, glance

## Licence option to pick

- MakerWorld: **CC BY-NC**
- Printables: **Creative Commons — Attribution — Noncommercial**

## Pictures, in upload order

1. A photo of the printed radio with a board running (to be taken)
2. `hardware/cases/radio/img/hero.jpg` (render)
3. `hardware/cases/radio/img/front.jpg` (render)
4. `hardware/cases/radio/img/inside.jpg` (render: back off, the speaker behind the grille)
5. `hardware/cases/radio/img/back.jpg` (render)
6. `hardware/cases/radio/img/exploded.jpg` (render: the parts, speaker and cell)
7. `hardware/cases/radio/img/2.8in/hero.jpg` (render: the 2.8" radio)
8. `hardware/img/family.jpg` (render: the five cases in both sizes)

## Files to upload

Everything in `hardware/cases/radio/print/` (2.4") and
`hardware/cases/radio/print/2.8in/` (2.8"): the `.stl` and `.step` files, and
a slicer project per size saved after the test print (see
[README.md](README.md)). Name the files so the size is clear, for example in a
folder per size.
