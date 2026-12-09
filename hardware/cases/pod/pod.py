#!/usr/bin/env python3
"""Glance pod and dock: a slim HUD case for the ESP32-2432S024 (2.4") or
the ESP32-2432S028 (2.8").

    uv run --with build123d==0.14.0 python hardware/cases/build.py pod

The board data and everything that touches the board (pads, pins, light
bar, cover and latches, USB notch) come from ../common/glance_case.py; this
file draws the pod's outside, its graphics, the dock and the name plates.
"""
from __future__ import annotations

import math
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "common"))

from build123d import Align, Axis, Box, Cylinder, Plane, Polygon, Pos, Rectangle, Rot, Text, chamfer, extrude

import glance_case as gc
from glance_case import FONT, Board, Case, Part, Seat, prism

Pod = Seat                                    # the pod is the seat with a skin: its walls are the seat's walls

# What changes with the board, beyond what the seat takes from it.
LOOK = {
    "2432s024": {"ruler_step": 3.0, "name_size": 6.6},
    "2432s028": {"ruler_step": 3.5, "name_size": 7.6},
}


def face_graphics(p: Pod, flipped: bool = False):
    """Sketches of the coloured graphics on the front, by colour. `flipped`
    is for a pod that stands upside down (USB-C to the right): what has a
    right way up is turned in place."""
    turn = 180 if flipped else 0
    b = p.board
    ww, wh = p.window
    cx = b.screen_x
    look = LOOK[b.key]
    out = {}

    # Cyan: brackets at the corners of the screen, a ruler down the left edge.
    arm, line, off = 7.0, 0.9, 1.5
    cyan = None
    for sx in (-1, 1):
        for sy in (-1, 1):
            ox, oy = cx + sx * (ww / 2 + off), sy * (wh / 2 + off)
            h = Pos(ox - sx * (arm - line) / 2 + sx * line / 2, oy + sy * line / 2) * Rectangle(arm, line)
            v = Pos(ox + sx * line / 2, oy - sy * (arm - line) / 2 + sy * line / 2) * Rectangle(line, arm)
            cyan = h + v if cyan is None else cyan + h + v
    ruler_x = -p.out_x / 2 + 3.4
    for i, y in enumerate([n * look["ruler_step"] for n in range(-5, 6)]):
        long = i % 5 == 0
        cyan += Pos(ruler_x + (1.6 if long else 0.9), y) * Rectangle(3.2 if long else 1.8, 0.8)
    out["cyan"] = cyan

    # White: the name, reading upwards in the wide left bezel.
    screen_edge = cx - ww / 2
    name_x = (ruler_x + 3.4 + screen_edge - off - line) / 2 + 0.3
    out["white"] = Pos(name_x, 0) * Rot(0, 0, 90 + turn) * Text("GLANCE", font_size=look["name_size"], font_path=str(FONT),
                                                         align=(Align.CENTER, Align.CENTER))

    # Amber: marks beside the light bar (on a board with the LED behind:
    # down the right edge under the sensor) and a pointer at the sensor.
    amber = None
    sx_, sy_ = b.sensor
    if b.led_front:
        bar_w, bar_x, bar_y0, _ = b.bar
        bar_left = bar_x - bar_w / 2
        ticks = [Pos(bar_left - 1.9, y) * Rectangle(1.6, 0.8) for y in (bar_y0 + 1.0, bar_y0 + 6.0, bar_y0 + 11.0)]  # clear of the bracket above
    else:
        ticks = [Pos(sx_, sy_ - d) * Rectangle(2.4 if d % 2 else 1.6, 0.8) for d in (5.0, 8.0, 11.0)]
    for t in ticks:
        amber = t if amber is None else amber + t
    # A pointer at the sensor window and a short bar at each end of the name.
    amber += Pos(sx_, sy_ + 4.2) * Rot(0, 0, turn) * Polygon((-1.5, 1.2), (0, -1.2), (1.5, 1.2), align=None)
    amber += Pos(name_x, -p.out_y / 2 + 3.6) * Rectangle(5.0, 0.9)
    amber += Pos(name_x, p.out_y / 2 - 3.6) * Rectangle(5.0, 0.9)
    out["amber"] = amber
    return out


def face(p: Pod, flipped: bool = False):
    """The front shell: bezel, walls, the pads the board rests on, its pins.
    Returns the body and the coloured inlays as separate solids."""
    d = p.depth
    shell = prism(gc.clipped(p.out_x, p.out_y, p.corner), -d, 0)
    # A small bevel round the front edge hides the first layer's squash.
    shell = chamfer(shell.edges().group_by(Axis.Z)[-1], 0.6)
    shell -= prism(Rectangle(p.cav_x, p.cav_y), -d - 1, -p.face)
    shell = shell - gc.seat_front_cuts(p) + gc.pads_and_pins(p)
    shell -= gc.usb_notch(p, -p.out_x / 2, 3 * p.wall)
    # Windows the cover's latches click into (also where a pin releases them).
    shell -= gc.latch_windows(p)
    return gc.apply_inlays(shell, face_graphics(p, flipped), p.inlay)


# ---- The dock --------------------------------------------------------------

@dataclass
class Dock:
    pod: Pod
    pods: int = 1                 # side by side
    lean: float = 40.0            # degrees back from upright
    gap: float = 0.6              # between neighbouring pods
    cheek: float = 3.6
    lip: float = 2.4              # how far the front lip comes up the pod
    cheek_up: float = 13.0        # how far the sides come up the pod
    rest_up: float = 31.0         # how far the back rest comes up the pod
    rest: float = 3.4
    floor: float = 4.0            # thinnest material under the pod
    toe: float = 7.0              # height of the upright front (name plate)
    tail: float = 60.0            # how far the foot reaches back
    slack: float = 0.3

    @property
    def width(self):
        return self.pods * self.pod.out_x + (self.pods - 1) * self.gap + 2 * self.slack + 2 * self.cheek

    def frame(self):
        """Side view: origin of the pod's bottom front edge, its up and
        front directions, as (depth, height) pairs."""
        t = math.radians(self.lean)
        up, front = (-math.sin(t), math.cos(t)), (math.cos(t), math.sin(t))
        origin = (0.0, self.floor + self.pod.depth * math.sin(t) + self.slack)
        return origin, up, front

    def at(self, a: float, b: float):
        """Side-view point `a` up the pod's face and `b` in front of it."""
        o, up, front = self.frame()
        return (o[0] + a * up[0] + b * front[0], o[1] + a * up[1] + b * front[1])


# The dock's sides stay below the plug of a pod that stands upside down
# (the 2.8" board's micro-USB sits higher on the edge), and the rest
# behind comes up the same share of the pod.
DOCK = {
    "2432s024": {},
    "2432s028": {"cheek_up": 10.0, "rest_up": 35.5},
}

NAME_W, NAME_H, NAME_T = 62.0, 4.3, 1.8


def dock(k: Dock):
    """A wedge the pod leans in: lip in front, low sides, a rest behind.
    Side profile in (depth, height), swept across the width; the pocket is
    the pod's own shape slid out along its face."""
    p = k.pod
    d = p.depth
    lip_front = k.at(k.lip, 2.4)
    # Down the front, parallel to the pod, to the top of the toe.
    o, up, front = k.frame()
    run = (lip_front[1] - k.toe) / up[1]
    toe_top = (lip_front[0] - run * up[0], k.toe)
    rest_top_back = k.at(k.rest_up, -d - k.slack - k.rest)
    tail_x = min(rest_top_back[0] - 12.0, toe_top[0] - k.tail)
    profile = [
        (toe_top[0], 0), toe_top, lip_front,
        k.at(k.lip, -2.0), k.at(k.cheek_up, -2.0), k.at(k.cheek_up, -d - k.slack),
        k.at(k.rest_up, -d - k.slack), rest_top_back,
        (tail_x, 3.0), (tail_x, 0),
    ]
    # Side view lives in the YZ plane: depth along world Y (front = +Y), height along Z.
    side = Plane.YZ * Polygon(*profile, align=None)
    body = extrude(side, k.width / 2, both=True)
    ends = body.faces().sort_by(Axis.X)
    body = chamfer(ends[0].edges() + ends[-1].edges(), 1.4)

    # Pocket: the pod (with slack), slid upwards out of the dock.
    inner = k.width - 2 * k.cheek
    pocket_profile = [k.at(0, k.slack), k.at(120, k.slack), k.at(120, -d - k.slack), k.at(0, -d - k.slack)]
    body -= extrude(Plane.YZ * Polygon(*pocket_profile, align=None), inner / 2, both=True)

    # A slot per pod for its name plate, in the upright toe.
    for i in range(k.pods):
        x = (i - (k.pods - 1) / 2) * (p.out_x + k.gap)
        body -= Pos(x, toe_top[0], k.toe / 2) * Box(NAME_W + 0.3, 2 * (NAME_T + 0.1), NAME_H + 0.3)

    # Recesses for 10 mm stick-on feet.
    feet_y = (toe_top[0] - 9, tail_x + 9)
    for fx in (-k.width / 2 + 10, k.width / 2 - 10):
        for fy in feet_y:
            body -= Pos(fx, fy, 0) * Cylinder(5.3, 2 * 1.2)

    return body


def dock_layout(k: Dock):
    """Where things sit in a dock (Z up, front towards +Y): per pod, the
    matrix from the pod's frame; and where the name plates go."""
    p = k.pod
    o, up, front = k.frame()
    run = (k.at(k.lip, 2.4)[1] - k.toe) / up[1]
    toe_y = k.at(k.lip, 2.4)[0] - run * up[0]
    c = k.at(p.out_y / 2, 0)
    xs = [(i - (k.pods - 1) / 2) * (p.out_x + k.gap) for i in range(k.pods)]
    pods = [gc.matrix(((-1, 0, 0), (0, up[0], up[1]), (0, front[0], front[1])), (x, c[0], c[1])) for x in xs]
    # A name plate prints lettering down; it stands in the toe with the lettering outwards.
    names = [gc.matrix(((-1, 0, 0), (0, 0, 1), (0, 1, 0)), (x, toe_y - NAME_T, k.toe / 2)) for x in xs]
    return pods, names


def name_plate(text: str):
    """A strip for the dock's toe: body and flush lettering as two solids,
    drawn standing: lettering on its +Z face."""
    body = Pos(0, 0, NAME_T / 2) * Box(NAME_W, NAME_H, NAME_T)
    label = Text(text, font_size=3.4, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    ink = prism(label, NAME_T - 0.6, NAME_T)
    return body - ink, ink


NAMES = ("GLANCE // 01", "GLANCE // 02", "AGENTS", "DECK")


def slug(text: str):
    return "name-" + text.lower().replace(" // ", "-").replace(" ", "-")


def build(board_key: str = "2432s024") -> Case:
    board = gc.board(board_key)
    pod = Pod(board)
    front = gc.face_down
    in_slab = ((0.0, pod.inlay + 0.01),)

    body, inlays = face(pod)
    body2, inlays2 = face(pod, flipped=True)
    bar = gc.light_bar(pod)
    back = gc.cover(pod, f"GLANCE // POD-{board.tag}")

    parts = [
        Part("pod-face", {"black": body, **inlays}, lay=front, thin_ok=in_slab, explode=(0, 0, 28)),
        Part("pod-lightbar", {"clear": bar}, lay=front, explode=(0, 0, 14)),
        Part("pod-cover", {"black": back}, explode=(0, 0, -24), thin_ok=((0.0, 0.41),)),
        Part("pod-face-flipped", {"black": body2, **inlays2}, lay=front, thin_ok=in_slab, assembled=False),
        Part("fit-test", {"black": gc.fit_test(pod, body)}, lay=front, thin_ok=in_slab, assembled=False),
    ]

    # Docks and name plates, placed in the pod's frame for the checks.
    layouts = {}
    for n in (1, 2):
        k = Dock(pod, pods=n, **DOCK[board.key])
        pods, names = dock_layout(k)
        layouts[n] = (pods, names)
        to_pod = gc.to_location(gc.mat_inv(pods[-1]))
        parts.append(Part(f"dock-{n}", {"black": to_pod * dock(k)}, lay=lambda s, t=to_pod: t.inverse() * s,
                          assembled=(n == 1)))
    pods1, names1 = layouts[1]
    for text in NAMES:
        plate, ink = name_plate(text)
        place = gc.to_location(gc.mat_mul(gc.mat_inv(pods1[0]), names1[0]))
        parts.append(Part(slug(text), {"cyan": place * plate, "white": place * ink},
                          lay=lambda s, t=place: gc.face_down(t.inverse() * s), thin_ok=in_slab,
                          assembled=(text == NAMES[0])))

    case = Case("pod", "Pod", pod, parts, holds=[("pod-cover", "pod-face", (0, 0, -1))], button_access_off=("dock-1",))
    case.facts = {"size": (pod.out_x, pod.out_y, pod.depth)}

    # Pictures.
    shell = ["pod-face", "pod-lightbar", "pod-cover"]
    one = {"items": [{"part": n, "at": pods1[0]} for n in shell + ["dock-1", slug(NAMES[0])]],
           "boards": [{"at": pods1[0], "screen": "focus-running.png"}]}
    pods2, names2 = layouts[2]
    # Seen from the front +X is on the left, so the left pod is index 1. The
    # right pod stands upside down: both USB-C sockets face outwards.
    turned = gc.mat_mul(pods2[0], gc.matrix(((-1, 0, 0), (0, -1, 0), (0, 0, 1))))

    def duo_plugs():
        """In the two-pod dock both pods take a straight plug in every socket,
        the upside-down one too (dock-2 is drawn in the left pod's frame)."""
        dock2 = case.part("dock-2").body
        spots = (("left", gc.Location()), ("right, upside down", gc.to_location(gc.mat_mul(gc.mat_inv(pods2[1]), turned))))
        rows = []
        for port in board.ports:
            clash = [f"{name}: {gc.volume(where * gc.plug(pod, port) & dock2):.2f} mm3" for name, where in spots
                     if gc.volume(where * gc.plug(pod, port) & dock2) > 0.01]
            rows.append((f"dock-2: straight {port.name} plug{' (' + port.rev + ')' if port.rev else ''} in both pods",
                         not clash, "; ".join(clash) or "clear"))
        return rows
    case.extra_checks = duo_plugs
    duo = {"items": [{"part": n, "at": pods2[1]} for n in shell] + [{"part": "dock-2", "at": pods2[1]}]
           + [{"part": n, "at": turned} for n in ("pod-face-flipped", "pod-lightbar", "pod-cover")]
           + [{"part": slug("DECK"), "at": gc.mat_mul(names2[0], gc.mat_inv(names1[0])), "raw": pods1[0]},
              {"part": slug("AGENTS"), "at": gc.mat_mul(names2[1], gc.mat_inv(names1[0])), "raw": pods1[0]}],
           "boards": [{"at": pods2[1], "screen": "focus-running.png"},
                      {"at": turned, "screen": "deck.png", "flipped": True, "glow": (1.0, 0.35, 0.02)}]}
    Z = board.zoom
    up = gc.standing(0, (0, 0, 40))
    high = gc.standing(0, (0, 0, 60))
    case.views = {
        "hero": {**one, "camera": gc.camera((0, -8, 24), 300, 28, 24, zoom=Z)},
        "duo": {**duo, "camera": gc.camera((0, -8, 24), 430, 20, 26, zoom=Z)},
        "back": {**one, "exposure": 1.4, "camera": gc.camera((0, -18, 22), 330, 205, 24, zoom=Z)},
        "front": {"items": [{"part": n, "at": up} for n in shell], "boards": [{"at": up, "screen": "focus-running.png"}],
                  "camera": gc.camera((0, 0, 40), 300, 0, 2, lens=100, zoom=Z)},
        "exploded": {"items": [{"part": n, "at": high} for n in shell], "boards": [{"at": high, "screen": "focus-running.png"}],
                     "explode": 1.0, "exposure": 0.8, "camera": gc.camera((0, -4, 58), 340, 52, 18, zoom=Z)},
    }
    return case


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build
    build.main(["pod", *sys.argv[1:]])
