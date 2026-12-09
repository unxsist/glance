#!/usr/bin/env python3
"""The pages that play on the site's boards: simulator frames -> one strip per page.

    uv run --with pillow python docs/site/tools/build_screens.py FRAMES_DIR OUT_DIR

FRAMES_DIR holds `glance-sim frames <id> --scale 1 --out FRAMES_DIR/<id>` for
every id named below (numbered 320x240 PNGs; see tools/README.md for the
commands). Every picture is the real renderer with its sample data. Nothing is
drawn here. The only changes are the ones listed per page under "ops", and they
only take brand names out, the way the UI mock-ups and the marketing kit did:

  rows    copy a band of rows from the same frame of another page of the simulator
  clone   copy a rectangle of the same frame over another place in it

Per page this writes OUT_DIR/<page>.webp, the page's different frames one under
the other (lossless), OUT_DIR/<page>.png, its first frame, and OUT_DIR/pages.json:
for each page its title and the order and duration in which the frames play.
"""
from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

from PIL import Image

W, H = 320, 240

# id on the site -> where it comes from. fps is the rate the frames were rendered at.
PAGES = [
    # The agent list of the simulator, with its first row replaced by the third row of
    # the three-agent sample (the first row's title names a payment company).
    dict(id="agents", src="cockpit", fps=10, title="Agents", ops=[("rows", "cockpit-agents", 172, 53, 66)]),
    dict(id="permission", src="cockpit-agents-permission-claude", fps=10, title="Permission"),
    dict(id="pet", src="pet-day", fps=5, title="Pet"),
    dict(id="limits", src="limits", fps=10, title="Plan limits"),
    dict(id="pulse", src="pulse", fps=10, title="Pulse"),
    dict(id="deck", src="deck-custom", fps=10, title="Deck"),
    dict(id="deck-home", src="deck-home", fps=10, title="Home keys"),
    dict(id="deck-desk", src="deck", fps=10, title="Desk keys"),
    # The sample printer is named after its model: the name is painted out of the header.
    dict(id="printer", src="printer", fps=10, title="Printer", ops=[("clone", 60, 3, 32, 19, 14, 3)]),
    # The aircraft's maker and model in words: painted out. Callsign, type code and route stay.
    dict(id="overhead", src="overhead", fps=10, title="Overhead", ops=[("clone", 205, 63, 88, 9, 205, 80)]),
    # The header names the music player: painted out, as in the mock-ups.
    dict(id="playing", src="playing-color", fps=10, title="Now playing", ops=[("clone", 165, 3, 75, 15, 240, 3)]),
    dict(id="playing-b", src="playing-ambient", fps=10, title="Now playing", ops=[("clone", 165, 3, 75, 15, 240, 3)]),
    dict(id="orbital", src="clock-orbital", fps=10, title="Orbital clock"),
    dict(id="matrix", src="matrix", fps=10, title="Rain"),
    dict(id="focus", src="focus-running", fps=10, title="Focus"),
]


def frames_of(folder: Path):
    files = sorted(folder.glob("*.png"))
    if not files:
        raise SystemExit(f"no frames in {folder}")
    return files


def build(page: dict, frames_dir: Path, out: Path) -> dict:
    files = frames_of(frames_dir / page["src"])
    others = {op[1]: frames_of(frames_dir / op[1]) for op in page.get("ops", []) if op[0] == "rows"}
    tiles, order, seen = [], [], {}
    for i, f in enumerate(files):
        im = Image.open(f).convert("RGB")
        if im.size != (W, H):
            raise SystemExit(f"{f}: {im.size}, expected {W}x{H}")
        for op in page.get("ops", []):
            if op[0] == "rows":
                _, src, sy, h, dy = op
                other = Image.open(others[src][min(i, len(others[src]) - 1)]).convert("RGB")
                im.paste(other.crop((0, sy, W, sy + h)), (0, dy))
            elif op[0] == "clone":
                _, sx, sy, w, h, dx, dy = op
                im.paste(im.crop((sx, sy, sx + w, sy + h)), (dx, dy))
        key = hashlib.sha1(im.tobytes()).hexdigest()
        if key not in seen:
            seen[key] = len(tiles)
            tiles.append(im)
        order.append(seen[key])
    ms = round(1000 / page["fps"])
    seq = []
    for t in order:
        if seq and seq[-1][0] == t:
            seq[-1][1] += ms
        else:
            seq.append([t, ms])
    strip = Image.new("RGB", (W, H * len(tiles)))
    for n, im in enumerate(tiles):
        strip.paste(im, (0, n * H))
    strip.save(out / f"{page['id']}.webp", lossless=True, quality=100, method=6, exact=True)
    tiles[0].save(out / f"{page['id']}.png", optimize=True)
    size = (out / f"{page['id']}.webp").stat().st_size
    print(f"{page['id']:12s} {len(files):4d} frames, {len(tiles):3d} different, {size / 1024:6.0f} KB")
    entry = {"title": page["title"], "tiles": len(tiles), "bytes": size}
    if len(tiles) > 1:
        entry["seq"] = seq
    return entry


def main(argv):
    if len(argv) != 2:
        raise SystemExit(__doc__)
    frames_dir, out = Path(argv[0]), Path(argv[1])
    out.mkdir(parents=True, exist_ok=True)
    pages = {p["id"]: build(p, frames_dir, out) for p in PAGES}
    (out / "pages.json").write_text(json.dumps({"width": W, "height": H, "pages": pages}, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main(sys.argv[1:])
