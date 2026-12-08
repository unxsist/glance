#!/usr/bin/env python3
"""Glance Console: a low control-desk wedge for the key deck.

    uv run --with build123d==0.14.0 python hardware/cases/build.py console

The screen lies back at 28 degrees like a section of a mixing desk, between
two thick end cheeks that slide on from below; write-on fields sit under the
four columns of keys. Everything that touches the board comes from
../common/glance_case.py.
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "common"))

from build123d import Align, Axis, Plane, Polygon, Pos, Rectangle, RectangleRounded, Rot, Text, chamfer, extrude, fillet, offset

import glance_case as gc
from glance_case import FONT, Board, Case, Part, Seat, block, prism

TILT = 28.0                                   # the panel, from the desk
BACK_RAKE = 15.0                              # the back wall leans out towards the desk
LIP = 11.0                                    # height of the front edge
Y_FRONT, Y_BACK = -35.0, 32.0                 # the panel along the seat's Y: towards you, away from you
BAY = 11.5                                    # room beside the board's USB-C socket for an angled plug
CHEEK, PROUD = 8.0, 2.0                       # end cheeks: thickness, and how far they stand out all round
RAILS = (-22.0, 16.0)                         # where the cheeks' rails are, along the seat's Y
RAIL_TOP = -2.3                               # the rails stop this far under the panel's surface
LIFT = 0.6                                    # the body hangs this far above the desk; it stands on its cheeks


class Desk:
    def __init__(self, seat: Seat):
        self.seat = p = seat
        b = p.board
        s, c = math.sin(math.radians(TILT)), math.cos(math.radians(TILT))
        self.x0 = -b.length / 2 - BAY - p.wall
        self.x1 = 2 * b.screen_x - self.x0                       # the screen in the middle
        length = Y_BACK - Y_FRONT
        top = (length * c, LIP + length * s)
        self.profile = [(0, 0), (0, LIP), top, (top[0] + top[1] * math.tan(math.radians(BACK_RAKE)), 0)]
        # Desk frame (X as the seat's, Y away from you, Z up) from the seat's frame, and back.
        self.from_seat = gc.matrix(((1, 0, 0), (0, c, s), (0, -s, c)), (0, -Y_FRONT * c, LIP - Y_FRONT * s))
        self.to_seat = gc.to_location(gc.mat_inv(self.from_seat))
        self.size = (self.x1 - self.x0 + 2 * CHEEK, self.profile[3][0] + 2 * PROUD, top[1] + PROUD)

    def side(self, grow: float = 0.0):
        """The side view as a face in the desk frame's YZ plane."""
        face = Plane.YZ * Polygon(*self.profile, align=None)
        face = fillet(face.vertices().sort_by(Axis.Z)[-2:], 3.0)        # the two upper corners
        return offset(face, grow) if grow else face

    def below(self, z: float):
        """Everything under height z above the desk, in the seat's frame."""
        return self.to_seat * block(-200, 200, -200, 200, -100, z)


def graphics(d: Desk):
    p = d.seat
    cx = p.board.screen_x
    white = None
    for i in range(4):                                             # a write-on field under each column of keys
        f = Pos(cx + (i - 1.5) * p.board.screen_w / 4, -27.6) * RectangleRounded(10.4, 6.2, 1.2)
        white = f if white is None else white + f
    white += Pos(cx - p.window[0] / 2, 26.2) * Text("GLANCE", font_size=4.6, font_path=str(FONT), align=(Align.MIN, Align.CENTER))
    amber = None
    x_end = cx + p.window[0] / 2
    for i in range(8):                                             # a level ladder, the last two lit
        bar = gc.rect(x_end - 1.2 - i * 2.6, x_end - i * 2.6, 24.4, 28.0)
        if i < 2:
            amber = bar if amber is None else amber + bar
        else:
            white += bar
    return {"white": white, "amber": amber}


def rail(d: Desk, x: float, y: float, turn: float, clear: float, z_top: float):
    return Pos(x, y) * Rot(0, 0, turn) * prism(gc.dovetail(clear), -90, z_top)


def body(d: Desk):
    p = d.seat
    width = d.x1 - d.x0
    outer = Pos(d.x0, 0, 0) * extrude(d.side(), width, dir=(1, 0, 0))
    hollow = Pos(d.x0 + p.wall, 0, 0) * extrude(d.side(-p.wall), width - 2 * p.wall, dir=(1, 0, 0))
    hollow += Pos(0, 0, -8) * hollow                                # open underneath
    shell = d.to_seat * (outer - hollow)
    shell = gc.seat_into(shell, p)

    # Sockets for the cheeks' rails, in ribs on the inside of the side walls
    # (cut to the outside shape, so they end in the back wall and not behind it).
    inside = d.to_seat * outer
    for y in RAILS:
        shell += block(d.x0 + p.wall - 0.1, d.x0 + p.wall + 3.2, y - 6.5, y + 6.5, -90, -p.face) & inside
        shell += block(d.x1 - p.wall - 3.2, d.x1 - p.wall + 0.1, y - 6.5, y + 6.5, -90, -p.face) & inside
        shell -= rail(d, d.x0, y, -90, 0.2, RAIL_TOP + 0.3)
        shell -= rail(d, d.x1, y, 90, 0.2, RAIL_TOP + 0.3)

    # A straight USB-C plug comes in through the left cheek; an angled one stays inside
    # and its cable leaves under the back wall.
    shell -= gc.usb_port(p, d.x0 - 1, -p.out_x / 2 + 0.2)
    back = d.profile[3][0]
    shell -= d.to_seat * block(d.x0 + 12, d.x0 + 22, back - 12, back + 2, -1, 6.5)
    shell -= d.below(LIFT)
    return gc.apply_inlays(shell, graphics(d), p.inlay)


def cheek(d: Desk, left: bool):
    p = d.seat
    x_in = d.x0 if left else d.x1
    x_out = x_in - CHEEK if left else x_in + CHEEK
    plate = Pos(min(x_in, x_out), 0, 0) * extrude(d.side(PROUD), CHEEK, dir=(1, 0, 0))
    outside = plate.faces().sort_by(Axis.X)[0 if left else -1]
    plate = chamfer(outside.edges(), 1.6)
    solid = d.to_seat * plate
    for y in RAILS:
        solid += rail(d, x_in, y, -90 if left else 90, 0.0, RAIL_TOP)
    if left:
        solid -= gc.usb_port(p, x_out - 1, x_in + 1)
    return solid - d.below(0.0)


def build() -> Case:
    board = Board()
    seat = Seat(board, face=2.4)
    d = Desk(seat)
    in_slab = ((0.0, seat.inlay + 0.01),)

    shell, inlays = body(d)
    left, right = cheek(d, True), cheek(d, False)
    parts = [
        Part("console-body", {"black": shell, **inlays}, lay=gc.face_down, thin_ok=in_slab, explode=(0, 0, 30)),
        Part("console-lightbar", {"clear": gc.light_bar(seat)}, lay=gc.face_down, explode=(0, 0, 44)),
        Part("console-cover", {"black": gc.cover(seat, "GLANCE")}, explode=(0, 0, -26), thin_ok=((0.0, 0.41),)),
        Part("console-cheek-left", {"wood": left}, lay=lambda s: Rot(0, -90, 0) * s, explode=(-30, 0, 0)),
        Part("console-cheek-right", {"wood": right}, lay=lambda s: Rot(0, 90, 0) * s, explode=(30, 0, 0)),
        Part("fit-test", {"black": gc.fit_frame(seat)}, lay=gc.face_down, assembled=False),
    ]
    case = Case("console", "Console", seat, parts, holds=[("console-cover", "console-body", (0, 0, -1))])

    def rails():
        import checks
        rows = []
        for name, solid, out in (("left", left, -1), ("right", right, 1)):
            off = checks.overlap(Pos(out * 0.8, 0, 0) * solid, shell)
            up = checks.overlap(Pos(0, 0, 0.8) * solid, shell)
            along = checks.overlap(Pos(0, 0.8, 0) * solid, shell)
            down = checks.overlap(Pos(0, 0, -0.8) * solid, shell)
            rows.append((f"{name} cheek keyed on (0.8 mm moves, mm3 of collision; it comes off downwards only)",
                         min(off, up, along) > 0.05 and down <= 0.01,
                         f"outwards {off:.2f}, upwards {up:.2f}, along {along:.2f}, downwards {down:.3f}"))
        return rows

    case.extra_checks = rails
    case.facts = {"size": d.size, "tilt": TILT}

    # Desk frame to the pictures' frame: turned so the front faces the viewer.
    depth = d.profile[3][0]
    place = gc.mat_mul(gc.matrix(((-1, 0, 0), (0, -1, 0), (0, 0, 1)), (board.screen_x, depth / 2, 0)), d.from_seat)
    names = [p.name for p in parts if p.assembled]
    shot = {"items": [{"part": n, "at": place} for n in names], "boards": [{"at": place, "screen": "deck.png"}]}
    high = gc.mat_mul(gc.mat_move(0, 0, 55), place)
    burst = {"items": [{"part": n, "at": high} for n in names], "boards": [{"at": high, "screen": "deck.png"}], "explode": 1.0}
    case.views = {
        "hero": {**shot, "camera": gc.camera((0, 0, 18), 420, 30, 34)},
        "front": {**shot, "camera": gc.camera((0, 0, 18), 420, 0, 40, lens=90)},
        "back": {**shot, "exposure": 0.8, "camera": gc.camera((0, 0, 18), 420, 208, 24)},
        "side": {**shot, "camera": gc.camera((0, 0, 20), 420, 90, 3, lens=90)},
        "exploded": {**burst, "exposure": 0.6, "camera": gc.camera((0, 0, 60), 600, 40, 22)},
    }
    return case


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["console", *sys.argv[1:]])
