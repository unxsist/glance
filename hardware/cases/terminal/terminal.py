#!/usr/bin/env python3
"""Glance Terminal: a small video terminal on a foot, for the agent cockpit.
For the ESP32-2432S024 (2.4") or the ESP32-2432S028 (2.8").

    uv run --with build123d==0.14.0 python hardware/cases/build.py terminal

A deep head that narrows to the back, the screen set into a dark mask,
a latched back and a foot the head slides onto and clicks into. Everything
that touches the board comes from ../common/glance_case.py.
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "common"))

from build123d import Align, Axis, Plane, Polygon, Pos, Rectangle, RectangleRounded, Rot, Text, chamfer, extrude, fillet, loft

import glance_case as gc
from glance_case import FONT, FONT_MONO, Board, Case, Latch, Lid, Part, Seat, block, prism

T = 2.2                                       # the head's walls
LEAN = 8.0                                    # the head leans back on its foot
NECK = 17.0                                   # desk to the head's underside, under its middle

# The foot's rail in the head's socket. The socket is the shared dovetail
# with 0.2 mm all round, the rail 0.1 mm smaller than the key all round, so
# they slide with 0.3 mm (0.2 was a little too tight to slide easily). Only
# the rail changed, so a new foot also fits a head printed before.
SOCKET_CL, RAIL_CL = 0.2, -0.1
STOP_CL = 0.05                                # the rail's front end to the end of the socket

# The click: the back of the socket's roof is a sprung tongue, open to the
# back, with a window in it. A bump on the back of the rail lifts the tongue
# as the head slides home and drops into the window. Its back is steep enough
# to hold the head, not so steep that a firm pull forwards cannot take it off.
TONGUE_L, TONGUE_T, TONGUE_SLOT = 20.0, 1.8, 1.2
BAR, WINDOW, WINDOW_W = 1.8, 3.8, 5.6         # the tongue's end behind the window, then the window
BUMP_H, BUMP_W, BUMP_TOP = 1.2, 5.0, 0.6
CATCH, RAMP = 50.0, 30.0                      # the bump's back and front, in degrees from the rail
LATCH_CL = 0.05                               # the bump's back to the tongue's end, at the end's lower edge

# The head per board. The 2.8" one is the 2.4" one scaled by about 1.15,
# the larger seat's size; walls, lean, neck and the joints stay the same.
#   front     the head's front: width, height, corner radius
#   rear      the back end: width, height
#   z         where the head turns: straight to z1, narrowing to z2, straight to z3
#   drop      the screen sits this far above the middle of the front
#   rail      the foot's rail under the head, front to back; the rib it runs in ends at rib_z
#   slits     in the top: pitch, from y0 to y1, between z0 and z1
#   mask      the dark field round the screen: width, height, radius
#   name      left end of the name from the screen's middle, and its size
#   foot      the foot's base (width, depth, radius) and half the neck (across, along)
#   lid       the back: x of its latches, the slits' top y, pitch and half-width, the label's y
SIZES = {
    "2432s024": {"front": (106.0, 76.0, 7.0), "rear": (88.0, 58.0), "z": (-12.0, -46.0, -54.0), "drop": 5.0,
                 "rail": (-52.5, -9.5), "rib_z": -49.0, "slits": (6.5, 6, 40, -42, -24),
                 "mask": (67.0, 49.0, 6.0), "name": (36, 6.4), "foot": ((78, 68, 12), (11, 22)),
                 "lid": (22, 16, 4.4, 17, -12)},
    "2432s028": {"front": (121.0, 87.0, 8.0), "rear": (101.0, 67.0), "z": (-14.0, -53.0, -62.0), "drop": 6.0,
                 "rail": (-60.5, -11.0), "rib_z": -56.5, "slits": (7.5, 6, 46, -49, -28),
                 "mask": (77.0, 56.0, 7.0), "name": (41.5, 7.4), "foot": ((90, 78, 13), (11, 25)),
                 "lid": (25, 18.5, 5.0, 19.5, -14)},
}


class Head:
    def __init__(self, seat: Seat):
        self.seat = seat
        self.size = size = SIZES[seat.board.key]
        self.W, self.H, self.R = size["front"]
        self.REAR_W, self.REAR_H = size["rear"]
        self.Z1, self.Z2, self.Z3 = size["z"]
        self.RAIL = size["rail"]
        self.cx, self.cy = seat.board.screen_x, -size["drop"]    # middle of the front, in the seat's frame
        self.y0 = self.cy - self.H / 2                           # underside
        self.rear_cy = self.y0 + self.REAR_H / 2

    def section(self, w, h, r, cy, z):
        return Plane.XY.offset(z) * Pos(self.cx, cy) * RectangleRounded(w, h, r)

    def solid(self, inset: float, z_front: float, z_back: float):
        """The head's outline shrunk by `inset`, from z_front to z_back."""
        W, H, R, REAR_W, REAR_H, Z1, Z2 = self.W, self.H, self.R, self.REAR_W, self.REAR_H, self.Z1, self.Z2
        fw, fh, rw, rh = W - 2 * inset, H - 2 * inset, REAR_W - 2 * inset, REAR_H - 2 * inset
        r = R - inset
        front = extrude(self.section(fw, fh, r, self.cy, Z1), z_front - Z1, dir=(0, 0, 1))
        mid = loft([self.section(fw, fh, r, self.cy, Z1), self.section(rw, rh, r, self.rear_cy, Z2)])
        rear = extrude(self.section(rw, rh, r, self.rear_cy, Z2), Z2 - z_back, dir=(0, 0, -1))
        return front + mid + rear


def graphics(h: Head):
    p = h.seat
    mw, mh, mr = h.size["mask"]
    left, size = h.size["name"]
    mask = Pos(p.board.screen_x, 0) * RectangleRounded(mw, mh, mr)
    y = (-mh / 2 + h.y0) / 2
    name = Pos(h.cx - left, y) * Text("GLANCE", font_size=size, font_path=str(FONT_MONO), align=(Align.MIN, Align.CENTER))
    x_end = name.bounding_box().max.X
    cursor = gc.rect(x_end + 1.6, x_end + 5.2, y - 3.3, y + 3.3)
    return {"brown": mask + name, "green": cursor}


def socket_roof(h: Head) -> float:
    return h.y0 + gc.KEY_DEPTH + SOCKET_CL


def tongue(h: Head, body):
    """Free the back of the socket's roof as a sprung tongue, open to the
    back, with the window the foot's bump clicks into. It lies along the
    head, so it prints standing, and the window's edges bridge."""
    Z3, roof = h.Z3, socket_roof(h)
    half = gc.KEY_NECK / 2 + gc.KEY_DEPTH + 2 * SOCKET_CL             # the roof's half width
    root = Z3 + TONGUE_L
    body -= block(h.cx - half - TONGUE_SLOT, h.cx + half + TONGUE_SLOT, roof, h.y0 + 6.0, Z3 - 1, root)
    half -= 0.3                                                       # clear of the socket's top corners
    body += block(h.cx - half, h.cx + half, roof, roof + TONGUE_T, Z3, root + 1.0)
    w0 = Z3 + BAR
    body -= block(h.cx - WINDOW_W / 2, h.cx + WINDOW_W / 2, roof - 0.1, roof + TONGUE_T + 0.1, w0, w0 + WINDOW)
    # A lead-in under the tongue's end, for the bump to ride up on.
    lead = Polygon((roof - 0.01, Z3 - 0.01), (roof + 0.8, Z3 - 0.01), (roof - 0.01, Z3 + 0.8), align=None)
    return body - Pos(h.cx, 0, 0) * extrude(Plane.YZ * lead, half + 1, both=True)


def bump(h: Head):
    """The bump on the back of the foot's rail: ramped in front, its back
    LATCH_CL clear of the tongue's end where that end's lower edge is."""
    top = h.y0 + gc.KEY_DEPTH + RAIL_CL                              # the rail's top
    gap = socket_roof(h) - top
    cot_c, cot_r = 1 / math.tan(math.radians(CATCH)), 1 / math.tan(math.radians(RAMP))
    z0 = h.Z3 + BAR + LATCH_CL - gap * cot_c
    z1, z2 = z0 + BUMP_H * cot_c, z0 + BUMP_H * cot_c + BUMP_TOP
    z3 = z2 + BUMP_H * cot_r
    assert z0 > h.RAIL[0] + 0.05, "the bump must sit on the rail"
    pts = [(top - 0.5, z0), (top, z0), (top + BUMP_H, z1), (top + BUMP_H, z2), (top, z3), (top - 0.5, z3)]
    return Pos(h.cx, 0, 0) * extrude(Plane.YZ * Polygon(*pts, align=None), BUMP_W / 2, both=True)


def lid_spec(h: Head):
    return Lid(h.REAR_W - 2 * T, h.REAR_H - 2 * T, h.Z3 + 1.4, back=2.0, wall=T, radius=h.R - T)


def lid_latches(h: Head):
    x = h.size["lid"][0]
    return (Latch("top", x, +1), Latch("top", -x, -1), Latch("bottom", x, +1), Latch("bottom", -x, -1))


def head(h: Head):
    p = h.seat
    W, Z3, RAIL = h.W, h.Z3, h.RAIL
    outer = h.solid(0, 0, Z3)
    outer = chamfer(outer.edges().group_by(Axis.Z)[-1], 1.0)
    body = outer - h.solid(T, -p.face, Z3 - 1)
    body = gc.seat_into(body, p)

    # A straight USB-C plug comes in through the left cheek; an angled one stays inside.
    body -= gc.usb_port(p, h.cx - W / 2 - 1, -p.out_x / 2 + 0.2)

    # Slits in the top, over the narrowing part.
    pitch, y0, y1, z0, z1 = h.size["slits"]
    for i in range(-3, 4):
        x = h.cx + i * pitch
        body -= block(x - 1.1, x + 1.1, y0, y1, z0, z1)

    # A rail socket under the head for the foot, in a rib that starts at the front so it prints.
    body += block(h.cx - 8.5, h.cx + 8.5, h.y0 + 0.1, h.y0 + 5.0, h.size["rib_z"], -p.face)
    body -= Pos(h.cx, h.y0) * prism(gc.dovetail(SOCKET_CL), Z3 - 1, RAIL[1] + STOP_CL)
    body = tongue(h, body)

    body -= Pos(h.cx, h.rear_cy) * gc.latch_windows(lid_spec(h), reach=T + 1, latches=lid_latches(h), tabs=())
    return gc.apply_inlays(body, graphics(h), p.inlay)


def back(h: Head):
    l = lid_spec(h)
    _, top, pitch, half, label_y = h.size["lid"]
    plate = gc.lid_plate(l, lid_latches(h))
    # The cable leaves at the bottom, over the foot's rail and the tongue that clicks onto it.
    plate -= block(-6, 6, -l.cav_y / 2 - 1, -l.cav_y / 2 + 9, l.z_cover_out - 1, l.z_cover_out + l.back + 1)
    for i in range(5):
        y = top - i * pitch
        plate -= block(-half, half, y - 0.9, y + 0.9, l.z_cover_out - 1, l.z_cover_out + l.back + 1)
    text = Text("GLANCE // TERMINAL", font_size=4.2, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    plate -= Pos(0, label_y, l.z_cover_out + 0.4) * (Rot(0, 180, 0) * extrude(text, 0.4))
    return Pos(h.cx, h.rear_cy) * plate


def foot_frame(h: Head):
    """The foot's own frame (X as the head's, Y to the back, Z up) in the head's frame."""
    s, c = math.sin(math.radians(LEAN)), math.cos(math.radians(LEAN))
    under = (h.cx, h.y0, (h.RAIL[0] + h.RAIL[1]) / 2)
    origin = (under[0], under[1] - NECK * c, under[2] - NECK * s)
    return gc.matrix(((1, 0, 0), (0, s, -c), (0, c, s)), origin)


def foot(h: Head):
    to_head = gc.to_location(foot_frame(h))
    (bw, bd, br), (nx, ny) = h.size["foot"]
    base = prism(RectangleRounded(bw, bd, br), 0, 4.0)
    base = chamfer(base.edges().group_by(Axis.Z)[-1], 1.2)
    neck = block(-nx, nx, -ny, ny, 3.9, 40)
    neck = fillet(neck.edges().filter_by(Axis.Z), 5.0)
    solid = to_head * (base + neck)
    solid -= block(h.cx - 60, h.cx + 60, h.y0, h.y0 + 60, -120, 60)      # the head's underside
    solid += Pos(h.cx, h.y0) * prism(gc.dovetail(RAIL_CL), h.RAIL[0], h.RAIL[1])
    solid += bump(h)
    return solid, to_head


def build(board_key: str = "2432s024") -> Case:
    board = gc.board(board_key)
    seat = Seat(board, face=3.4)
    h = Head(seat)
    front = gc.face_down
    in_slab = ((0.0, seat.inlay + 0.01),)

    body, inlays = head(h)
    stand, to_head = foot(h)
    parts = [
        Part("terminal-head", {"ivory": body, **inlays}, lay=front, thin_ok=in_slab, explode=(0, 0, 34)),
        Part("terminal-lightbar", {"clear": gc.light_bar(seat)}, lay=front, explode=(0, 0, 16)),
        Part("terminal-cover", {"brown": gc.cover(seat, "GLANCE")}, explode=(0, 0, -16), thin_ok=gc.COVER_THIN),
        Part("terminal-back", {"brown": back(h)}, explode=(0, 0, -44), thin_ok=((0.0, 0.41),)),
        Part("terminal-foot", {"brown": stand}, lay=lambda s: to_head.inverse() * s, explode=(0, -34, -10)),
    ]
    case = Case("terminal", "Terminal", seat, parts,
                holds=[("terminal-cover", "terminal-head", (0, 0, -1)), ("terminal-back", "terminal-head", (0, 0, -1))],
                button_access_off=("terminal-back",))

    def rail():
        import checks
        a, f = body, stand
        down = checks.overlap(Pos(0, -0.8, 0) * f, a)
        side = checks.overlap(Pos(0.8, 0, 0) * f, a)
        fwd = checks.overlap(Pos(0, 0, 0.8) * f, a)
        back = checks.overlap(Pos(0, 0, -0.8) * f, a)
        return [("foot keyed under the head (0.8 mm moves, mm3 of collision)", min(down, side, fwd) > 0.05,
                 f"down {down:.2f}, sideways {side:.2f}, forwards {fwd:.2f}"),
                ("head clicked onto the foot (the head 0.8 mm forwards, mm3 of collision)", back > 0.05, f"{back:.2f}")]

    case.extra_checks = rail
    case.facts = {"size": (h.W, h.H, -h.Z3), "lean": LEAN}

    t = math.radians(LEAN)
    o = gc.mat_point(foot_frame(h), (0, 0, 0))
    place = gc.standing(LEAN, (h.cx, 0, -(o[1] * math.cos(t) + o[2] * math.sin(t))))
    names = [p.name for p in parts if p.assembled]
    shot = {"items": [{"part": n, "at": place} for n in names], "boards": [{"at": place, "screen": "agent-canvas.png"}]}
    mid = gc.mat_point(place, (h.cx, h.cy - 8, -27))
    lifted = gc.mat_mul(gc.mat_move(0, 0, 45), place)
    burst = {"items": [{"part": n, "at": lifted} for n in names], "boards": [{"at": lifted, "screen": "agent-canvas.png"}], "explode": 1.0}
    Z = board.zoom
    case.views = {
        "hero": {**shot, "camera": gc.camera(mid, 430, 32, 16, zoom=Z, aim=False)},
        "front": {**shot, "camera": gc.camera(mid, 470, 0, 3, lens=100, zoom=Z, aim=False)},
        "back": {**shot, "camera": gc.camera(mid, 430, 212, 18, zoom=Z, aim=False)},
        "side": {**shot, "camera": gc.camera(mid, 470, 90, 4, lens=90, zoom=Z, aim=False)},
        "exploded": {**burst, "camera": gc.camera((mid[0], mid[1] - 10, mid[2] + 40), 640, 62, 14, zoom=Z, aim=False)},
    }
    return case


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["terminal", *sys.argv[1:]])
