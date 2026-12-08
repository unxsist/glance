# Glance Radio

A portable-radio block for the now-playing page: grille and screen side by
side under a carrying bar, a tuning scale above the screen. Behind the grille
there is a pocket for a small speaker on the board's speaker connector, and
behind the board room for a flat LiPo cell. It holds one ESP32-2432S024. Part
of the [case family](../../README.md).

![The radio](img/hero.jpg)

| | |
|---|---|
| ![Front](img/front.jpg) | ![Back](img/back.jpg) |
| ![Inside, back off](img/inside.jpg) | ![Exploded](img/exploded.jpg) |

The pictures are renders. The black block behind the grille is the speaker,
the grey one in the exploded view the cell.

**The fit-test part of the family was printed and fits** (the Pod's, on a
Bambu X1C with one board: "snug and great fit"; the Radio holds the board
with the same numbers). **The Radio itself has not been printed yet**, and no
speaker or cell has been tried in it.

It is 113 × 68 mm, 83 mm high with the carrying bar, and 25.5 mm deep. It
stands on its bottom edge.

## What goes inside, as assumed

| | Assumed | Notes |
|---|---|---|
| Speaker | 30 × 20 mm, at most 7 mm thick, 8 Ω, with a 2-pin JST 1.25 plug | Sold as a "2030" cavity speaker, 1 to 2 W. It lies wide behind the grille. Optional. |
| Cell | 603450 LiPo: 50 × 34 × 6 mm, 3.7 V, about 1000 mAh, with protection circuit and a 2-pin JST 1.25 plug | Optional. See the warnings below. |
| USB-C plug | straight, up to 24 mm long from the board's edge | The cable bends inside and leaves through the back. |

The pocket for the cell is 53.5 × 35.5 mm between four corners, with 7.6 mm
between the back and the board's cover; a thinner or smaller cell wants a
piece of foam.

**About the battery, read this first:**

- **Whether this board charges a cell is not confirmed.** It has a 2-pin
  connector with BAT printed next to it. Nobody on this project has plugged a
  cell in, measured a charge current or found a charger chip on the board.
- **Which 2-pin connector is which** was read from the silkscreen in one
  photo: battery nearer the USB corner, speaker nearer the middle of the
  bottom edge. Check your own board.
- **Polarity.** Cells with a JST 1.25 plug come wired both ways round. Compare
  the plug with the + and − on the board before it goes in; the wrong way can
  destroy the board or the cell.
- Use a cell with a protection circuit, do not squeeze it into the pocket, and
  do not leave a home-built battery device charging unattended.

## Parts

Everything is in [`print/`](print/), already turned the way it prints.

| Part | Files | Colours | Size on the bed (mm) | Notes |
|---|---|---|---|---|
| Fit test | `fit-test.teal.stl` | any one | 80 × 49 × 10 | The seat only. Print this first. |
| Body | `radio-body.{teal,red,cream}.stl` | 3 | 113 × 83 × 26 | Front down. The colours are only in the first 0.6 mm. |
| Light bar | `radio-lightbar.clear.stl` | clear | 5 × 16 × 6 | Solid. |
| Cover | `radio-cover.teal.stl` | 1 | 76 × 45 × 6 | Holds the board. Outside down. |
| Back | `radio-back.teal.stl` | 1 | 108 × 64 × 15 | Outside down. Carries the speaker's post and the cell's corners. |

Roughly 75 g of filament at 15 % infill.

Each part also comes as `<part>.step` (every colour as its own solid) and as
a plain `<part>.3mf` (one object per colour; not a slicer project).

## Colours

A teal body with a cream face plate; the tuning scale and "GLANCE" are the
body's teal showing through the cream, and the needle is red. Cream and one
strong body colour is the idea: orange, red or olive do as well as teal.

## Printing (Bambu Studio or OrcaSlicer)

- Import the three `radio-body.*.stl` together, answer *Yes* to "load these
  files as a single object with multiple parts", and give each part its
  filament. The colours change in the first three layers only. The cream
  plate covers most of the front, so this is the case with the most purging.
- 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support.
- PLA or PETG; PETG for the cover and the back if PLA latches break.
- The body prints front down, so the plate decides the look of the front.
- Light bar: 100 % infill.

## Putting it together

1. Take the microSD card out of the board if there is one.
2. Push the light bar into its slot from the inside of the body.
3. Lay the body front down. Lay the speaker between the two ribs behind the
   grille, cone towards the grille.
4. Lower the board onto the four pins, screen down, USB-C towards the grille.
5. Plug the speaker into the speaker connector at the board's bottom edge (and
   the cell into the battery connector, if you use one). The wall under those
   two connectors is cut away for the plugs.
6. The cover tilts in: hook its two fixed tabs into the windows on the USB
   side, then swing the other side down until the three latches click.
7. Plug in the USB-C cable and lead it down behind the grille side.
8. Lay the cell on the cover, wires towards the bottom. Press the back in
   until its four latches click (two in the top, two in the bottom), with the
   cable in the notch at its bottom edge. The post on the back holds the
   speaker against the grille; its four corners hold the cell.

To take the back off, push a pin into the four small windows in the top and
bottom of the body. BOOT and RST are reachable with a paper clip through the
slot in the back, without opening anything.

Glance's firmware does not drive the board's speaker output at the time of
writing (0.4.0); the pocket is there for firmware that does.

## What is unverified

- **Nothing of the Radio has been printed**, and no speaker, cell or cable has
  been put in one.
- **Charging**, the connector order and polarity: see above.
- **Room for the two small plugs.** Below the board's bottom edge there are
  5.75 mm to the outer wall. A side-entry JST 1.25 plug with its wires bent
  over should fit in that; it has not been tried, and if the connectors on
  your board point backwards instead of downwards it does not matter.
- **The speaker.** "2030" speakers vary by a millimetre and in thickness; the
  pocket is 31 mm wide, 20.6 mm high and 7 mm deep. How it sounds behind a
  slotted grille in an unsealed box is unknown.
- **The cell's wires** have to pass the edge of the board's cover to reach the
  connector. There is room in CAD; it has not been tried.
- **The straight plug.** 24 mm from the board's edge plus the bend of the
  cable in a 31 mm wide column: a stiff cable may not make it.
- **Standing.** 25.5 mm deep and 68 mm high on a flat bottom edge: it stands
  in CAD, and a firm tap may tip it. Feet are not drawn.
- **The carrying bar** is for looks: 5 mm thick, printed with the body.
- **The back's latches** are the cover's latches in a 2.4 mm wall.
- **The cover**, the shortened pins, the button opening, the connector
  positions (from a photo, about ±1.5 mm) and the height of the display: as
  for the [Pod](../pod/README.md#what-is-unverified).

## Changing it

[`radio.py`](radio.py) has the speaker's and the cell's sizes and places at
the top (`SPEAKER`, `CELL`): change them for the parts you have, and the
checks tell you whether they still fit. The board and everything that touches
it are in [`../common/glance_case.py`](../common/glance_case.py).

```sh
uv run --with build123d==0.14.0 python hardware/cases/build.py radio
uv run --with build123d==0.14.0 --with trimesh --with rtree python hardware/cases/build.py radio --check
```

## Licence

[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/): share and
remix freely with credit, do not sell the files or prints. The originals to
remix from are here: the script, `print/*.step` and `print/*.stl`. See
[../../LICENSE](../../LICENSE).
