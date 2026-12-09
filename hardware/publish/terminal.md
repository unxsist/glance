# Listing draft: Glance Terminal

For MakerWorld and Printables. See [README.md](README.md) for the steps.

> **NOT TEST-PRINTED.** Only the family's fit-test part has been printed (it
> fits). The Terminal has not, in either size. Do not publish a size until it
> has been printed and fitted with a board; then replace this block with what
> was printed.

## Title

Glance Terminal: a tiny video terminal case for the 2.4" and 2.8" CYD

## Summary (one line)

A deep-headed desk terminal on a foot for the 2.4" and 2.8" "Cheap Yellow Display": screen in a dark mask, slits in the top, beige and brown, no screws.

## Description

**What Glance is.** Glance turns ESP32-2432S024 and ESP32-2432S028 boards
(the 2.4" and the 2.8" "Cheap Yellow Display") into small touchscreens beside
your keyboard. Your computer draws
every page and streams it to the boards over USB or Wi-Fi; the boards send
touches back. One board is a cockpit for your AI coding agents, with
permission requests answered by touch. It is open source:
https://github.com/unxsist/glance

**What this is.** A case that makes the board look like what it does when it
shows your agents: a small terminal. 106 × 76 mm at the front, 54 mm deep,
96 mm high on its foot; for the 2.8" board 121 × 87 mm, 62 mm deep, 108 mm
high.

- A deep head that narrows to the back, with slits in the top.
- The screen sits in a dark mask printed into the front, with a block cursor
  after the name.
- A foot the head slides onto, leaning it back 8°.
- No screws, no glue, no supports: the board's cover and the back click in.
- A straight USB plug enters through the side; an angled one hides inside
  with the cable leaving at the back.
- A light pipe for the board's RGB LED, and a one-colour fit test to print
  first.

The case works with any firmware for this board; it is not tied to Glance.

**Tested so far.** `[replace after the test print]` The family's fit-test part
was printed on a Bambu X1C and fits one ESP32-2432S024R: snug. The Terminal
had not been printed when this text was written. The pictures are renders.

**Fits.** Two sizes, each with its own files: ESP32-2432S024 (2.4", PCB
74.3 × 43.0 mm) and ESP32-2432S028 (2.8", PCB 86.0 × 50.0 mm; the micro-USB
and the USB-C revision). The microSD slot is covered.

### Parts and colours

The same parts for both sizes, under the same names: the 2.4" files in
`print/`, the 2.8" files in `print/2.8in/`.

| Part | Colours | Notes |
|---|---|---|
| `fit-test` | any | Print first. |
| `terminal-head` | ivory, brown, green | Front down. |
| `terminal-lightbar` | clear | Solid. A bar in the front (2.4"), a pipe through the cover (2.8"). |
| `terminal-cover` | brown | Outside down. |
| `terminal-back` | brown | Outside down. |
| `terminal-foot` | brown | As it stands. |

Roughly 120 g of filament (2.8": about 155 g).

### Print settings

- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill, no supports.
- PLA or PETG (PETG if the latches break in PLA).
- Multicolour: import the three `terminal-head` STLs together and answer *Yes*
  to "load these files as a single object with multiple parts"; assign a
  filament to each. Colours change in the first three layers only.
- Head front down on the plate: textured PEI for a matte front.
- Light bar or pipe: clear PETG or PLA, 100 % infill.

### Assembly

1. 2.4": light bar into its slot from the inside of the head. 2.8": light
   pipe through the cover from the inside.
2. Board through the open back onto the four pins, screen down.
3. Cover: hook the two tabs in on the USB side, swing down until three latches
   click.
4. Cable in, back on (four latches).
5. Slide the head onto the foot from the front.

### Firmware

Flash a board from the browser (desktop Chrome or Edge, a USB cable that
carries data): https://unxsist.github.io/glance/flash/

### Source and licence

Parametric source (Python, build123d), STEP and STL:
https://github.com/unxsist/glance/tree/main/hardware/cases/terminal

Licence: CC BY-NC 4.0. Share and remix freely with credit; do not sell the
files or prints.

## Category

Electronics cases. From memory, not checked against the sites today:

- MakerWorld: Hobby & DIY > Electronics
- Printables: Hobby & Makers > Electronics

## Tags

esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.8 inch, case, enclosure, retro, terminal, crt, desk, snap fit, no screws, multicolor, touchscreen, glance

## Licence option to pick

- MakerWorld: **CC BY-NC**
- Printables: **Creative Commons — Attribution — Noncommercial**

## Pictures, in upload order

1. A photo of the printed terminal with a board running (to be taken)
2. `hardware/cases/terminal/img/hero.jpg` (render)
3. `hardware/cases/terminal/img/front.jpg` (render)
4. `hardware/cases/terminal/img/side.jpg` (render)
5. `hardware/cases/terminal/img/back.jpg` (render)
6. `hardware/cases/terminal/img/exploded.jpg` (render: the parts)
7. `hardware/cases/terminal/img/2.8in/hero.jpg` (render: the 2.8" terminal)
8. `hardware/img/family.jpg` (render: the five cases in both sizes)

## Files to upload

Everything in `hardware/cases/terminal/print/` (2.4") and
`hardware/cases/terminal/print/2.8in/` (2.8"): the `.stl` and `.step` files,
and a slicer project per size saved after the test print (see
[README.md](README.md)). Name the files so the size is clear, for example in a
folder per size.
