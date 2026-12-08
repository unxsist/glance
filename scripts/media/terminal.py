#!/usr/bin/env python3
"""A board next to a terminal transcript (for features whose proof is a
command's real output, such as Wi-Fi). Run with Pillow.

    terminal.py SCREEN.png TRANSCRIPT.txt OUT.png --bezel BEZEL.png --screen X,Y
                --backdrop IMG --font TTF

Lines of TRANSCRIPT starting with "$ " are commands (drawn brighter).
"""
import argparse

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ap = argparse.ArgumentParser()
ap.add_argument("screen")
ap.add_argument("transcript")
ap.add_argument("out")
ap.add_argument("--bezel", required=True)
ap.add_argument("--screen-at", dest="at", required=True)
ap.add_argument("--backdrop", required=True)
ap.add_argument("--font", required=True)
a = ap.parse_args()

sx, sy = (int(v) for v in a.at.split(","))
bezel = Image.open(a.bezel).convert("RGBA")
import textwrap
lines = []
for raw in open(a.transcript).read().rstrip("\n").split("\n"):
    # A terminal about 56 columns wide, as a narrow window would wrap it.
    lines += textwrap.wrap(raw, 56, subsequent_indent="  ", break_on_hyphens=False) or [""]
font = ImageFont.truetype(a.font, 26)
lh = 38
text_w = max(font.getlength(l) for l in lines)
pad = 30
term_w, term_h = int(text_w + 2 * pad), len(lines) * lh + 2 * pad
gap = 56
W = 60 + bezel.width + gap + term_w + 60
H = max(bezel.height, term_h) + 100
bx, by = 60, (H - bezel.height) // 2
tx, ty = bx + bezel.width + gap, (H - term_h) // 2

bg = Image.open(a.backdrop).convert("RGB")
s = max(W / bg.width, H / bg.height)
bg = bg.resize((round(bg.width * s), round(bg.height * s)), Image.LANCZOS)
bg = bg.crop(((bg.width - W) // 2, (bg.height - H) // 2, (bg.width - W) // 2 + W, (bg.height - H) // 2 + H))
shadow = Image.new("L", (W, H), 0)
shadow.paste(bezel.getchannel("A"), (bx, by + 12))
shadow.paste(255, (tx, ty + 12, tx + term_w, ty + 12 + term_h))
shadow = shadow.filter(ImageFilter.GaussianBlur(16)).point(lambda v: int(v * 0.7))
img = Image.composite(Image.new("RGB", (W, H), (0, 0, 0)), bg, shadow).convert("RGBA")

screen = Image.open(a.screen).convert("RGB").resize((640, 480), Image.NEAREST)
img.paste(screen, (bx + sx, by + sy))
img.alpha_composite(bezel, (bx, by))

term = Image.new("RGBA", (term_w, term_h), (4, 7, 11, 238))
d = ImageDraw.Draw(term)
d.rectangle((0, 0, term_w - 1, term_h - 1), outline=(0, 240, 255, 70))
for i, line in enumerate(lines):
    cmd = line.startswith("$ ")
    d.text((pad, pad + i * lh), line, font=font, fill=(0, 240, 255, 255) if cmd else (196, 232, 242, 255))
img.alpha_composite(term, (tx, ty))
img.convert("RGB").save(a.out)
