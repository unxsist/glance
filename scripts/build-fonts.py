#!/usr/bin/env -S uv run --quiet --with pillow --with fonttools python
"""Builds app/Assets/fonts/*.gfont from the sources in art/fonts-src.

A .gfont is JSON: line metrics, a glyph table keyed by code point, and one
base64 blob of 8-bit coverage for all glyphs. Pixel fonts (BDF) come out
1-bit crisp; TrueType fonts are rasterised with antialiasing at a fixed size.

Add a font by adding a line to FONTS and running this script.
"""
import base64
import json
import sys
from pathlib import Path

from fontTools.ttLib import TTFont
from PIL import ImageFont

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "art" / "fonts-src"
OUT = ROOT / "app" / "Assets" / "fonts"

ASCII = "".join(chr(c) for c in range(32, 127))
EXTRA = "…·•°×÷±→←↑↓▲▼◆■□●○✓✗─│┌┐└┘├┤▶◀█▓▒░µ€"
DIGITS = "0123456789:.%$-+/ "

# name, source file, pixel size (TrueType only), weight (variable fonts only), characters
FONTS = [
    ("pixel-5x8", "spleen-5x8.bdf", None, None, None),
    ("pixel-6x12", "spleen-6x12.bdf", None, None, None),
    ("pixel-8x16", "spleen-8x16.bdf", None, None, None),
    ("pixel-12x24", "spleen-12x24.bdf", None, None, None),
    ("mono-12", "ShareTechMono-Regular.ttf", 12, None, ASCII + EXTRA),
    ("mono-14", "ShareTechMono-Regular.ttf", 14, None, ASCII + EXTRA),
    ("label-12", "ChakraPetch-Medium.ttf", 12, None, ASCII + EXTRA),
    ("label-14", "ChakraPetch-Medium.ttf", 14, None, ASCII + EXTRA),
    ("label-bold-14", "ChakraPetch-Bold.ttf", 14, None, ASCII + EXTRA),
    ("label-bold-18", "ChakraPetch-Bold.ttf", 18, None, ASCII + EXTRA),
    ("display-14", "Orbitron.ttf", 14, 700, ASCII + EXTRA),
    ("display-18", "Orbitron.ttf", 18, 800, ASCII + EXTRA),
    ("display-24", "Orbitron.ttf", 24, 800, ASCII + EXTRA),
    ("display-36", "Orbitron.ttf", 36, 900, ASCII),
    ("display-56", "Orbitron.ttf", 56, 900, DIGITS + "APM"),
    ("display-80", "Orbitron.ttf", 80, 900, DIGITS),
    ("display-176", "Orbitron.ttf", 176, 900, DIGITS),  # wall clock: two digits a board
]


def pack(name, ascent, descent, glyphs):
    """glyphs: {codepoint: (w, h, xoff, yoff, advance, coverage bytes)}"""
    blob = bytearray()
    table = {}
    for code in sorted(glyphs):
        w, h, x, y, adv, cov = glyphs[code]
        table[str(code)] = {"w": w, "h": h, "x": x, "y": y, "a": adv, "o": len(blob)}
        blob += cov
    return {
        "name": name,
        "ascent": ascent,
        "descent": descent,
        "glyphs": table,
        "coverage": base64.b64encode(bytes(blob)).decode(),
    }


def build_bdf(name, path):
    ascent = descent = 0
    glyphs = {}
    lines = path.read_text(encoding="latin-1").splitlines()
    i = 0
    while i < len(lines):
        parts = lines[i].split()
        if not parts:
            i += 1
            continue
        if parts[0] == "FONT_ASCENT":
            ascent = int(parts[1])
        elif parts[0] == "FONT_DESCENT":
            descent = int(parts[1])
        elif parts[0] == "STARTCHAR":
            code = adv = None
            w = h = xoff = yoff = 0
            while not lines[i].startswith("BITMAP"):
                p = lines[i].split()
                if p[0] == "ENCODING":
                    code = int(p[1])
                elif p[0] == "DWIDTH":
                    adv = int(p[1])
                elif p[0] == "BBX":
                    w, h, xoff, yoff = (int(v) for v in p[1:5])
                i += 1
            rows = []
            i += 1
            while not lines[i].startswith("ENDCHAR"):
                rows.append(lines[i].strip())
                i += 1
            cov = bytearray()
            for row in rows[:h]:
                bits = int(row, 16) if row else 0
                total = len(row) * 4
                for col in range(w):
                    cov.append(255 if (bits >> (total - 1 - col)) & 1 else 0)
            if code is not None and code >= 0:
                glyphs[code] = (w, h, xoff, yoff, adv if adv is not None else w, bytes(cov))
        i += 1
    return pack(name, ascent, descent, glyphs)


def build_ttf(name, path, size, weight, chars):
    font = ImageFont.truetype(str(path), size)
    if weight is not None:
        font.set_variation_by_axes([weight])
    supported = set(TTFont(str(path)).getBestCmap().keys())
    ascent, descent = font.getmetrics()
    glyphs = {}
    for ch in dict.fromkeys(chars):
        if ord(ch) not in supported:
            continue
        advance = round(font.getlength(ch))
        box = font.getbbox(ch, anchor="ls")  # relative to the pen on the baseline
        mask = font.getmask(ch, mode="L")
        w, h = mask.size
        if w == 0 or h == 0 or box is None:
            glyphs[ord(ch)] = (0, 0, 0, 0, advance, b"")
            continue
        glyphs[ord(ch)] = (w, h, box[0], -box[1] - h, advance, bytes(mask))
    return pack(name, ascent, descent, glyphs)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    only = set(sys.argv[1:])
    for name, source, size, weight, chars in FONTS:
        if only and name not in only:
            continue
        path = SRC / source
        data = build_bdf(name, path) if source.endswith(".bdf") else build_ttf(name, path, size, weight, chars)
        (OUT / f"{name}.gfont").write_text(json.dumps(data, separators=(",", ":")))
        print(f"{name}: {len(data['glyphs'])} glyphs, line {data['ascent']}+{data['descent']}")


if __name__ == "__main__":
    main()
