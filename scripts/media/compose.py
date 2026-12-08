#!/usr/bin/env python3
"""Puts filmed wall frames (bare screens, as /v1/wall/screenshot?bezels=0
returns them) into the painted board bezels on the painted desk, and marks
the taps. Run with Pillow: `uv run --with pillow python -I compose.py ...`.

    compose.py FRAMES_DIR OUT_DIR --wall WALL.json --bezel BEZEL.png --screen X,Y
               [--scale N] [--backdrop IMG] [--size W,H] [--from A] [--to B]

WALL.json is GET /v1/wall (each board's rect on the wall canvas). BEZEL.png
is one board's bezel with the 320x240 screen at X,Y times --scale (the screen
is magnified by whole factors, nearest neighbour). taps.json in FRAMES_DIR
(written by film.py) places the touch marks.
"""
import argparse
import json
import os

from PIL import Image, ImageDraw, ImageFilter

ap = argparse.ArgumentParser()
ap.add_argument("frames")
ap.add_argument("out")
ap.add_argument("--wall", required=True)
ap.add_argument("--bezel", required=True)
ap.add_argument("--screen", required=True)
ap.add_argument("--scale", type=int, default=1)
ap.add_argument("--margin", type=int, default=8, help="the bare wall picture's margin around the canvas (WallPicture)")
ap.add_argument("--backdrop")
ap.add_argument("--size")
ap.add_argument("--caption", help="a line of text under the boards")
ap.add_argument("--font", help="TTF for the caption")
ap.add_argument("--every", type=int, default=1, help="keep every Nth frame up to --fast-until (a faster part)")
ap.add_argument("--fast-until", type=int, default=-1)
ap.add_argument("--from", dest="first", type=int, default=0)
ap.add_argument("--to", dest="last", type=int, default=10**9)
a = ap.parse_args()

k = a.scale
sx, sy = (int(v) for v in a.screen.split(","))
bezel = Image.open(a.bezel).convert("RGBA")
boards = [b for b in json.load(open(a.wall))["wall"]["boards"]]
# Board bezel origins on the wall canvas (magnified), from each screen's rect.
places = [(b["rect"]["x"] * k - sx, b["rect"]["y"] * k - sy, b) for b in boards]
minx = min(p[0] for p in places); miny = min(p[1] for p in places)
maxx = max(p[0] for p in places) + bezel.width; maxy = max(p[1] for p in places) + bezel.height
wall_w, wall_h = maxx - minx, maxy - miny
W, H = (int(v) for v in a.size.split(",")) if a.size else (wall_w, wall_h)
ox, oy = (W - wall_w) // 2 - minx, (H - wall_h) // 2 - miny

# The still part: desk, the boards' shadows. The bezels go on top of the
# screens in every frame (their glass edge overlaps the picture slightly).
if a.backdrop:
    bg = Image.open(a.backdrop).convert("RGB")
    s = max(W / bg.width, H / bg.height)
    bg = bg.resize((round(bg.width * s), round(bg.height * s)), Image.LANCZOS)
    bg = bg.crop(((bg.width - W) // 2, (bg.height - H) // 2, (bg.width - W) // 2 + W, (bg.height - H) // 2 + H))
else:
    bg = Image.new("RGB", (W, H), (12, 12, 16))
shadow = Image.new("L", (W, H), 0)
for x, y, _ in places:
    shadow.paste(bezel.getchannel("A"), (x + ox, y + oy + 10 * k))
shadow = shadow.filter(ImageFilter.GaussianBlur(14 * k)).point(lambda v: int(v * 0.75))
under = Image.composite(Image.new("RGB", (W, H), (0, 0, 0)), bg, shadow)
over = Image.new("RGBA", (W, H), (0, 0, 0, 0))
for x, y, _ in places:
    over.alpha_composite(bezel, (x + ox, y + oy))
if a.caption:
    from PIL import ImageFont
    font = ImageFont.truetype(a.font, 15 * k)
    ImageDraw.Draw(over).text((W // 2, oy + maxy + (H - wall_h) // 4), a.caption, font=font,
                              fill=(160, 200, 214, 255), anchor="mm")

taps = []
tp = os.path.join(a.frames, "taps.json")
if os.path.exists(tp):
    taps = json.load(open(tp))


def mark(img, tap, age):
    """A touch: a finger-sized dot for 0.4 s before the tap lands (the
    engine answers within a frame, so the mark has to come first), then a
    ring that opens and fades."""
    r = tap["rect"] or {"x": 0, "y": 0}
    cx = ox + (r["x"] + tap["x"]) * k
    cy = oy + (r["y"] + tap["y"]) * k
    t = max(age, 0) / 7.0
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    if age < 0:
        rad = (13 - 1.5 * (age + 4)) * k
        d.ellipse((cx - rad, cy - rad, cx + rad, cy + rad), fill=(240, 255, 255, 110), outline=(240, 255, 255, 230), width=max(2, 2 * k))
    else:
        alpha = int(255 * (1 - t) ** 1.5)
        rad = (9 + 22 * t) * k
        d.ellipse((cx - rad, cy - rad, cx + rad, cy + rad), outline=(220, 255, 255, alpha), width=max(2, int(3 * k)))
    glow = layer.filter(ImageFilter.GaussianBlur(4 * k))
    img.alpha_composite(glow)
    img.alpha_composite(layer)


os.makedirs(a.out, exist_ok=True)
names = sorted(f for f in os.listdir(a.frames) if f.endswith(".png") and f[:-4].isdigit())
n = 0
for i, name in enumerate(names):
    if i < a.first or i > a.last:
        continue
    if i <= a.fast_until and i % a.every:
        continue
    wall = Image.open(os.path.join(a.frames, name)).convert("RGB")
    frame = under.copy().convert("RGBA")
    for x, y, b in places:
        r = b["rect"]
        m = a.margin
        part = wall.crop((r["x"] + m, r["y"] + m, r["x"] + m + 320, r["y"] + m + 240))
        if k > 1:
            part = part.resize((320 * k, 240 * k), Image.NEAREST)
        frame.paste(part, (x + ox + sx, y + oy + sy))
    frame.alpha_composite(over)
    for tap in taps:
        age = i - tap["frame"]
        if -4 <= age < 7:
            mark(frame, tap, age)
    frame.convert("RGB").save(os.path.join(a.out, "%05d.png" % n))
    n += 1
print("%d frames, %dx%d" % (n, W, H))
