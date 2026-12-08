#!/usr/bin/env python3
"""The video figure: the source frame next to what the board itself shows,
from `glancectl play FILE --capture DIR` (pairs tNNN.NN-source.png and
tNNN.NN-board.png, the board's pixels after the JPEG link). Run with Pillow.

    side_by_side.py CAPTURE_DIR OUT_DIR --bezel BEZEL.png --screen X,Y
                    --backdrop IMG --font TTF [--label-left T] [--label-right T]
"""
import argparse
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ap = argparse.ArgumentParser()
ap.add_argument("captures")
ap.add_argument("out")
ap.add_argument("--bezel", required=True)
ap.add_argument("--screen", required=True)
ap.add_argument("--backdrop", required=True)
ap.add_argument("--font", required=True)
ap.add_argument("--label-left", default="THE FILE")
ap.add_argument("--label-right", default="THE BOARD")
a = ap.parse_args()

sx, sy = (int(v) for v in a.screen.split(","))
bezel = Image.open(a.bezel).convert("RGBA")
W, H = 1760, 690
src_w, src_h = 640, 480
gap = 70
left_x = (W - (src_w + gap + bezel.width)) // 2
top = 40
board_x, board_y = left_x + src_w + gap, top
src_y = board_y + sy  # the photo lines up with the board's glass

bg = Image.open(a.backdrop).convert("RGB")
s = max(W / bg.width, H / bg.height)
bg = bg.resize((round(bg.width * s), round(bg.height * s)), Image.LANCZOS)
bg = bg.crop(((bg.width - W) // 2, (bg.height - H) // 2, (bg.width - W) // 2 + W, (bg.height - H) // 2 + H))
shadow = Image.new("L", (W, H), 0)
shadow.paste(bezel.getchannel("A"), (board_x, board_y + 12))
shadow.paste(255, (left_x, src_y + 12, left_x + src_w, src_y + 12 + src_h))
shadow = shadow.filter(ImageFilter.GaussianBlur(16)).point(lambda v: int(v * 0.7))
base = Image.composite(Image.new("RGB", (W, H), (0, 0, 0)), bg, shadow).convert("RGBA")
font = ImageFont.truetype(a.font, 24)
d = ImageDraw.Draw(base)
label_y = board_y + bezel.height + 30
d.text((left_x + src_w // 2, label_y), a.label_left, font=font, fill=(160, 200, 214), anchor="mm")
d.text((board_x + sx + 320, label_y), a.label_right, font=font, fill=(160, 200, 214), anchor="mm")

stamps = sorted({f.split("-")[0] for f in os.listdir(a.captures) if f.endswith("-board.png")})
os.makedirs(a.out, exist_ok=True)
for n, t in enumerate(stamps):
    frame = base.copy()
    src = Image.open(os.path.join(a.captures, t + "-source.png")).convert("RGB").resize((src_w, src_h), Image.LANCZOS)
    frame.paste(src, (left_x, src_y))
    board = Image.open(os.path.join(a.captures, t + "-board.png")).convert("RGB").resize((640, 480), Image.NEAREST)
    frame.paste(board, (board_x + sx, board_y + sy))
    frame.alpha_composite(bezel, (board_x, board_y))
    frame.convert("RGB").save(os.path.join(a.out, "%05d.png" % n))
print(len(stamps), "frames")
