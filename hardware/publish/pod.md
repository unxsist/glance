# Listing draft: Glance Pod

For MakerWorld and Printables. See [README.md](README.md) for the steps.

> **NOT TEST-PRINTED.** Only the fit-test part has been printed (it fits).
> The complete pod, its cover and the dock have not. Do not publish until they
> have been printed and fitted; then replace this block with what was printed.

## Title

Glance Pod: no-screw multicolour case and dock for the ESP32-2432S024 (2.4" CYD)

## Summary (one line)

A slim snap-together case for the 2.4" "Cheap Yellow Display" with printed-in graphics, a light pipe for the RGB LED, and a dock for one or two.

## Description

**What Glance is.** Glance turns ESP32-2432S024 boards (the 2.4" "Cheap Yellow
Display") into small touchscreens beside your keyboard. Your computer draws
every page and streams it to the boards over USB or Wi-Fi; the boards send
touches back. One board is a cockpit for your AI coding agents, with
permission requests answered by touch; several side by side act as one
screen. It is open source: https://github.com/unxsist/glance

**What this is.** The plain case of the Glance family: a shell 80 × 49 ×
16 mm round the board.

- No screws, no glue, no supports. The back tilts in and clicks.
- The graphics (brackets, hairlines, lettering) are printed into the first
  three layers of the face, so a multicolour print wastes little.
- A clear bar brings the board's RGB LED to the front; a window lets the light
  sensor see the room.
- USB-C leaves on the left. BOOT and RST stay reachable with a paper clip.
- A dock leans one pod, or two side by side, back at 40°, with a name plate
  you can change.
- A one-colour fit test (about 20 minutes) to print first.

The case works with any firmware for this board; it is not tied to Glance.

**Tested so far.** `[replace after the test print]` The fit-test part was
printed on a Bambu X1C and fits one ESP32-2432S024R: snug. The complete case
had not been printed when this text was written. Some pictures are renders
and are marked as such.

**Fits.** ESP32-2432S024 (silkscreen ESP32-024): PCB 74.3 × 43.0 mm, holes
68.0 × 36.8 mm apart. Drawn for and tried with the resistive R variant; the
capacitive C and the touchless N have not been tried. It does **not** fit the
2.8" ESP32-2432S028 or other sizes. The microSD slot is covered: take the card
out.

### Parts and colours

| Part | Colours | Notes |
|---|---|---|
| `fit-test` | any | Print first. |
| `pod-face` | black, cyan, white, amber | Front down. |
| `pod-face-flipped` | the same | Right-hand pod of the two-pod dock. |
| `pod-lightbar` | clear | Solid. |
| `pod-cover` | black | Outside down. |
| `dock-1`, `dock-2` | black | As it stands. |
| `name-*` | cyan, white | Lettering down. |

One colour works too: load all files of a part as one object and give them
the same filament.

### Print settings

- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill, no supports.
- PLA or PETG (PETG if the cover's latches break in PLA).
- Multicolour: import all STLs of a part together and answer *Yes* to "load
  these files as a single object with multiple parts"; assign a filament to
  each. Colours change in the first three layers only.
- Face down on the plate: textured PEI for a matte front.
- Light bar: clear PETG or PLA, 100 % infill.

### Assembly

1. Light bar into its slot from the inside of the face.
2. Board onto the four pins, screen down, USB-C at the notch.
3. Cover: hook the two tabs in on the USB side, swing down until three latches
   click. A pin through the latch windows opens it again.
4. Pod into the dock.

In the two-pod dock the right pod stands upside down so both cables leave
outwards; in Glance, turn on **Upside down** for that board.

### Firmware

Flash a board from the browser (desktop Chrome or Edge, a USB-C cable that
carries data): https://unxsist.github.io/glance/flash/

### Source and licence

Parametric source (Python, build123d), STEP and STL:
https://github.com/unxsist/glance/tree/main/hardware/cases/pod

Licence: CC BY-NC 4.0. Share and remix freely with credit; do not sell the
files or prints.

## Category

Electronics cases. From memory, not checked against the sites today:

- MakerWorld: Hobby & DIY > Electronics
- Printables: Hobby & Makers > Electronics

## Tags

esp32, cyd, cheap yellow display, esp32-2432s024, case, enclosure, snap fit, no screws, multicolor, ams, mmu, touchscreen, desk, dock, glance

## Licence option to pick

- MakerWorld: **CC BY-NC**
- Printables: **Creative Commons — Attribution — Noncommercial**

## Pictures, in upload order

1. A photo of the printed pod with a board running (to be taken)
2. `hardware/cases/pod/img/hero.jpg` (render: one pod in its dock)
3. `hardware/cases/pod/img/duo.jpg` (render: two pods in the wide dock)
4. `hardware/cases/pod/img/front.jpg` (render)
5. `hardware/cases/pod/img/back.jpg` (render)
6. `hardware/cases/pod/img/exploded.jpg` (render: the parts)

## Files to upload

Everything in `hardware/cases/pod/print/`: the `.stl` and `.step` files, and a
slicer project saved after the test print (see [README.md](README.md)).
