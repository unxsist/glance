#!/usr/bin/env python3
"""Export one case for the marketing renders. Reads hardware/cases, writes nothing there.

    uv run --with build123d==0.14.0 python hardware/marketing/export_case.py <case> <out-dir> [--board 2432s028]

Writes <out-dir>/<case>/ (<out-dir>/<case>-2.8in/ for the 2.8" board): the assembled STLs and scene.json exactly as
hardware/cases/build.py --scenes makes them, plus kit.json with what the
pictures also need: how each part lies on the bed (so layer lines run the
right way), how many of each part a build takes, and whether the print/
folder in the repository still matches the scripts.
"""
from __future__ import annotations

import hashlib
import json
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
CASES = HERE.parent / "cases"
sys.dont_write_bytecode = True
sys.path.insert(0, str(CASES))
sys.path.insert(0, str(CASES / "common"))

import build  # noqa: E402
import glance_case as gc  # noqa: E402
from build123d import Box, Pos  # noqa: E402


def lay_matrix(part):
    """The 4x4 that turns the part from where it sits in the case to how it
    lies on the bed (lowest point at z = 0), found by sending four small
    cubes through the part's own `lay`."""
    lay = part.lay or (lambda s: s)
    probe = [(0, 0, 0), (100, 0, 0), (0, 100, 0), (0, 0, 100)]
    seen = []
    for p in probe:
        c = lay(Pos(*p) * Box(1, 1, 1)).bounding_box().center()
        seen.append((c.X, c.Y, c.Z))
    o = seen[0]
    cols = [[(seen[i][k] - o[k]) / 100 for k in range(3)] for i in (1, 2, 3)]
    z = min(lay(s).bounding_box().min.Z for s in part.solids.values())
    return [[cols[0][0], cols[1][0], cols[2][0], o[0]],
            [cols[0][1], cols[1][1], cols[2][1], o[1]],
            [cols[0][2], cols[1][2], cols[2][2], o[2] - z],
            [0, 0, 0, 1]]


def sha(path: Path):
    return hashlib.sha256(path.read_bytes()).hexdigest()[:16]


def main():
    args = sys.argv[1:]
    board = "2432s024"
    if "--board" in args:
        i = args.index("--board")
        board = args[i + 1]
        del args[i:i + 2]
    name, out = args[0], Path(args[1])
    case = build.load(name, board)
    build.write_scenes(case, out)
    folder = out / build.scene_name(case)
    print_dir = build.print_dir(case)

    # Does print/ hold what the scripts make today? Compare fresh STLs byte for byte.
    sync = {}
    with tempfile.TemporaryDirectory() as tmp:
        for part in case.parts:
            for colour, solid in part.printed().items():
                fresh = Path(tmp) / f"{part.name}.{colour}.stl"
                gc.export_stl(solid, str(fresh), tolerance=0.02, angular_tolerance=0.2)
                there = print_dir / fresh.name
                sync[fresh.name] = "missing" if not there.exists() else "same" if sha(there) == sha(fresh) else "differs"

    seat, b = case.seat, case.seat.board
    # The RGB LED sits on the front of the 2.4" board and on the back of the 2.8": the clear part glows from there.
    led_z = seat.z_pcb_front + b.led_height if b.led_front else seat.z_pcb_back - b.led_height
    kit = {
        "case": case.name, "title": case.title, "board": b.key, "size": b.size, "folder": b.folder,
        "facts": {k: list(v) if isinstance(v, tuple) else v for k, v in case.facts.items()},
        "parts": {p.name: {"colours": list(p.solids), "explode": list(p.explode), "count": p.count,
                           "assembled": p.assembled, "note": p.note, "lay": lay_matrix(p),
                           "size": [round(x, 2) for x in _size(p)]} for p in case.parts},
        "seat": {"out": [seat.out_x, seat.out_y, seat.depth], "z_cover_out": seat.z_cover_out, "face": seat.face,
                 "led": [b.led[0], b.led[1], led_z], "sensor": list(b.sensor),
                 "usb": [-b.length / 2, b.usb_y, seat.z_pcb_back - b.usb_drop],
                 "buttons": [list(x) for x in b.buttons], "holes": [b.hole_pitch_x, b.hole_pitch_y],
                 "bar": [gc.BAR_X, (gc.BAR_Y0 + gc.BAR_Y1) / 2], "window": list(seat.window), "screen_x": b.screen_x},
        "print_sync": sync,
        "print_files": {f.name: sha(f) for f in sorted(print_dir.glob("*")) if f.is_file()} if print_dir.exists() else {},
        "scene_files": {f.name: sha(f) for f in sorted(folder.glob("*.stl"))},
    }
    (folder / "kit.json").write_text(json.dumps(kit, indent=1))
    same = sum(v == "same" for v in sync.values())
    print(f"{case.title} {b.size}: kit.json written; print/ matches the scripts for {same} of {len(sync)} files")


def _size(part):
    boxes = [s.bounding_box() for s in part.printed().values()]
    return (max(b.max.X for b in boxes) - min(b.min.X for b in boxes),
            max(b.max.Y for b in boxes) - min(b.min.Y for b in boxes),
            max(b.max.Z for b in boxes))


if __name__ == "__main__":
    main()
