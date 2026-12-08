#!/usr/bin/env python3
"""Glance pod and dock: a printable case for the ESP32-2432S024.

    uv run --with build123d==0.14.0 python hardware/case/case.py [out_dir]

Writes STEP and STL for every part, print-oriented, and one colour-separated
STL set per multi-colour part (see README.md for how to load them).

Frame of the assembled pod: X to the right and Y up as you look at the
screen, Z towards you. The front of the face is z = 0; the board lies behind
it. The USB-C socket is on the left edge, the RGB LED top right and the
light sensor bottom right, as on the board (see README.md for where each
number comes from and how sure it is).
"""
from __future__ import annotations

import json
import math
import sys
from dataclasses import dataclass
from pathlib import Path

from build123d import (Align, Axis, Box, Circle, Compound, Cylinder, Location, Mode, Plane, Polygon, Pos, Rectangle,
                       RectangleRounded, Rot, SlotOverall, Text, chamfer, export_step, export_stl, extrude, fillet)

ROOT = Path(__file__).resolve().parent
FONT = ROOT.parent.parent / "art" / "fonts-src" / "ChakraPetch-Bold.ttf"


@dataclass
class Board:
    """The ESP32-2432S024, front view, origin at the centre of the PCB."""
    length: float = 74.3          # PCB, along X
    width: float = 43.0           # PCB, along Y
    thickness: float = 1.6
    hole_pitch_x: float = 68.0
    hole_pitch_y: float = 36.8
    hole_d: float = 3.0
    # Front of the PCB to the touch surface. Unmeasured on the resistive
    # board; 5.2 fits the capacitive one. Too large only sinks the screen a
    # little behind the bezel, too small presses the bezel on the touch
    # panel, so the default errs large.
    stack: float = 5.4
    # Centre of the lit area relative to the PCB centre.
    screen_x: float = 2.65
    screen_w: float = 48.96
    screen_h: float = 36.72
    # Glass edge to PCB edge on the right; the corner pads must stay clear.
    glass_right_margin: float = 5.2
    led: tuple[float, float] = (33.2, 12.6)
    led_height: float = 1.6
    sensor: tuple[float, float] = (33.2, -12.9)
    usb_y: float = 2.5            # USB-C centre on the left edge
    usb_drop: float = 1.65        # socket centre behind the PCB's back face
    back_height: float = 3.3      # tallest part on the back
    # BOOT and RST on the back, front-view coordinates, for pin holes in
    # the cover. Empty until someone confirms where they are: a case that
    # fits has holes at (20.5, 18.3) and (24.0, 18.3) on its lid, but which
    # way round that lid goes on is not known.
    buttons: tuple[tuple[float, float], ...] = ()


@dataclass
class Pod:
    board: Board
    fit: float = 0.35             # air around the PCB
    wall: float = 2.4
    face: float = 2.0             # thickness of the front
    back: float = 1.6             # thickness of the cover
    back_air: float = 0.6         # above the tallest back part
    rim: float = 1.4              # the walls stand this far behind the cover
    corner: float = 2.6           # clipped outer corners
    window_margin: float = 0.8    # bezel opening beyond the lit area
    inlay: float = 0.6            # depth of the coloured graphics (3 layers)

    @property
    def cav_x(self): return self.board.length + 2 * self.fit
    @property
    def cav_y(self): return self.board.width + 2 * self.fit
    @property
    def out_x(self): return self.cav_x + 2 * self.wall
    @property
    def out_y(self): return self.cav_y + 2 * self.wall
    @property
    def z_pcb_front(self): return -(self.face + self.board.stack)
    @property
    def z_pcb_back(self): return self.z_pcb_front - self.board.thickness
    @property
    def gap(self): return self.board.back_height + self.back_air
    @property
    def depth(self): return self.face + self.board.stack + self.board.thickness + self.gap + self.back + self.rim
    @property
    def window(self): return (self.board.screen_w + 2 * self.window_margin, self.board.screen_h + 2 * self.window_margin)


def prism(sketch, z0: float, z1: float):
    """A sketch drawn on XY, as a solid between two heights."""
    return Pos(0, 0, min(z0, z1)) * extrude(sketch, abs(z1 - z0))


def clipped(w: float, h: float, c: float):
    """A rectangle with its corners cut at 45 degrees."""
    x, y = w / 2, h / 2
    return Polygon((-x + c, -y), (x - c, -y), (x, -y + c), (x, y - c), (x - c, y), (-x + c, y), (-x, y - c), (-x, -y + c),
                   align=None)


def holes(b: Board):
    return [(sx * b.hole_pitch_x / 2, sy * b.hole_pitch_y / 2) for sx in (-1, 1) for sy in (-1, 1)]


# ---- The light bar ---------------------------------------------------------

BAR_W, BAR_X = 3.2, 33.6                      # the visible slot
BAR_Y0, BAR_Y1 = 1.6, 15.6
BAR_FLARE = 1.0                               # widens by this towards the inside


def bar_slot(p: Pod, grow: float = 0.0):
    """The hole for the light bar through the face: straight for the front
    half, then widening at 45 degrees, so the bar cannot come out forwards
    and both parts print without support."""
    length = BAR_Y1 - BAR_Y0
    cx, cy = BAR_X, (BAR_Y0 + BAR_Y1) / 2
    half = p.face / 2
    straight = prism(Pos(cx, cy) * Rot(0, 0, 90) * SlotOverall(length + 2 * grow, BAR_W + 2 * grow), -half, 0)
    flare = extrude(Plane.XY.offset(-half) * Pos(cx, cy) * Rot(0, 0, 90) * SlotOverall(length + 2 * grow, BAR_W + 2 * grow),
                    amount=half, dir=(0, 0, -1), taper=-math.degrees(math.atan(BAR_FLARE / half)))
    return straight + flare


def light_bar(p: Pod):
    """Clear part: sits in the face over the RGB LED and carries its light to
    the front. Held in by its flare and by the board behind it."""
    b = p.board
    body = bar_slot(p, grow=-0.12)
    # A foot down to just above the LED, only where there is no glass.
    x0 = b.length / 2 - b.glass_right_margin + 0.5
    x1 = min(b.length / 2 - 0.3, BAR_X + BAR_W / 2 + BAR_FLARE - 0.12)   # no wider than the flare: no overhang
    y0, y1 = b.led[1] - 3.0, min(b.led[1] + 3.0, BAR_Y1 + 0.6)
    top = p.z_pcb_front + b.led_height + 0.3
    foot = prism(Pos((x0 + x1) / 2, (y0 + y1) / 2) * Rectangle(x1 - x0, y1 - y0), top, -p.face)
    return body + foot


# ---- The face --------------------------------------------------------------

def face_graphics(p: Pod, flipped: bool = False):
    """Sketches of the coloured graphics on the front, by colour. `flipped`
    is for a pod that stands upside down (USB-C to the right): what has a
    right way up is turned in place."""
    turn = 180 if flipped else 0
    b = p.board
    ww, wh = p.window
    cx = b.screen_x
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
    for i, y in enumerate(range(-15, 16, 3)):
        long = i % 5 == 0
        cyan += Pos(ruler_x + (1.6 if long else 0.9), y) * Rectangle(3.2 if long else 1.8, 0.8)
    out["cyan"] = cyan

    # White: the name, reading upwards in the wide left bezel.
    left_edge, screen_edge = -p.out_x / 2, cx - ww / 2
    name_x = (ruler_x + 3.4 + screen_edge - off - line) / 2 + 0.3
    out["white"] = Pos(name_x, 0) * Rot(0, 0, 90 + turn) * Text("GLANCE", font_size=6.6, font_path=str(FONT),
                                                         align=(Align.CENTER, Align.CENTER))

    # Amber: marks beside the light bar and under the screen.
    amber = None
    bar_left = BAR_X - BAR_W / 2
    for y in (BAR_Y0 + 1.0, (BAR_Y0 + BAR_Y1) / 2, BAR_Y1 - 1.0):
        t = Pos(bar_left - 1.9, y) * Rectangle(1.6, 0.8)
        amber = t if amber is None else amber + t
    # A pointer at the sensor window and a short bar under the name.
    sx_, sy_ = b.sensor
    amber += Pos(sx_, sy_ + 4.2) * Rot(0, 0, turn) * Polygon((-1.5, 1.2), (1.5, 1.2), (0, -1.2), align=None)
    amber += Pos(name_x, -p.out_y / 2 + 3.6) * Rectangle(5.0, 0.9)
    amber += Pos(name_x, p.out_y / 2 - 3.6) * Rectangle(5.0, 0.9)
    out["amber"] = amber
    return out


def face(p: Pod, flipped: bool = False):
    """The front shell: bezel, walls, the pads the board rests on, its pins.
    Returns the body and the coloured inlays as separate solids."""
    b = p.board
    d = p.depth
    shell = prism(clipped(p.out_x, p.out_y, p.corner), -d, 0)
    # A small bevel round the front edge hides the first layer's squash.
    shell = chamfer(shell.edges().group_by(Axis.Z)[-1], 0.6)
    shell -= prism(Rectangle(p.cav_x, p.cav_y), -d - 1, -p.face)

    # The window, widening towards the front.
    ww, wh = p.window
    land = p.face / 2
    shell -= prism(Pos(b.screen_x, 0) * RectangleRounded(ww, wh, 1.0), -p.face - 1, 0)
    shell -= extrude(Plane.XY.offset(-land) * Pos(b.screen_x, 0) * RectangleRounded(ww, wh, 1.0), amount=land,
                     taper=-45)

    # Corner pads at the height of the PCB's front, each with a pin.
    pad_x = p.fit + b.glass_right_margin - 0.6
    pad_y = p.fit + 5.2
    for hx, hy in holes(b):
        sx, sy = (1 if hx > 0 else -1), (1 if hy > 0 else -1)
        pad = Pos(sx * (p.cav_x / 2 - pad_x / 2), sy * (p.cav_y / 2 - pad_y / 2)) * Rectangle(pad_x, pad_y)
        shell += prism(pad, p.z_pcb_front, -p.face)
        pin = Pos(hx, hy, p.z_pcb_back - 0.9) * Cylinder(b.hole_d / 2 - 0.25, b.thickness + 0.9 + 0.01,
                                                         align=(Align.CENTER, Align.CENTER, Align.MIN))
        shell += chamfer(pin.edges().group_by(Axis.Z)[0], 0.4)

    # Light bar and sensor window.
    shell -= bar_slot(p)
    sx_, sy_ = b.sensor
    shell -= prism(Pos(sx_ + 0.2, sy_) * SlotOverall(3.4, 2.0), -p.face - 1, 1)

    # USB-C: a notch from the back, wide enough for the cable's moulding.
    usb_w = 13.6
    z_top = p.z_pcb_back - b.usb_drop + 3.7
    notch = Pos(-p.out_x / 2, b.usb_y, (z_top - d - 1) / 2) * Box(3 * p.wall, usb_w, z_top + d + 1)
    shell -= fillet(notch.edges().filter_by(Axis.X).group_by(Axis.Z)[-1], 1.5)

    # Windows the cover's latches click into (also where a pin releases them).
    for x, y in latch_points(p):
        sy = 1 if y > 0 else -1
        shell -= Pos(x, sy * (p.cav_y / 2 + p.wall / 2), LATCH_Z(p)) * Box(LATCH_LEN + 0.8, 3 * p.wall, LATCH_H + 0.5)

    # Graphics: cut from the body, kept as their own solids.
    inlays = {}
    for name, sketch in face_graphics(p, flipped).items():
        solid = prism(sketch, -p.inlay, 0)
        shell -= solid
        inlays[name] = solid
    return shell, inlays


def fit_test(p: Pod):
    """The front of the face only, up to the back of the PCB, one colour:
    a 20 minute print that shows whether the board, its holes, the screen
    and the LED line up before the real thing is printed."""
    body, _ = face(p)
    z = p.z_pcb_back - 0.9
    return body & (Pos(0, 0, z / 2) * Box(p.out_x + 2, p.out_y + 2, -z))


# ---- The cover -------------------------------------------------------------

LATCH_LEN, LATCH_H, LATCH_OUT = 5.0, 1.2, 0.6
LATCH_X = 14.0                                # nose centres, either side of the middle
BEAM_LEN, BEAM_W, BEAM_SLOT = 13.0, 2.0, 1.0


def LATCH_Z(p: Pod):
    return -p.depth + p.rim + p.back / 2


def latch_points(p: Pod):
    """Centres of the four latch noses, on the long edges."""
    y = p.cav_y / 2
    return [(-LATCH_X, y), (LATCH_X, y), (-LATCH_X, -y), (LATCH_X, -y)]


def cover(p: Pod):
    """The back: a plate inside the walls, posts that hold the board against
    the pads, and four sprung latches. It sits `rim` inside the walls, so
    each latch has wall behind it to hold on to."""
    b = p.board
    cl = 0.2
    z0 = -p.depth + p.rim                     # outside of the plate
    z_in = z0 + p.back
    mid = z0 + p.back / 2
    plate = prism(Rectangle(p.cav_x - 2 * cl, p.cav_y - 2 * cl), z0, z_in)

    # Posts onto the back of the PCB, with a socket for the pin's tip.
    for hx, hy in holes(b):
        plate += Pos(hx, hy, z_in) * Cylinder(2.9, p.gap, align=(Align.CENTER, Align.CENTER, Align.MIN))
        plate -= Pos(hx, hy, p.z_pcb_back - 1.3) * Cylinder(b.hole_d / 2 + 0.15, 1.31,
                                                             align=(Align.CENTER, Align.CENTER, Align.MIN))

    # Latches: on each long edge two beams reach outwards from a shared root
    # in the middle, each freed by an L-shaped slot, with a nose at its tip
    # that springs into the wall's window.
    edge = p.cav_y / 2 - cl
    for x, y in latch_points(p):
        sy = 1 if y > 0 else -1
        sx = 1 if x > 0 else -1
        x_free = x + sx * (LATCH_LEN / 2 + 0.01)          # the beam's free end
        x_root = x_free - sx * BEAM_LEN
        plate -= Pos((x_free + x_root) / 2, sy * (edge - BEAM_W - BEAM_SLOT / 2), mid) * Box(BEAM_LEN, BEAM_SLOT, p.back + 1)
        plate -= Pos(x_free + sx * BEAM_SLOT / 2, sy * (edge - (BEAM_W + BEAM_SLOT) / 2), mid) * Box(
            BEAM_SLOT, BEAM_W + BEAM_SLOT + 0.02, p.back + 1)
        # The nose: ramped towards the front so the cover pushes in, square
        # behind so it stays.
        nose = Polygon((0, 0), (LATCH_OUT + cl, 0), (LATCH_OUT + cl, 0.45), (0, LATCH_H), align=None)
        solid = extrude(Plane.YZ * nose, LATCH_LEN / 2, both=True)
        if sy < 0:
            solid = solid.mirror(Plane.XZ)
        plate += Pos(x, sy * edge, mid - LATCH_H / 2) * solid

    # Room for the USB-C cable's moulding.
    plate -= Pos(-p.cav_x / 2, b.usb_y, mid) * Box(2 * 1.6, 13.6, p.back + 1)

    for bx, by in b.buttons:
        plate -= Pos(bx, by, z0 - 1) * Cylinder(1.1, p.back + 2, align=(Align.CENTER, Align.CENTER, Align.MIN))

    # Marking on the outside, cut 0.4 deep, turned to read from behind.
    label = Text("GLANCE // POD-24", font_size=4.2, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    plate -= Pos(0, 0, z0 + 0.4) * (Rot(0, 180, 0) * extrude(label, 0.4))
    return plate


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


NAME_W, NAME_H, NAME_T = 62.0, 4.6, 1.6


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
    """Where things sit in a dock, for pictures: per pod, the scene position
    of the pod's centre and its axes; and the name plates."""
    p = k.pod
    o, up, front = k.frame()
    run = (k.at(k.lip, 2.4)[1] - k.toe) / up[1]
    toe_y = k.at(k.lip, 2.4)[0] - run * up[0]
    c = k.at(p.out_y / 2, 0)
    xs = [(i - (k.pods - 1) / 2) * (p.out_x + k.gap) for i in range(k.pods)]
    return {"pods": [{"centre": [x, c[0], c[1]], "up": [0, up[0], up[1]], "front": [0, front[0], front[1]]} for x in xs],
            "names": [[x, toe_y, k.toe / 2] for x in xs], "name_t": NAME_T}


def name_plate(text: str):
    """A strip for the dock's toe: body and raised-flush lettering as two solids."""
    body = Pos(0, 0, NAME_T / 2) * Box(NAME_W, NAME_H, NAME_T)
    label = Text(text, font_size=3.4, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
    ink = prism(label, NAME_T - 0.6, NAME_T)
    return body - ink, ink


# ---- Output ----------------------------------------------------------------

def to_print(solid, flip: bool):
    """Print orientation: the face and name plates lie front down."""
    return Rot(180, 0, 0) * solid if flip else solid


def drop(solid):
    return Pos(0, 0, -solid.bounding_box().min.Z) * solid


def write(out: Path, name: str, parts: dict[str, object]):
    """One STEP with every colour as its own solid, and an STL per colour."""
    out.mkdir(parents=True, exist_ok=True)
    solids = list(parts.values())
    for (colour, solid) in parts.items():
        solid.label = colour
        export_stl(solid, str(out / f"{name}.{colour}.stl"), tolerance=0.02, angular_tolerance=0.2)
    export_step(Compound(children=solids, label=name), str(out / f"{name}.step"))
    box = Compound(children=solids).bounding_box()
    print(f"{name:14s} {box.size.X:6.1f} x {box.size.Y:5.1f} x {box.size.Z:5.1f} mm   {', '.join(parts)}")


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "out"
    board = Board()
    pod = Pod(board)

    body, inlays = face(pod)
    z0 = -(Rot(180, 0, 0) * body).bounding_box().min.Z
    flip = lambda s: Pos(0, 0, z0) * (Rot(180, 0, 0) * s)
    write(out, "pod-face", {"black": flip(body), **{c: flip(s) for c, s in inlays.items()}})
    body2, inlays2 = face(pod, flipped=True)
    write(out, "pod-face-flipped", {"black": flip(body2), **{c: flip(s) for c, s in inlays2.items()}})

    write(out, "fit-test", {"black": flip(fit_test(pod))})

    bar = light_bar(pod)
    write(out, "pod-lightbar", {"clear": drop(Rot(180, 0, 0) * bar)})
    write(out, "pod-cover", {"black": drop(cover(pod))})

    for n in (1, 2):
        write(out, f"dock-{n}", {"black": drop(dock(Dock(pod, pods=n)))})
    for text in ("GLANCE // 01", "GLANCE // 02", "AGENTS", "DECK"):
        plate, ink = name_plate(text)
        slug = text.lower().replace(" // ", "-").replace(" ", "-")
        write(out, f"name-{slug}", {"cyan": drop(Rot(180, 0, 0) * plate), "white": Pos(0, 0, 0) * drop(Rot(180, 0, 0) * ink)})

    # The assembled pod, for pictures and checks.
    write(out / "assembly", "pod", {"black": body, **inlays, "clear": bar, "cover": cover(pod)})
    write(out / "assembly", "pod-flipped", {"black": body2, **inlays2})
    layout = {"pod": {"x": pod.out_x, "y": pod.out_y, "depth": pod.depth, "face": pod.face, "stack": board.stack,
                      "screen_x": board.screen_x, "pcb": [board.length, board.width, board.thickness],
                      "usb_y": board.usb_y},
              "dock": {str(n): dock_layout(Dock(pod, pods=n)) for n in (1, 2)}}
    (out / "assembly" / "layout.json").write_text(json.dumps(layout, indent=1))
    print(f"pod {pod.out_x:.1f} x {pod.out_y:.1f} x {pod.depth:.1f} mm")


if __name__ == "__main__":
    main()
