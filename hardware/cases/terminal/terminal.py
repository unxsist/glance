#!/usr/bin/env python3
"""Glance Terminal: a small video terminal on a foot, for the agent cockpit.

    uv run --with build123d==0.14.0 python hardware/cases/build.py terminal

A deep head that narrows to the back, the screen set into a dark mask,
a latched back and a foot the head slides onto. Everything
that touches the board comes from ../common/glance_case.py.
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "common"))

from build123d import Align, Axis, Plane, Pos, Rectangle, RectangleRounded, Rot, Text, chamfer, extrude, fillet, loft

import glance_case as gc
from glance_case import FONT, FONT_MONO, Board, Case, Latch, Lid, Part, Seat, block, prism

W, H, R = 106.0, 76.0, 7.0                    # the head's front
T = 2.2                                       # its walls
REAR_W, REAR_H = 88.0, 58.0                   # the back end
Z1, Z2, Z3 = -12.0, -46.0, -54.0              # straight, narrowing, straight
DROP = 5.0                                    # the screen sits this far above the middle of the front
LEAN = 8.0                                    # the head leans back on its foot
NECK = 17.0                                   # desk to the head's underside, under its middle
RAIL = (-52.5, -9.5)                          # the foot's rail under the head, front to back


class Head:
    def __init__(self, seat: Seat):
        self.seat = seat
        self.cx, self.cy = seat.board.screen_x, -DROP            # middle of the front, in the seat's frame
        self.y0 = self.cy - H / 2                                # underside
        self.rear_cy = self.y0 + REAR_H / 2

    def section(self, w, h, r, cy, z):
        return Plane.XY.offset(z) * Pos(self.cx, cy) * RectangleRounded(w, h, r)

    def solid(self, inset: float, z_front: float, z_back: float):
        """The head's outline shrunk by `inset`, from z_front to z_back."""
        fw, fh, rw, rh = W - 2 * inset, H - 2 * inset, REAR_W - 2 * inset, REAR_H - 2 * inset
        r = R - inset
        front = extrude(self.section(fw, fh, r, self.cy, Z1), z_front - Z1, dir=(0, 0, 1))
        mid = loft([self.section(fw, fh, r, self.cy, Z1), self.section(rw, rh, r, self.rear_cy, Z2)])
        rear = extrude(self.section(rw, rh, r, self.rear_cy, Z2), Z2 - z_back, dir=(0, 0, -1))
        return front + mid + rear


def graphics(h: Head):
    p = h.seat
    mask = Pos(p.board.screen_x, 0) * RectangleRounded(67.0, 49.0, 6.0)
    y = (-24.5 + h.y0) / 2
    name = Pos(h.cx - 36, y) * Text("GLANCE", font_size=6.4, font_path=str(FONT_MONO), align=(Align.MIN, Align.CENTER))
    x_end = name.bounding_box().max.X
    cursor = gc.rect(x_end + 1.6, x_end + 5.2, y - 3.3, y + 3.3)
    return {"brown": mask + name, "green": cursor}


def lid_spec(h: Head):
    return Lid(REAR_W - 2 * T, REAR_H - 2 * T, Z3 + 1.4, back=2.0, wall=T, radius=R - T)


LID_LATCHES = (Latch("top", 22, +1), Latch("top", -22, -1), Latch("bottom", 22, +1), Latch("bottom", -22, -1))


def head(h: Head):
    p = h.seat
    outer = h.solid(0, 0, Z3)
    outer = chamfer(outer.edges().group_by(Axis.Z)[-1], 1.0)
    body = outer - h.solid(T, -p.face, Z3 - 1)
    body = gc.seat_into(body, p)

    # A straight USB-C plug comes in through the left cheek; an angled one stays inside.
    body -= gc.usb_port(p, h.cx - W / 2 - 1, -p.out_x / 2 + 0.2)

    # Slits in the top, over the narrowing part.
    for i in range(-3, 4):
        x = h.cx + i * 6.5
        body -= block(x - 1.1, x + 1.1, 6, 40, -42, -24)

    # A rail socket under the head for the foot, in a rib that starts at the front so it prints.
    body += block(h.cx - 8.5, h.cx + 8.5, h.y0 + 0.1, h.y0 + 5.0, -49.0, -p.face)
    body -= Pos(h.cx, h.y0) * prism(gc.dovetail(0.2), Z3 - 1, RAIL[1] + 0.2)

    body -= Pos(h.cx, h.rear_cy) * gc.latch_windows(lid_spec(h), reach=T + 1, latches=LID_LATCHES, tabs=())
    return gc.apply_inlays(body, graphics(h), p.inlay)


def back(h: Head):
    l = lid_spec(h)
    plate = gc.lid_plate(l, LID_LATCHES)
    # The cable leaves at the bottom, over the foot's rail.
    plate -= block(-6, 6, -l.cav_y / 2 - 1, -l.cav_y / 2 + 7, l.z_cover_out - 1, l.z_cover_out + l.back + 1)
    for i in range(5):
        y = 16 - i * 4.4
        plate -= block(-17, 17, y - 0.9, y + 0.9, l.z_cover_out - 1, l.z_cover_out + l.back + 1)
    text = Text("GLANCE // TERMINAL", font_size=4.2, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    plate -= Pos(0, -12, l.z_cover_out + 0.4) * (Rot(0, 180, 0) * extrude(text, 0.4))
    return Pos(h.cx, h.rear_cy) * plate


def foot_frame(h: Head):
    """The foot's own frame (X as the head's, Y to the back, Z up) in the head's frame."""
    s, c = math.sin(math.radians(LEAN)), math.cos(math.radians(LEAN))
    under = (h.cx, h.y0, (RAIL[0] + RAIL[1]) / 2)
    origin = (under[0], under[1] - NECK * c, under[2] - NECK * s)
    return gc.matrix(((1, 0, 0), (0, s, -c), (0, c, s)), origin)


def foot(h: Head):
    to_head = gc.to_location(foot_frame(h))
    base = prism(RectangleRounded(78, 68, 12), 0, 4.0)
    base = chamfer(base.edges().group_by(Axis.Z)[-1], 1.2)
    neck = block(-11, 11, -22, 22, 3.9, 40)
    neck = fillet(neck.edges().filter_by(Axis.Z), 5.0)
    solid = to_head * (base + neck)
    solid -= block(h.cx - 60, h.cx + 60, h.y0, h.y0 + 60, -120, 60)      # the head's underside
    solid += Pos(h.cx, h.y0) * prism(gc.dovetail(0.0), RAIL[0], RAIL[1])
    return solid, to_head


def build() -> Case:
    board = Board()
    seat = Seat(board, face=3.4)
    h = Head(seat)
    front = gc.face_down
    in_slab = ((0.0, seat.inlay + 0.01),)

    body, inlays = head(h)
    stand, to_head = foot(h)
    parts = [
        Part("terminal-head", {"ivory": body, **inlays}, lay=front, thin_ok=in_slab, explode=(0, 0, 34)),
        Part("terminal-lightbar", {"clear": gc.light_bar(seat)}, lay=front, explode=(0, 0, 16)),
        Part("terminal-cover", {"brown": gc.cover(seat, "GLANCE")}, explode=(0, 0, -16), thin_ok=((0.0, 0.41),)),
        Part("terminal-back", {"brown": back(h)}, explode=(0, 0, -44), thin_ok=((0.0, 0.41),)),
        Part("terminal-foot", {"brown": stand}, lay=lambda s: to_head.inverse() * s, explode=(0, -34, -10)),
        Part("fit-test", {"ivory": gc.fit_frame(seat)}, lay=front, assembled=False),
    ]
    case = Case("terminal", "Terminal", seat, parts,
                holds=[("terminal-cover", "terminal-head", (0, 0, -1)), ("terminal-back", "terminal-head", (0, 0, -1))])

    def rail():
        import checks
        a, f = body, stand
        down = checks.overlap(Pos(0, -0.8, 0) * f, a)
        side = checks.overlap(Pos(0.8, 0, 0) * f, a)
        fwd = checks.overlap(Pos(0, 0, 0.8) * f, a)
        return [("foot keyed under the head (0.8 mm moves, mm3 of collision)", min(down, side, fwd) > 0.05,
                 f"down {down:.2f}, sideways {side:.2f}, forwards {fwd:.2f}")]

    case.extra_checks = rail
    case.facts = {"size": (W, H, -Z3), "lean": LEAN}

    t = math.radians(LEAN)
    o = gc.mat_point(foot_frame(h), (0, 0, 0))
    place = gc.standing(LEAN, (h.cx, 0, -(o[1] * math.cos(t) + o[2] * math.sin(t))))
    names = [p.name for p in parts if p.assembled]
    shot = {"items": [{"part": n, "at": place} for n in names], "boards": [{"at": place, "screen": "cockpit.png"}]}
    mid = gc.mat_point(place, (h.cx, h.cy - 8, -27))
    lifted = gc.mat_mul(gc.mat_move(0, 0, 45), place)
    burst = {"items": [{"part": n, "at": lifted} for n in names], "boards": [{"at": lifted, "screen": "cockpit.png"}], "explode": 1.0}
    case.views = {
        "hero": {**shot, "camera": gc.camera(mid, 430, 32, 16)},
        "front": {**shot, "camera": gc.camera(mid, 470, 0, 3, lens=100)},
        "back": {**shot, "camera": gc.camera(mid, 430, 212, 18)},
        "side": {**shot, "camera": gc.camera(mid, 470, 90, 4, lens=90)},
        "exploded": {**burst, "camera": gc.camera((mid[0], mid[1] - 10, mid[2] + 40), 640, 62, 14)},
    }
    return case


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["terminal", *sys.argv[1:]])
