#!/usr/bin/env python3
"""Build, check and prepare pictures for every Glance case.

    uv run --with build123d==0.14.0 python hardware/cases/build.py [case ...] [--check] [--no-write] [--scenes DIR]

Without names it does the whole family. It writes each case's print files
to hardware/cases/<case>/print/ (one STL per colour, a STEP and a 3MF per
part, turned the way they print, lowest point at z = 0). `--check` runs the CAD
checks (needs trimesh for the wall thickness: add `--with trimesh`).
`--scenes DIR` writes the assembled parts and a scene description that
common/render.py turns into pictures with Blender.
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


def load(name: str) -> gc.Case:
    sys.path.insert(0, str(HERE / name))
    try:
        return importlib.import_module(name).build()
    finally:
        sys.path.pop(0)


def write_prints(case: gc.Case, out: Path):
    print(f"{case.title}: print files in {out.relative_to(HERE.parent.parent) if out.is_relative_to(HERE.parent.parent) else out}")
    for old in list(out.glob("*.stl")) + list(out.glob("*.step")) + list(out.glob("*.3mf")):
        old.unlink()
    for part in case.parts:
        gc.write(out, part.name, part.printed())


def write_scenes(case: gc.Case, out: Path):
    """Assembled STLs and scene.json for the picture script."""
    folder = out / case.name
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
        "case": case.name, "parts": files, "views": case.views,
        "palette": {k: {"rgb": list(v[0]), "rough": v[1]} for k, v in gc.PALETTE.items()},
        "board": {"pcb": [b.length, b.width, b.thickness], "glass": [*b.glass, b.stack - 0.5], "glass_x": b.glass_x,
                  "screen": [b.screen_w, b.screen_h], "screen_x": b.screen_x, "z_pcb_front": seat.z_pcb_front,
                  "stack": b.stack, "usb_y": b.usb_y,
                  "back": [[p.name, p.x0, p.x1, p.y0, p.y1, p.height] for p in b.back]},
    }
    (folder / "scene.json").write_text(json.dumps(scene, indent=1))
    print(f"{case.title}: scene in {folder}")


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    check = "--check" in argv
    write = "--no-write" not in argv
    scenes = None
    if "--scenes" in argv:
        scenes = Path(argv[argv.index("--scenes") + 1])
        del argv[argv.index("--scenes"):argv.index("--scenes") + 2]
    names = [a for a in argv if not a.startswith("--")] or list(FAMILY)
    failed = 0
    for name in names:
        case = load(name)
        if write:
            write_prints(case, HERE / name / "print")
        if scenes:
            write_scenes(case, scenes)
        if check:
            import checks
            print(f"{case.title}: checks")
            for label, ok, detail in checks.check_case(case):
                failed += not ok
                print(f"  {'ok  ' if ok else 'FAIL'} {label}: {detail}")
    if check:
        print("all checks passed" if not failed else f"{failed} check(s) FAILED")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
