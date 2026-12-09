#!/usr/bin/env python3
"""Glance Console: a low control-desk wedge for the key deck. For the
ESP32-2432S024 (2.4") or the ESP32-2432S028 (2.8").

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
BAY = 11.5                                    # room beside the board's USB sockets for an angled plug
PROUD = 2.0                                   # how far the end cheeks stand out all round
RAIL_TOP = -2.3                               # the rails stop this far under the panel's surface

# The desk per board. The 2.8" one is the 2.4" one scaled by about 1.15
# round its larger seat; the tilt, the bay and the joints stay the same.
#   lip      height of the front edge
#   panel    the panel along the seat's Y: towards you, away from you
#   rails    where the cheeks' rails are, along the seat's Y. On the 2.8"
#            board the plugs take up the edge to 18.6 above the middle, so
#            the upper rail is above that (its socket's corner 0.5 clear of
#            the port, not touching it) and the panel goes back further to
#            keep the rail inside the back wall.
#   cheek    the end cheeks' thickness
#   fields   the write-on fields: y, width, height
#   name     the name's y and size
#   ladder   the level ladder: bar width, pitch, from y, to y
SIZES = {
    "2432s024": {"lip": 11.0, "panel": (-35.0, 32.0), "rails": (-22.0, 16.0), "cheek": 8.0,
                 "fields": (-27.6, 10.4, 6.2), "name": (26.2, 4.6), "ladder": (1.2, 2.6, 24.4, 28.0)},
    "2432s028": {"lip": 12.5, "panel": (-40.0, 40.0), "rails": (-25.5, 23.5), "cheek": 9.0,
                 "fields": (-31.6, 12.0, 7.1), "name": (32.0, 5.2), "ladder": (1.4, 3.0, 29.9, 34.0)},
}
LIFT = 0.6                                    # the body hangs this far above the desk; it stands on its cheeks


class Desk:
    def __init__(self, seat: Seat):
        self.seat = p = seat
        b = p.board
        self.sizes = sizes = SIZES[b.key]
        LIP, (Y_FRONT, Y_BACK), CHEEK = sizes["lip"], sizes["panel"], sizes["cheek"]
        self.rails, self.cheek = sizes["rails"], CHEEK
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

    def side(self, grow: float = 0.0, below: float = 0.0):
        """The side view as a face in the desk frame's YZ plane. `below`
        carries the front and back edges on that far under the desk."""
        (y0, _), lip, top, (y1, _) = self.profile
        profile = [(y0, -below), lip, top, (y1 + below * math.tan(math.radians(BACK_RAKE)), -below)]
        face = Plane.YZ * Polygon(*profile, align=None)
        face = fillet(face.vertices().sort_by(Axis.Z)[-2:], 3.0)        # the two upper corners
        return offset(face, grow) if grow else face

    def below(self, z: float):
        """Everything under height z above the desk, in the seat's frame."""
        return self.to_seat * block(-200, 200, -200, 200, -100, z)


def graphics(d: Desk):
    p = d.seat
    cx = p.board.screen_x
    fy, fw, fh = d.sizes["fields"]
    ny, size = d.sizes["name"]
    bw, pitch, ly0, ly1 = d.sizes["ladder"]
    white = None
    for i in range(4):                                             # a write-on field under each column of keys
        f = Pos(cx + (i - 1.5) * p.board.screen_w / 4, fy) * RectangleRounded(fw, fh, 1.2)
        white = f if white is None else white + f
    white += Pos(cx - p.window[0] / 2, ny) * Text("GLANCE", font_size=size, font_path=str(FONT), align=(Align.MIN, Align.CENTER))
    amber = None
    x_end = cx + p.window[0] / 2
    for i in range(8):                                             # a level ladder, the last two lit
        bar = gc.rect(x_end - bw - i * pitch, x_end - i * pitch, ly0, ly1)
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
    # Open underneath: the hollow runs on through the desk along the walls,
    # so the raked back wall keeps its thickness down to its foot.
    hollow = Pos(d.x0 + p.wall, 0, 0) * extrude(d.side(-p.wall, below=8.0), width - 2 * p.wall, dir=(1, 0, 0))
    shell = d.to_seat * (outer - hollow)
    shell = gc.seat_into(shell, p)

    # Sockets for the cheeks' rails, in ribs on the inside of the side walls
    # (cut to the outside shape, so they end in the back wall and not behind it).
    inside = d.to_seat * outer
    for y in d.rails:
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
    CHEEK = d.cheek
    x_in = d.x0 if left else d.x1
    x_out = x_in - CHEEK if left else x_in + CHEEK
    plate = Pos(min(x_in, x_out), 0, 0) * extrude(d.side(PROUD), CHEEK, dir=(1, 0, 0))
    outside = plate.faces().sort_by(Axis.X)[0 if left else -1]
    plate = chamfer(outside.edges(), 1.6)
    solid = d.to_seat * plate
    for y in d.rails:
        solid += rail(d, x_in, y, -90 if left else 90, 0.0, RAIL_TOP)
    if left:
        solid -= gc.usb_port(p, x_out - 1, x_in + 1)
    return solid - d.below(0.0)


def build(board_key: str = "2432s024") -> Case:
    board = gc.board(board_key)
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
        # The rails run down and back to the desk: they must end inside the back wall.
        outline = d.to_seat * (Pos(d.x0 - 20, 0, 0) * extrude(d.side(), d.x1 - d.x0 + 40, dir=(1, 0, 0)))
        out = sum(gc.volume(rail(d, d.x0, y, -90, 0.0, RAIL_TOP) - d.below(0.0) - outline) for y in d.rails)
        rows.append(("the cheeks' rails stay inside the body's outline", out <= 0.01, f"{out:.3f} mm3 outside"))
        # The front and back walls keep their thickness down to the desk: between
        # the rails' ribs, nothing of the body in the 6 mm inside their faces.
        xa, xb = d.x0 + seat.wall + 3.3, d.x1 - seat.wall - 3.3

        def inner(grow):
            return d.to_seat * (Pos(xa, 0, 0) * extrude(d.side(grow, below=8.0), xb - xa, dir=(1, 0, 0)))

        skin = inner(-seat.wall) - inner(-seat.wall - 6.0)
        ledge = checks.overlap(shell, (skin - d.below(LIFT)) & d.below(seat.wall + 1.0))
        rows.append(("the walls keep their thickness down to the desk (no ledge inside)", ledge <= 0.01,
                     f"{ledge:.3f} mm3 inside the walls' faces"))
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
    Z = board.zoom
    case.views = {
        "hero": {**shot, "camera": gc.camera((0, 0, 18), 420, 30, 34, zoom=Z)},
        "front": {**shot, "camera": gc.camera((0, 0, 18), 420, 0, 40, lens=90, zoom=Z)},
        "back": {**shot, "exposure": 0.8, "camera": gc.camera((0, 0, 18), 420, 208, 24, zoom=Z)},
        "side": {**shot, "camera": gc.camera((0, 0, 20), 420, 90, 3, lens=90, zoom=Z)},
        "exploded": {**burst, "exposure": 0.6, "camera": gc.camera((0, 0, 60), 600, 40, 22, zoom=Z)},
    }
    return case


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["console", *sys.argv[1:]])
