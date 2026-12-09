"""What every Glance case shares: the board and the parts that hold it.

A case script imports this, draws its own outside and calls the building
blocks below for everything that touches the board. A corrected measurement
in `Board` (or a changed latch) then reaches every case at once.

Frame of a seated board: X to the right and Y up as you look at the screen,
Z towards you. The front of the bezel is z = 0; the board lies behind it.
The USB sockets are on the left edge. See ../README.md for where each number
comes from and how sure it is.

Two boards are drawn: the 2.4" ESP32-2432S024 (`Board()`) and the 2.8"
ESP32-2432S028 (`board("2432s028")`). Every case builds for either; the
blocks below only read the board's fields.
"""
from __future__ import annotations

import math
import re
from dataclasses import dataclass, field
from pathlib import Path

from build123d import (Align, Axis, Box, Compound, Cone, Cylinder, Location, Plane, Polygon, Pos, Rectangle,
                       RectangleRounded, Rot, SlotOverall, Text, chamfer, export_step, export_stl, extrude, fillet)

COMMON = Path(__file__).resolve().parent
REPO = COMMON.parents[2]
FONTS = REPO / "art" / "fonts-src"
FONT = FONTS / "ChakraPetch-Bold.ttf"
FONT_MEDIUM = FONTS / "ChakraPetch-Medium.ttf"
FONT_MONO = FONTS / "ShareTechMono-Regular.ttf"
FONT_WIDE = FONTS / "Orbitron.ttf"

STEP_TIME = "2026-12-08T00:00:00"             # fixed, so the files do not change from run to run


# ---- The board -------------------------------------------------------------

@dataclass(frozen=True)
class BackPart:
    """Something on the back of the PCB, front-view coordinates."""
    name: str
    x0: float
    x1: float
    y0: float
    y1: float
    height: float
    enters: str = ""                          # the edge a plug, card or tool reaches it from; "" if nothing does
    rev: str = ""                             # "" on every revision of the board, else the one revision that has it


@dataclass(frozen=True)
class Port:
    """A USB socket on the board's left edge: the Y of its centre, how far its
    centre sits behind the PCB's back face, and the plug's moulding (width
    along Y, height along Z) that has to reach it."""
    name: str
    y: float
    drop: float
    plug: tuple[float, float]
    rev: str = ""


# ---- The cover's latches (where they go is part of each board) ---------------

LATCH_LEN, LATCH_H = 5.0, 1.2                 # the windows in the walls are cut for these
# The latch on the cover: its nose reaches LATCH_OUT into the window (past
# the wall's inside), stands NOSE_H tall with a NOSE_TIP straight end, and
# sits on a beam BEAM_W wide with BEAM_SLOT of room to spring into. The
# windows do not depend on these, so a cover made with them fits a wall cut
# for the first covers (0.6 mm noses on 1.6 mm beams).
LATCH_OUT, NOSE_H, NOSE_TIP = 1.0, 1.35, 0.3
BEAM_W, BEAM_SLOT = 2.0, 1.3
COVER_CL = 0.2                                # air between the cover and the walls
COVER_THIN = ((0.0, 0.81),)                   # thin on purpose, in print position: the label (0.4) and the pockets' floors (0.8)


@dataclass(frozen=True)
class Latch:
    """A sprung latch on the cover's edge. `at` is the centre of its nose
    along that edge (x on top and bottom, y on the right); the beam runs
    from its root towards `toward` (+1 or -1) and ends just past the nose."""
    edge: str
    at: float
    toward: int
    beam: float = 16.0


# Where the cover holds on the 2.4" board. The noses and the windows they
# click into stay clear of every connector on the board's edge (so a case can
# open its wall at a connector), of the corner posts and of the buttons:
#   top     left of the microSD slot
#   bottom  between the speaker connector and the buttons
#   right   the edge with nothing on it
#   left    two fixed tabs above USB-C and below the 4-pin connector: the
#           cover goes in left edge first and swings down until it clicks.
LATCHES = (Latch("top", -26.8, -1), Latch("bottom", 11.0, +1), Latch("right", 10.5, +1, 18.0))
TABS = (("left", 14.0), ("left", -18.0))
TAB_OUT, TAB_H = 1.2, 1.2                     # a tab reaches TAB_OUT - 0.2 past the wall's inside

# The light bar of the 2.4" board: the visible slot in the face.
BAR_W, BAR_X = 3.2, 33.6
BAR_Y0, BAR_Y1 = 1.6, 15.6
BAR_FLARE = 1.0                               # widens by this towards the inside

USB_W = 13.6                                  # wide enough for a cable's moulding


@dataclass
class Board:
    """A board as the cases see it, front view, origin at the centre of the
    PCB. The defaults are the ESP32-2432S024; `board("2432s028")` is the 2.8"."""
    name: str = "ESP32-2432S024"
    key: str = "2432s024"
    size: str = '2.4"'
    folder: str = ""              # print/<folder>/ for this board's files; "" is print/ itself
    tag: str = "24"               # in part labels: POD-24
    length: float = 74.3          # PCB, along X
    width: float = 43.0           # PCB, along Y
    thickness: float = 1.6
    hole_pitch_x: float = 68.0
    hole_pitch_y: float = 36.8
    hole_d: float = 3.0
    # Front of the PCB to the touch surface; 5.2 fits the capacitive
    # board. Too large only sinks the screen a
    # little behind the bezel, too small presses the bezel on the touch
    # panel, so the default errs large.
    stack: float = 5.4
    # Centre of the lit area relative to the PCB centre.
    screen_x: float = 2.65
    screen_w: float = 48.96
    screen_h: float = 36.72
    # The display module (glass and frame) on the front of the PCB.
    glass: tuple[float, float] = (60.3, 42.7)
    glass_x: float = 2.0
    # Glass edge to PCB edge on the right; the corner pads must stay clear.
    glass_right_margin: float = 5.2
    led: tuple[float, float] = (33.2, 12.6)
    led_height: float = 1.6
    led_front: bool = True        # the RGB LED on the front, beside the glass: the light bar goes through the face
    bar: tuple[float, float, float, float] = (BAR_W, BAR_X, BAR_Y0, BAR_Y1)
    sensor: tuple[float, float] = (33.2, -12.9)
    sensor_slot: tuple[float, float, float] = (3.4, 2.0, 0.0)    # the window over the light sensor: length, width, turn
    sensor_dx: float = 0.2
    usb_y: float = 2.5            # middle of the opening for the plugs on the left edge (here: the USB-C socket)
    usb_w: float = USB_W          # its width along the edge
    usb_drop: float = 1.65        # socket centre behind the PCB's back face
    ports: tuple[Port, ...] = (Port("usb-c", 2.5, 1.65, (12.4, 6.6)),)
    back_height: float = 3.3      # the cover's inside stands back_air above this; taller parts get pockets
    pad: tuple[float, float] | None = None      # corner pads (along X, along Y); None: as the glass allows
    latches: tuple[Latch, ...] = LATCHES
    tabs: tuple[tuple[str, float], ...] = TABS
    front: tuple[BackPart, ...] = ()            # parts on the front beside the glass; `height` in front of the PCB
    notch: tuple[float, float, float, float] | None = None     # a cut-out in the PCB's outline (x0, x1, y0, y1)
    corner: float = 1.0           # radius of the PCB's corners (pictures only)
    zoom: float = 1.0             # the pictures' cameras stand this much further off (pictures only)
    revisions: str = ""           # what the board's revisions are called, for the docs
    # BOOT and RST, read from a photo of the back taken at an angle: each
    # position is good to about 1.5 mm, which is why covers get one notch
    # over both instead of two pin holes.
    buttons: tuple[tuple[float, float], ...] = ((19.0, -18.9), (23.6, -18.9))
    button_slack: float = 1.5
    # The back of the board, from the same photo (so also about 1.5 mm).
    # Heights are typical values for these parts. A part taller than
    # `back_height` gets a pocket in the inside of the cover (see `pockets`).
    # The connectors stand taller than the rest: a cover 3.9 mm off the PCB
    # touches them, so they are taken as 4.3.
    back: tuple[BackPart, ...] = (
        BackPart("usb-c", -37.4, -29.8, -2.0, 7.0, 3.3, "left"),
        BackPart("power-4pin", -37.2, -33.5, -14.3, -3.3, 4.3, "left"),      # 5 V, TX, RX, GND
        BackPart("battery-2pin", -32.7, -25.0, -21.5, -17.6, 4.3, "bottom"),  # silkscreen BAT
        BackPart("between", -21.7, -17.9, -21.5, -19.3, 2.0, "bottom"),       # a small part, perhaps a switch: kept reachable
        BackPart("speaker-2pin", -14.0, -6.9, -21.5, -17.6, 4.3, "bottom"),
        BackPart("boot-rst", 17.2, 25.4, -20.9, -17.0, 2.2, "bottom"),
        BackPart("expansion-a", 22.1, 31.2, 16.3, 21.5, 4.3, "top"),
        BackPart("expansion-b", 9.2, 18.9, 16.3, 21.5, 4.3, "top"),
        BackPart("microsd", -9.8, 5.0, 7.8, 21.5, 2.0, "top"),                # the card goes in from above
        BackPart("esp32-module", 10.5, 37.0, -9.8, 9.1, 3.2),
    )

    def part(self, name: str) -> BackPart:
        return next(p for p in self.back if p.name == name)

    def shown(self, parts=None):
        """The parts of the revision the pictures show (the checks use all)."""
        return tuple(p for p in (self.back if parts is None else parts) if p.rev in ("", PICTURED.get(self.key, "")))


# The 2.8" ESP32-2432S028 ("Cheap Yellow Display"). Sources, cited as
#   [D]  the vendor's size drawing and specification (ESP32-2432S028
#        Specifications-EN.pdf, "Product Size"; Dimensions.png), as kept in
#        github.com/witnessmenow/ESP32-Cheap-Yellow-Display, OriginalDocumentation/
#   [L]  the display's datasheet in the same folder (JC2432A028N, mechanical drawing)
#   [S]  the vendor's schematic in the same folder (part names give sizes)
#   [M]  the community board model in the same repository
#        (3dModels/Havenview_CYD_CAD/Cheap Yellow Display v16.step)
#   [P]  a vendor listing photo of the back of the two-port revision, measured
#        against the 42 mm hole pitch (repository issue 384)
#   [E]  an estimate; the comment says from what.
# Two revisions are sold under this name: the original with micro-USB only,
# and the common one with USB-C and micro-USB side by side. The cases fit
# both; parts tagged rev="micro" or rev="2usb" exist on one revision only.
PICTURED = {"2432s028": "2usb"}               # the revision the pictures show


def board_2432s028() -> Board:
    return Board(
        name="ESP32-2432S028", key="2432s028", size='2.8"', folder="2.8in", tag="28",
        revisions="micro-USB only, or USB-C and micro-USB",
        length=86.0, width=50.0,                                    # [D] 50.0 x 86.0 module size
        thickness=1.6,                                              # [E] standard; [M] draws 1.5
        hole_pitch_x=78.0, hole_pitch_y=42.0,                       # [D] holes 4.0 in from every edge
        hole_d=3.2,                                                 # [D] R1.60
        stack=4.2,                                                  # [E] [L] 2.30 + 0.3 foam tape, plus the resistive film; [M] 3.6
        screen_x=2.75, screen_w=57.6, screen_h=43.2,                # [L] active area 43.2 x 57.6, 3.05 from the end without the cable
        glass=(69.2, 50.0), glass_x=0.0, glass_right_margin=8.4,    # [L] 50.0 x 69.2 module; [D] centred, 8.4 from each end
        led=(12.5, 14.0), led_height=1.6, led_front=False,          # [M] [P] on the back, 5050 package; about ±1 mm
        sensor=(39.4, 14.0),                                        # [D] [M] light sensor (GT36516) on the front, right end
        sensor_slot=(4.4, 2.4, 90.0), sensor_dx=0.0,
        usb_y=6.15, usb_w=24.9, usb_drop=1.65,                      # one opening for both plugs, -6.3 to 18.6
        ports=(Port("micro-usb", 9.2, 1.35, (11.0, 6.4), "micro"),  # [D] [M]
               Port("micro-usb", 11.5, 1.35, (11.0, 6.4), "2usb"),  # [P] about ±1 mm
               Port("usb-c", 1.5, 1.65, (12.4, 6.6), "2usb")),      # [P] about ±1 mm
        back_height=4.8,                                            # speaker connector 4.6 [M]; BOOT, RST under their own opening
        buttons=((29.65, -20.2), (33.65, -20.2)),                   # [M] [P] 3 x 6 x 4.3 switches [S]
        button_slack=1.0,
        pad=(0.35 + 6.6, 0.35 + 6.85),
        latches=(Latch("top", -27.0, -1), Latch("bottom", 8.0, +1), Latch("right", 10.5, +1, 18.0)),
        tabs=(("left", 21.5), ("left", -21.5)),
        back=(
            BackPart("micro-usb", -43.6, -38.1, 5.4, 13.2, 2.7, "left", "micro"),   # [D] [M] 0.6 past the edge
            BackPart("micro-usb", -43.6, -38.1, 7.6, 15.4, 2.7, "left", "2usb"),    # [P]
            BackPart("usb-c", -43.6, -36.2, -3.0, 6.0, 3.3, "left", "2usb"),        # [P]; height [E] typical socket
            BackPart("serial-4pin", -42.5, -37.5, -15.0, -4.0, 3.5, "left"),        # P1, JST 1.25 [S]; [M] -14..-4, [P] -15..-5
            BackPart("speaker-2pin", -19.5, -11.4, -24.0, -20.6, 4.6, "bottom"),    # P4 [S] [M] [P]
            BackPart("boot-rst", 27.9, 35.4, -23.2, -17.2, 4.7, "bottom"),          # [M] [P]
            BackPart("expansion-a", 6.8, 18.0, 20.6, 25.0, 3.5, "top"),             # CN1 [M] [P]
            BackPart("expansion-b", 22.8, 34.1, 20.6, 25.0, 3.5, "top"),            # P3 [M] [P]
            BackPart("microsd", -12.4, 3.0, 9.9, 25.0, 2.0, "top"),                 # [D] [M] [P]
            BackPart("esp32-module", 17.6, 43.0, -9.0, 9.0, 3.2),                   # ESP32-WROOM-32 [S] [M], antenna at the edge
            BackPart("rgb-led", 10.0, 15.0, 11.5, 16.5, 1.6),                       # [M] [P]
        ),
        front=(BackPart("light-sensor", 37.9, 40.9, 11.2, 16.8, 0.6),               # [D] pads, [M]
               BackPart("usb-tabs", -42.0, -37.5, 4.5, 16.5, 1.2)),                 # [D] the sockets' solder tabs; height [E]
        notch=(36.6, 43.0, -9.0, 9.0),                              # [D] [M] under the module's antenna
        corner=3.0,                                                 # [E] from [D]
        zoom=1.15,
    )


BOARDS = {"2432s024": Board, "2432s028": board_2432s028}


def board(key: str = "2432s024") -> Board:
    """A fresh board by its key: "2432s024" (2.4") or "2432s028" (2.8")."""
    try:
        return BOARDS[key]()
    except KeyError:
        raise SystemExit(f"unknown board {key!r}: one of {', '.join(BOARDS)}") from None


def holes(b: Board):
    return [(sx * b.hole_pitch_x / 2, sy * b.hole_pitch_y / 2) for sx in (-1, 1) for sy in (-1, 1)]


# ---- The seat: how a case holds the board -----------------------------------

@dataclass
class Seat:
    """The inside every case has in common: a bezel in front of the screen,
    walls round the PCB, pads and pins under its corners, and a cover that
    clicks in behind it. A case draws its own outside around this."""
    board: Board
    fit: float = 0.35             # air around the PCB
    wall: float = 2.4             # the walls the cover latches into
    face: float = 2.0             # thickness of the front
    land: float = 1.0             # straight part of the window's edge; the rest opens at 45 degrees
    back: float = 1.6             # thickness of the cover
    back_air: float = 0.6         # above back_height
    pocket_air: float = 0.4       # above a part that stands in a pocket in the cover
    pocket_floor: float = 0.8     # the cover left under a pocket (4 layers)
    pocket_margin: float = 1.5    # round the part: the positions are good to about that
    rim: float = 1.4              # the walls stand this far behind the cover
    corner: float = 2.6           # clipped outer corners (pod)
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
    def z_cover_in(self): return self.z_pcb_back - self.gap           # inside face of the cover
    @property
    def z_cover_out(self): return self.z_cover_in - self.back
    @property
    def depth(self): return self.face + self.board.stack + self.board.thickness + self.gap + self.back + self.rim
    @property
    def window(self): return (self.board.screen_w + 2 * self.window_margin, self.board.screen_h + 2 * self.window_margin)


def prism(sketch, z0: float, z1: float):
    """A sketch drawn on XY, as a solid between two heights."""
    return Pos(0, 0, min(z0, z1)) * extrude(sketch, abs(z1 - z0), dir=(0, 0, 1))


def clipped(w: float, h: float, c: float):
    """A rectangle with its corners cut at 45 degrees."""
    x, y = w / 2, h / 2
    return Polygon((-x + c, -y), (x - c, -y), (x, -y + c), (x, y - c), (x - c, y), (-x + c, y), (-x, y - c), (-x, -y + c),
                   align=None)


def rect(x0: float, x1: float, y0: float, y1: float):
    return Pos((x0 + x1) / 2, (y0 + y1) / 2) * Rectangle(abs(x1 - x0), abs(y1 - y0))


def block(x0, x1, y0, y1, z0, z1):
    return Pos((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2) * Box(abs(x1 - x0), abs(y1 - y0), abs(z1 - z0))


# ---- The light bar ---------------------------------------------------------

def bar_slot(p: Seat, grow: float = 0.0):
    """The hole for the light bar through the face: straight for the front
    half, then widening at 45 degrees, so the bar cannot come out forwards
    and both parts print without support."""
    BAR_W, BAR_X, BAR_Y0, BAR_Y1 = p.board.bar
    length = BAR_Y1 - BAR_Y0
    cx, cy = BAR_X, (BAR_Y0 + BAR_Y1) / 2
    half = min(p.face / 2, 1.0)
    straight = prism(Pos(cx, cy) * Rot(0, 0, 90) * SlotOverall(length + 2 * grow, BAR_W + 2 * grow), -(p.face - half), 0)
    flare = extrude(Plane.XY.offset(-(p.face - half)) * Pos(cx, cy) * Rot(0, 0, 90) * SlotOverall(length + 2 * grow, BAR_W + 2 * grow),
                    amount=half, dir=(0, 0, -1), taper=-math.degrees(math.atan(BAR_FLARE / half)))
    return straight + flare


PIPE_ROD, PIPE_HOLE, PIPE_FLANGE, PIPE_EYE = 3.6, 4.0, 8.0, 6.0     # diameters
PIPE_FLANGE_T = 1.0


def light_bar(p: Seat):
    """Clear part: sits in the face over the RGB LED and carries its light to
    the front. Held in by its flare and by the board behind it. A board with
    its LED on the back gets the light pipe through the cover instead."""
    b = p.board
    if not b.led_front:
        return light_pipe(p)
    body = bar_slot(p, grow=-0.12)
    # A foot down to just above the LED, only where there is no glass.
    x0 = b.length / 2 - b.glass_right_margin + 0.5
    x1 = min(b.length / 2 - 0.3, BAR_X + BAR_W / 2 + BAR_FLARE - 0.12)   # no wider than the flare: no overhang
    y0, y1 = b.led[1] - 3.0, min(b.led[1] + 3.0, BAR_Y1 + 0.6)
    top = p.z_pcb_front + b.led_height + 0.3
    foot = prism(rect(x0, x1, y0, y1), top, -p.face)
    return body + foot


def light_pipe(p: Seat):
    """For a board whose RGB LED faces backwards: a clear pipe through the
    cover, from just behind the LED to the cover's outer face, so the LED
    glows on the back of the case. A flange inside the cover keeps it from
    falling out; it prints standing on its wide end."""
    b = p.board
    x, y = b.led
    eye_top = p.z_pcb_back - b.led_height - 0.4
    z_flange = p.z_cover_in + PIPE_FLANGE_T
    rod = Pos(x, y, p.z_cover_out) * Cylinder(PIPE_ROD / 2, p.z_cover_in - p.z_cover_out + 0.01,
                                               align=(Align.CENTER, Align.CENTER, Align.MIN))
    # Flat against the cover, narrowing at 45 degrees towards the board: no overhang as it prints.
    flange = Pos(x, y, p.z_cover_in) * Cone(PIPE_FLANGE / 2, PIPE_EYE / 2, PIPE_FLANGE_T,
                                            align=(Align.CENTER, Align.CENTER, Align.MIN))
    eye = Pos(x, y, z_flange - 0.01) * Cylinder(PIPE_EYE / 2, eye_top - z_flange + 0.01,
                                                align=(Align.CENTER, Align.CENTER, Align.MIN))
    return rod + flange + eye


def light_pipe_hole(p: Seat):
    x, y = p.board.led
    return Pos(x, y, p.z_cover_out - 1) * Cylinder(PIPE_HOLE / 2, p.back + 2, align=(Align.CENTER, Align.CENTER, Align.MIN))


# ---- The front of the seat ---------------------------------------------------

def window_cut(p: Seat):
    """The screen opening: a straight land, then opening at 45 degrees to the front."""
    b = p.board
    ww, wh = p.window
    cut = prism(Pos(b.screen_x, 0) * RectangleRounded(ww, wh, 1.0), -p.face - 1, 0)
    flare = p.face - p.land
    cut += extrude(Plane.XY.offset(-flare) * Pos(b.screen_x, 0) * RectangleRounded(ww, wh, 1.0), amount=flare, taper=-45)
    return cut


def sensor_cut(p: Seat):
    b = p.board
    sx_, sy_ = b.sensor
    length, width, turn = b.sensor_slot
    slot = SlotOverall(length, width)
    if turn:
        slot = Rot(0, 0, turn) * slot
    return prism(Pos(sx_ + b.sensor_dx, sy_) * slot, -p.face - 1, 1)


PIN_SHORT = 0.4                               # the pins stop this far inside the PCB's holes


def pads_and_pins(p: Seat):
    """Corner pads at the height of the PCB's front, each with a pin for the
    board's hole. The pins stop inside the holes, so the cover's posts can
    be solid and any shape the connectors next to them allow."""
    b = p.board
    if b.pad:
        pad_x, pad_y = b.pad
    else:
        pad_x = p.fit + b.glass_right_margin - 0.6
        pad_y = p.fit + 5.2
    out = None
    for hx, hy in holes(b):
        sx, sy = (1 if hx > 0 else -1), (1 if hy > 0 else -1)
        pad = Pos(sx * (p.cav_x / 2 - pad_x / 2), sy * (p.cav_y / 2 - pad_y / 2)) * Rectangle(pad_x, pad_y)
        solid = prism(pad, p.z_pcb_front, -p.face)
        length = b.thickness - PIN_SHORT + 0.01
        pin = Pos(hx, hy, p.z_pcb_front - length + 0.01) * Cylinder(b.hole_d / 2 - 0.25, length,
                                                                  align=(Align.CENTER, Align.CENTER, Align.MIN))
        solid += chamfer(pin.edges().group_by(Axis.Z)[0], 0.4)
        out = solid if out is None else out + solid
    return out


def usb_z_top(p: Seat):
    return p.z_pcb_back - p.board.usb_drop + 3.7


def usb_notch(p: Seat, x: float, width: float, z_back: float | None = None):
    """A notch from the back for the USB plugs, through a wall centred at `x`."""
    z_back = -p.depth - 1 if z_back is None else z_back
    z_top = usb_z_top(p)
    notch = Pos(x, p.board.usb_y, (z_top + z_back) / 2) * Box(width, p.board.usb_w, z_top - z_back)
    return fillet(notch.edges().filter_by(Axis.X).group_by(Axis.Z)[-1], 1.5)


def usb_port(p: Seat, x0: float, x1: float):
    """A closed port for a straight USB plug through an outer wall between
    x0 and x1: a rounded rectangle that takes the largest plug moulding the
    USB-C standard allows (12.4 x 6.6 mm, square corners). Its flat roof
    bridges when the part prints face down. On a board with two sockets it
    takes either plug."""
    z = p.z_pcb_back - p.board.usb_drop
    hole = Plane.YZ * Pos(p.board.usb_y, z) * RectangleRounded(p.board.usb_w, 7.8, 2.0)
    return Pos(min(x0, x1), 0, 0) * extrude(hole, abs(x1 - x0))


def apply_inlays(body, sketches: dict, depth: float, z: float = 0.0):
    """Cut flat graphics `depth` deep into the surface at height z and keep
    them as their own solids, one per colour. Each colour is cut from the
    body as it then is, so a later colour never overlaps an earlier one and
    graphics that run off an edge follow the edge's bevel."""
    inlays = {}
    for name, sketch in sketches.items():
        if sketch is None:
            continue
        solid = prism(sketch, z - depth, z) & body
        body -= solid
        inlays[name] = solid
    return body, inlays


# ---- The cover and its latches -------------------------------------------------

def latch_z(p):
    return p.z_cover_out + p.back / 2


def _edge(p, edge: str):
    """How to carry something drawn on the top edge (edge along X, outside
    towards +Y) to the named edge, and that edge's distance from the centre."""
    turn = {"top": 0, "left": 90, "bottom": 180, "right": -90}[edge]
    dist = (p.cav_y if edge in ("top", "bottom") else p.cav_x) / 2
    flip = -1 if edge in ("bottom", "right") else 1          # edge coordinate to local x
    return Rot(0, 0, turn), dist, flip


def board_latches(p, latches=None, tabs=None):
    """The latches and tabs to use: as given, else the board's (a Seat),
    else the 2.4\" board's."""
    b = getattr(p, "board", None)
    latches = (b.latches if b else LATCHES) if latches is None else latches
    tabs = (b.tabs if b else TABS) if tabs is None else tabs
    return latches, tabs


def latch_windows(p, reach: float | None = None, latches=None, tabs=None):
    """What to cut from the walls: a window per latch and per tab. `reach` is
    how far it goes outwards from the cavity; the default goes through the
    wall, so a pin from outside can push a latch back."""
    latches, tabs = board_latches(p, latches, tabs)
    reach = p.wall + 1.0 if reach is None else reach
    out = None
    for edge, at, _ in [(l.edge, l.at, l) for l in latches] + [(e, a, None) for e, a in tabs]:
        turn, dist, flip = _edge(p, edge)
        cut = turn * block(flip * at - (LATCH_LEN + 0.8) / 2, flip * at + (LATCH_LEN + 0.8) / 2, dist - 1.0, dist + reach,
                           latch_z(p) - (LATCH_H + 0.5) / 2, latch_z(p) + (LATCH_H + 0.5) / 2)
        out = cut if out is None else out + cut
    return out


def button_notch(p: Seat, z0: float, z1: float):
    """One opening over BOOT and RST at the cover's bottom edge, with the
    photo's uncertainty added all round. Open to the edge: a strip left
    below it would be too thin to print."""
    b = p.board
    xs = [x for x, _ in b.buttons]
    ys = [y for _, y in b.buttons]
    s = b.button_slack + 0.8
    return block(min(xs) - s, max(xs) + s, -p.cav_y / 2, max(ys) + s, z0, z1)


def latched(plate, p, latches=None, tabs=None):
    """Give a plate that sits inside walls its sprung latches and fixed
    tabs. `p` says where: cav_x, cav_y (the opening), z_cover_out and back
    (the plate's outer face and thickness)."""
    latches, tabs = board_latches(p, latches, tabs)
    cl = COVER_CL
    z0, z_in = p.z_cover_out, p.z_cover_out + p.back
    mid = latch_z(p)
    for latch in latches:
        turn, dist, flip = _edge(p, latch.edge)
        edge = dist - cl
        x, sx = flip * latch.at, flip * latch.toward
        x_free = x + sx * (LATCH_LEN / 2 + 0.01)          # the beam's free end
        x_root = x_free - sx * latch.beam
        cut = block(x_free, x_root, edge - BEAM_W - BEAM_SLOT, edge - BEAM_W, z0 - 0.5, z_in + 0.5)
        cut += block(x_free, x_free + sx * BEAM_SLOT, edge - BEAM_W - BEAM_SLOT, edge + 0.02, z0 - 0.5, z_in + 0.5)
        plate -= turn * cut
        # The nose: ramped towards the front so the cover pushes in, square
        # behind so it stays.
        out = LATCH_OUT + cl
        nose = Polygon((0, 0), (out, 0), (out, NOSE_TIP), (0, NOSE_H), align=None)
        solid = extrude(Plane.YZ * nose, LATCH_LEN / 2, both=True)
        plate += turn * (Pos(x, edge, mid - LATCH_H / 2) * solid)
    for edge_name, at in tabs:
        turn, dist, flip = _edge(p, edge_name)
        edge = dist - cl
        tab = block(flip * at - LATCH_LEN / 2, flip * at + LATCH_LEN / 2, edge - 1.0, edge + cl + TAB_OUT - 0.2,
                    mid - TAB_H / 2, mid + TAB_H / 2)
        plate += turn * tab
    return plate


def latch_room(p, latches=None, tabs=None, grow: float = 0.5):
    """The part of a plate each latch's beam and each tab needs whole
    (through the plate's thickness and well past it)."""
    latches, tabs = board_latches(p, latches, tabs)
    z0, z1 = p.z_cover_out - 1, p.z_cover_out + p.back + 1
    out = None
    for latch in latches:
        turn, dist, flip = _edge(p, latch.edge)
        x, sx = flip * latch.at, flip * latch.toward
        x_free = x + sx * (LATCH_LEN / 2 + 0.01)
        x_root = x_free - sx * latch.beam
        a, b = sorted((x_root, x_free + sx * BEAM_SLOT))
        k = turn * block(a - grow, b + grow, dist - BEAM_W - BEAM_SLOT - grow, dist + 1, z0, z1)
        out = k if out is None else out + k
    for edge, at in tabs:
        turn, dist, flip = _edge(p, edge)
        k = turn * block(flip * at - LATCH_LEN / 2 - grow, flip * at + LATCH_LEN / 2 + grow, dist - 1.0 - grow, dist + 1, z0, z1)
        out = k if out is None else out + k
    return out


def pockets(p: Seat):
    """Recesses in the inside of the cover over every part taller than
    `back_height` (the connectors on the 2.4" board): `pocket_air` above the
    part, `pocket_margin` round it, at least `pocket_floor` of cover under
    it. None if no part needs one."""
    b = p.board
    m = p.pocket_margin
    boxes = []
    for part in b.back:
        if part.height <= b.back_height:
            continue
        z = p.z_pcb_back - part.height - p.pocket_air
        if z < p.z_cover_out + p.pocket_floor - 1e-6:
            raise ValueError(f"{b.key}: {part.name} ({part.height} mm) is too tall for a pocket in the cover; "
                             f"raise back_height")
        boxes.append([part.x0 - m, part.x1 + m, part.y0 - m, part.y1 + m, z])
    if not boxes:
        return None
    # Pockets closer than a printable wall join: the gap between them is
    # filled (at the shallower depth), each keeps its own outline.
    top = p.z_cover_in + 0.5
    out = None
    for x0, x1, y0, y1, z in boxes:
        k = block(x0, x1, y0, y1, z, top)
        out = k if out is None else out + k
    for i, a in enumerate(boxes):
        for c in boxes[i + 1:]:
            dx, dy = max(a[0] - c[1], c[0] - a[1]), max(a[2] - c[3], c[2] - a[3])
            if not 0 < max(dx, dy) < 1.2:
                continue
            bx = (min(a[1], c[1]), max(a[0], c[0])) if dx > 0 else (max(a[0], c[0]), min(a[1], c[1]))
            by = (min(a[3], c[3]), max(a[2], c[2])) if dy > 0 else (max(a[2], c[2]), min(a[3], c[3]))
            out += block(*bx, *by, max(a[4], c[4]), top)
    return out


@dataclass
class Lid:
    """A second latched plate, for cases with a back of their own: the
    opening it closes (inside the walls) and where its outer face is. Drawn
    round the origin; move it and its windows to where the opening is."""
    cav_x: float
    cav_y: float
    z_cover_out: float
    back: float = 2.0
    wall: float = 2.4
    radius: float = 0.0


def lid_plate(l: Lid, latches, tabs=()):
    w, h = l.cav_x - 2 * COVER_CL, l.cav_y - 2 * COVER_CL
    outline = RectangleRounded(w, h, l.radius - COVER_CL) if l.radius > COVER_CL else Rectangle(w, h)
    return latched(prism(outline, l.z_cover_out, l.z_cover_out + l.back), l, latches, tabs)


def cover(p: Seat, label: str | None = "GLANCE", label_size: float = 4.2, latches=None, tabs=None,
          post_margin: float = 0.6):
    """The back: a plate inside the walls, posts that hold the board against
    the pads, sprung latches and two fixed tabs. It sits `rim` inside the
    walls, so each latch has wall behind it to hold on to."""
    b = p.board
    cl = COVER_CL
    z0, z_in = p.z_cover_out, p.z_cover_in
    mid = latch_z(p)
    plate = prism(Rectangle(p.cav_x - 2 * cl, p.cav_y - 2 * cl), z0, z_in)

    # Posts onto the back of the PCB round each hole, cut away where a
    # connector sits next to the hole.
    keep_out = None
    for part in b.back:
        k = block(part.x0 - post_margin, part.x1 + post_margin, part.y0 - post_margin, part.y1 + post_margin,
                  p.z_pcb_back - part.height - 0.3, p.z_pcb_back + 1)
        keep_out = k if keep_out is None else keep_out + k
    for hx, hy in holes(b):
        post = Pos(hx, hy, z_in - 0.01) * Cylinder(2.9, p.gap + 0.01, align=(Align.CENTER, Align.CENTER, Align.MIN))
        plate += post - keep_out

    # Pockets over the tallest parts, kept off the latches, the tabs and
    # the cover under each post.
    hollow = pockets(p)
    if hollow is not None:
        hollow -= latch_room(p, latches, tabs)
        # Where a post is cut away for a tall part, the pocket may go on.
        tall = [part for part in b.back if part.height > b.back_height]
        cut = None
        for part in tall:
            k = block(part.x0 - post_margin, part.x1 + post_margin, part.y0 - post_margin, part.y1 + post_margin,
                      z0 - 2, p.z_pcb_back + 2)
            cut = k if cut is None else cut + k
        for hx, hy in holes(b):
            under = Pos(hx, hy, z0 - 1) * Cylinder(2.9, p.gap + p.back + 2, align=(Align.CENTER, Align.CENTER, Align.MIN))
            hollow -= under - cut
        plate -= hollow

    plate = latched(plate, p, latches, tabs)

    # Room for the USB cable's moulding, and the opening over the buttons.
    plate -= Pos(-p.cav_x / 2, b.usb_y, mid) * Box(2 * 1.6, b.usb_w, p.back + 1)
    if b.buttons:
        plate -= button_notch(p, z0 - 0.5, z_in + 0.5)
    if not b.led_front:
        plate -= light_pipe_hole(p)

    # Marking on the outside, cut 0.4 deep, turned to read from behind.
    if label:
        text = Text(label, font_size=label_size, font_path=str(FONT), align=(Align.CENTER, Align.CENTER))
        plate -= Pos(0, 0, z0 + 0.4) * (Rot(0, 180, 0) * extrude(text, 0.4))
    return plate


def collar(p: Seat):
    """The walls round the PCB as a ring, for cases whose outside is larger
    than the pod: from the back of the face to the rim behind the cover."""
    ring = Rectangle(p.out_x, p.out_y) - Rectangle(p.cav_x, p.cav_y)
    return prism(ring, -p.depth, -p.face + 0.01)


def seat_space(p: Seat, grow: float = 0.0, z_back: float | None = None):
    """Everything the seat needs kept free inside a larger body."""
    z_back = -p.depth - 1 if z_back is None else z_back
    return prism(Rectangle(p.out_x + 2 * grow, p.out_y + 2 * grow), z_back, -p.face)


def seat_front_cuts(p: Seat):
    """Through the face: the window, the light bar's slot (if the board's LED
    is on the front) and the sensor's window."""
    if not p.board.led_front:
        return window_cut(p) + sensor_cut(p)
    return window_cut(p) + bar_slot(p) + sensor_cut(p)


def edge_relief(p: Seat, edge: str, a0: float, a1: float, reach: float = 6.0):
    """An opening in a seat wall for a plug that enters at the board's edge
    (between a0 and a1 along it), from the back down to the PCB."""
    turn, dist, flip = _edge(p, edge)
    lo, hi = sorted((flip * a0, flip * a1))
    return turn * block(lo, hi, dist - 0.5, dist + reach, -p.depth - 1, p.z_pcb_back + 0.2)


def plug_opening(b: Board):
    """Along the left edge, from where to where a wall must be open for the
    USB plugs and the 4-pin plug below them. It ends exactly at the lower
    tab's window, so no sliver of wall is left between them, and at the upper
    one if it would come closer than 1.2 mm."""
    half = (LATCH_LEN + 0.8) / 2
    low = [at for edge, at in b.tabs if edge == "left" and at < 0][0] + half
    high = b.usb_y + b.usb_w / 2 + 0.3
    above = [at - half for edge, at in b.tabs if edge == "left" and at > 0]
    if above and high > min(above) - 1.2:
        high = min(above)
    return low, high


def seat_into(body, p: Seat, plugs: bool = True, reliefs=()):
    """Put a seat into a hollow body whose front is `p.face` thick: its
    walls as a ring, pads and pins, the openings through the front, the
    windows for the cover, and a gap in the ring where plugs enter.
    `reliefs` are (edge, from, to) openings for other connectors."""
    body = body + collar(p)
    body = body - seat_front_cuts(p) + pads_and_pins(p)
    body -= latch_windows(p)
    if plugs:
        y0, y1 = plug_opening(p.board)
        body -= block(-p.out_x / 2 - 0.5, -p.cav_x / 2 + 0.5, y0, y1, -p.depth - 1, usb_z_top(p))
    for edge, a0, a1 in reliefs:
        body -= edge_relief(p, edge, a0, a1, reach=p.wall + 0.5)
    return body


def fit_test(p: Seat, body):
    """The front of a face only, to just past the back of the PCB, one
    colour: a short print that shows whether the board, its holes, the screen
    and the LED line up before the real thing is printed."""
    z = p.z_pcb_back - 0.6
    box = body.bounding_box()
    return body & block(box.min.X - 1, box.max.X + 1, box.min.Y - 1, box.max.Y + 1, z, box.max.Z + 1)


def fit_frame(p: Seat):
    """A fit test that belongs to no case: bezel, walls, pads and pins."""
    body = prism(Rectangle(p.out_x, p.out_y), -p.depth, 0)
    body -= prism(Rectangle(p.cav_x, p.cav_y), -p.depth - 1, -p.face)
    body = body - seat_front_cuts(p) + pads_and_pins(p)
    body -= usb_notch(p, -p.out_x / 2, 3 * p.wall)
    return fit_test(p, body)


# ---- The board, for checks and pictures ----------------------------------------

def board_model(p: Seat, with_cable: bool = False):
    """The board as solids in the seat's frame: PCB with its holes, the
    display, every part on the back and beside the glass as a box. Parts of
    either revision are all in it, so a case has to make room for both."""
    b = p.board
    pcb = block(-b.length / 2, b.length / 2, -b.width / 2, b.width / 2, p.z_pcb_back, p.z_pcb_front)
    for hx, hy in holes(b):
        pcb -= Pos(hx, hy, p.z_pcb_back - 1) * Cylinder(b.hole_d / 2, b.thickness + 2, align=(Align.CENTER, Align.CENTER, Align.MIN))
    if b.notch:
        pcb -= block(*b.notch, p.z_pcb_back - 1, p.z_pcb_front + 1)
    gw, gh = b.glass
    out = {"pcb": pcb,
           "glass": block(b.glass_x - gw / 2, b.glass_x + gw / 2, -gh / 2, gh / 2, p.z_pcb_front, p.z_pcb_front + b.stack - 0.02)}
    for part in b.back:
        name = part.name + (f"@{part.rev}" if part.rev else "")
        out[name] = block(part.x0, part.x1, part.y0, part.y1, p.z_pcb_back - part.height, p.z_pcb_back)
    for part in b.front:
        out[part.name] = block(part.x0, part.x1, part.y0, part.y1, p.z_pcb_front, p.z_pcb_front + part.height)
    return out


def plug(p: Seat, port: Port, length: float = 24.0):
    """A straight plug's moulding in a socket on the left edge, `length` long
    from the socket's mouth (0.6 past the PCB's edge)."""
    b = p.board
    w, h = port.plug
    x0 = -b.length / 2 - 0.6
    z = p.z_pcb_back - port.drop
    return block(x0 - length, x0, port.y - w / 2, port.y + w / 2, z - h / 2, z + h / 2)


# ---- Joints: one dovetail for everything that slides together --------------------

KEY_NECK, KEY_DEPTH = 3.6, 2.2                # flanks at 45 degrees: prints lying down or standing


def dovetail(clear: float = 0.0, neck: float = KEY_NECK, depth: float = KEY_DEPTH):
    """Half a key as a sketch: its neck on y = 0, widening towards +y.
    With `clear` it is the socket for one."""
    n, d = neck / 2 + clear, depth + clear
    return Polygon((-n, -0.01), (n, -0.01), (n + d, d), (-n - d, d), align=None)


def key_sketch(clear: float = 0.0):
    """A whole key: two dovetails back to back. Negative `clear` makes it smaller."""
    half = dovetail(clear)
    return half + Rot(0, 0, 180) * half


# ---- Output ----------------------------------------------------------------

def volume(shape) -> float:
    """Volume of whatever a boolean left, 0 for nothing."""
    try:
        return float(sum(s.volume for s in shape.solids()))
    except Exception:
        return 0.0


def drop(solid):
    """Lowest point to z = 0."""
    return Pos(0, 0, -solid.bounding_box().min.Z) * solid


def face_down(solid):
    return Rot(180, 0, 0) * solid


def write_3mf(path: Path, name: str, parts: dict[str, object], size: str = ""):
    """A plain 3MF: one object per colour, each with its colour, already in
    place. The same bytes every run: fixed ids, no dates. `size` (as \"2.8in\")
    goes into the title and the ids of a board other than the 2.4\"."""
    import uuid
    import zipfile
    from build123d import Color, Mesher, Unit
    mesher = Mesher(unit=Unit.MM)
    for colour, solid in parts.items():
        solid.label = colour
        solid.color = Color(*PALETTE.get(colour, PALETTE["grey"])[0])
        mesher.add_shape(solid, linear_deflection=0.02, angular_deflection=0.2, part_number=colour)
    mesher.add_meta_data("", "Title", f"Glance {name}" + (f" ({size})" if size else ""), "xs:string", True)
    mesher.add_meta_data("", "LicenseTerms", "CC BY-NC 4.0, https://creativecommons.org/licenses/by-nc/4.0/", "xs:string", True)
    mesher.write(str(path))
    with zipfile.ZipFile(path) as z:
        files = {i.filename: z.read(i.filename) for i in z.infolist()}
    model = files["3D/3dmodel.model"].decode()
    count = iter(range(10 ** 6))
    space = f"glance/{size}/{name}" if size else f"glance/{name}"
    model = re.sub(r'UUID="[0-9a-f-]+"', lambda m: f'UUID="{uuid.uuid5(uuid.NAMESPACE_URL, f"{space}/{next(count)}")}"', model)
    model = re.sub(r'<base name="[^"]*"', lambda m, c=iter(parts): f'<base name="{next(c)}"', model)
    files["3D/3dmodel.model"] = model.encode()
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for filename in sorted(files):
            z.writestr(zipfile.ZipInfo(filename, (1980, 1, 1, 0, 0, 0)), files[filename], zipfile.ZIP_DEFLATED)


def write(out: Path, name: str, parts: dict[str, object], quiet: bool = False, size: str = ""):
    """One STEP with every colour as its own solid, an STL per colour, and
    a 3MF with every colour as its own object."""
    out.mkdir(parents=True, exist_ok=True)
    solids = list(parts.values())
    for (colour, solid) in parts.items():
        solid.label = colour
        export_stl(solid, str(out / f"{name}.{colour}.stl"), tolerance=0.02, angular_tolerance=0.2)
    step = out / f"{name}.step"
    export_step(Compound(children=solids, label=name), str(step))
    # No date, author or machine in a file that goes into a public repository.
    text = step.read_text()
    # (The writer wraps this line where it likes, so replace the whole statement.)
    header = f"FILE_NAME('{name}','{STEP_TIME}',('Author'),('Open CASCADE'),'Open CASCADE STEP processor','build123d','Unknown');"
    text, n = re.subn(r"FILE_NAME\(.*?\);", lambda m: header, text, count=1, flags=re.S)
    if n != 1 or STEP_TIME not in text[:600]:
        raise RuntimeError(f"{step.name}: could not fix the STEP header")
    step.write_text(text)
    write_3mf(out / f"{name}.3mf", name, parts, size)
    box = Compound(children=solids).bounding_box()
    if not quiet:
        print(f"  {name:22s} {box.size.X:6.1f} x {box.size.Y:5.1f} x {box.size.Z:5.1f} mm   {', '.join(parts)}")


# ---- A case, as the build, check and picture tools see it -------------------------

@dataclass
class Part:
    """One printed part. `solids` are in the assembled position, by colour,
    the first being the body. `lay` turns the part to how it prints."""
    name: str
    solids: dict
    lay: object = None                        # callable(solid) -> solid in print orientation (before dropping to z = 0)
    at: tuple = ()                            # extra placements of the same part in the assembly (Locations); () = as drawn
    note: str = ""
    thin_ok: tuple = ()                       # (z0, z1) slabs in print coordinates where thin features are wanted (graphics)
    explode: tuple = (0.0, 0.0, 0.0)          # where it moves to in the exploded picture
    assembled: bool = True                    # takes part in the overlap checks (False: a variant or a test piece)
    count: int = 1                            # how many a build needs

    @property
    def body(self):
        return next(iter(self.solids.values()))

    def printed(self):
        """Every colour in print orientation, lowest point at z = 0."""
        lay = self.lay or (lambda s: s)
        turned = {c: lay(s) for c, s in self.solids.items()}
        z = min(s.bounding_box().min.Z for s in turned.values())
        return {c: Pos(0, 0, -z) * s for c, s in turned.items()}


@dataclass
class Case:
    name: str
    title: str
    seat: Seat
    parts: list
    boards: list = field(default_factory=lambda: [Location()])      # where boards sit in the assembly
    holds: list = field(default_factory=list)                        # (moving part, held-by part, direction) latch tests
    extra_checks: object = None                                      # callable() -> [(name, ok, detail)]
    views: dict = field(default_factory=dict)                        # name -> scene description for the pictures
    facts: dict = field(default_factory=dict)
    plugs: list | None = None                                        # (board index, length) that take a straight USB plug; None: all, 24 mm
    button_access_off: tuple = ()                                    # parts that come off before BOOT and RST can be reached

    def part(self, name: str) -> Part:
        return next(p for p in self.parts if p.name == name)


# ---- Placing things: 4x4 matrices shared by the checks and the pictures -------------

def matrix(columns=((1, 0, 0), (0, 1, 0), (0, 0, 1)), origin=(0, 0, 0)):
    """A 4x4 as nested lists: where the frame's X, Y and Z axes point, and its origin."""
    x, y, z = columns
    return [[x[0], y[0], z[0], origin[0]], [x[1], y[1], z[1], origin[1]], [x[2], y[2], z[2], origin[2]], [0, 0, 0, 1]]


def mat_mul(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(4)) for j in range(4)] for i in range(4)]


def mat_inv(m):
    """Inverse of a rigid 4x4."""
    r = [[m[j][i] for j in range(3)] for i in range(3)]
    t = [-sum(r[i][k] * m[k][3] for k in range(3)) for i in range(3)]
    return [r[0] + [t[0]], r[1] + [t[1]], r[2] + [t[2]], [0, 0, 0, 1]]


def mat_move(x=0.0, y=0.0, z=0.0):
    return matrix(origin=(x, y, z))


def mat_point(m, p):
    return tuple(sum(m[i][k] * p[k] for k in range(3)) + m[i][3] for i in range(3))


def standing(lean: float = 0.0, origin=(0.0, 0.0, 0.0), yaw: float = 0.0):
    """Case frame to scene (Z up, the viewer on +Y): the case stands on its
    bottom edge, leaning back by `lean` degrees, turned by `yaw` about the
    vertical. Case X ends up towards scene -X, so text reads the right way
    from +Y."""
    t, w = math.radians(lean), math.radians(yaw)
    x = (-math.cos(w), -math.sin(w), 0)
    up = (math.sin(t) * math.sin(w), -math.sin(t) * math.cos(w), math.cos(t))
    front = (-math.cos(t) * math.sin(w), math.cos(t) * math.cos(w), math.sin(t))
    return matrix((x, up, front), origin)


def to_location(m):
    """A rigid 4x4 as a build123d Location."""
    from OCP.gp import gp_Trsf
    t = gp_Trsf()
    t.SetValues(m[0][0], m[0][1], m[0][2], m[0][3], m[1][0], m[1][1], m[1][2], m[1][3], m[2][0], m[2][1], m[2][2], m[2][3])
    return Location(t)


def camera(target, distance, azimuth, elevation, lens=70, zoom=1.0, aim=True):
    """A view's camera. `zoom` moves it back by that factor, and the target
    away from the scene's origin unless `aim` is False (a target worked out
    from the geometry is already where it should be): a larger board's case
    in the same frame."""
    if zoom != 1.0:
        target, distance = ([v * zoom for v in target] if aim else target), distance * zoom
    return {"target": list(target), "distance": distance, "azimuth": azimuth, "elevation": elevation, "lens": lens}


# Filament colours as the pictures show them: (r, g, b), roughness.
PALETTE = {
    "black": ((0.012, 0.013, 0.016), 0.55),
    "graphite": ((0.035, 0.038, 0.045), 0.55),
    "white": ((0.85, 0.85, 0.83), 0.5),
    "cyan": ((0.0, 0.62, 0.78), 0.45),
    "amber": ((0.95, 0.42, 0.02), 0.45),
    "orange": ((0.9, 0.22, 0.02), 0.5),
    "red": ((0.75, 0.03, 0.02), 0.5),
    "green": ((0.1, 0.75, 0.25), 0.45),
    "ivory": ((0.80, 0.74, 0.60), 0.6),
    "cream": ((0.86, 0.80, 0.66), 0.6),
    "brown": ((0.10, 0.055, 0.03), 0.55),
    "teal": ((0.02, 0.23, 0.25), 0.5),
    "wood": ((0.36, 0.17, 0.06), 0.65),
    "grey": ((0.32, 0.33, 0.34), 0.6),
    "clear": ((0.9, 0.95, 1.0), 0.35),
}
