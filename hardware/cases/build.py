#!/usr/bin/env python3
"""Build, check and prepare pictures for every Glance case.

    uv run --with build123d==0.14.0 python hardware/cases/build.py [case ...] [--board KEY] [--check] [--no-write] [--scenes DIR]

Without names it does the whole family, for both boards. It writes each
case's print files to hardware/cases/<case>/print/ for the 2.4" board and to
print/2.8in/ for the 2.8" one (one STL per colour, a STEP and a 3MF per part,
turned the way they print, lowest point at z = 0). `--board 2432s024` or
`--board 2432s028` does one board only. `--check` runs the CAD checks (needs
trimesh, rtree, shapely and networkx for the walls and the layers: add
`--with trimesh --with rtree --with shapely --with networkx`). `--scenes DIR` writes
the assembled parts and a scene description that common/render.py turns into
pictures with Blender: DIR/<case>/ for the 2.4", DIR/<case>-2.8in/ for the 2.8".
"""
from __future__ import annotations

import importlib
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "common"))

import glance_case as gc  # noqa: E402

FAMILY = ("pod", "link", "terminal", "console", "radio")
BOARDS = tuple(gc.BOARDS)                     # "2432s024", "2432s028"


def load(name: str, board: str = "2432s024") -> gc.Case:
    sys.path.insert(0, str(HERE / name))
    try:
        return importlib.import_module(name).build(board)
    finally:
        sys.path.pop(0)


def print_dir(case: gc.Case) -> Path:
    """print/ for the 2.4" board, print/2.8in/ for the 2.8"."""
    folder = case.seat.board.folder
    return HERE / case.name / "print" / folder if folder else HERE / case.name / "print"


def scene_name(case: gc.Case) -> str:
    folder = case.seat.board.folder
    return f"{case.name}-{folder}" if folder else case.name


def label(case: gc.Case) -> str:
    return f"{case.title} {case.seat.board.size}"


def write_prints(case: gc.Case, out: Path):
    print(f"{label(case)}: print files in {out.relative_to(HERE.parent.parent) if out.is_relative_to(HERE.parent.parent) else out}")
    for old in list(out.glob("*.stl")) + list(out.glob("*.step")) + list(out.glob("*.3mf")):
        old.unlink()
    for part in case.parts:
        gc.write(out, part.name, part.printed(), size=case.seat.board.folder)


def write_scenes(case: gc.Case, out: Path):
    """Assembled STLs and scene.json for the picture script."""
    folder = out / scene_name(case)
    folder.mkdir(parents=True, exist_ok=True)
    used = {item["part"] for view in case.views.values() for item in view["items"]}
    files = {}
    for part in case.parts:
        if part.name not in used:
            continue
        files[part.name] = {"colours": list(part.solids), "explode": list(part.explode)}
        for colour, solid in part.solids.items():
            gc.export_stl(solid, str(folder / f"{part.name}.{colour}.stl"), tolerance=0.02, angular_tolerance=0.2)
    seat, b = case.seat, case.seat.board
    scene = {
        "case": scene_name(case), "parts": files, "views": case.views,
        "palette": {k: {"rgb": list(v[0]), "rough": v[1]} for k, v in gc.PALETTE.items()},
        "board": {"pcb": [b.length, b.width, b.thickness], "glass": [*b.glass, b.stack - 0.5], "glass_x": b.glass_x,
                  "screen": [b.screen_w, b.screen_h], "screen_x": b.screen_x, "z_pcb_front": seat.z_pcb_front,
                  "stack": b.stack, "usb_y": b.usb_y,
                  "back": [[p.name, p.x0, p.x1, p.y0, p.y1, p.height] for p in b.shown()],
                  # For the pictures only (older readers ignore them):
                  "key": b.key, "size": b.size, "holes": [list(h) for h in gc.holes(b)], "hole_d": b.hole_d,
                  "corner": b.corner, "notch": list(b.notch) if b.notch else None,
                  "front": [[p.name, p.x0, p.x1, p.y0, p.y1, p.height] for p in b.shown(b.front)],
                  "led": list(b.led), "led_front": b.led_front},
        "case_name": case.name, "size": b.size, "folder": b.folder,
    }
    (folder / "scene.json").write_text(json.dumps(scene, indent=1))
    print(f"{label(case)}: scene in {folder}")


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    check = "--check" in argv
    write = "--no-write" not in argv
    scenes = None
    if "--scenes" in argv:
        scenes = Path(argv[argv.index("--scenes") + 1])
        del argv[argv.index("--scenes"):argv.index("--scenes") + 2]
    boards = list(BOARDS)
    while "--board" in argv:
        i = argv.index("--board")
        value = argv[i + 1]
        del argv[i:i + 2]
        boards = list(BOARDS) if value == "all" else [gc.board(value).key]
    names = [a for a in argv if not a.startswith("--")] or list(FAMILY)
    failed = 0
    for board in boards:
        for name in names:
            case = load(name, board)
            if write:
                write_prints(case, print_dir(case))
            if scenes:
                write_scenes(case, scenes)
            if check:
                import checks
                print(f"{label(case)}: checks")
                for row, ok, detail in checks.check_case(case):
                    failed += not ok
                    print(f"  {'ok  ' if ok else 'FAIL'} {row}: {detail}")
    if check:
        print("all checks passed" if not failed else f"{failed} check(s) FAILED")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
