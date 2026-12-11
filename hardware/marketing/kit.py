#!/usr/bin/env python3
"""The marketing kit for the printable cases: one command per case.

    hardware/marketing/kit all pod            # export, screens, render on BEAST, compose
    hardware/marketing/kit all                # every case that has a print/ folder, then the family
    hardware/marketing/kit render pod --preview 0.35 --only cover,front
    hardware/marketing/kit family

Steps (each can be run alone): export, screens, jobs, push, render, motion,
pull, compose. See README.md. Nothing here renders on this machine: Blender
runs on the render PC through the `beast` command, and this script only
prepares the jobs and puts the results together.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
CASES_DIR = REPO / "hardware" / "cases"
OUT = Path(os.environ.get("GLANCE_MARKETING_OUT", REPO.parent / "glance-marketing"))
WORK = OUT / ".work"
STAGE = WORK / "stage"                        # mirrored to the render PC
REMOTE = os.environ.get("GLANCE_MARKETING_REMOTE", "C:/beast/jobs/glance-marketing")
BLENDER = os.environ.get("GLANCE_MARKETING_BLENDER", r"C:\Program Files\Blender Foundation\Blender 5.2\blender.exe")
FAMILY = ("pod", "link", "terminal", "console", "radio")
MOCKUPS = REPO.parent / "glance-ui-mockups"

STILL = (2400, 1800)                          # 4:3, what both sites show covers and galleries in
TALL = (1800, 2400)                           # 3:4, MakerWorld's optional cover for the phone app
CLIP = (1280, 960)
FPS = 24


def run(cmd, **kw):
    print("$", cmd if isinstance(cmd, str) else " ".join(map(str, cmd)), flush=True)
    return subprocess.run(cmd, shell=isinstance(cmd, str), check=True, **kw)


# ---- Geometry helpers ------------------------------------------------------------

def stl_points(path: Path) -> np.ndarray:
    raw = path.read_bytes()
    n = int.from_bytes(raw[80:84], "little")
    tri = np.frombuffer(raw, dtype=np.dtype([("n", "<f4", 3), ("v", "<f4", (3, 3)), ("a", "<u2")]), count=n, offset=84)
    return tri["v"].reshape(-1, 3).astype(np.float64)


def T(v):
    m = np.eye(4)
    m[:3, 3] = v
    return m


def rot_z(deg):
    a = math.radians(deg)
    m = np.eye(4)
    m[0, 0], m[0, 1], m[1, 0], m[1, 1] = math.cos(a), -math.sin(a), math.sin(a), math.cos(a)
    return m


def apply(m, pts):
    return pts @ np.asarray(m)[:3, :3].T + np.asarray(m)[:3, 3]


class Case:
    """A case as exported by export_case.py."""

    def __init__(self, name):
        self.name = name
        self.dir = WORK / "scenes" / name
        self.scene = json.loads((self.dir / "scene.json").read_text())
        self.kit = json.loads((self.dir / "kit.json").read_text())
        self.title = self.kit["title"]
        self.base = self.scene.get("case_name", name)        # "pod" for "pod-2.8in": its CONFIG, texts and titles
        folder = self.scene.get("folder", "")
        self.print_dir = CASES_DIR / self.base / "print" / folder if folder else CASES_DIR / self.base / "print"
        self._pts = {}

    def points(self, part, colour):
        key = (part, colour)
        if key not in self._pts:
            self._pts[key] = stl_points(self.dir / f"{part}.{colour}.stl")
        return self._pts[key]

    def layout(self, view="hero", explode=None, hide=(), offset=None, only=None):
        """What stands where in a view, as explicit objects and boards (4x4 in mm)."""
        v = self.scene["views"][view]
        factor = v.get("explode", 0.0) if explode is None else explode
        base = np.eye(4) if offset is None else np.asarray(offset)
        boards = []
        for b in v.get("boards", []):
            boards.append({"at": (base @ np.asarray(b["at"])).tolist(), "screen": b.get("screen"), "flipped": b.get("flipped", False),
                           "glow": b.get("glow"), "src": np.asarray(b["at"])})
        objects = []
        for it in v["items"]:
            part = it["part"]
            if part in hide or (only and part not in only):
                continue
            m = np.asarray(it["at"], dtype=float)
            if "raw" in it:
                m = m @ np.asarray(it["raw"], dtype=float)
            info = self.kit["parts"][part]
            ex = np.asarray(info["explode"], dtype=float)
            axis = np.asarray(info["lay"])[2, :3]
            glow = None
            for b in boards:
                if np.allclose(b["src"], np.asarray(it["at"]), atol=1e-6):
                    glow = b["glow"]
            for colour in self.scene["parts"][part]["colours"]:
                objects.append({"stl": f"cases/{self.name}/{part}.{colour}.stl", "colour": colour, "part": part,
                                "at": (base @ m @ T(ex * factor)).tolist(), "base": (base @ m).tolist(),
                                "explode": ex.tolist(), "axis": axis.tolist(), "led": self.kit["seat"]["led"],
                                "glow": glow})
        for b in boards:
            del b["src"]
        return {"objects": objects, "boards": boards}

    def bounds(self, lay):
        lo, hi = np.full(3, 1e9), np.full(3, -1e9)
        for o in lay["objects"]:
            p = apply(o["at"], self.points(o["part"], o["colour"]))
            lo, hi = np.minimum(lo, p.min(0)), np.maximum(hi, p.max(0))
        return lo, hi


def corners(lo, hi):
    return np.array([[x, y, z] for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])])


def camera(lo, hi, az, el, lens=85, size=STILL, fit=0.8, fstop=None, focus=None, target=None, lift=0.0, shift=None):
    """A camera that frames a box: looks at its middle from (az, el), far
    enough that the box fills `fit` of the frame."""
    c = (lo + hi) / 2 if target is None else np.asarray(target, dtype=float)
    a, e = math.radians(az), math.radians(el)
    d = np.array([math.sin(a) * math.cos(e), math.cos(a) * math.cos(e), math.sin(e)])       # towards the camera
    right = np.cross([0, 0, 1], d)
    right /= np.linalg.norm(right)
    up = np.cross(d, right)
    th = (36 / 2) / lens                                      # the 36 mm of the sensor lie along the longer side
    tv = th * size[1] / size[0]
    if size[1] > size[0]:
        tv = (36 / 2) / lens
        th = tv * size[0] / size[1]
    dist = 0.0
    for p in corners(lo, hi):
        q = p - c
        need = q @ d + max(abs(q @ right) / (th * fit), abs(q @ up) / (tv * fit))
        dist = max(dist, need)
    cam = {"target": (c + np.array([0, 0, lift])).tolist(), "distance": float(dist), "azimuth": az, "elevation": el, "lens": lens}
    if fstop:
        cam["fstop"] = fstop
    if focus is not None:
        cam["focus"] = list(focus)
    if shift:
        cam["shift"] = shift
    return cam


# ---- Sets: a floor, lights and what is behind, per mood --------------------------
#
# Light directions are given relative to the camera's azimuth, as a
# photographer walks round with the camera: "az": -45 is 45 degrees to the
# camera's left. Distances are in units of the subject's radius.

POWER = float(os.environ.get("KIT_POWER", 0.006))        # watts per unit in the moods below


def lights(cam, r, spec):
    out = []
    for L in spec:
        d = dict(L)
        d["az"] = cam["azimuth"] + L["az"]
        d["dist"] = L["dist"] * r
        d["size"] = L["size"] * r
        if "size_y" in L:
            d["size_y"] = L["size_y"] * r
        d["power"] = L["power"] * POWER * (r / 60.0) ** 2    # tuned on the pod, whose radius is about 60 mm
        out.append(d)
    return out


CYAN = (0.10, 0.80, 1.00)
AMBER = (1.00, 0.45, 0.05)
MAGENTA = (1.00, 0.12, 0.55)
WARM = (1.00, 0.78, 0.58)
COOL = (0.62, 0.80, 1.00)

MOODS = {
    # Blue-black glass, one cyan edge: the app's own look.
    "instrument": {
        "floor": {"type": "gloss", "colour": (0.010, 0.013, 0.018), "rough": 0.10},
        "lights": [
            {"az": -62, "el": 60, "dist": 6.0, "size": 4.5, "power": 420, "colour": (1.0, 0.97, 0.94)},
            {"az": 150, "el": 30, "dist": 6.0, "size": 2.2, "size_y": 6.0, "power": 520, "colour": CYAN},
            {"az": 62, "el": 12, "dist": 7.0, "size": 4.0, "power": 60, "colour": COOL},
            {"az": -150, "el": 55, "dist": 6.5, "size": 3.0, "power": 240, "colour": (0.9, 0.95, 1.0)},
        ],
        "world": {"colour": (0.010, 0.014, 0.020), "strength": 1.0},
        "practicals": [
            {"at": (-520, -1400, 240), "r": 16, "colour": CYAN, "strength": 30},
            {"at": (-260, -1700, 420), "r": 12, "colour": MAGENTA, "strength": 24},
            {"at": (300, -1500, 320), "r": 14, "colour": CYAN, "strength": 26},
            {"at": (640, -1800, 200), "r": 12, "colour": (0.4, 0.5, 1.0), "strength": 26},
            {"at": (80, -2000, 520), "r": 10, "colour": AMBER, "strength": 22},
            {"at": (-760, -1900, 520), "r": 12, "colour": (0.4, 0.5, 1.0), "strength": 22},
        ],
        "backdrop": {"image": "plates/city.png", "dist": 900, "width": 1500, "strength": 1.4, "lift": -450},
        "accent": CYAN,
    },
    # Mission control: cold blue, ordered.
    "control": {
        "floor": {"type": "gloss", "colour": (0.012, 0.016, 0.022), "rough": 0.16},
        "lights": [
            {"az": -30, "el": 62, "dist": 6.0, "size": 6.0, "power": 520, "colour": (0.92, 0.96, 1.0)},
            {"az": 140, "el": 25, "dist": 6.0, "size": 2.0, "size_y": 7.0, "power": 420, "colour": (0.25, 0.6, 1.0)},
            {"az": -140, "el": 25, "dist": 6.0, "size": 2.0, "size_y": 7.0, "power": 300, "colour": CYAN},
            {"az": 60, "el": 15, "dist": 7.0, "size": 4.0, "power": 50, "colour": COOL},
        ],
        "world": {"colour": (0.008, 0.014, 0.024), "strength": 1.0},
        "practicals": [
            {"at": (x, -1600, 300 + 90 * (i % 2)), "strip": (90, 34), "colour": (AMBER if i == 4 else CYAN if i % 3 else (0.3, 0.5, 1.0)), "strength": 16}
            for i, x in enumerate(range(-900, 901, 225))
        ],
        "backdrop": {"image": "plates/link_wall.png", "dist": 900, "width": 1500, "strength": 1.5, "lift": -450},
        "accent": CYAN,
    },
    # After hours in the archive: warm lamp, phosphor.
    "archive": {
        "floor": {"type": "wood", "colour": (0.10, 0.045, 0.018), "rough": 0.32, "coat": 0.35},
        "lights": [
            {"az": -50, "el": 48, "dist": 6.0, "size": 4.5, "power": 520, "colour": (1.0, 0.86, 0.66)},
            {"az": 150, "el": 30, "dist": 6.0, "size": 2.5, "size_y": 6.0, "power": 380, "colour": (0.45, 0.65, 1.0)},
            {"az": 65, "el": 14, "dist": 7.0, "size": 4.0, "power": 70, "colour": (1.0, 0.8, 0.6)},
        ],
        "world": {"colour": (0.014, 0.012, 0.012), "strength": 1.0},
        "practicals": [
            {"at": (-560, -1500, 300), "r": 20, "colour": AMBER, "strength": 30},
            {"at": (420, -1700, 260), "r": 9, "colour": (0.2, 1.0, 0.4), "strength": 22},
            {"at": (520, -1700, 260), "r": 9, "colour": AMBER, "strength": 22},
            {"at": (-140, -1900, 480), "r": 10, "colour": (0.3, 0.45, 1.0), "strength": 20},
            {"at": (760, -1500, 520), "r": 16, "colour": AMBER, "strength": 24},
        ],
        "backdrop": {"image": "plates/terminal_archive.png", "dist": 900, "width": 1500, "strength": 1.6, "lift": -450},
        "accent": AMBER,
    },
    # A flight deck at dusk: burnt orange on blue-black, brushed metal underneath.
    "deck": {
        "floor": {"type": "gloss", "colour": (0.020, 0.018, 0.018), "rough": 0.24},
        "lights": [
            {"az": -40, "el": 55, "dist": 6.0, "size": 5.0, "power": 500, "colour": (1.0, 0.93, 0.86)},
            {"az": 155, "el": 22, "dist": 6.0, "size": 2.2, "size_y": 6.0, "power": 520, "colour": (1.0, 0.36, 0.08)},
            {"az": -120, "el": 30, "dist": 6.5, "size": 3.0, "power": 200, "colour": (0.4, 0.55, 1.0)},
            {"az": 60, "el": 14, "dist": 7.0, "size": 4.0, "power": 60, "colour": WARM},
        ],
        "world": {"colour": (0.016, 0.012, 0.016), "strength": 1.0},
        "practicals": [
            {"at": (x, -1700, 420), "strip": (260, 26), "colour": (1.0, 0.3, 0.06), "strength": 18} for x in (-700, -300, 100, 500, 900)
        ] + [{"at": (-420, -1500, 160), "r": 10, "colour": CYAN, "strength": 22}, {"at": (360, -1500, 150), "r": 10, "colour": AMBER, "strength": 22}],
        "backdrop": {"image": "plates/console_deck.png", "dist": 900, "width": 1500, "strength": 1.5, "lift": -450},
        "accent": (1.0, 0.45, 0.1),
    },
    # A listening room: tungsten and teal, on walnut.
    "lounge": {
        "floor": {"type": "wood", "colour": (0.16, 0.07, 0.025), "rough": 0.30, "coat": 0.3},
        "lights": [
            {"az": -48, "el": 46, "dist": 6.0, "size": 4.5, "power": 540, "colour": (1.0, 0.82, 0.60)},
            {"az": 150, "el": 28, "dist": 6.0, "size": 2.4, "size_y": 6.0, "power": 420, "colour": (0.10, 0.85, 0.80)},
            {"az": 65, "el": 14, "dist": 7.0, "size": 4.0, "power": 80, "colour": (1.0, 0.8, 0.6)},
        ],
        "world": {"colour": (0.016, 0.013, 0.011), "strength": 1.0},
        "practicals": [
            {"at": (-600, -1500, 300), "r": 26, "colour": (1.0, 0.5, 0.12), "strength": 26},
            {"at": (560, -1700, 420), "r": 22, "colour": (0.1, 0.9, 0.8), "strength": 22},
            {"at": (200, -1900, 240), "r": 9, "colour": (1.0, 0.4, 0.1), "strength": 22},
            {"at": (-200, -1900, 520), "r": 9, "colour": (0.1, 0.9, 0.8), "strength": 20},
        ],
        "backdrop": {"image": "plates/radio_room.png", "dist": 900, "width": 1500, "strength": 1.6, "lift": -450},
        "accent": (1.0, 0.55, 0.15),
    },
    # Plain studio for the pictures that explain: even, neutral, no backdrop.
    "bench": {
        "floor": {"type": "gloss", "colour": (0.014, 0.016, 0.020), "rough": 0.26},
        "lights": [
            {"az": -50, "el": 58, "dist": 6.0, "size": 5.0, "power": 520, "colour": (1.0, 0.98, 0.96)},
            {"az": 55, "el": 35, "dist": 6.5, "size": 4.0, "power": 170, "colour": (0.85, 0.92, 1.0)},
            {"az": 165, "el": 28, "dist": 6.0, "size": 2.0, "size_y": 6.0, "power": 150, "colour": (0.55, 0.85, 1.0)},
        ],
        "world": {"colour": (0.012, 0.014, 0.018), "strength": 1.0},
        "accent": CYAN,
    },
}


def make_set(mood, cam, r, backdrop="plate", accent=None, dim=1.0):
    """`backdrop`: "plate" (painted picture), "lamps" (only the small lamps, no generated picture) or None."""
    m = copy.deepcopy(MOODS[mood])
    s = {"floor": m["floor"], "lights": lights(cam, r, m["lights"]), "world": m["world"]}
    scale = max(r / 60.0, 0.6)
    if backdrop in ("plate", "lamps") and m.get("practicals"):
        # Behind the subject as the camera sees it.
        a = math.radians(cam["azimuth"])
        out = []
        for p in m["practicals"]:
            x, y, z = p["at"]
            q = dict(p)
            # y is "behind": rotate so -Y means away from the camera.
            q["at"] = [(x * math.cos(a) + y * math.sin(a)) * scale, (-x * math.sin(a) + y * math.cos(a)) * scale, z * scale]
            if "r" in q:
                q["r"] = q["r"] * scale
            if "strip" in q:
                q["strip"] = [q["strip"][0] * scale, q["strip"][1] * scale]
            out.append(q)
        s["practicals"] = out if backdrop == "lamps" else out[:2]
    if backdrop == "plate" and m.get("backdrop"):
        b = dict(m["backdrop"])
        for k in ("dist", "width", "lift"):
            b[k] = b[k] * scale
        s["backdrop"] = b
    for L in s["lights"]:
        L["power"] *= dim
    return s


# ---- Cases: what each one is, and its look --------------------------------------

def swap(**kw):
    return kw


CONFIG = {
    "pod": {
        "mood": "instrument", "glow": CYAN,
        "screens": {"cover": "clock", "hero": "pulse", "front": "focus-running", "back": "clock", "desk": "deck",
                    "exploded": "clock", "tall": "clock-orbital"},
        "extras": [("duo", "Two in the wide dock", "The right pod stands upside down, so both cables leave outwards", ["deck", "pulse"])],
        "stand": ("Dock", "Stand the pod in its dock."),
        "playlist": ["clock", "pulse", "deck", "focus-running"],
        "variants": [
            ("Stealth", "black, cyan, white, amber", {}, CYAN),
            ("Arctic", "white, cyan, black, amber", {"black": "white", "white": "black"}, CYAN),
            ("Signal", "orange, black, white", {"black": "orange", "cyan": "black", "amber": "white"}, AMBER),
            ("Graphite", "grey, amber, white", {"black": "grey", "cyan": "amber", "amber": "white"}, AMBER),
        ],
    },
    "link": {
        "mood": "control", "glow": CYAN,
        "screens": {"cover": "wall", "hero": "wall", "front": "wall", "back": "clock", "desk": "wall", "exploded": "clock", "tall": "wall"},
        "playlist": ["clock", "pulse", "matrix", "deck"],
        "back_az": 152,
        "extras": [("grid-2x2", "Four on a wall", "Keys join links top to bottom as well; one screw per link", ["clock", "pulse", "deck", "matrix"])],
        "stand": ("Keys and feet", "Key the links together from behind, then slide in the feet."),
        "variants": [
            ("Night", "black, cyan, white", {}, CYAN),
            ("Paper", "white, cyan, black", {"black": "white", "white": "black"}, CYAN),
            ("Amber", "black, amber, white", {"cyan": "amber"}, AMBER),
            ("Slate", "grey, green, white", {"black": "grey", "cyan": "green"}, (0.2, 1.0, 0.4)),
        ],
    },
    "terminal": {
        "mood": "archive", "glow": AMBER,
        "screens": {"cover": "pulse", "hero": "agent-canvas", "front": "clock", "back": "clock", "desk": "agent-canvas",
                    "exploded": "clock", "tall": "pulse"},
        "playlist": ["pulse", "matrix", "agent-canvas", "life"],
        "back_az": 152, "bench": -1.0,
        "extras": [("side", "Side", "54 mm deep, leaning back 8 degrees on its foot", ["clock"])],
        "stand": ("Foot", "Slide the head onto the foot's rail until it clicks."),
        "variants": [
            ("Ivory", "ivory and brown", {}, AMBER),
            ("Graphite", "graphite and black", {"ivory": "graphite", "brown": "black", "cream": "graphite"}, (0.2, 1.0, 0.4)),
            ("Paper", "white and grey", {"ivory": "white", "brown": "grey"}, CYAN),
            ("Signal", "orange and black", {"ivory": "orange", "brown": "black"}, AMBER),
        ],
    },
    "console": {
        "mood": "deck", "glow": AMBER,
        "screens": {"cover": "deck", "hero": "deck-custom", "front": "deck", "back": "clock", "desk": "deck-custom", "exploded": "deck", "tall": "deck"},
        "playlist": ["deck", "deck-custom", "deck-system", "clock"],
        "back_az": 152,
        "extras": [("side", "Side", "The panel lies back at 28 degrees between two cheeks", ["deck"])],
        "stand": ("Cheeks", "Push a cheek onto each side from below."),
        "variants": [
            ("Studio", "black with wood-fill cheeks", {}, AMBER),
            ("Graphite", "grey with black cheeks", {"black": "grey", "wood": "black"}, CYAN),
            ("Paper", "white with wood-fill cheeks", {"black": "white", "white": "black"}, AMBER),
            ("Signal", "black with orange cheeks", {"wood": "orange"}, AMBER),
        ],
    },
    "radio": {
        "mood": "lounge", "glow": (1.0, 0.5, 0.1), "bench": -0.8,
        "cable_back": (-61.4, -24.2, -25.0),                  # the notch in the back, under the grille side (radio.py)
        # The plug is inside this case: the cable goes in before the back does.
        "step_text": {"back": "USB-C cable in and down to the notch, then press the back on."},
        "power": ("Power", "Other end into a USB supply, and the board shows its first page."),
        "extras": [("inside", "Inside, back off", "A pocket for a speaker behind the grille; the cover holds the board", ["clock"])],
        "screens": {"cover": "playing-ambient", "hero": "playing-ambient", "front": "playing-ambient", "back": "clock", "desk": "playing-ambient", "exploded": "clock", "tall": "playing-ambient"},
        "playlist": ["playing-ambient", "clock-orbital", "playing-ambient", "pulse"],
        "variants": [
            ("Teal", "teal, cream, red", {}, (1.0, 0.5, 0.1)),
            ("Cream", "cream, teal, red", {"teal": "cream", "cream": "teal"}, (1.0, 0.5, 0.1)),
            ("Tomato", "red, cream, black", {"teal": "red", "red": "black"}, AMBER),
            ("Graphite", "graphite, amber, white", {"teal": "graphite", "cream": "amber", "red": "white"}, AMBER),
        ],
    },
}


def palette(case: Case, overrides=None):
    pal = copy.deepcopy(case.scene["palette"])
    for k, v in (overrides or {}).items():
        pal[k] = copy.deepcopy(case.scene["palette"][v])
    return pal


def screen_file(page):
    return f"screens/{page}.png"


def finish(case, lay, cfg, screens, lit=True, glow=None):
    """Turn a layout into the job's objects and boards."""
    glow = glow or cfg["glow"]
    objs = []
    for o in lay["objects"]:
        d = {k: o[k] for k in ("stl", "colour", "at", "axis", "part")}
        if o["colour"] == "clear":
            d["glow"] = list(o["glow"] or glow)
            d["led"] = o["led"]
            d["lit"] = lit
        objs.append(d)
    boards = []
    for i, b in enumerate(lay["boards"]):
        s = screens[i % len(screens)] if isinstance(screens, list) else screens
        boards.append({"at": b["at"], "screen": s if isinstance(s, dict) else screen_file(s), "flipped": b["flipped"], "lit": lit,
                       "strength": 2.2})
    return objs, boards


def radius(lo, hi):
    return float(np.linalg.norm(hi - lo) / 2)


def shot(case, name, lay, cam, mood, screens, cfg, size=STILL, samples=320, backdrop="plate", pal=None, glow=None,
         lit=True, extra=None, dim=1.0, anchors=None, folder="stills"):
    lo, hi = case.bounds(lay)
    objs, boards = finish(case, lay, cfg, screens, lit=lit, glow=glow)
    s = {"name": name, "out": f"out/{case.name}/{folder}/{name}.png", "size": list(size), "samples": samples,
         "camera": cam, "set": make_set(mood, cam, radius(lo, hi), backdrop=backdrop, dim=dim),
         "palette": pal or palette(case), "board": board_spec(case), "objects": objs, "boards": boards}
    if anchors:
        s["anchors"] = anchors
    if extra:
        s.update(extra)
    return s


def board_spec(case):
    b = dict(case.scene["board"])
    b["led"] = case.kit["seat"]["led"][:2]
    b["hole_pitch"] = case.kit["seat"]["holes"]
    return b


def world_point(lay, case_point, board=0):
    """A point given in the seat's frame, in the scene."""
    m = np.asarray(lay["boards"][board]["at"])
    return apply(m, np.asarray([case_point], dtype=float))[0].tolist()


def case_shots(case: Case):
    """Every still of one case."""
    cfg = CONFIG[case.base]
    mood = cfg["mood"]
    scr = cfg["screens"]
    hero = case.layout("hero")
    lo, hi = case.bounds(hero)
    seat = case.kit["seat"]
    focus = world_point(hero, (seat["screen_x"], 0, 0))
    height = float(hi[2] - lo[2])
    shots = []

    def S(*a, **k):
        shots.append(shot(case, *a, cfg=cfg, **k))

    n_boards = len(hero["boards"])
    bench = cfg.get("bench", 0.0)                             # light cases need less exposure on the bench

    def pages(key):
        p = scr[key]
        if p == "wall":
            return [f"wall-{i}" for i in range(n_boards)]
        return p

    # Cover: low and close, with room above the product for what is behind
    # it. One per site: with the painted plate (Printables) and with lamps
    # only (MakerWorld does not take generated pictures as model images).
    wide = float(np.linalg.norm((hi - lo)[:2])) > 2.4 * height
    cov = camera(lo, hi, 30, 9, lens=85, fit=0.86 if wide else 0.70, fstop=5.6, focus=focus, lift=0.22 * height,
                 shift=(-0.03, -0.05) if wide else (-0.08, -0.04))
    S("cover", hero, cov, mood, pages("cover"), samples=400)
    # The two MakerWorld covers also say where the case's box lands in the
    # frame: the photo-cover guide is drawn from that.
    box = {f"c{i}": p.tolist() for i, p in enumerate(corners(lo, hi))}
    box["screen"] = focus
    S("cover-lamps", hero, cov, mood, pages("cover"), samples=400, backdrop="lamps", anchors=box)
    tall = camera(lo, hi, 24, 11, lens=85, size=TALL, fit=0.84, fstop=5.6, focus=focus, lift=0.3 * height,
                  shift=(0.0, -0.09))                        # the print sits above the title
    S("cover-tall", hero, tall, mood, pages("tall"), size=TALL, samples=400, backdrop="lamps", anchors=box)
    # Gallery.
    hcam = camera(lo, hi, -34, 22, lens=70, fit=0.76, fstop=8, focus=focus)
    S("hero", hero, hcam, mood, pages("hero"), backdrop="lamps")
    S("hero-plate", hero, camera(lo, hi, -34, 12, lens=70, fit=0.72, fstop=8, focus=focus, lift=0.2 * height), mood, pages("hero"))
    front_view = "front" if "front" in case.scene["views"] else "hero"
    fl = case.layout(front_view)
    flo, fhi = case.bounds(fl)
    if front_view != "hero" and flo[2] > 0.05:                # drawn in mid-air by the case scripts: put it down
        fl = case.layout(front_view, offset=T([0, 0, -flo[2]]))
        flo, fhi = case.bounds(fl)
    front_el = max(3.0, float(case.scene["views"][front_view].get("camera", {}).get("elevation", 3)))
    S("front", fl, camera(flo, fhi, 0, front_el, lens=120, fit=0.72, fstop=11), "bench", pages("front"), backdrop=None)
    # The back: the case as it stands in the front view, walked round.
    back_focus = world_point(fl, (0, 0, seat["z_cover_out"]))
    S("back", fl, camera(flo, fhi, cfg.get("back_az", 208), 16, lens=85, fit=0.70, fstop=8, focus=back_focus), "bench", pages("back"), backdrop=None,
      anchors=back_anchors(case, fl), extra={"exposure": 1.3 + bench})
    for view, _title, _sub, scr_pages in cfg.get("extras", []):
        if view not in case.scene["views"]:
            continue
        vl = case.layout(view)
        vlo, vhi = case.bounds(vl)
        vc = case.scene["views"][view].get("camera", {})
        on_wall = vlo[2] > 20
        inside = view in ("inside", "side")
        cam = camera(vlo, vhi, vc.get("azimuth", 28), max(4, vc.get("elevation", 18)), lens=85, fit=0.66 if on_wall else 0.72,
                     fstop=22 if inside else 8, focus=None if inside else world_point(vl, (seat["screen_x"], 0, 0)))
        extra = {"exposure": (1.0 + bench) if view == "inside" else 0.0}
        if on_wall:                                           # a wall right behind the links
            extra["props"] = [{"type": "slab", "size": [2400, 6, 1400], "at": [float((vlo[0] + vhi[0]) / 2), float(vlo[1]) - 3.2, 0],
                               "colour": [0.035, 0.04, 0.048], "rough": 0.55, "bevel": 0.0}]
        S(f"extra-{view}", vl, cam, "bench" if inside else mood, scr_pages, backdrop=None if (inside or on_wall) else "lamps",
          extra=extra)
    ex_view = "exploded" if "exploded" in case.scene["views"] else "hero"
    ex = case.layout(ex_view, explode=None if ex_view == "exploded" else 1.0)
    elo, ehi = case.bounds(ex)
    S("exploded", ex, camera(elo, ehi, 52, 16, lens=85, fit=0.70, fstop=11), "bench", pages("exploded"), backdrop=None,
      lit=False, anchors=exploded_anchors(case, ex), extra={"exposure": 0.6 + bench})
    # Colour variants: one camera, four filament sets.
    vcam = camera(lo, hi, 30, 20, lens=85, size=(1200, 900), fit=0.74, fstop=8, focus=focus)
    for i, (label, _, over, glow) in enumerate(cfg["variants"]):
        S(f"variant-{i + 1}", hero, vcam, mood, pages("hero"), size=(1200, 900), samples=256, backdrop="lamps",
          pal=palette(case, over), glow=glow)
    shots.append(plate_shot(case))
    shots.append(desk_shot(case, hero, lo, hi, pages("desk")))
    shots.append(desk_shot(case, hero, lo, hi, pages("desk"), painted=False))
    shots.extend(feature_shots(case, hero, fl, pages("hero"), pages("back")))
    shots.extend(step_shots(case))
    # For the family comparison: every case from the same place, no floor.
    line = camera(lo, hi, 28, 18, lens=85, size=(1200, 1200), fit=0.8)
    shots.append(shot(case, "lineup", hero, line, "bench", pages("hero"), cfg, size=(1200, 1200), samples=256, backdrop=None,
                      extra={"transparent": True, "bloom": {"strength": 0.0}}))
    shots[-1]["set"].pop("floor")
    return shots


SIZE_SHOTS = ("hero", "back", "front")              # what a listing shows of a case's other size


def size_shots(case: Case):
    """The few stills a listing shows of a case's 2.8" version (`kit 2.8in <case>`):
    in its stand, from behind with the LED lit, and straight on. The same mood,
    lamps (no generated backdrop) and cameras as the case's own set."""
    cfg = CONFIG[case.base]
    mood, scr = cfg["mood"], cfg["screens"]
    hero = case.layout("hero")
    lo, hi = case.bounds(hero)
    seat = case.kit["seat"]
    focus = world_point(hero, (seat["screen_x"], 0, 0))
    height = float(hi[2] - lo[2])
    n_boards = len(hero["boards"])
    shots = []

    def S(*a, **k):
        shots.append(shot(case, *a, cfg=cfg, **k))

    def pages(key):
        return [f"wall-{i}" for i in range(n_boards)] if scr[key] == "wall" else scr[key]

    # In its stand, low from the right as on the cover, with plain lamps behind.
    S("hero", hero, camera(lo, hi, 30, 10, lens=85, fit=0.70, fstop=5.6, focus=focus, lift=0.12 * height), mood,
      pages("cover"), samples=400, backdrop="lamps")
    front_view = "front" if "front" in case.scene["views"] else "hero"
    fl = case.layout(front_view)
    flo, fhi = case.bounds(fl)
    if front_view != "hero" and flo[2] > 0.05:
        fl = case.layout(front_view, offset=T([0, 0, -flo[2]]))
        flo, fhi = case.bounds(fl)
    front_el = max(3.0, float(case.scene["views"][front_view].get("camera", {}).get("elevation", 3)))
    S("front", fl, camera(flo, fhi, 0, front_el, lens=120, fit=0.72, fstop=11), "bench", pages("front"), backdrop=None)
    # From behind in the case's own mood, so the LED that lights the clear part reads.
    back_focus = world_point(fl, (0, 0, seat["z_cover_out"]))
    S("back", fl, camera(flo, fhi, cfg.get("back_az", 208), 16, lens=85, fit=0.70, fstop=8, focus=back_focus), mood,
      pages("back"), backdrop="lamps", anchors=back_anchors(case, fl), extra={"exposure": 1.1})
    return shots


def cmd_size(case_name, board="2432s028", preview=None, only=None, force=False):
    """`kit 2.8in <case>`: export the case for the 2.8" board, render SIZE_SHOTS on the
    render PC, pull them, and compose them into the case's MakerWorld folder."""
    run(["uv", "run", "--quiet", "--with", "build123d==0.14.0", "python", str(HERE / "export_case.py"), case_name,
         str(WORK / "scenes"), "--board", board], env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"), stderr=subprocess.DEVNULL)
    variant = f"{case_name}-2.8in"
    _DIGESTS.clear()
    stage_plates()
    shutil.copytree(HERE / "blender", STAGE / "blender", dirs_exist_ok=True)
    case = Case(variant)
    dst = STAGE / "cases" / variant
    dst.mkdir(parents=True, exist_ok=True)
    for f in case.dir.glob("*.stl"):
        shutil.copy(f, dst / f.name)
    write_job(f"{variant}.stills.json", size_shots(case))
    cmd_push()
    cmd_render(f"{variant}.stills", preview, only, force)
    cmd_pull(f"out/{variant}/preview" if preview else f"out/{variant}/stills", WORK / "pulled")
    if not preview:
        import compose
        compose.size_extras(case_name, variant)


def seat_bounds(case, lay):
    """The layout's bounding box in the first board's seat frame (X right, Y up, Z to the viewer)."""
    inv = np.linalg.inv(np.asarray(lay["boards"][0]["at"]))
    lo, hi = np.full(3, 1e9), np.full(3, -1e9)
    for o in lay["objects"]:
        p = apply(inv @ np.asarray(o["at"]), case.points(o["part"], o["colour"]))
        lo, hi = np.minimum(lo, p.min(0)), np.maximum(hi, p.max(0))
    return lo, hi


def back_anchors(case, lay):
    """Points a callout can lead to. Seat points are exact; "side-usb",
    "back-buttons", "back-led" and "top" push a seat point out to the case's own skin;
    "part:<name>" lets the render pick a visible spot on that part."""
    s = case.kit["seat"]
    lo, hi = seat_bounds(case, lay)
    pts = {"usb": world_point(lay, s["usb"]),
           "side-usb": world_point(lay, (lo[0], s["usb"][1], s["usb"][2])),
           "bay": world_point(lay, ((lo[0] + s["usb"][0]) / 2 - 1.0, 0, s["z_cover_out"])),
           "cover": world_point(lay, (0, 6, s["z_cover_out"])),
           "latch": world_point(lay, (-26.8, s["out"][1] / 2 - 2.4, s["z_cover_out"])),
           "top": world_point(lay, (0, hi[1], (lo[2] + hi[2]) / 2))}
    if s["buttons"]:
        bx = (s["buttons"][0][0] + s["buttons"][-1][0]) / 2
        pts["buttons"] = world_point(lay, (bx, s["buttons"][0][1], s["z_cover_out"]))
        pts["back-buttons"] = world_point(lay, (bx, s["buttons"][0][1], lo[2]))
    if s.get("led"):                                          # where the LED is, on the back's skin (a window for a light pipe)
        pts["back-led"] = world_point(lay, (s["led"][0], s["led"][1], lo[2]))
    cb = CONFIG[case.base].get("cable_back")
    if cb:                                                    # the cable's way out, on the back's skin
        pts["cable"] = world_point(lay, (cb[0], cb[1], lo[2]))
    for o in lay["objects"]:
        pts["part:" + o["part"]] = {"part": o["part"]}
    return pts


def exploded_anchors(case, lay):
    """Each part and each board by name: the render finds a point of it that
    the camera can see."""
    out = {o["part"]: {"part": o["part"]} for o in lay["objects"]}
    for i in range(len(lay["boards"])):
        out[f"board-{i}"] = {"part": f"board-{i}"}
    return out


# ---- The print plate --------------------------------------------------------------

PLATE = 256.0


def plate_parts(case):
    """What one build takes: every part marked `assembled`, times its count,
    laid out on a 256 mm plate. Returns [(part, x, y)] and the parts left off."""
    kit = case.kit
    want = []
    for name, info in kit["parts"].items():
        if not info["assembled"]:
            continue
        files = sorted(case.print_dir.glob(f"{name}.*.stl"))
        if not files:
            continue
        want += [(name, info["size"])] * info["count"]
    want.sort(key=lambda w: -w[1][1])
    gap, x, y, row_h, placed, left = 12.0, 0.0, 0.0, 0.0, [], []
    width = PLATE - 20
    for name, (sx, sy, _) in want:
        if x > 0 and x + sx > width:
            x, y, row_h = 0.0, y + row_h + gap, 0.0
        if y + sy > PLATE - 20:
            left.append(name)
            continue
        placed.append([name, x + sx / 2, y + sy / 2])
        x += sx + gap
        row_h = max(row_h, sy)
    # Centre the lot on the plate.
    x1 = max(p[1] + kit["parts"][p[0]]["size"][0] / 2 for p in placed)
    y1 = y + row_h
    for p in placed:
        p[1] += (PLATE - x1) / 2
        p[2] += (PLATE - y1) / 2
    return placed, left


def print_points(case, name):
    pts = [stl_points(f) for f in sorted(case.print_dir.glob(f"{name}.*.stl"))]
    return np.concatenate(pts)


def plate_shot(case):
    cfg = CONFIG[case.base]
    placed, left = plate_parts(case)
    objs = []
    for name, cx, cy in placed:
        p = print_points(case, name)
        c = (p.min(0) + p.max(0)) / 2
        m = T([cx - PLATE / 2 - c[0], cy - PLATE / 2 - c[1], 0.0])     # tall parts at the back, small ones in front
        for f in sorted(case.print_dir.glob(f"{name}.*.stl")):
            colour = f.name.split(".")[-2]
            d = {"stl": f"cases/{case.name}/print/{f.name}", "colour": colour, "at": m.tolist(), "axis": [0, 0, 1]}
            if colour == "clear":
                d.update({"lit": False, "glow": list(cfg["glow"]), "led": [0, 0, 0]})
            objs.append(d)
    xy = np.array([[cx - PLATE / 2, cy - PLATE / 2] for _, cx, cy in placed])
    half = np.array([[case.kit["parts"][n]["size"][0] / 2, case.kit["parts"][n]["size"][1] / 2] for n, _, _ in placed])
    top = max(case.kit["parts"][n]["size"][2] for n, _, _ in placed)
    lo = np.array([*(xy - half).min(0) - 14, 0.0])
    hi = np.array([*(xy + half).max(0) + 14, top])
    cam = camera(lo, hi, 18, 44, lens=70, fit=0.80, fstop=11)
    s = {"name": "plate", "out": f"out/{case.name}/stills/plate.png", "size": list(STILL), "samples": 320, "camera": cam,
         "set": make_set("bench", cam, 150.0, backdrop=None, dim=0.8), "palette": palette(case), "board": board_spec(case),
         "objects": objs, "boards": [], "bloom": {"strength": 0.0}, "exposure": 1.2 + cfg.get("bench", 0.0),
         "props": [{"type": "plate", "size": PLATE, "at": [0, 0, 0], "colour": [0.050, 0.040, 0.024]}],
         "note": {"placed": [p[0] for p in placed], "left": left}}
    s["set"]["floor"] = {"type": "gloss", "colour": (0.012, 0.013, 0.016), "rough": 0.3, "z": -3.0}
    return s


# ---- On a desk --------------------------------------------------------------------

def desk_shot(case, hero, lo, hi, pages, painted=True):
    """The case beside a keyboard: 19.05 mm keys give the scale."""
    cfg = CONFIG[case.base]
    seat = case.kit["seat"]
    focus = world_point(hero, (seat["screen_x"], 0, 0))
    w = float(hi[0] - lo[0])
    c = (lo + hi) / 2
    # Scene X runs to the viewer's left. The keyboard lies in front and to the right.
    box_lo = np.array([lo[0] - 95, lo[1], 0.0])
    box_hi = np.array([hi[0] + 25, hi[1], hi[2]])
    cam = camera(box_lo, box_hi, 20, 9, lens=50, fit=0.84, fstop=3.2, focus=focus, lift=0.5 * float(hi[2] - lo[2]))
    props = [
        {"type": "keyboard", "at": [lo[0] - 165, c[1] + 95, 0], "turn": -8, "accent": [x * 0.5 for x in MOODS[cfg["mood"]]["accent"]]},
        {"type": "mug", "at": [hi[0] + 30, c[1] - 190, 0], "turn": 200},
        {"type": "monitor", "at": [c[0] - 60, c[1] - 430, 0], "turn": 0, "image": "plates/app.png", "size": [560, 350], "lift": 70, "strength": 3.0},
        {"type": "slab", "size": [200, 150, 12], "at": [c[0] - 60, c[1] - 450, 0], "colour": [0.02, 0.02, 0.022], "metal": 0.8, "rough": 0.35},
        {"type": "cable", "points": cable_points(hero, seat, cfg.get("cable_back")), "r": 1.6},
    ]
    s = shot(case, "desk", hero, cam, cfg["mood"], pages, cfg, samples=400, backdrop="plate", extra={"props": props}, dim=0.8)
    s["set"]["floor"] = {"type": "mat", "colour": (0.016, 0.017, 0.020), "rough": 0.7}
    s["set"]["backdrop"] = {"image": "plates/desk_room.png", "dist": 1300, "width": 2600, "strength": 1.3, "lift": -780}
    s["set"].pop("practicals", None)
    if not painted:                                           # for the site that takes no generated pictures
        s["name"], s["out"] = "desk-lamps", f"out/{case.name}/stills/desk-lamps.png"
        s["set"].pop("backdrop")
        s["set"]["practicals"] = make_set(cfg["mood"], cam, radius(lo, hi) * 1.6, backdrop="lamps")["practicals"]
    return s


def cable_points(lay, seat, back=None):
    """A cable from the first board's USB-C socket, down to the desk and away.

    `back` is for a case that leads the cable out through its back: the
    seat-frame point of that opening. The plug is then inside the case."""
    m = np.asarray(lay["boards"][0]["at"])
    usb = np.asarray(seat["usb"], dtype=float)
    out_dir = m[:3, :3] @ np.array([-1.0, 0, 0])              # the plug leaves along the board's -X
    if back is not None:
        b = np.asarray(back, dtype=float)
        rear = m[:3, :3] @ np.array([0, 0, -1.0])             # out of the back of the case
        inside = apply(m, np.array([[b[0], b[1] + 14, b[2] + 10], [b[0], b[1] + 3, b[2] + 4], b, [b[0], b[1] - 1.5, b[2] - 7]]))
        q = inside[-1] + rear * 16
        q[2] = 1.8
        pts = [*inside, q, q + rear * 22 + out_dir * 26, q + rear * 26 + out_dir * 90,
               q + out_dir * 150 + np.array([0, -200.0, 0]), q + out_dir * 240 + np.array([0, -520.0, 0])]
    else:
        p0 = apply(m, usb[None])[0]
        pts = [p0 + out_dir * 2, p0 + out_dir * 16, p0 + out_dir * 34 + np.array([0, 0, -6])]
        q = p0 + out_dir * 70
        q[2] = 1.8
        pts += [q, q + np.array([out_dir[0] * 50, -60, 0]), q + np.array([out_dir[0] * 40, -220, 0]), q + np.array([out_dir[0] * 120, -520, 0])]
    for p in pts:
        p[2] = max(p[2], 1.8)
    return [np.asarray(p).tolist() for p in pts]


# ---- Features: close-ups that the callouts are put on -----------------------------------

def feature_shots(case, hero, standing, pages, back_page):
    """The text is put on by compose.py; here only the camera and the
    points the hairlines lead to."""
    cfg = CONFIG[case.base]
    seat = case.kit["seat"]
    out = []
    # 1. The light bar and the printed graphics, close.
    bar = np.array(world_point(hero, (seat["bar"][0] - 8, seat["bar"][1] - 6, 0)))
    cam = camera(bar - 30, bar + 30, -34, 26, lens=100, fit=0.9, fstop=6.3, focus=world_point(hero, (seat["bar"][0], seat["bar"][1], 0)),
                 shift=(0.10, 0.0))
    out.append(shot(case, "feature-light", hero, cam, cfg["mood"], pages, cfg, samples=400, backdrop="lamps",
                    anchors={"bar": world_point(hero, (seat["bar"][0], seat["bar"][1] + 4, 0)),
                             "sensor": world_point(hero, (seat["sensor"][0], seat["sensor"][1], 0)),
                             "bezel": graphic_point(case, hero, (seat["bar"][0] - 10, seat["bar"][1] + 13))
                             or world_point(hero, (seat["screen_x"] + seat["window"][0] / 2 - 6, seat["window"][1] / 2, 0))}))
    # 3. The surface: what printed plastic looks like at arm's length.
    side_x, side_y, side_z = -seat["out"][0] / 2, -10.0, -6.0
    if case.name != "pod":
        side_x, side_y, side_z = side_point(case, hero)
    p2 = np.array(world_point(hero, (-seat["out"][0] / 2 + 14, -4, 0)))
    cam = camera(p2 - 24, p2 + 24, 36, 24, lens=100, fit=0.9, fstop=5.6, focus=p2.tolist(), shift=(-0.14, 0.0))
    out.append(shot(case, "feature-print", hero, cam, cfg["mood"], pages, cfg, samples=400, backdrop="lamps",
                    anchors={"face": world_point(hero, (-seat["out"][0] / 2 + 9, 8, 0)),
                             "edge": world_point(hero, (side_x, side_y, side_z))}))
    return out


def graphic_point(case, lay, target):
    """A point on a printed graphic (a second colour let into the front
    face) near `target`, which is (x, y) in the first board's seat frame.
    The middle of a face triangle of that inlay, so it lies on the colour."""
    front = roles(case)["front"]
    inv = np.linalg.inv(np.asarray(lay["boards"][0]["at"]))
    objs = [o for o in lay["objects"] if o["part"] == front]
    if not objs:
        return None
    body = max(objs, key=lambda o: float(np.ptp(case.points(o["part"], o["colour"]), axis=0).prod()))["colour"]
    tx, ty = target
    best = None
    for o in objs:
        if o["colour"] == body:
            continue
        t = apply(inv @ np.asarray(o["at"]), case.points(o["part"], o["colour"])).reshape(-1, 3, 3)
        face = t[(t[:, :, 2] > t[:, :, 2].max() - 0.05).all(1)]   # triangles in the face plane
        if not len(face):
            continue
        c = face.mean(1)
        near = (c[:, 0] > tx - 20) & (c[:, 0] < tx + 22) & (c[:, 1] > ty - 6) & (c[:, 1] < ty + 8)
        for pick in (c[near], c):
            if len(pick):
                d = np.hypot(pick[:, 0] - tx, pick[:, 1] - ty)
                i = int(d.argmin())
                if best is None or (pick is c, d[i]) < best[0]:
                    best = ((pick is c, float(d[i])), pick[i])
                break
    if best is None or best[0][1] > 40:
        return None
    return world_point(lay, tuple(float(v) for v in best[1]))


def side_point(case, lay):
    """A point on the case's left skin, in the first board's seat frame:
    where a ray coming in from the left, a little under the middle of the
    front part and halfway back in it, first meets plastic. Whatever part
    that is (a wall, a cheek), the hairline ends on it and not beside it."""
    front = roles(case)["front"]
    inv = np.linalg.inv(np.asarray(lay["boards"][0]["at"]))
    tris, best = [], None
    for o in lay["objects"]:
        p = apply(inv @ np.asarray(o["at"]), case.points(o["part"], o["colour"]))
        tris.append(p.reshape(-1, 3, 3))
        if o["part"] == front:
            c, size = (p.min(0) + p.max(0)) / 2, p.max(0) - p.min(0)
            key = (-round(float(size.prod())), float(np.linalg.norm(c[:2])))   # the body colour, of the nearest copy
            if best is None or key < best[0]:
                best = (key, p)
    lo, hi = best[1].min(0), best[1].max(0)
    t = np.concatenate(tris)
    a, b, c = t[:, 0], t[:, 1], t[:, 2]
    den = (b[:, 1] - a[:, 1]) * (c[:, 2] - a[:, 2]) - (c[:, 1] - a[:, 1]) * (b[:, 2] - a[:, 2])
    ok = np.abs(den) > 1e-9
    for y in (-10.0, -6.0, -14.0, -2.0):
        for z in ((lo[2] + hi[2]) / 2, lo[2] + 0.35 * (hi[2] - lo[2]), lo[2] + 0.65 * (hi[2] - lo[2])):
            with np.errstate(divide="ignore", invalid="ignore"):
                u = ((y - a[:, 1]) * (c[:, 2] - a[:, 2]) - (c[:, 1] - a[:, 1]) * (z - a[:, 2])) / den
                v = ((b[:, 1] - a[:, 1]) * (z - a[:, 2]) - (y - a[:, 1]) * (b[:, 2] - a[:, 2])) / den
                hit = ok & (u >= 0) & (v >= 0) & (u + v <= 1)
                x = (a[:, 0] + u * (b[:, 0] - a[:, 0]) + v * (c[:, 0] - a[:, 0]))[hit]
            x = x[x < 0]                                      # the left half only
            if len(x):
                return float(x.min()), float(y), float(z)
    return float(lo[0]), -10.0, float((lo[2] + hi[2]) / 2)


# ---- Assembly: the same stages for the stills and the clip -------------------------------
#
# Every case holds the board the same way, so they go together the same
# way. Phase A happens on the table: the front lies face down (as it came
# off the bed) and light bar, board and cover go in from above. Phase B is
# the case standing as in the hero picture, with what is left (a dock, a
# foot, cheeks) joining it.

def roles(case):
    kit = case.kit
    parts = [p for p, info in kit["parts"].items() if info["assembled"] and p in case.scene["parts"]]
    ex = {p: np.asarray(kit["parts"][p]["explode"], dtype=float) for p in parts}
    bars = [p for p in parts if "lightbar" in p]
    front = max((p for p in parts if p not in bars), key=lambda p: ex[p][2])
    backs = sorted([p for p in parts if ex[p][2] < 0 and abs(ex[p][0]) < 1 and abs(ex[p][1]) < 1], key=lambda p: -ex[p][2])
    rest = [p for p in parts if p not in bars + [front] + backs]
    return {"front": front, "bars": bars, "backs": backs, "rest": rest, "explode": ex}


LIFT = {"bar": 16.0, "board": 30.0, "back": 46.0}             # how far above its place a part waits, phase A


def table_layout(case, state):
    """Phase A. `state` maps "bar", "board" and each back part to 0 (seated) .. 1 (waiting above)."""
    kit, r = case.kit, roles(case)
    lay_m = np.asarray(kit["parts"][r["front"]]["lay"])        # front face down on the table
    objects = []

    def add(part, lift):
        info = kit["parts"][part]
        m = lay_m @ T([0, 0, -lift])                           # the case's -Z is up here
        for colour in case.scene["parts"][part]["colours"]:
            objects.append({"stl": f"cases/{case.name}/{part}.{colour}.stl", "colour": colour, "part": part, "at": m.tolist(),
                            "axis": np.asarray(info["lay"])[2, :3].tolist(), "led": kit["seat"]["led"], "glow": None})
    add(r["front"], 0.0)
    for b in r["bars"]:
        add(b, LIFT["bar"] * state.get("bar", 0.0))
    for i, b in enumerate(r["backs"]):
        f = state.get(b, 0.0)
        if f is not None:
            add(b, (LIFT["back"] + 14 * i) * f)
    board = {"at": (lay_m @ T([0, 0, -LIFT["board"] * state.get("board", 0.0)])).tolist(), "screen": None, "flipped": False, "glow": None}
    return {"objects": objects, "boards": [board]}


def stages(case):
    """[(phase, title, text, state)] from loose parts to a lit screen."""
    r = roles(case)
    out = []
    st = {"bar": 1.0, "board": 1.0, **{b: 1.0 for b in r["backs"]}}
    out.append(("A", "The parts", "Front face down, as it came off the bed.", dict(st)))
    st["bar"] = 0.0
    out.append(("A", "Light bar", "Drop the clear bar into its slot from the inside.", dict(st)))
    st["board"] = 0.0
    out.append(("A", "Board", "Lower the board onto the four pins, screen down.", dict(st)))
    for b in r["backs"]:
        st[b] = 0.0
        word = b.split("-", 1)[-1]
        text = CONFIG[case.base].get("step_text", {}).get(word, f"Press the {word} on until it clicks. No screws.")
        out.append(("A", word.capitalize(), text, dict(st)))
    if r["rest"]:
        title, text = CONFIG[case.base].get("stand", ("Stand", "Add the rest and stand it up."))
        out.append(("B", title, text, {"rest": 1.0}))
    title, text = CONFIG[case.base].get("power", ("Plug in", "USB-C in, and the board shows its first page."))
    out.append(("B", title, text, {"rest": 0.0, "lit": True}))
    return out


def stand_layout(case, f):
    """Phase B: the hero layout with what is left `f` of the way out.

    Which side moves follows from what stands on the desk. A part with no
    explode vector (the pod's dock) stays, and the closed case lifts out of
    it along its own face. Parts that stand on the desk and all leave the
    same way (the terminal's foot) stay as well, and the case moves the
    other way. Anything else (cheeks, keys, feet) moves by its own vector.
    If that takes something under the desk, the whole group is lifted."""
    r = roles(case)
    ex = r["explode"]
    lay = case.layout("hero", explode=0.0)
    unit = [r["front"], *r["bars"], *r["backs"]]
    static = [p for p in r["rest"] if not ex[p].any()]
    moving = [p for p in r["rest"] if ex[p].any()]
    by_part = {}
    for o in lay["objects"]:
        by_part.setdefault(o["part"], []).append(o)

    def rot(part, v):
        return np.asarray(by_part[part][0]["base"])[:3, :3] @ np.asarray(v, dtype=float)

    def on_desk(part):
        return min(apply(o["base"], case.points(o["part"], o["colour"]))[:, 2].min() for o in by_part[part]) < 1.0

    unit_move = np.zeros(3)                                   # in the scene's frame
    if static:
        unit_move = rot(r["front"], [0, 42.0, 0])
    elif moving and all(np.allclose(ex[p], ex[moving[0]]) for p in moving) and all(on_desk(p) for p in moving):
        unit_move = -rot(moving[0], ex[moving[0]])
        moving = []
    for o in lay["objects"]:
        if o["part"] in moving:
            o["at"] = (np.asarray(o["base"]) @ T(ex[o["part"]] * f)).tolist()
        elif o["part"] in unit:
            o["at"] = (T(unit_move * f) @ np.asarray(o["base"])).tolist()
    for b in lay["boards"]:
        b["at"] = (T(unit_move * f) @ np.asarray(b["at"])).tolist()
    low = min(apply(o["at"], case.points(o["part"], o["colour"]))[:, 2].min() for o in lay["objects"])
    if low < 0:
        up = T([0, 0, -low])
        for o in lay["objects"]:
            o["at"] = (up @ np.asarray(o["at"])).tolist()
        for b in lay["boards"]:
            b["at"] = (up @ np.asarray(b["at"])).tolist()
    return lay


def step_shots(case):
    cfg = CONFIG[case.base]
    out = []
    sts = stages(case)
    a_all = table_layout(case, sts[0][3])
    alo, ahi = case.bounds(a_all)
    ahi = ahi + np.array([0, 0, 4.0])
    cam_a = camera(alo, ahi, 32, 34, lens=85, size=(1600, 1200), fit=0.8, fstop=11)
    b_all = stand_layout(case, 1.0)
    blo, bhi = case.bounds(b_all)
    cam_b = camera(blo, bhi, 30, 20, lens=85, size=(1600, 1200), fit=0.78, fstop=11)
    for i, (phase, title, text, state) in enumerate(sts):
        lit = bool(state.get("lit"))
        if phase == "A":
            lay, cam, lo, hi = table_layout(case, state), cam_a, alo, ahi
        else:
            lay, cam, lo, hi = stand_layout(case, state["rest"]), cam_b, blo, bhi
        objs, boards = finish(case, lay, cfg, "clock", lit=lit)
        out.append({"name": f"step-{i + 1}", "out": f"out/{case.name}/stills/step-{i + 1}.png", "size": [1600, 1200], "samples": 256,
                    "camera": cam, "set": make_set("bench", cam, radius(lo, hi), backdrop=None), "palette": palette(case),
                    "board": board_spec(case), "objects": objs, "boards": boards, "bloom": {"strength": 0.25 if lit else 0.0},
                    "exposure": (0.0 if lit else 0.7) + (0.0 if phase == "B" and lit else cfg.get("bench", 0.0)),
                    "note": {"title": title, "text": text}})
        if lit:                                               # the last step: the cable is in
            out[-1]["props"] = [{"type": "cable", "points": cable_points(lay, case.kit["seat"], cfg.get("cable_back")), "r": 1.6}]
    return out


# ---- Motion --------------------------------------------------------------------------

def screens_sequence(case, name, frames):
    return {"dir": f"screens/seq/{case.name}-{name}", "count": frames}


TURN_FRAMES = 144


def motion_shots(case):
    cfg = CONFIG[case.base]
    hero = case.layout("hero")
    lo, hi = case.bounds(hero)
    c = (lo + hi) / 2
    out = []
    # Turntable: the product turns once on the spot, the screen plays its pages.
    n = TURN_FRAMES
    rr = float(np.linalg.norm((hi - lo)[:2]) / 2)            # frame the circle it sweeps
    tlo, thi = np.array([c[0] - rr, c[1] - rr, lo[2]]), np.array([c[0] + rr, c[1] + rr, hi[2]])
    cam = camera(tlo, thi, 0, 15, lens=85, size=CLIP, fit=0.84, fstop=8, lift=0.12 * float(hi[2] - lo[2]))
    s = shot(case, "turntable", hero, cam, cfg["mood"], screens_sequence(case, "turntable", n), cfg, size=CLIP, samples=72,
             backdrop="plate", folder="frames",
             extra={"anim": {"frames": n, "fps": FPS, "turntable": True, "pivot": [float(c[0]), float(c[1]), 0], "start": -30,
                             "preview_frames": [1, 36, 72, 108]}, "noise": 0.03})
    s["out"] = f"out/{case.name}/frames/turntable"
    out.append(s)
    # The same turn with lamps behind it and no painted plate: MakerWorld
    # takes no generated picture as a model image, moving or not.
    s = shot(case, "turntable-lamps", hero, cam, cfg["mood"], screens_sequence(case, "turntable", n), cfg, size=CLIP, samples=72,
             backdrop="lamps", folder="frames",
             extra={"anim": {"frames": n, "fps": FPS, "turntable": True, "pivot": [float(c[0]), float(c[1]), 0], "start": -30,
                             "preview_frames": [1, 36, 72, 108]}, "noise": 0.03})
    s["out"] = f"out/{case.name}/frames/turntable-lamps"
    out.append(s)

    # Assembly, phase A and phase B as two shots that are cut together.
    sts = stages(case)
    a = [s for s in sts if s[0] == "A"]
    hold, move = 8, 22
    na = 14 + (len(a) - 1) * (hold + move) + 14
    lay = table_layout(case, {k: 0.0 for k in a[0][3]})
    first = table_layout(case, a[0][3])
    alo, ahi = case.bounds(first)
    cam_a = camera(alo, ahi + np.array([0, 0, 4.0]), 32, 34, lens=85, size=CLIP, fit=0.8, fstop=11)
    objs, boards = finish(case, lay, cfg, "clock", lit=False)
    r = roles(case)

    def lift_of(part, state):
        if part in r["bars"]:
            return LIFT["bar"] * state.get("bar", 0.0)
        if part in r["backs"]:
            return (LIFT["back"] + 14 * r["backs"].index(part)) * state.get(part, 0.0)
        return 0.0

    def keys(fn):
        ks, f = [[1, [0, 0, -fn(a[0][3])]]], 14
        prev = fn(a[0][3])
        for st in a[1:]:
            cur = fn(st[3])
            ks += [[f + hold, [0, 0, -prev]], [f + hold + move, [0, 0, -cur]]]
            prev, f = cur, f + hold + move
        return ks
    for o, src in zip(objs, lay["objects"]):
        if src["part"] != r["front"]:
            o["keys"] = keys(lambda st, p=src["part"]: lift_of(p, st))
    for b in boards:
        b["keys"] = keys(lambda st: LIFT["board"] * st.get("board", 0.0))
    out.append({"name": "assembly-a", "out": f"out/{case.name}/frames/assembly-a", "size": list(CLIP), "samples": 72, "noise": 0.03,
                "camera": cam_a, "set": make_set("bench", cam_a, radius(alo, ahi), backdrop=None), "palette": palette(case),
                "board": board_spec(case), "objects": objs, "boards": boards, "bloom": {"strength": 0.0}, "exposure": 0.7 + cfg.get("bench", 0.0),
                "anim": {"frames": na, "fps": FPS, "preview_frames": [1, na // 2, na]}})

    # Phase B: the rest joins, then the screen comes on and the camera moves in.
    nb = 96
    lay = stand_layout(case, 0.0)
    far = stand_layout(case, 1.0)
    blo, bhi = case.bounds(far)
    cam0 = camera(blo, bhi, 30, 20, lens=85, size=CLIP, fit=0.78, fstop=11)
    hlo, hhi = case.bounds(lay)
    cam1 = camera(hlo, hhi, 24, 15, lens=85, size=CLIP, fit=0.74, fstop=8)
    objs, boards = finish(case, lay, cfg, screens_sequence(case, "assembly", nb), lit=True)
    for o, src, dst in zip(objs, lay["objects"], far["objects"]):
        delta = (np.linalg.inv(np.asarray(src["at"])) @ np.asarray(dst["at"]))[:3, 3]
        if np.abs(delta).max() > 1e-6:
            o["keys"] = [[1, delta.tolist()], [8, delta.tolist()], [34, [0, 0, 0]]]
        if o["colour"] == "clear":
            o["lit_keys"] = [[1, 0.0], [44, 0.0], [52, 1.0]]
    for b, src, dst in zip(boards, lay["boards"], far["boards"]):
        delta = (np.linalg.inv(np.asarray(src["at"])) @ np.asarray(dst["at"]))[:3, 3]
        if np.abs(delta).max() > 1e-6:
            b["keys"] = [[1, delta.tolist()], [8, delta.tolist()], [34, [0, 0, 0]]]
        b["lit_keys"] = [[1, 0.0], [44, 0.0], [50, 1.0]]
    out.append({"name": "assembly-b", "out": f"out/{case.name}/frames/assembly-b", "size": list(CLIP), "samples": 72, "noise": 0.03,
                "camera": cam0, "set": make_set(cfg["mood"], cam0, radius(blo, bhi), backdrop="lamps"), "palette": palette(case),
                "board": board_spec(case), "objects": objs, "boards": boards,
                "anim": {"frames": nb, "fps": FPS, "camera_keys": [[1, cam0], [40, cam0], [nb, cam1]], "preview_frames": [1, 30, nb]}})
    return out


# ---- Screens: real frames from the simulator ------------------------------------------

def sim_env():
    home = WORK / "simhome"
    home.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home / ".config"), XDG_CACHE_HOME=str(home / ".cache"),
               XDG_DATA_HOME=str(home / ".local/share"), GLANCE_CONTROL_CONFIG=str(home / "control.json"))
    return env


def sim():
    for kind in ("release", "debug"):
        p = REPO / "app" / ".build" / kind / "glance-sim"
        if p.exists():
            return p
    sys.exit("glance-sim is not built: run `swift build` in app/ first")


def upscale(src: Path, dst: Path, k=4, page=""):
    from PIL import Image
    im = Image.open(src).convert("RGB")
    if page.startswith("playing"):
        # The one retouch in the kit: the now-playing page names the music
        # player in its header (a product name). That label is painted over
        # with the header's own background, row by row.
        # The simulator's stills are 320 wide and its clip frames 640.
        s = im.width // 320
        strip = im.crop((244 * s, 4 * s, 245 * s, 16 * s)).resize((58 * s, 12 * s))
        im.paste(strip, (245 * s, 4 * s))
    im = im.resize((320 * k, 240 * k), Image.NEAREST)
    dst.parent.mkdir(parents=True, exist_ok=True)
    im.save(dst)


def cmd_screens(cases):
    """Still pages, the wall, and the page sequences for the clips. All from
    glance-sim with a temporary home: the app's real settings are never read."""
    from PIL import Image
    env = sim_env()
    raw = WORK / "sim"
    raw.mkdir(parents=True, exist_ok=True)
    pages = {"clock"}
    for c in cases:
        cfg = CONFIG[c]
        pages |= {p for p in cfg["screens"].values() if p != "wall"} | set(cfg["playlist"])
    for p in sorted(pages):
        if not (raw / f"{p}.png").exists():
            run([str(sim()), "render", p, "--out", str(raw), "--scale", "1"], env=env, stdout=subprocess.DEVNULL)
        upscale(raw / f"{p}.png", STAGE / "screens" / f"{p}.png", page=p)
    # The wall: one picture across three boards, cut the way the engine cuts it.
    wall = raw / "wall"
    wall.mkdir(exist_ok=True)
    if not (wall / "wall-clock.png").exists():
        run([str(sim()), "wall", "render", "wall-clock", "--bare", "--boards", "3", "--scale", "1", "--out", str(wall)], env=env,
            stdout=subprocess.DEVNULL)
    pic = Image.open(wall / "wall-clock.png").convert("RGB")
    margin = (pic.height - 240) // 2
    pitch = (pic.width - 2 * margin - 320) / 2
    for i in range(3):
        x = margin + round(i * pitch)
        part = pic.crop((x, margin, x + 320, margin + 240))
        part.resize((1280, 960), Image.NEAREST).save(STAGE / "screens" / f"wall-{i}.png")
    # Sequences: each page of the playlist for a share of the clip, at the simulator's 10 fps.
    for c in cases:
        cfg = CONFIG[c]
        for clip, frames in (("turntable", TURN_FRAMES),):
            dst = STAGE / "screens" / "seq" / f"{c}-{clip}"
            if dst.exists():
                continue
            dst.mkdir(parents=True)
            per = frames // len(cfg["playlist"])
            for k, page in enumerate(cfg["playlist"]):
                src = page_frames(page, per / FPS, env)
                for f in range(per):
                    i = min(int(f / FPS * 10), len(src) - 1)
                    upscale(src[i], dst / f"{k * per + f + 1:04d}.png", page=page)
        dst = STAGE / "screens" / "seq" / f"{c}-assembly"
        if not dst.exists():
            dst.mkdir(parents=True)
            src = page_frames(cfg["playlist"][0], 3.0, env)
            for f in range(96):
                upscale(src[min(int(f / FPS * 10) % len(src), len(src) - 1)], dst / f"{f + 1:04d}.png", page=cfg["playlist"][0])
    print("screens staged")


def page_frames(page, seconds, env):
    d = WORK / "sim" / "frames" / page
    if not d.exists() or not list(d.glob("*.png")):
        d.mkdir(parents=True, exist_ok=True)
        run([str(sim()), "frames", page, "--out", str(d), "--fps", "10", "--seconds", str(max(3, math.ceil(seconds)))], env=env,
            stdout=subprocess.DEVNULL)
    return sorted(d.glob("*.png"))


# ---- Staging and the render PC -------------------------------------------------------

def cmd_export(cases):
    for c in cases:
        run(["uv", "run", "--quiet", "--with", "build123d==0.14.0", "python", str(HERE / "export_case.py"), c, str(WORK / "scenes")],
            env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"), stderr=subprocess.DEVNULL)


def stage_plates():
    from PIL import Image, ImageFilter
    d = STAGE / "plates"
    d.mkdir(parents=True, exist_ok=True)
    art = OUT / "art" / "backdrops"
    for f in art.glob("*.png"):
        Image.open(f).convert("RGB").filter(ImageFilter.GaussianBlur(3)).save(d / f.name)
    city = MOCKUPS / "assets" / "img" / "city.jpg"
    if city.exists():
        Image.open(city).convert("RGB").filter(ImageFilter.GaussianBlur(4)).save(d / "city.png")
    app = MOCKUPS / "png" / "frames" / "b-1-boards.png"
    if app.exists():
        Image.open(app).convert("RGB").save(d / "app.png")


_DIGESTS = {}


def digest(path: Path):
    """A file by its content, a folder of frames by its names and sizes."""
    if path not in _DIGESTS:
        if path.is_dir():
            text = "".join(f"{f.name}:{f.stat().st_size};" for f in sorted(path.iterdir()))
            _DIGESTS[path] = hashlib.sha256(text.encode()).hexdigest()
        else:
            _DIGESTS[path] = hashlib.sha256(path.read_bytes()).hexdigest()
    return _DIGESTS[path]


def stamp(shot):
    """What a picture depends on: its own description, every staged file it
    names, and the script that renders it. The render PC keeps the stamp next
    to the picture and renders again only when it differs, so one command
    re-renders exactly what a change to a case touches."""
    h = hashlib.sha256(json.dumps(shot, sort_keys=True).encode())
    h.update(digest(HERE / "blender" / "scene.py").encode())
    found = set()

    def walk(v):
        if isinstance(v, dict):
            for x in v.values():
                walk(x)
        elif isinstance(v, list):
            for x in v:
                walk(x)
        elif isinstance(v, str) and "/" in v and (STAGE / v).exists():
            found.add(v)
    walk(shot)
    for rel in sorted(found):
        h.update(rel.encode() + digest(STAGE / rel).encode())
    return h.hexdigest()[:20]


def write_job(name, shots):
    for s in shots:
        s.pop("stamp", None)
        s["stamp"] = stamp(s)
    (STAGE / name).write_text(json.dumps({"shots": shots}, indent=1))


def cmd_jobs(cases, motion=True):
    _DIGESTS.clear()
    stage_plates()
    shutil.copytree(HERE / "blender", STAGE / "blender", dirs_exist_ok=True)
    for c in cases:
        case = Case(c)
        dst = STAGE / "cases" / c
        dst.mkdir(parents=True, exist_ok=True)
        for f in case.dir.glob("*.stl"):
            shutil.copy(f, dst / f.name)
        (dst / "print").mkdir(exist_ok=True)
        for f in case.print_dir.glob("*.stl"):
            shutil.copy(f, dst / "print" / f.name)
        stills = case_shots(case)
        write_job(f"{c}.stills.json", stills)
        if motion:
            write_job(f"{c}.motion.json", motion_shots(case))
        print(f"{c}: {len(stills)} stills staged")


def beast(args, **kw):
    return run(["beast", *args], **kw)


def cmd_push():
    tar = WORK / "stage.tar"
    with tarfile.open(tar, "w") as t:
        for p in sorted(STAGE.rglob("*")):
            if p.is_file():
                t.add(p, arcname=str(p.relative_to(STAGE)))
    beast(["run", f"New-Item -ItemType Directory -Force -Path '{REMOTE}' | Out-Null"])
    beast(["push", str(tar), REMOTE + "/"])
    beast(["run", f"cd '{REMOTE}'; tar -xf stage.tar; Remove-Item stage.tar"])


def cmd_render(job, preview=None, only=None, force=False):
    extra = ""
    if preview:
        extra += f" --preview {preview}"
    if only:
        extra += f" --only {only}"
    if force:
        extra += " --force"
    ps = (f"cd '{REMOTE}'; & '{BLENDER}' -b --factory-startup -P blender/scene.py -- {job}.json{extra} 2>&1 "
          "| ForEach-Object { [string]$_ } | Select-String -Pattern '^\\[|Error|Traceback|device:|line \\d+'; exit $LASTEXITCODE")
    beast(["run", ps])


def cmd_pull(rel, dst: Path):
    """Fetch a folder of results as one archive."""
    dst.mkdir(parents=True, exist_ok=True)
    name = "pull-" + hashlib.sha1(rel.encode()).hexdigest()[:8] + ".tar"
    beast(["run", f"cd '{REMOTE}'; tar -cf {name} {rel}"])
    beast(["pull", f"{REMOTE}/{name}", str(WORK / name)])
    with tarfile.open(WORK / name) as t:
        t.extractall(WORK / "pulled", filter="data")
    beast(["run", f"cd '{REMOTE}'; Remove-Item {name}"])
    (WORK / name).unlink()


def ready(case):
    return (CASES_DIR / case / "print").exists() and any((CASES_DIR / case / "print").glob("*.stl"))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("step", choices=["all", "export", "screens", "jobs", "push", "render", "motion", "encode", "pull", "compose", "family", "copy",
                                     "sheet", "check", "cover", "photos", "2.8in", "post"])
    ap.add_argument("cases", nargs="*")
    ap.add_argument("--preview", type=float)
    ap.add_argument("--only")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--no-motion", action="store_true")
    ap.add_argument("--tall", action="store_true", help="cover: make the 3:4 phone cover")
    ap.add_argument("--zoom", type=float, default=1.0, help="cover: crop tighter than the whole photo")
    ap.add_argument("--shift", default="0,0", help="cover: move the crop, as fractions of the photo: x,y")
    a = ap.parse_args()
    if a.step == "cover":                                     # kit cover <case> <photo>: a MakerWorld cover from a real photo
        import compose
        if len(a.cases) != 2:
            ap.error("cover takes a case and a photo: kit cover pod photo.jpg")
        compose.photo_cover(a.cases[0], Path(a.cases[1]), tall=a.tall, zoom=a.zoom, shift=tuple(float(v) for v in a.shift.split(",")))
        return
    if a.step == "photos":                                    # kit photos pod: the cover and pages from photos/<case>/photos.json
        import compose
        import photos
        for c in a.cases or [c for c in FAMILY if photos.config(c)]:
            if not photos.config(c):
                ap.error(f"no {OUT / 'photos' / c / 'photos.json'}: see photos.py for what goes in it")
            compose.case(c)                                   # writes them, and puts them first in the Printables set
        return
    if a.step == "2.8in":                                     # kit 2.8in pod: the 2.8" pictures beside the case's own set
        for c in a.cases or ["pod"]:
            cmd_size(c, preview=a.preview, only=a.only, force=a.force)
        return
    cases = a.cases or [c for c in FAMILY if ready(c)]
    if a.step in ("all", "export"):
        cmd_export(cases)
    if a.step in ("all", "screens"):
        cmd_screens(cases)
    if a.step in ("all", "jobs"):
        cmd_jobs(cases)
    if a.step in ("all", "push"):
        cmd_push()
    if a.step in ("all", "render"):
        for c in cases:
            cmd_render(f"{c}.stills", a.preview, a.only, a.force)
    if a.step in ("all", "motion") and not a.no_motion:
        import motion
        for c in cases:
            cmd_render(f"{c}.motion", a.preview, a.only, a.force)
            if not a.preview:
                motion.encode(c)
    if a.step == "encode":
        import motion
        for c in cases:
            motion.encode(c)
    if a.step in ("all", "pull"):
        for c in cases:
            cmd_pull(f"out/{c}/preview" if a.preview else f"out/{c}/stills", WORK / "pulled")
    if a.step in ("all", "compose"):
        import compose
        for c in cases:
            compose.case(c)
    built = [c for c in FAMILY if (WORK / "scenes" / c / "kit.json").exists()]
    if a.step in ("all", "family"):
        import family
        family.build(built, preview=a.preview)
    if a.step in ("all", "copy"):
        import listings
        listings.build(cases)
    if a.step in ("all", "sheet"):
        import compose
        compose.sheets(built)
    if a.step == "post":                                    # kit post <case>: LISTING.md, files/, upload/ and the upload zip
        import post
        post.build(cases)
    if a.step in ("all", "check"):
        import check
        check.run()


if __name__ == "__main__":
    main()
