#!/usr/bin/env python3
"""Glance Radio: a portable-radio block for now playing, with a real speaker.

    uv run --with build123d==0.14.0 python hardware/cases/build.py radio

Grille and screen side by side under a carrying bar. Behind the grille sit a
small speaker (on the board's speaker connector) and the USB-C plug; behind
the board there is room for a flat LiPo cell. Everything that touches the
board comes from ../common/glance_case.py.
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "common"))

from build123d import Align, Axis, Pos, Rectangle, RectangleRounded, Rot, Text, chamfer, extrude

import glance_case as gc
from glance_case import FONT, Board, Case, Latch, Lid, Part, Seat, block, prism, rect

COLUMN = 31.0                                 # inside width of the grille side: a straight USB-C plug and its bend
TOP, BOTTOM = 38.0, -30.0                     # the outside, above and below the board's centre
R = 9.0
DEPTH = 25.5
# What goes inside, as assumed (see README.md):
SPEAKER = (30.0, 20.0, 7.0)                   # a "2030" 8 ohm cavity speaker, lying wide, at most 7 mm thick
SPEAKER_Y = 11.0                              # its lower edge, clear of the USB-C plug below it
CELL = (50.0, 34.0, 6.0)                      # a 603450 LiPo cell
CELL_AT = (-2.0, 3.0)
SLOT, PITCH = 1.8, 3.8                        # the grille


class Box:
    def __init__(self, seat: Seat):
        self.seat = p = seat
        self.x1 = p.out_x / 2                                    # the right wall is the seat's own
        self.x0 = -p.out_x / 2 - COLUMN - p.wall
        self.cx, self.cy = (self.x0 + self.x1) / 2, (TOP + BOTTOM) / 2
        self.w, self.h = self.x1 - self.x0, TOP - BOTTOM
        self.col = (self.x0 + p.wall, -p.out_x / 2)              # the column behind the grille
        self.spk_x = (self.col[0] + self.col[1]) / 2
        self.z_lid_in = -DEPTH + 1.4 + 2.0

    def outline(self, inset: float = 0.0):
        return Pos(self.cx, self.cy) * RectangleRounded(self.w - 2 * inset, self.h - 2 * inset, R - inset)

    def slots(self):
        """Centres of the grille's slots; the speaker's lower rib hides behind a bar."""
        first = SPEAKER_Y - 1.2 - 1.3 - 8 * PITCH
        return [first + i * PITCH for i in range(14)]


def lid_spec(k: Box):
    p = k.seat
    return Lid(k.w - 2 * p.wall, k.h - 2 * p.wall, -DEPTH + 1.4, back=2.0, wall=p.wall, radius=R - p.wall)


LID_LATCHES = (Latch("top", 30, +1), Latch("top", -30, -1), Latch("bottom", 30, +1), Latch("bottom", -30, -1))


def graphics(k: Box):
    p = k.seat
    cx = p.board.screen_x
    # A tuning scale above the screen. Its marks stay in the body's colour: they are left out of the face plate.
    x0, x1, base = cx - 24.0, cx + 24.0, 24.6
    marks = rect(x0, x1, base, base + 0.8)
    n = int((x1 - x0) / 3.0)
    for i in range(n + 1):
        x = x0 + i * 3.0
        marks += rect(x - 0.4, x + 0.4, base, base + (4.6 if i % 4 == 0 else 2.6))
    name = Pos(cx + 24.0, -24.3) * Text("GLANCE", font_size=4.4, font_path=str(FONT), align=(Align.MAX, Align.CENTER))
    needle = rect(cx + 8.0, cx + 9.2, base - 1.6, base + 6.4)
    plate = k.outline(3.5) - marks - name
    return {"red": needle, "cream": plate}


def shell(k: Box):
    p = k.seat
    outer = prism(k.outline(), -DEPTH, 0)
    # The carrying bar: part of the same print, flush with the front.
    bar = Pos(k.cx, TOP) * (RectangleRounded(64, 30, 7) - RectangleRounded(54, 20, 3))
    outer += prism(bar, -12, 0) & block(-200, 200, TOP - 1.0, 200, -50, 1)
    outer = chamfer(outer.edges().group_by(Axis.Z)[-1], 0.8)
    body = outer - prism(k.outline(p.wall), -DEPTH - 1, -p.face)

    b = p.board
    body = gc.seat_into(body, p, reliefs=[("bottom", b.part("battery-2pin").x0 - 1.0, b.part("speaker-2pin").x1 + 1.0)])

    # The grille, and two ribs that hold the speaker behind it.
    for y in k.slots():
        body -= block(k.col[0] + 2.4, k.col[1] - 2.4, y - SLOT / 2, y + SLOT / 2, -p.face - 1, 1)
    z_rib = -p.face - SPEAKER[2]
    for y in (SPEAKER_Y - 1.2, SPEAKER_Y + SPEAKER[1] + 0.6):
        body += block(k.col[0] - 0.1, k.col[1] + 0.1, y, y + 1.2, z_rib, -p.face)

    body -= Pos(k.cx, k.cy) * gc.latch_windows(lid_spec(k), latches=LID_LATCHES, tabs=())
    return gc.apply_inlays(body, graphics(k), p.inlay)


def back(k: Box):
    p = k.seat
    l = lid_spec(k)
    z0, z1 = l.z_cover_out, l.z_cover_out + l.back
    plate = Pos(k.cx, k.cy) * gc.lid_plate(l, LID_LATCHES)
    through = lambda x0, x1, y0, y1: block(x0, x1, y0, y1, z0 - 1, z1 + 1)

    # A post that keeps the speaker against the grille.
    sx, sy = k.spk_x, SPEAKER_Y + SPEAKER[1] / 2 + 0.3
    z_spk = -p.face - SPEAKER[2] - 0.4
    plate += block(sx - 5, sx + 5, sy - 0.9, sy + 0.9, z1 - 0.01, z_spk) + block(sx - 0.9, sx + 0.9, sy - 5, sy + 5, z1 - 0.01, z_spk)

    # Four corners that keep the cell in place between this plate and the board's cover.
    w, h, t = CELL[0] + 3.5, CELL[1] + 1.5, 1.4
    cx, cy = CELL_AT
    for sx_ in (-1, 1):
        for sy_ in (-1, 1):
            ox, oy = cx + sx_ * w / 2, cy + sy_ * h / 2
            plate += block(ox, ox + sx_ * t, oy - sy_ * 8, oy + sy_ * t, z1 - 0.01, z1 + 5.0)
            plate += block(ox - sx_ * 8, ox + sx_ * t, oy, oy + sy_ * t, z1 - 0.01, z1 + 5.0)

    # The cable leaves under the grille side; a slot reaches BOOT and RST with a paper clip.
    plate -= through(k.spk_x - 11, k.spk_x - 1, BOTTOM, BOTTOM + p.wall + 7)
    xs = [x for x, _ in p.board.buttons]
    plate -= through(min(xs) - 2.3, max(xs) + 2.3, -23.4, -18.4)
    text = Text("GLANCE // RADIO", font_size=4.6, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    plate -= Pos(k.cx, TOP - 9.5, z0 + 0.4) * (Rot(0, 180, 0) * extrude(text, 0.4))
    return plate


def build() -> Case:
    board = Board()
    seat = Seat(board)
    k = Box(seat)
    in_slab = ((0.0, seat.inlay + 0.01),)

    body, inlays = shell(k)
    parts = [
        Part("radio-body", {"teal": body, **inlays}, lay=gc.face_down, thin_ok=in_slab, explode=(0, 0, 34)),
        Part("radio-lightbar", {"clear": gc.light_bar(seat)}, lay=gc.face_down, explode=(0, 0, 50)),
        Part("radio-cover", {"teal": gc.cover(seat, "GLANCE")}, explode=(0, 0, -14), thin_ok=((0.0, 0.41),)),
        Part("radio-back", {"teal": back(k)}, explode=(0, 0, -52), thin_ok=((0.0, 0.41),)),
        Part("fit-test", {"teal": gc.fit_frame(seat)}, lay=gc.face_down, assembled=False),
    ]
    case = Case("radio", "Radio", seat, parts,
                holds=[("radio-cover", "radio-body", (0, 0, -1)), ("radio-back", "radio-body", (0, 0, -1))])

    # The speaker and the cell as boxes: they must fit where the README says they go.
    spk = block(k.spk_x - SPEAKER[0] / 2, k.spk_x + SPEAKER[0] / 2, SPEAKER_Y + 0.3, SPEAKER_Y + 0.3 + SPEAKER[1],
                -seat.face - SPEAKER[2], -seat.face)
    cell = block(CELL_AT[0] - CELL[0] / 2, CELL_AT[0] + CELL[0] / 2, CELL_AT[1] - CELL[1] / 2, CELL_AT[1] + CELL[1] / 2,
                 k.z_lid_in, k.z_lid_in + CELL[2])
    plug = block(-board.length / 2 - 24, -board.length / 2, board.usb_y - 6.2, board.usb_y + 6.2,
                 seat.z_pcb_back - board.usb_drop - 3.3, seat.z_pcb_back - board.usb_drop + 3.3)

    def contents():
        import checks
        rows = []
        for name, solid in (("speaker 30 x 20 x 7", spk), ("LiPo cell 50 x 34 x 6", cell), ("straight USB-C plug, 24 mm", plug)):
            worst = max(checks.overlap(solid, q.body) for q in parts if q.assembled)
            others = [s for n, s in (("spk", spk), ("cell", cell), ("plug", plug)) if s is not solid]
            worst = max([worst] + [checks.overlap(solid, o) for o in others])
            rows.append((f"room for the {name}", worst <= 0.01, f"largest overlap {worst:.3f} mm3"))
        return rows

    case.extra_checks = contents
    case.facts = {"size": (k.w, k.h + 14, DEPTH), "speaker": SPEAKER, "cell": CELL}

    place = gc.standing(0, (k.cx, 0, -BOTTOM))
    names = [p.name for p in parts if p.assembled]
    props = [{"box": [k.spk_x, SPEAKER_Y + 0.3 + SPEAKER[1] / 2, -seat.face - SPEAKER[2] / 2, *SPEAKER], "colour": "black",
              "explode": [0, 0, 10]},
             {"box": [CELL_AT[0], CELL_AT[1], k.z_lid_in + CELL[2] / 2, *CELL], "colour": "grey", "explode": [0, 0, -34]}]
    shot = {"items": [{"part": n, "at": place} for n in names], "boards": [{"at": place, "screen": "playing.png"}]}
    high = gc.standing(0, (k.cx, 0, -BOTTOM + 30))
    burst = {"items": [{"part": n, "at": high} for n in names], "boards": [{"at": high, "screen": "playing.png"}],
             "props": [{**q, "at": high} for q in props], "explode": 1.0}
    mid = (0, 0, 38)
    case.views = {
        "hero": {**shot, "camera": gc.camera(mid, 470, 28, 14)},
        "front": {**shot, "camera": gc.camera(mid, 470, 0, 3, lens=100)},
        "back": {**shot, "camera": gc.camera(mid, 470, 208, 16)},
        "inside": {"items": [{"part": n, "at": place} for n in names if n != "radio-back"],
                   "boards": [{"at": place, "screen": "playing.png"}], "props": [{**q, "at": place} for q in props[:1]],
                   "exposure": 0.6, "camera": gc.camera((0, -12, 38), 400, 196, 22)},
        "exploded": {**burst, "camera": gc.camera((0, -12, 66), 620, 58, 14)},
    }
    return case


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["radio", *sys.argv[1:]])
