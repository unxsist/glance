#!/usr/bin/env python3
"""Bambu Studio projects for the Glance cases: Bambu Lab X1 Carbon, 0.4 mm
nozzle, one AMS (at most four filaments on a plate).

    python3 hardware/cases/bambu.py [case ...] [--board 2432s024|2432s028|all] [--studio PATH] [--check] [--keep DIR]

Without names it does the whole family, for both boards. For every case and
board it writes bambu/<case>-<size>-x1c.3mf next to the case's print/ folder,
built from the print STLs: every multi-colour part is one object with a part
per colour, each part on its filament and in place exactly as exported; the
plates are named and laid out as plates() says. Then it opens the finished
project again, slices every plate and prints time and filament per plate;
--check only does that second half, on the projects as they are.

It needs Bambu Studio: its command line builds and slices the project from
the system presets it ships with. --studio or $BAMBU_STUDIO points at the
bambu-studio program, at the AppRun of an extracted AppImage, or at the
folder that holds either. Bambu Studio runs with a home folder of its own
under the system's temp folder, so it never reads or writes your settings.
The projects carry no G-code and nothing of the machine they were made on.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import uuid
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
FAMILY = ("pod", "link", "terminal", "console", "radio")
BOARDS = {"2432s024": ("2.4in", ""), "2432s028": ("2.8in", "2.8in")}     # key: (size in file names, print/ subfolder)
TITLES = {"pod": "Pod", "link": "Link", "terminal": "Terminal", "console": "Console", "radio": "Radio"}
SIZE_TEXT = {"2.4in": '2.4"', "2.8in": '2.8"'}

MACHINE = "Bambu Lab X1 Carbon 0.4 nozzle"
PROCESS = "0.20mm Standard @BBL X1C"
PROCESS_CHANGES = {"wall_loops": "3", "sparse_infill_density": "15%"}
BED = "Textured PEI Plate"
SOLID = {"sparse_infill_density": "100%"}           # light bars and pipes: clear all through

# Palette colour (common/glance_case.py) -> Bambu system filament and the
# colour of that filament Bambu sells that is nearest (CIEDE2000) to the
# colour the pictures show (the palette is linear RGB).
FILAMENT = {
    "black": ("Bambu PLA Basic @BBL X1C", "Black", "#000000"),
    "white": ("Bambu PLA Basic @BBL X1C", "Jade White", "#FFFFFF"),
    "cyan": ("Bambu PLA Basic @BBL X1C", "Turquoise", "#00B1B7"),
    "amber": ("Bambu PLA Basic @BBL X1C", "Sunflower Yellow", "#FEC600"),
    "red": ("Bambu PLA Basic @BBL X1C", "Red", "#C12E1F"),
    "green": ("Bambu PLA Basic @BBL X1C", "Bambu Green", "#00AE42"),
    "teal": ("Bambu PLA Basic @BBL X1C", "Turquoise", "#00B1B7"),
    "ivory": ("Bambu PLA Basic @BBL X1C", "Beige", "#F7E6DE"),
    "cream": ("Bambu PLA Basic @BBL X1C", "Beige", "#F7E6DE"),
    "brown": ("Bambu PLA Basic @BBL X1C", "Cocoa Brown", "#6F5034"),
    "wood": ("Bambu PLA Wood @BBL X1C", "Clay Brown", "#995F11"),       # the console's cheeks: wood-filled PLA
    "clear": ("Bambu PETG Translucent @BBL X1C", "Clear", "#00000000"),
}

# The X1C bed, and where things go on it.
BED_SIZE = 256.0
EDGE = 12.0                                         # free border round the bed
FRONT = 32.0                                        # keep clear of the front-left corner the X1C excludes (18 x 28)
GAP = 8.0                                           # between objects
TOWER_BOX = (-5.0, -5.0, 40.0, 40.0)                # room the prime tower takes round its corner (it is about 39 x 38 mm with its brim)
TOWER_GAP = 3.0                                     # between that room and the objects
TOWER_HOME = (200.0, 200.0)                         # its corner when the back-right of the plate is free
TOWER_MAX = (BED_SIZE - EDGE - TOWER_BOX[2], BED_SIZE - EDGE - TOWER_BOX[3])

# Warnings Bambu Studio gives for a part's own shape, lying the way its
# README says. Each is expected on every plate that holds the part; any other
# warning, or one of these that stops appearing, fails the check.
KNOWN = {
    "link-foot": "floating regions",                # the key rail's lower flank starts 2 mm above the plate
    "console-body": "floating cantilever",          # the step inside the foot of the back wall
}


@dataclass
class Item:
    part: str                                       # file stem in print/: "pod-face" -> pod-face.<colour>.stl
    name: str                                       # object name in the project
    settings: dict = field(default_factory=dict)    # per-object print settings


@dataclass
class Plate:
    name: str
    items: list


def plates(case: str, size: str) -> list[Plate]:
    """The plates of one project, in print order. A plate name may not hold
    any of \\ / : * ? " < > | (Bambu Studio drops such a name)."""
    pipe = "Light pipe" if size == "2.8in" else "Light bar"
    if case == "pod":
        return [
            # One plate for a whole pod: the colours change only in the first
            # layers, so the black parts and the name plate cost no extra
            # plate and almost no extra purge.
            Plate("One pod - face (4 colours), cover, dock, name plate", [
                Item("pod-face", "Face"), Item("pod-cover", "Cover"), Item("dock-1", "Dock"),
                Item("name-glance-01", "Name plate GLANCE 01")]),
            Plate(f"{pipe}s (clear PETG) - one per pod", [
                Item("pod-lightbar", f"{pipe} 1", SOLID), Item("pod-lightbar", f"{pipe} 2", SOLID)]),
            Plate("Two pods - faces (4 colours), covers, wide dock, name plates", [
                Item("pod-face", "Face, left pod"), Item("pod-face-flipped", "Face, right pod (upside down)"),
                Item("pod-cover", "Cover, left pod"), Item("pod-cover", "Cover, right pod"), Item("dock-2", "Wide dock"),
                Item("name-deck", "Name plate DECK"), Item("name-agents", "Name plate AGENTS")]),
            Plate("Fit test (black)", [Item("fit-test", "Fit test")]),
        ]
    if case == "link":
        # A row of three: two joints of two keys, and a foot in each bottom
        # socket of the first and the last link.
        frames = [Item("link-frame", f"Frame {n}") for n in (1, 2, 3)]
        covers = [Item("link-cover", f"Cover {n}") for n in (1, 2, 3)]
        keys = [Item("link-key", f"Key {n}") for n in (1, 2, 3, 4)]
        feet = [Item("link-foot", f"Foot {n}") for n in (1, 2, 3, 4)]
        if size == "2.8in":                                         # too big for one plate with the prime tower
            row = [Plate("Row of three - frames (3 colours) and covers", frames + covers),
                   Plate("Row of three - keys and feet (black)", keys + feet)]
        else:
            row = [Plate("Row of three - frames (3 colours), covers, keys, feet", frames + covers + keys + feet)]
        return row + [
            Plate(f"{pipe}s (clear PETG) - one per link", [Item("link-lightbar", f"{pipe} {n}", SOLID) for n in (1, 2, 3)]),
            Plate("Tighter and looser keys (black) - instead of the keys if needed",
                  [Item("link-key-tight", f"Key, tighter {n}") for n in (1, 2, 3, 4)]
                  + [Item("link-key-loose", f"Key, looser {n}") for n in (1, 2, 3, 4)]),
            Plate("Fit test (black)", [Item("fit-test", "Fit test")]),
        ]
    if case == "terminal":
        # The head's body is ivory: brown parts beside it would change
        # filament on every layer.
        return [
            Plate("Head (3 colours)", [Item("terminal-head", "Head")]),
            Plate("Cover, back and foot (brown)", [
                Item("terminal-cover", "Cover"), Item("terminal-back", "Back"), Item("terminal-foot", "Foot")]),
            Plate(f"{pipe} (clear PETG)", [Item("terminal-lightbar", pipe, SOLID)]),
            Plate("Fit test (ivory)", [Item("fit-test", "Fit test")]),
        ]
    if case == "console":
        return [
            Plate("Body (3 colours) and cover", [Item("console-body", "Body"), Item("console-cover", "Cover")]),
            Plate("Cheeks (PLA Wood)", [Item("console-cheek-left", "Cheek, left"), Item("console-cheek-right", "Cheek, right")]),
            Plate(f"{pipe} (clear PETG)", [Item("console-lightbar", pipe, SOLID)]),
            Plate("Fit test (black)", [Item("fit-test", "Fit test")]),
        ]
    if case == "radio":
        return [
            Plate("Body (3 colours), back and cover", [
                Item("radio-body", "Body"), Item("radio-back", "Back"), Item("radio-cover", "Cover")]),
            Plate(f"{pipe} (clear PETG)", [Item("radio-lightbar", pipe, SOLID)]),
            Plate("Fit test (teal)", [Item("fit-test", "Fit test")]),
        ]
    raise KeyError(case)


# ---- Bambu Studio -----------------------------------------------------------------

def studio(path: str | None) -> tuple[Path, Path]:
    """The program to run and its resources folder."""
    path = path or os.environ.get("BAMBU_STUDIO") or shutil.which("bambu-studio") or shutil.which("BambuStudio")
    if not path:
        sys.exit("Bambu Studio not found: pass --studio PATH or set BAMBU_STUDIO")
    p = Path(path).expanduser().resolve()
    if p.is_dir():
        for cand in ("AppRun", "bin/bambu-studio", "bambu-studio", "bambu-studio.exe", "Contents/MacOS/BambuStudio"):
            if (p / cand).exists():
                p = p / cand
                break
    for res in (p.parent / "resources", p.parent.parent / "resources", p.parent.parent / "Resources"):
        if (res / "profiles" / "BBL").is_dir():
            return p, res
    sys.exit(f"no resources/profiles/BBL next to {p}")


def run_studio(exe: Path, args: list[str], home: Path, log: Path) -> int:
    """Bambu Studio's command line in a home folder of its own."""
    for sub in ("config", "data", "cache", "tmp"):
        (home / sub).mkdir(parents=True, exist_ok=True)
    env = {k: v for k, v in os.environ.items() if k in ("PATH", "LANG")}
    env.update({"HOME": str(home), "XDG_CONFIG_HOME": str(home / "config"), "XDG_DATA_HOME": str(home / "data"),
                "XDG_CACHE_HOME": str(home / "cache"), "TMPDIR": str(home / "tmp"), "LC_ALL": "C"})
    with log.open("w") as f:
        return subprocess.run([str(exe), *args], cwd=home, env=env, stdout=f, stderr=subprocess.STDOUT).returncode


class Presets:
    """Bambu Studio's system presets (profiles/BBL), with `inherits` and
    `include` resolved the way Bambu Studio resolves them."""

    def __init__(self, resources: Path):
        self.index = {}
        for kind in ("machine", "process", "filament"):
            for f in (resources / "profiles" / "BBL" / kind).glob("*.json"):
                try:
                    name = json.loads(f.read_text()).get("name")
                except ValueError:
                    continue
                if name:
                    self.index[(kind, name)] = f

    def raw(self, kind: str, name: str) -> dict:
        return json.loads(self.index[(kind, name)].read_text())

    def resolve(self, kind: str, name: str) -> dict:
        own = self.raw(kind, name)
        out = self.resolve(kind, own["inherits"]) if own.get("inherits") else {}
        include = own.get("include") or []
        for inc in [include] if isinstance(include, str) else include:
            out.update({k: v for k, v in self.raw(kind, inc).items() if k not in ("name", "instantiation", "from", "type")})
        out.update(own)
        return out

    def flat(self, kind: str, name: str, changes: dict | None = None) -> dict:
        """A preset file the command line takes as the system preset itself."""
        cfg = self.resolve(kind, name)
        cfg.pop("include", None)
        cfg.update({"name": name, "from": "system", "inherits": "", "instantiation": "true"})
        cfg.update(changes or {})
        return cfg


# ---- the STLs and the layout ------------------------------------------------------

def stl_box(path: Path) -> tuple[list, list]:
    """(min, max) corners of a binary STL."""
    data = path.read_bytes()
    n = struct.unpack_from("<I", data, 80)[0]
    lo, hi = [1e9] * 3, [-1e9] * 3
    for i in range(n):
        v = struct.unpack_from("<12f", data, 84 + 50 * i)[3:]
        for k in range(3):
            for c in (v[k], v[k + 3], v[k + 6]):
                lo[k], hi[k] = min(lo[k], c), max(hi[k], c)
    return lo, hi


def colour_files(folder: Path, part: str) -> dict[str, Path]:
    """{colour: stl} of one part, the body (the largest file) first."""
    files = {p.name[len(part) + 1:-4]: p for p in folder.glob(f"{part}.*.stl") if p.name.count(".") == 2}
    if not files:
        raise FileNotFoundError(f"{folder}/{part}.*.stl")
    return dict(sorted(files.items(), key=lambda kv: (-kv[1].stat().st_size, kv[0])))


def part_box(folder: Path, part: str) -> tuple[list, list]:
    boxes = [stl_box(p) for p in colour_files(folder, part).values()]
    return ([min(b[0][k] for b in boxes) for k in range(3)], [max(b[1][k] for b in boxes) for k in range(3)])


def layout(sizes: list[tuple[float, float]], tower: bool) -> tuple[list[tuple[float, float]], tuple | None]:
    """Front-left corners for footprints (w, d), and the prime tower's corner
    on a multi-colour plate. Rows from the front, the deepest part first; the
    block centred on the bed if it can be, and the tower in the free spot
    nearest the back-right corner."""
    order = sorted(range(len(sizes)), key=lambda i: (-sizes[i][1], -sizes[i][0], i))
    x0, y0, x1, y1 = EDGE, FRONT, BED_SIZE - EDGE, BED_SIZE - EDGE
    spots, x, y, row = {}, x0, y0, 0.0
    for i in order:
        w, d = sizes[i]
        if x + w > x1 and x > x0:
            x, y, row = x0, y + row + GAP, 0.0
        spots[i] = (x, y)
        x, row = x + w + GAP, max(row, d)
    right = max(spots[i][0] + sizes[i][0] for i in spots)
    back = max(spots[i][1] + sizes[i][1] for i in spots)
    if back > y1 or right > x1:
        raise ValueError("the parts do not fit on one plate")

    def free_tower(s):
        boxes = [(s[i][0] - TOWER_GAP, s[i][1] - TOWER_GAP, s[i][0] + sizes[i][0] + TOWER_GAP,
                  s[i][1] + sizes[i][1] + TOWER_GAP) for i in s]

        def free(tx, ty):
            t = (tx + TOWER_BOX[0], ty + TOWER_BOX[1], tx + TOWER_BOX[2], ty + TOWER_BOX[3])
            return not any(t[0] < b[2] and b[0] < t[2] and t[1] < b[3] and b[1] < t[3] for b in boxes)

        if free(*TOWER_HOME):
            return TOWER_HOME
        # Otherwise the free spot nearest the back-right corner, on a 1 mm grid.
        spots = [(float(tx), float(ty)) for tx in range(int(TOWER_MAX[0]), int(x0 - TOWER_BOX[0]) - 1, -1)
                 for ty in range(int(TOWER_MAX[1]), int(y0 - TOWER_BOX[1]) - 1, -1)]
        spots.sort(key=lambda t: (TOWER_MAX[0] - t[0] + TOWER_MAX[1] - t[1], -t[1]))
        return next((t for t in spots if free(*t)), None)

    for dx, dy in (((x1 - right) / 2, (y1 - back) / 2), (0.0, (y1 - back) / 2), (0.0, 0.0)):
        moved = {i: (spots[i][0] + dx, spots[i][1] + dy) for i in spots}
        spot = free_tower(moved) if tower else None
        if spot or not tower:
            return [moved[i] for i in range(len(sizes))], spot
    raise ValueError("the parts leave no room for the prime tower")


# ---- building ---------------------------------------------------------------------

def filament_order(plan: list[Plate], folder: Path) -> list[str]:
    """Palette colours of the project in slot order: as they first appear."""
    order = []
    for plate in plan:
        for item in plate.items:
            for colour in colour_files(folder, item.part):
                if colour not in order:
                    order.append(colour)
    return order


def assemble_list(plan: list[Plate], folder: Path, colours: list[str]) -> tuple[dict, list]:
    """The command line's assemble list (one entry per STL; the STLs of one
    part share an assemble_index and an offset, which keeps them aligned) and
    the prime tower corner of every plate."""
    plates_out, towers, index = [], [], 0
    for plate in plan:
        boxes = [part_box(folder, it.part) for it in plate.items]
        multi = len({c for it in plate.items for c in colour_files(folder, it.part)}) > 1
        spots, tower = layout([(b[1][0] - b[0][0], b[1][1] - b[0][1]) for b in boxes], multi)
        objects, params = [], []
        for item, box, (x, y) in zip(plate.items, boxes, spots):
            index += 1
            for colour, stl in colour_files(folder, item.part).items():
                objects.append({"path": str(stl), "count": 1, "filaments": [colours.index(colour) + 1],
                                "assemble_index": [index],
                                "pos_x": [round(x - box[0][0], 4)], "pos_y": [round(y - box[0][1], 4)], "pos_z": [round(-box[0][2], 4)]})
            if item.settings:
                params.append({"assemble_index": index, "print_params": item.settings})
        plates_out.append({"plate_name": plate.name, "need_arrange": False, "objects": objects,
                           "plate_params": {"curr_bed_type": BED}, "assembled_params": params})
        towers.append(tower or TOWER_HOME)                         # (unused on a one-filament plate)
    return {"plates": plates_out}, towers


def build(case: str, size: str, plan: list[Plate], out: Path, exe: Path, presets: Presets, work: Path):
    """Have Bambu Studio build the project, then finish it (names, filament
    of single-part objects, tower spots, metadata)."""
    folder = HERE / case / "print" / BOARDS_BY_SIZE[size]
    colours = filament_order(plan, folder)
    for c in colours:
        if c not in FILAMENT:
            raise KeyError(f"no filament for palette colour {c!r}")
    names = [it.name for plate in plan for it in plate.items]
    if len(set(names)) != len(names):
        raise ValueError("object names must be unique in a project")
    for plate in plan:
        if re.search(r'[\\/:*?"<>|]', plate.name):
            raise ValueError(f"plate name {plate.name!r}: Bambu Studio drops names with \\ / : * ? \" < > |")
        used = {c for it in plate.items for c in colour_files(folder, it.part)}
        kinds = {FILAMENT[c][0].split()[1] for c in used}
        if len(used) > 4:
            raise ValueError(f"{plate.name}: {len(used)} filaments, the AMS holds 4")
        if len(kinds) > 1:
            raise ValueError(f"{plate.name}: mixes {', '.join(sorted(kinds))}")
    work.mkdir(parents=True, exist_ok=True)
    (work / "machine.json").write_text(json.dumps(presets.flat("machine", MACHINE), indent=1))
    (work / "process.json").write_text(json.dumps(presets.flat("process", PROCESS, PROCESS_CHANGES), indent=1))
    fil = []
    for name in dict.fromkeys(FILAMENT[c][0] for c in colours):
        f = work / (re.sub(r"[^A-Za-z0-9]+", "-", name).strip("-") + ".json")
        f.write_text(json.dumps(presets.flat("filament", name), indent=1))
        fil.append((name, f))
    files = [str(dict(fil)[FILAMENT[c][0]]) for c in colours]
    alist, towers = assemble_list(plan, folder, colours)
    (work / "assemble.json").write_text(json.dumps(alist, indent=1))
    (work / "raw").mkdir(exist_ok=True)
    args = ["--load-settings", f"{work / 'machine.json'};{work / 'process.json'}", "--load-filaments", ";".join(files),
            "--filament-colour", ";".join(FILAMENT[c][2] for c in colours), "--curr-bed-type", BED,
            "--load-assemble-list", str(work / "assemble.json"), "--outputdir", str(work / "raw"), "--export-3mf", "raw.3mf"]
    rc = run_studio(exe, args, work / "home", work / "build.log")
    if rc != 0 or not (work / "raw" / "raw.3mf").exists():
        raise RuntimeError(f"Bambu Studio could not build the project ({rc}), see {work / 'build.log'}")
    system = presets.flat("process", PROCESS)
    changed = sorted(k for k, v in PROCESS_CHANGES.items() if str(system.get(k)) != v)
    finish(work / "raw" / "raw.3mf", out, case, size, plan, folder, colours, towers, changed)
    return colours


BOARDS_BY_SIZE = {size: sub for size, sub in BOARDS.values()}


def finish(raw: Path, out: Path, case: str, size: str, plan: list[Plate], folder: Path, colours: list[str],
           towers: list, changed: list[str]):
    with zipfile.ZipFile(raw) as z:
        files = {i.filename: z.read(i.filename) for i in z.infolist()}

    # Object and part names, the filament of single-part objects, no source
    # files, and part ids that stay the same from one build to the next.
    items = [it for plate in plan for it in plate.items]
    count = iter(range(10 ** 6))
    cfg = ET.fromstring(files["Metadata/model_settings.config"])
    # Bambu Studio writes the objects in no fixed order: sort them by id.
    objects = sorted(cfg.findall("object"), key=lambda o: int(o.get("id")))
    for obj in objects:
        cfg.remove(obj)
    for k, obj in enumerate(objects):
        cfg.insert(k, obj)
    for obj in objects:
        meta = {m.get("key"): m for m in obj.findall("metadata") if m.get("key")}
        n = int(meta["name"].get("value").split("_")[-1])
        item = items[n - 1]
        meta["name"].set("value", item.name)
        body = next(iter(colour_files(folder, item.part)))
        ext = meta.get("extruder")
        if ext is None:
            ext = ET.Element("metadata", key="extruder")
            obj.insert(list(obj).index(meta["name"]) + 1, ext)
        ext.set("value", str(colours.index(body) + 1))
        for part in obj.findall("part"):
            if part.get("uuid"):
                part.set("uuid", str(uuid.uuid5(uuid.NAMESPACE_URL, f"glance/{case}/{size}/bambu/{next(count)}")))
            for m in list(part.findall("metadata")):
                key = m.get("key", "")
                if key.startswith("source_"):
                    part.remove(m)
                elif key == "name":
                    m.set("value", re.sub(r"_\d+$", "", m.get("value")))
    for i, plate in enumerate(cfg.findall("plate")):
        for m in plate.findall("metadata"):
            if m.get("key") == "plater_name":
                m.set("value", plan[i].name)
    ET.indent(cfg, "  ")
    files["Metadata/model_settings.config"] = (b'<?xml version="1.0" encoding="UTF-8"?>\n'
                                               + ET.tostring(cfg, encoding="utf-8") + b"\n")

    # Project settings: which process settings differ from the system preset,
    # where the prime towers stand.
    settings = json.loads(files["Metadata/project_settings.config"])
    diff = settings.get("different_settings_to_system") or [""] * (len(colours) + 2)
    diff[0] = ";".join(changed)
    settings["different_settings_to_system"] = diff
    settings["wipe_tower_x"] = [f"{t[0]:g}" for t in towers]
    settings["wipe_tower_y"] = [f"{t[1]:g}" for t in towers]
    files["Metadata/project_settings.config"] = (json.dumps(settings, indent=4, sort_keys=True) + "\n").encode()

    # The model: a title and licence, no dates or designer fields.
    model = files["3D/3dmodel.model"].decode()
    title = f"Glance {TITLES[case]} {SIZE_TEXT[size]} for the Bambu Lab X1 Carbon"
    keep = {"Application", "BambuStudio:3mfVersion"}
    fill = {"Title": title, "License": "CC BY-NC 4.0", "Description": "", "Designer": "", "Origin": ""}

    def meta_line(m):
        name = m.group(1)
        if name in keep:
            return m.group(0)
        if name in fill and fill[name]:
            return f' <metadata name="{name}">{xml_text(fill[name])}</metadata>\n'
        return ""
    model = re.sub(r' <metadata name="([^"]+)">[^<]*</metadata>\n', meta_line, model)
    files["3D/3dmodel.model"] = model.encode()

    # Thumbnails: the command line cannot render them without OSMesa, so drop
    # the links to pictures that are not there.
    rels = files["_rels/.rels"].decode()
    rels = re.sub(r'\s*<Relationship Target="(/Metadata/[^"]+\.png)"[^>]*/>',
                  lambda m: m.group(0) if m.group(1).lstrip("/") in files else "", rels)
    files["_rels/.rels"] = rels.encode()

    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(".tmp")
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as z:
        for name in sorted(files, key=lambda n: (n != "[Content_Types].xml", n)):
            z.writestr(zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0)), files[name], zipfile.ZIP_DEFLATED)
    tmp.replace(out)


def xml_text(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


# ---- checking ---------------------------------------------------------------------

PRIVATE = re.compile(rb"/home/|/Users/|C:\\\\Users|\\\\Users\\\\|user_id|UserId\">[^<]|Designer\">[^<]|source_file", re.I)


def scrub_check(path: Path, extra: list[bytes] = ()) -> list[str]:
    """Anything personal or machine-specific left in the project."""
    found = []
    with zipfile.ZipFile(path) as z:
        for name in z.namelist():
            data = z.read(name)
            if name.endswith((".gcode", ".png", ".bbsflag")):
                found.append(f"{name}: should not be in the project")
            if not name.endswith((".model", ".config", ".xml", ".rels", ".json")):
                continue
            for m in PRIVATE.finditer(data):
                found.append(f"{name}: {data[max(0, m.start() - 40):m.end() + 40]!r}")
            for word in extra:
                if word.lower() in data.lower():
                    found.append(f"{name}: contains {word!r}")
    return found


@dataclass
class PlateResult:
    index: int
    name: str
    seconds: float
    grams: dict                                     # filament slot -> grams (model, flush and tower)
    model_grams: dict                               # filament slot -> grams in the parts
    changes: int
    warning: str
    problems: list


def matrix(text: str | None):
    """A 3MF transform as a function on points."""
    if not text:
        return lambda v: v
    a = [float(t) for t in text.split()]
    return lambda v: (v[0] * a[0] + v[1] * a[3] + v[2] * a[6] + a[9],
                      v[0] * a[1] + v[1] * a[4] + v[2] * a[7] + a[10],
                      v[0] * a[2] + v[1] * a[5] + v[2] * a[8] + a[11])


def project_problems(path: Path, plan: list[Plate], folder: Path, colours: list[str]) -> list[str]:
    """Read the project back: every object on its plate under its name, every
    part on its filament and exactly where the STLs put it, the per-object
    settings in place."""
    ns = {"m": "http://schemas.microsoft.com/3dmanufacturing/core/2015/02",
          "p": "http://schemas.microsoft.com/3dmanufacturing/production/2015/06"}
    P = "{%s}" % ns["p"]
    problems = []
    with zipfile.ZipFile(path) as z:
        model = ET.fromstring(z.read("3D/3dmodel.model"))
        cfg = ET.fromstring(z.read("Metadata/model_settings.config"))
        meshes = {}
        for name in z.namelist():
            if name.startswith("3D/Objects/"):
                for obj in ET.fromstring(z.read(name)).iter("{%s}object" % ns["m"]):
                    meshes[("/" + name, obj.get("id"))] = [
                        (float(v.get("x")), float(v.get("y")), float(v.get("z"))) for v in obj.iter("{%s}vertex" % ns["m"])]
    items = {i.get("objectid"): i.get("transform") for i in model.iter("{%s}item" % ns["m"])}
    comps = {o.get("id"): [(c.get(P + "path"), c.get("objectid"), c.get("transform")) for c in o.iter("{%s}component" % ns["m"])]
             for o in model.iter("{%s}object" % ns["m"])}
    want = {it.name: (pl.name, it) for pl in plan for it in pl.items}
    seen = {}
    for obj in cfg.findall("object"):
        meta = {m.get("key"): m.get("value") for m in obj.findall("metadata") if m.get("key")}
        name = meta.get("name")
        if name not in want:
            problems.append(f"object {name!r} is not in the plan")
            continue
        seen[obj.get("id")] = name
        item = want[name][1]
        body = next(iter(colour_files(folder, item.part)))
        if meta.get("extruder") != str(colours.index(body) + 1):        # what a single-part object prints with
            problems.append(f"{name}: object on filament {meta.get('extruder')}, not {colours.index(body) + 1}")
        for key, value in item.settings.items():
            if meta.get(key) != value:
                problems.append(f"{name}: {key} is {meta.get(key)}, not {value}")
        shifts = []
        place = matrix(items.get(obj.get("id")))
        for part in obj.findall("part"):
            pmeta = {m.get("key"): m.get("value") for m in part.findall("metadata")}
            stl = folder / f"{pmeta.get('name')}.stl"
            colour = pmeta.get("name", "").split(".")[-1]
            if not stl.exists() or colour not in colours:
                problems.append(f"{name}: part {pmeta.get('name')!r} matches no print file")
                continue
            if int(pmeta.get("extruder", 0)) != colours.index(colour) + 1:
                problems.append(f"{name}: part {pmeta.get('name')} on filament {pmeta.get('extruder')}, not {colours.index(colour) + 1}")
            comp = next((c for c in comps.get(obj.get("id"), []) if c[1] == part.get("id")), None)
            if comp is None:
                problems.append(f"{name}: part {pmeta.get('name')} has no mesh")
                continue
            local = matrix(comp[2])
            pts = [place(local(v)) for v in meshes[(comp[0], comp[1])]]
            lo = [min(q[k] for q in pts) for k in range(3)]
            hi = [max(q[k] for q in pts) for k in range(3)]
            slo, shi = stl_box(stl)
            if any(abs((hi[k] - lo[k]) - (shi[k] - slo[k])) > 0.01 for k in range(3)):
                problems.append(f"{name}: part {pmeta.get('name')} is not the size of its STL")
            shifts.append((pmeta.get("name"), [lo[k] - slo[k] for k in range(3)], lo[2]))
        if len(obj.findall("part")) != len(colour_files(folder, item.part)):
            problems.append(f"{name}: {len(obj.findall('part'))} parts, {len(colour_files(folder, item.part))} print files")
        for pname, d, _ in shifts[1:]:
            if any(abs(d[k] - shifts[0][1][k]) > 0.005 for k in range(3)):
                problems.append(f"{name}: part {pname} moved against {shifts[0][0]} by "
                                f"{', '.join(f'{d[k] - shifts[0][1][k]:+.3f}' for k in range(3))} mm")
        if shifts and abs(min(sh[2] for sh in shifts)) > 0.005:
            problems.append(f"{name}: lowest point at z = {min(sh[2] for sh in shifts):.3f}")
    plates_found = cfg.findall("plate")
    if len(plates_found) != len(plan):
        problems.append(f"{len(plates_found)} plates, the plan has {len(plan)}")
    for pl, node in zip(plan, plates_found):
        pmeta = {m.get("key"): m.get("value") for m in node.findall("metadata")}
        if pmeta.get("plater_name") != pl.name:
            problems.append(f"plate {pmeta.get('plater_id')} is named {pmeta.get('plater_name')!r}, not {pl.name!r}")
        on = sorted(seen.get(i.find("metadata[@key='object_id']").get("value"), "?") for i in node.findall("model_instance"))
        if on != sorted(it.name for it in pl.items):
            problems.append(f"plate {pl.name!r} holds {on}")
    return problems


def check(path: Path, exe: Path, work: Path, plan: list[Plate], folder: Path, colours: list[str]) -> list[PlateResult]:
    """Open the project with Bambu Studio, slice every plate, and read back
    time, filament and anything the slicer or the layout gets wrong."""
    out = work / "sliced"
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    rc = run_studio(exe, ["--debug", "2", "--slice", "0", "--outputdir", str(out), "--export-3mf", "sliced.3mf", str(path)],
                    work / "home", work / "slice.log")
    result = json.loads((out / "result.json").read_text()) if (out / "result.json").exists() else {}
    # result.json keeps only a plate's last warning; the log has them all.
    warnings = {}
    for m in re.finditer(r"plate (\d+): found (?:NON_CRITICAL )?slicing warnings: (.*?)(?:, no_check=\d)?$",
                         (work / "slice.log").read_text(errors="replace"), re.M):
        warnings.setdefault(int(m.group(1)), set()).add(m.group(2).strip())
    if rc != 0 or result.get("return_code", -1) != 0:
        raise RuntimeError(f"slicing failed ({rc}): {result.get('error_string')}, see {work / 'slice.log'}")
    with zipfile.ZipFile(out / "sliced.3mf") as z:
        info = ET.fromstring(z.read("Metadata/slice_info.config"))
        cfg = ET.fromstring(z.read("Metadata/model_settings.config"))
        boxes = {int(p.split("_")[1].split(".")[0]): json.loads(z.read(p)) for p in z.namelist()
                 if re.fullmatch(r"Metadata/plate_\d+\.json", p)}
    # What Bambu Studio made of the project after opening it.
    names = [next((m.get("value") for m in p.findall("metadata") if m.get("key") == "plater_name"), "")
             for p in cfg.findall("plate")]
    sliced = {p["id"]: p for p in result.get("sliced_plates", [])}
    results = []
    for p in info.findall("plate"):
        meta = {m.get("key"): m.get("value") for m in p.findall("metadata")}
        i = int(meta["index"])
        plate = plan[i - 1]
        problems = []
        if names[i - 1] != plate.name:
            problems.append(f"Bambu Studio names the plate {names[i - 1]!r}")
        if meta.get("outside") != "false":
            problems.append("objects outside the plate")
        grams = {int(f.get("id")): float(f.get("used_g")) for f in p.findall("filament")}
        expect = {colours.index(c) + 1 for it in plate.items for c in colour_files(folder, it.part)}
        if set(grams) != expect:
            problems.append(f"prints with filaments {sorted(grams)}, should be {sorted(expect)}")
        s = sliced.get(i, {})
        model = {f["id"]: f["main_used_g"] for f in s.get("filaments", [])}
        rects = []
        for o in boxes.get(i, {}).get("bbox_objects", []):       # (in the plate's own coordinates)
            x0, y0, x1, y1 = o["bbox"]
            if x0 < 0 or y0 < 0 or x1 > BED_SIZE or y1 > BED_SIZE:
                problems.append(f"{o['name']} reaches off the plate: {x0:.1f}..{x1:.1f} x {y0:.1f}..{y1:.1f}")
            rects.append((o["name"], x0, y0, x1, y1))
        for a in range(len(rects)):
            for b in range(a + 1, len(rects)):
                ra, rb = rects[a], rects[b]
                if ra[1] < rb[3] and rb[1] < ra[3] and ra[2] < rb[4] and rb[2] < ra[4]:
                    problems.append(f"{ra[0]} and {rb[0]} overlap")
        found = warnings.get(i, set()) | ({s["warning_message"]} if s.get("warning_message") else set())
        expected = {f"It seems object {it.name} has {KNOWN[it.part]}. Please re-orient the object or enable support generation."
                    for it in plate.items if it.part in KNOWN}
        problems += [f"slicer warning: {w}" for w in sorted(found - expected)]
        problems += [f"expected warning gone, take it out of KNOWN: {w}" for w in sorted(expected - found)]
        results.append(PlateResult(i, plate.name, float(meta["prediction"]), grams, model,
                                   int(s.get("filament_change_times", 0)), "; ".join(sorted(found & expected)), problems))
    if len(results) != len(plan):
        raise RuntimeError(f"{len(plan)} plates in the project, {len(results)} sliced")
    return results


def hms(seconds: float) -> str:
    m = round(seconds / 60)
    return f"{m // 60} h {m % 60:02d} min" if m >= 60 else f"{m} min"


def report(results: list[PlateResult], colours: list[str]) -> str:
    lines = []
    for r in results:
        used = ", ".join(f"{colours[k - 1]} {v:.1f} g" for k, v in sorted(r.grams.items()))
        purge = max(0.0, sum(r.grams.values()) - sum(r.model_grams.values()))
        lines.append(f"  plate {r.index} {r.name}: {hms(r.seconds)}, {sum(r.grams.values()):.1f} g ({used}); "
                     f"{r.changes} filament changes, {purge:.1f} g flush and tower")
        lines += [f"    known warning: {r.warning}"] if r.warning else []
        lines += [f"    PROBLEM {p}" for p in r.problems]
    total_s = sum(r.seconds for r in results)
    total_g = sum(sum(r.grams.values()) for r in results)
    lines.append(f"  all plates: {hms(total_s)}, {total_g:.1f} g")
    return "\n".join(lines)


# ---- main -------------------------------------------------------------------------

def project_path(case: str, size: str) -> Path:
    return HERE / case / "bambu" / f"{case}-{size}-x1c.3mf"


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    path = None
    if "--studio" in argv:
        i = argv.index("--studio")
        path = argv[i + 1]
        del argv[i:i + 2]
    boards = list(BOARDS)
    if "--board" in argv:
        i = argv.index("--board")
        value = argv[i + 1]
        del argv[i:i + 2]
        boards = list(BOARDS) if value == "all" else [value]
    keep = None
    if "--keep" in argv:
        i = argv.index("--keep")
        keep = Path(argv[i + 1]).resolve()
        del argv[i:i + 2]
    only_check = "--check" in argv
    names = [a for a in argv if not a.startswith("--")] or list(FAMILY)
    exe, resources = studio(path)
    presets = Presets(resources)
    failed = 0
    with tempfile.TemporaryDirectory(prefix="glance-bambu-") as tmp:
        tmp = keep or tmp
        for board in boards:
            size = BOARDS[board][0]
            for case in names:
                try:
                    plan = plates(case, size)
                except KeyError:
                    print(f"{case} {SIZE_TEXT[size]}: no plates defined yet")
                    continue
                out = project_path(case, size)
                work = Path(tmp) / f"{case}-{size}"
                folder = HERE / case / "print" / BOARDS[board][1]
                colours = filament_order(plan, folder)
                if not only_check:
                    build(case, size, plan, out, exe, presets, work)
                print(f"{out.relative_to(HERE.parent.parent)}")
                results = check(out, exe, work, plan, folder, colours)
                print(report(results, [f"{c} ({FILAMENT[c][1]})" for c in colours]))
                other = project_problems(out, plan, folder, colours) + scrub_check(out)
                for problem in other:
                    print(f"  PROBLEM {problem}")
                failed += sum(len(r.problems) for r in results) + len(other)
    print("all projects check out" if not failed else f"{failed} problem(s)")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
