#!/usr/bin/env python3
"""Glance Link: frames that key together into a row or a grid for the wall.

    uv run --with build123d==0.14.0 python hardware/cases/build.py link

One part serves every position. Each link is a frame round one board with a
cable bay on the USB side; loose bow-tie keys join neighbours left-right and
top-bottom, feet use the same sockets. See README.md for the numbers the
app's wall setup needs.
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "common"))

from build123d import Align, Axis, Box, Location, Plane, Polygon, Pos, Rectangle, Rot, Text, chamfer, extrude, fillet

import glance_case as gc
from glance_case import FONT, Board, Case, Part, Seat, block, prism, rect

WALL_SIDE = 3.7                               # left and right outer walls (a key socket is 2.4 deep)
STUB = 2.4                                    # what is left of the seat's wall between board and bay
KEY_CLEAR = 0.2                               # socket larger than key, each side
KEY_FRONT = 2.3                               # sockets stop this far behind the front
LEAN = 18.0                                   # a row on its feet leans back this far
TAIL = 45.0                                   # how far a foot reaches behind the row
FOOT_W = 12.0                                 # the foot across, before its bed side is cut to the rail
FOOT_BED_IN = 0.4                             # bed side this far inside the rail's widest point: the rail's first layers are then a line (0.42 mm) wide
ANGLED = 10.5                                 # how far an angled plug's head may reach from the board's edge, in the bay

# Per board:
#   pitch    what one link measures, since links touch: the pitch of a wall.
#            The 2.8" link is the 2.4" one grown by the larger seat; the bay,
#            the walls and the keys stay the same.
#   key_y    sockets in the left and right sides, above and below the centre
#   key_x    sockets in the top and bottom, left and right of the centre
#   scale    the ticks up the spine
#   tab_reach  how far the windows for the cover's fixed tabs go into the bay
#            (None: as far as the latches'). The 2.8" board's upper tab sits
#            next to the bar the screw stops at; a window as deep as the
#            latches' would leave a fin of that bar.
#   outline  the board as the app's wall setup counts it, for the spacing.
#            For the 2.4": the app's own outline (WallGeometry.swift); the
#            app has none for the 2.8" yet, so that one is the PCB's edge.
SIZES = {
    "2432s024": {"pitch": (93.2, 51.5), "key_y": 19.0, "key_x": 30.5, "scale": range(-15, 16, 5), "tab_reach": None,
                 "outline": (478.5 * 48.96 / 320, 284.5 * 48.96 / 320)},
    "2432s028": {"pitch": (104.9, 58.5), "key_y": 22.5, "key_x": 34.3, "scale": range(-20, 21, 5), "tab_reach": 3.4,
                 "outline": (86.0, 50.0)},
}


class Link:
    def __init__(self, seat: Seat):
        self.seat = p = seat
        size = SIZES[p.board.key]
        self.pitch_x, self.pitch_y = size["pitch"]
        self.key_x, self.key_y = size["key_x"], size["key_y"]
        self.scale, self.outline, self.tab_reach = size["scale"], size["outline"], size["tab_reach"]
        self.x1 = p.cav_x / 2 + WALL_SIDE
        self.x0 = self.x1 - self.pitch_x
        self.y1 = self.pitch_y / 2
        self.y0 = -self.y1
        self.cx = (self.x0 + self.x1) / 2
        self.bay0 = self.x0 + WALL_SIDE                   # the bay, between the outer wall ...
        self.bay1 = -p.cav_x / 2                          # ... and the board
        self.depth = p.depth
        # The plugs' side of the board: open between these heights.
        b = p.board
        self.open_y0, self.open_y1 = gc.plug_opening(b)

    def sockets(self):
        """Key sockets as (edge, position): a turn that carries a dovetail
        drawn on y = 0 and widening to +y into the wall."""
        out = []
        for s in (-1, 1):
            out.append(("right", Pos(self.x1, s * self.key_y) * Rot(0, 0, 90)))
            out.append(("left", Pos(self.x0, s * self.key_y) * Rot(0, 0, -90)))
            out.append(("top", Pos(self.cx + s * self.key_x, self.y1) * Rot(0, 0, 180)))
            out.append(("bottom", Pos(self.cx + s * self.key_x, self.y0) * Rot(0, 0, 0)))
        return out


def graphics(k: Link):
    """Hairlines that run off the edges, so they continue from link to link."""
    line = 0.8
    vx, hy = k.x0 + 2.8, k.y0 + 2.4
    cyan = rect(vx - line / 2, vx + line / 2, k.y0 - 1, k.y1 + 1) + rect(k.x0 - 1, k.x1 + 1, hy - line / 2, hy + line / 2)
    cyan += Pos(vx, hy) * Rectangle(2.6, 2.6)                           # where they cross
    for y in k.scale:                                                  # a scale up the spine
        cyan += rect(vx, vx + (2.6 if y % 15 == 0 else 1.6), y - line / 2, y + line / 2)
    name_x = (vx + 2.6 + k.bay1 - STUB) / 2 + 0.6
    white = Pos(name_x, 0) * Rot(0, 0, 90) * Text("GLANCE", font_size=4.4, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    return {"cyan": cyan, "white": white}


def shell(k: Link):
    """The frame, printed front down."""
    p, d = k.seat, k.depth
    body = block(k.x0, k.x1, k.y0, k.y1, -d, 0)
    body = chamfer(body.edges().filter_by(Axis.Z), 0.8)                # a groove where two links meet
    body = chamfer(body.edges().group_by(Axis.Z)[-1], 0.6)
    body -= prism(Rectangle(p.cav_x, p.cav_y), -d - 1, -p.face)
    body = body - gc.seat_front_cuts(p) + gc.pads_and_pins(p)

    # The cable bay: a trough down the USB side, behind the front.
    inner_y = p.cav_y / 2
    body -= block(k.bay0, k.bay1 - STUB, -inner_y, inner_y, -d - 1, -p.face)
    # Open to the board where its plugs are, from the back to just in front of the socket.
    body -= block(k.bay1 - STUB - 0.5, k.bay1 + 0.5, k.open_y0, k.open_y1, -d - 1, gc.usb_z_top(p))
    # Cables leave through the top and bottom of the bay, into the next link's bay.
    for y in (k.y0, k.y1):
        body -= block(k.bay0, k.bay1 - STUB - 1.6, y - 5, y + 5, -d - 1, -7.5)
    # A straight plug can leave through the outer wall (the first link of a row).
    body -= gc.usb_notch(p, k.x0 + WALL_SIDE / 2, WALL_SIDE + 2)

    # A screw's head hangs behind two rails across the top of the bay: the
    # screw comes up the bay from below and stops at the bar between them.
    slot, top = 4.4, d
    rail = (k.bay1 - STUB - k.bay0 - slot) / 2
    y_lo, y_hi = k.open_y1 + 0.6, inner_y
    for x_wall, s in ((k.bay0, 1), (k.bay1 - STUB, -1)):
        tri = Polygon((0, -top), (s * rail, -top), (0, -top + rail), align=None)           # in (x, z): 45 degrees underneath
        body += Pos(x_wall, y_hi, 0) * extrude(Plane.XZ * tri, y_hi - y_lo, dir=(0, -1, 0))
    body += block(k.bay0, k.bay1 - STUB, y_hi - 3.0, y_hi, -d, -d + 2.0)

    if k.tab_reach is None:
        body -= gc.latch_windows(p, reach=5.0)
    else:
        body -= gc.latch_windows(p, reach=5.0, tabs=())
        body -= gc.latch_windows(p, reach=k.tab_reach, latches=())
    for _, turn in k.sockets():
        body -= turn * prism(gc.dovetail(KEY_CLEAR), -d - 1, -KEY_FRONT)
    return gc.apply_inlays(body, graphics(k), p.inlay)


def key(k: Link, clear: float = 0.0):
    """A bow-tie key between two links, drawn in the right-hand socket of a
    link and its neighbour's left-hand one. Prints standing."""
    z0, z1 = -k.depth + 0.2, -KEY_FRONT - 0.3
    solid = prism(gc.key_sketch(clear), z0, z1)
    solid = chamfer(solid.edges().group_by(Axis.Z)[-1], 0.5)          # leads into the sockets
    return solid


def foot(k: Link):
    """A foot for a row on a desk: slides into a bottom socket from behind
    and leans the row back. Drawn in the left bottom socket. Prints on its
    side, on its +X face: that face cuts FOOT_BED_IN into the rail's widest
    point, so the rail's lower flank starts on the plate, wide enough to
    print, instead of in the air."""
    d, t = k.depth, math.tan(math.radians(LEAN))
    under = 3.0                                                        # under the row's back edge
    desk = lambda z: k.y0 - under + (-z - d) * t                       # the desk as the row sees it, at depth z
    thick = 5.0 / math.cos(math.radians(LEAN))
    z_tail = -d - TAIL
    profile = [(0, k.y0), (-d - 0.3, k.y0), (-d - 0.3, desk(-d - 0.3) + thick), (z_tail, desk(z_tail) + thick),
               (z_tail, desk(z_tail)), (0, desk(0))]
    # (z, y) pairs: the YZ plane's local axes are Y then Z, so turn it.
    side = Plane(origin=(0, 0, 0), x_dir=(0, 0, 1), z_dir=(-1, 0, 0)) * Polygon(*profile, align=None)
    x = k.cx - k.key_x
    reach = gc.KEY_NECK / 2 + gc.KEY_DEPTH - FOOT_BED_IN               # the bed side, from the rail's middle
    body = Pos(x + (reach - FOOT_W / 2) / 2, 0, 0) * extrude(side, (FOOT_W / 2 + reach) / 2, both=True)
    body = fillet(body.edges().filter_by(Axis.X).group_by(Axis.Z)[0], 2.0)
    body += Pos(x, k.y0, 0) * prism(gc.dovetail(0.0), -d + 0.2, -KEY_FRONT - 0.3)
    body -= block(x + reach, x + FOOT_W, -200, 200, -200, 200)          # the rail's corner, level with the bed side
    return body


def spacing(k: Link):
    """What `glancectl wall spacing X Y` needs: the app counts from its own
    board outline, so the numbers are the pitch minus that outline."""
    return k.pitch_x - k.outline[0], k.pitch_y - k.outline[1]


def build(board_key: str = "2432s024") -> Case:
    board = gc.board(board_key)
    seat = Seat(board)
    k = Link(seat)
    front = gc.face_down
    in_slab = ((0.0, seat.inlay + 0.01),)

    body, inlays = shell(k)
    bar = gc.light_bar(seat)
    back = gc.cover(seat, "GLANCE // LINK")
    PITCH_X, PITCH_Y, KEY_X, KEY_Y = k.pitch_x, k.pitch_y, k.key_x, k.key_y
    right = Pos(PITCH_X, 0, 0)
    up = Pos(0, PITCH_Y, 0)
    here = Location()

    k_h = Pos(k.x1, KEY_Y) * Rot(0, 0, 90)                             # between a link and its right neighbour
    k_v = Pos(k.cx + KEY_X, k.y1)                                      # between a link and the one above
    key_h = [k_h * key(k), Pos(0, -2 * KEY_Y, 0) * (k_h * key(k))]
    key_v = [k_v * key(k), Pos(-2 * KEY_X, 0, 0) * (k_v * key(k))]
    foot_l = foot(k)
    foot_r = Pos(2 * KEY_X, 0, 0) * foot_l

    def lay_key(s):
        return (k_h.inverse() * s)

    def lay_foot(s):
        return Rot(0, 90, 0) * s

    three = (here, right, up)
    parts = [
        Part("link-frame", {"black": body, **inlays}, lay=front, thin_ok=in_slab, at=three, explode=(0, 0, 28)),
        Part("link-lightbar", {"clear": bar}, lay=front, at=three, explode=(0, 0, 14)),
        Part("link-cover", {"black": back}, at=three, explode=(0, 0, -24), thin_ok=((0.0, 0.41),)),
        Part("link-key", {"black": key_h[0]}, lay=lay_key,
             at=(here, Pos(0, -2 * KEY_Y, 0), k_h.inverse() and Location(), ), explode=(0, 14, -44), count=2),
        Part("link-foot", {"black": foot_l}, lay=lay_foot, at=(here, Pos(2 * KEY_X, 0, 0)), explode=(0, -22, -34), count=2),
        Part("link-key-tight", {"black": k_h * key(k, 0.08)}, lay=lay_key, assembled=False),
        Part("link-key-loose", {"black": k_h * key(k, -0.1)}, lay=lay_key, assembled=False),
        Part("fit-test", {"black": gc.fit_test(seat, body)}, lay=front, thin_ok=in_slab, assembled=False),
    ]
    # The vertical keys are the same part turned; place them through `at`.
    v_from_h = k_v * Rot(0, 0, 0) * (k_h.inverse())
    parts[3].at = (here, Pos(0, -2 * KEY_Y, 0), v_from_h, Pos(-2 * KEY_X, 0, 0) * v_from_h)

    # A straight plug leaves the first link of a row through its outer wall
    # (boards 0 and 2 are the left column); links further right take an
    # angled plug whose head stays in the bay.
    case = Case("link", "Link", seat, parts, boards=[here, right, up],
                holds=[("link-cover", "link-frame", (0, 0, -1))], plugs=[(0, 24.0), (2, 24.0), (1, ANGLED)])
    sx, sy = spacing(k)
    case.facts = {"pitch": (PITCH_X, PITCH_Y), "spacing": (sx, sy), "depth": k.depth, "lean": LEAN,
                  "bay": k.bay1 - k.bay0, "board_edge_gap": (PITCH_X - board.length, PITCH_Y - board.width),
                  "picture_gap": (PITCH_X - board.screen_w, PITCH_Y - board.screen_h)}

    def interlock():
        """Two links and their keys: pulled apart or slid past each other by 0.8 mm, something must collide."""
        import checks
        rows = []
        a = body
        pair_h = key_h[0] + key_h[1]
        pair_v = key_v[0] + key_v[1]
        for name, other, keys, moves in (
                ("left-right", right * body, pair_h, {"apart": (0.8, 0, 0), "up": (0, 0.8, 0), "down": (0, -0.8, 0)}),
                ("top-bottom", up * body, pair_v, {"apart": (0, 0.8, 0), "right": (0.8, 0, 0), "left": (-0.8, 0, 0)})):
            rest = checks.overlap(a, keys) + checks.overlap(other, keys) + checks.overlap(a, other)
            detail, ok = [f"at rest {rest:.3f}"], rest <= 0.01
            for label, (dx, dy, dz) in moves.items():
                moved = Pos(dx, dy, dz) * other
                # The keys may ride with either link; they hold if both ways collide.
                hit = min(checks.overlap(moved, keys), checks.overlap(Pos(dx, dy, dz) * keys, a))
                detail.append(f"{label} {hit:.2f}")
                ok = ok and hit > 0.05
            rows.append((f"links interlock {name} (0.8 mm moves, mm3 of collision)", ok, ", ".join(detail)))
        # A key goes in from behind and stops against the front.
        out = checks.overlap(Pos(0, 0, 0.8) * key_h[0], a)
        back_free = checks.overlap(Pos(0, 0, -0.8) * key_h[0], a)
        rows.append(("key stops against the front, comes out backwards", out > 0.05 and back_free <= 0.01,
                     f"forwards {out:.2f} mm3, backwards {back_free:.3f} mm3"))
        f_down = checks.overlap(Pos(0, -0.8, 0) * foot_l, a)
        f_side = checks.overlap(Pos(0.8, 0, 0) * foot_l, a)
        rows.append(("foot keyed into the bottom socket", f_down > 0.05 and f_side > 0.05, f"down {f_down:.2f}, sideways {f_side:.2f} mm3"))
        return rows

    case.extra_checks = interlock
    case.views = views(k, case)
    return case


def views(k: Link, case: Case):
    """Pictures: a row of three on its feet, a 2 x 2 grid on a wall, and one link alone."""
    seat = k.seat
    PITCH_X, PITCH_Y, KEY_X, KEY_Y = k.pitch_x, k.pitch_y, k.key_x, k.key_y
    trio = ["link-frame", "link-lightbar", "link-cover"]
    t = math.radians(LEAN)
    # A row on its feet: the feet's underside on the desk. The row's back bottom edge is 3 mm above it.
    lift = 3.0 * math.cos(t) + k.depth * math.sin(t) + (-k.y0) * math.cos(t)
    base = gc.standing(LEAN, (0, 0, lift))

    def row(n, m=base):
        # Scene -X is the row's +X: the first link is on the left as you look at it.
        return [gc.mat_mul(m, gc.mat_move((i - (n - 1) / 2) * PITCH_X - k.cx, 0, 0)) for i in range(n)]

    def keys_h(place):                       # both keys to the right of `place`
        return [{"part": "link-key", "at": place}, {"part": "link-key", "at": gc.mat_mul(place, gc.mat_move(0, -2 * KEY_Y, 0))}]

    def feet(place):
        return [{"part": "link-foot", "at": place}, {"part": "link-foot", "at": gc.mat_mul(place, gc.mat_move(2 * KEY_X, 0, 0))}]

    r3 = row(3)
    items3 = [{"part": n, "at": m} for m in r3 for n in trio]
    items3 += keys_h(r3[0]) + keys_h(r3[1]) + feet(r3[0]) + feet(r3[2])
    boards3 = [{"at": m, "screen": f"wall-clock-{i}.png"} for i, m in enumerate(r3)]
    row3 = {"items": items3, "boards": boards3}

    # A 2 x 2 grid flat against a wall.
    wall = gc.standing(0, (0, 0, 120))
    grid, shots = [], []
    for r in range(2):
        for c in range(2):
            m = gc.mat_mul(wall, gc.mat_move((c - 0.5) * PITCH_X - k.cx, (0.5 - r) * PITCH_Y, 0))
            grid += [{"part": n, "at": m} for n in trio]
            shots.append({"at": m, "screen": f"wall-prompt-{r * 2 + c}.png"})
    v_key = gc.mat_mul(gc.matrix(origin=(k.cx + KEY_X, k.y1, 0)), gc.mat_inv(gc.matrix(((0, 1, 0), (-1, 0, 0), (0, 0, 1)), (k.x1, KEY_Y, 0))))
    grid2 = {"items": grid, "boards": shots, "backdrop": "wall"}

    one = gc.standing(0, (k.cx, 0, 75))
    solo = [{"part": n, "at": one} for n in trio]
    span = 3 * PITCH_X
    Z = seat.board.zoom
    return {
        "hero": {**row3, "camera": gc.camera((0, -6, 30), 700, 16, 14, lens=85, zoom=Z)},
        "row-3x1": {**row3, "camera": gc.camera((0, -4, 30), 720, 0, 6, lens=85, zoom=Z)},
        "grid-2x2": {**grid2, "camera": gc.camera((0, 0, 120), 520, 22, 6, lens=85, zoom=Z)},
        "front": {"items": solo + [], "boards": [{"at": one, "screen": "pulse.png"}],
                  "camera": gc.camera((0, 0, 75), 330, 0, 2, lens=100, zoom=Z)},
        "back": {**row3, "exposure": 1.6, "camera": gc.camera((0, -14, 28), 700, 196, 20, lens=85, zoom=Z)},
        "bay": {"items": solo, "boards": [{"at": one, "screen": "pulse.png"}], "exposure": 2.2,
                "camera": gc.camera((0, -8, 75), 300, 152, 20, zoom=Z)},
        "exploded": {"items": solo + [{"part": "link-key", "at": one}, {"part": "link-foot", "at": one}],
                     "boards": [{"at": one, "screen": "pulse.png"}], "explode": 1.0, "exposure": 1.2,
                     "camera": gc.camera((0, -6, 66), 430, 50, 18, zoom=Z)},
    }


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["link", *sys.argv[1:]])
