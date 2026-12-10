"""`kit photos <case>`: the pictures made from photos of a real print.

The photos and how to crop them live beside the pictures, in
<kit output>/photos/<case>/photos.json (the photos are the owner's, so they
stay out of the repository):

    {
      "cover": "clock.jpg",                    the cover's photo
      "crop": {"cover": [x0, y0, x1, y1],      what must be in each frame, in the photo's
               "tall": [...],                  pixels; widened about its middle to the
               "page": [...]},                 frame's ratio
      "pages": [["clock.jpg", "CLOCK", "The time, ..."], ...],   the pages sheet, 2 x 2
      "hide": {"clock.jpg": [[x0, y0, x1, y1]]}                  blurred: a third-party
    }                                                             mark in the background

It writes, in makerworld/<case>/: 01-cover.jpg (4:3), 00-cover-phone-3x4.jpg
(the phone app's 3:4 cover) and 02-pages.jpg. `compose.case` puts the cover
and the pages first in the Printables set too.

MakerWorld allows "moderate enhancements to the background, lighting, and
similar elements of a real printed photo" on a cover, as long as material,
colours and structure stay as printed (see SPECS.md). So the photo itself
gets a crop, a scale and a light vignette, and nothing else, except a blur
over a region listed under "hide". Everything around it (the dark panel, the
type, the logo) is laid beside the photo, not over the print.
"""
from __future__ import annotations

import json

from PIL import Image, ImageDraw, ImageFilter, ImageOps

import compose as C
import kit

BG = (6, 9, 13)
GRID = (12, 18, 24)
TAG = "PHOTO OF THE PRINT"
# What the cover says the case has: the same claims as the renders' callouts.
FEATURES = [("CLICK-ON COVER", "Sprung latches and tabs, no screws"),
            ("PRINTED GRAPHICS", "In the print's colours: no paint, no stickers"),
            ("LIGHT BAR", "Carries the board's RGB LED to the front")]


def config(name):
    p = kit.OUT / "photos" / name / "photos.json"
    return json.loads(p.read_text()) if p.exists() else None


def photo(name, cfg, file):
    """The photo upright and in sRGB (a phone may write Display P3), with the "hide" regions blurred."""
    import io
    from PIL import ImageCms
    src = Image.open(kit.OUT / "photos" / name / file)
    icc = src.info.get("icc_profile")
    img = ImageOps.exif_transpose(src).convert("RGB")
    if icc:
        prof = ImageCms.ImageCmsProfile(io.BytesIO(icc))
        if "srgb" not in ImageCms.getProfileDescription(prof).lower():
            img = ImageCms.profileToProfile(img, prof, ImageCms.createProfile("sRGB"), outputMode="RGB")
    for box in cfg.get("hide", {}).get(file, []):
        box = tuple(int(v) for v in box)
        img.paste(img.crop(box).filter(ImageFilter.GaussianBlur(max(8, (box[3] - box[1]) // 2))), box[:2])
    return img


def fit(img, box, size, what):
    """The crop around `box`, widened (or made taller) about its middle to the
    ratio of `size`, kept inside the photo, then scaled to `size`."""
    x0, y0, x1, y1 = box
    ratio = size[0] / size[1]
    w, h = x1 - x0, y1 - y0
    w, h = (h * ratio, h) if w / h < ratio else (w, w / ratio)
    W, H = img.size
    k = min(1.0, W / w, H / h)
    if k < 1.0:
        print(f"WARNING {what}: the photo is too small for this frame around the box; part of the box is cut")
        w, h = w * k, h * k
    cx = min(max((x0 + x1) / 2, w / 2), W - w / 2)
    cy = min(max((y0 + y1) / 2, h / 2), H - h / 2)
    if w < size[0] * 0.8:
        print(f"note {what}: {w:.0f} px of photo for {size[0]} px; a full-size original would be sharper")
    return img.crop((round(cx - w / 2), round(cy - h / 2), round(cx + w / 2), round(cy + h / 2))).resize(size, Image.LANCZOS)


def vignette(img, depth=0.9):
    w, h = img.size
    mask = Image.new("L", (w // 8, h // 8), 0)
    ImageDraw.Draw(mask).ellipse((-w // 24, -h // 24, w // 8 + w // 24, h // 8 + h // 24), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(w // 40)).resize((w, h))
    return Image.composite(img, Image.eval(img, lambda v: int(v * depth)), mask)


# ---- The parts of a layout --------------------------------------------------------------

def canvas(size, glow):
    """Near black with a faint grid, and a cyan light behind where the photo goes."""
    w, h = size
    img = Image.new("RGB", size, BG)
    d = ImageDraw.Draw(img)
    step = 80
    for x in range(step // 2, w, step):
        d.line((x, 0, x, h), fill=GRID)
    for y in range(step // 2, h, step):
        d.line((0, y, w, y), fill=GRID)
    for x in range(step // 2, w, step):                       # a small cross where the lines meet
        for y in range(step // 2, h, step):
            d.line((x - 5, y, x + 5, y), fill=(22, 32, 40))
            d.line((x, y - 5, x, y + 5), fill=(22, 32, 40))
    gx0, gy0, gx1, gy1 = glow
    light = Image.new("L", size, 0)
    ImageDraw.Draw(light).ellipse((gx0, gy0, gx1, gy1), fill=110)
    light = light.filter(ImageFilter.GaussianBlur(min(w, h) * 0.12))
    img = Image.composite(Image.new("RGB", size, (24, 92, 108)), img, light)
    edge = Image.new("L", size, 0)                            # corners fall off
    ImageDraw.Draw(edge).rectangle((0, 0, w, h), outline=255, width=int(min(w, h) * 0.06))
    edge = edge.filter(ImageFilter.GaussianBlur(min(w, h) * 0.08))
    return Image.composite(Image.new("RGB", size, (2, 3, 5)), img, edge)


def brackets(d, box, k=70, t=7, o=18, fill=C.CYAN):
    """HUD corner brackets just outside `box`, as on the case's bezel."""
    x0, y0, x1, y1 = box
    for cx, cy, sx, sy in ((x0 - o, y0 - o, 1, 1), (x1 + o, y0 - o, -1, 1), (x0 - o, y1 + o, 1, -1), (x1 + o, y1 + o, -1, -1)):
        xa, xb = sorted((cx, cx + sx * k))
        ya, yb = sorted((cy, cy + sy * k))
        d.rectangle((xa, cy - (t if sy < 0 else 0), xb, cy + (t if sy > 0 else 0)), fill=fill)
        d.rectangle((cx - (t if sx < 0 else 0), ya, cx + (t if sx > 0 else 0), yb), fill=fill)


def framed(img, ph, xy, halo=True):
    """The photo on the canvas, with a cyan glow round it and a hairline."""
    x, y = xy
    w, h = ph.size
    if halo:
        g = Image.new("L", img.size, 0)
        ImageDraw.Draw(g).rectangle((x - 8, y - 8, x + w + 8, y + h + 8), outline=255, width=14)
        g = g.filter(ImageFilter.GaussianBlur(34)).point(lambda v: int(v * 0.55))
        img = Image.composite(Image.new("RGB", img.size, C.CYAN), img, g)
    img.paste(ph, (x, y))
    ImageDraw.Draw(img, "RGBA").rectangle((x - 2, y - 2, x + w + 1, y + h + 1), outline=(*C.CYAN, 170), width=2)
    return img


def chip(d, xy, text, f, fill=C.CYAN, back=(4, 7, 10, 205), pad=(22, 12), line=True):
    """A label in a rounded box. Returns its width."""
    x, y = xy
    tw = d.textlength(text, font=f)
    a, b = f.getbbox("HX0\"")[1], f.getbbox("HX0\"")[3]
    box = (x, y, x + tw + 2 * pad[0], y + (b - a) + 2 * pad[1])
    d.rounded_rectangle(box, radius=(b - a) // 2 + pad[1] // 2, fill=back, outline=(*fill, 200) if line else None, width=2)
    d.text((x + pad[0], y + pad[1] - a), text, font=f, fill=(*fill, 255) if len(fill) == 3 else fill)
    return box[2] - box[0]


def tag(d, xy, f, text=TAG):
    """The line that says what the picture is, as the renders' line says they are renders."""
    return chip(d, xy, text, f, fill=(214, 226, 236), back=(4, 7, 10, 190), line=False)


def mark(img, height, xy):
    return C.put_mark(img, C.lockup(height), xy, halo=0)


def boards(d, x, y, f, gap=18, across=False):
    """The two boards as two chips, under each other or side by side."""
    w = chip(d, (x, y), f'2.4"  {C.BOARD}', f)
    h = f.getbbox("HX0\"")[3] - f.getbbox("HX0\"")[1] + 24
    if across:
        chip(d, (x + w + gap, y), f'2.8"  {C.BOARD_28}', f)
    else:
        chip(d, (x, y + h + gap), f'2.8"  {C.BOARD_28}', f)


def features(d, x, y, step, fh, fb, bullet=14):
    for i, (head, body) in enumerate(FEATURES):
        yy = y + i * step
        d.rectangle((x, yy + 8, x + bullet, yy + 8 + bullet), fill=C.CYAN)
        C.tracked(d, (x + bullet + 22, yy - 4), head, fh, (*C.CYAN, 255), tracking=4)
        d.text((x + bullet + 22, yy + 46), body, font=fb, fill=(*C.TEXT, 240))


# ---- The pictures -----------------------------------------------------------------------

def cover(name, cfg):
    """4:3: the brand and the case's words on the left, the photo on the right."""
    W, H = kit.STILL
    px, py, pw, ph = 940, 70, 1390, 1660
    img = canvas((W, H), (px - 200, py + 200, px + pw + 200, py + ph - 200))
    shot = vignette(fit(photo(name, cfg, cfg["cover"]), cfg["crop"]["cover"], (pw, ph), f"{name} cover"))
    img = framed(img, shot, (px, py))
    img = mark(img, 116, (110, 104)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (px, py, px + pw, py + ph))
    x = 112
    k = C.tracked(d, (x, 302), "PRINTABLE CASE", C.font("mono", 32), (*C.CYAN, 255), tracking=9)
    d.line((x + k + 30, 320, x + 720, 320), fill=(*C.CYAN, 120), width=2)
    C.tracked(d, (x - 8, 350), C.TITLES[name].upper(), C.font("head", 250), (*C.TEXT, 255), tracking=16)
    d.text((x, 650), C.HOOKS[name], font=C.font("body", 54), fill=(*C.TEXT, 245))
    features(d, x, 810, 165, C.font("head", 34), C.font("body", 33))
    C.tracked(d, (x, 1452), "FITS", C.font("mono", 28), (*C.DIM, 255), tracking=8)
    boards(d, x, 1500, C.font("mono", 40))
    tag(d, (px + 30, py + ph - 30 - 54), C.font("mono", 26))
    return img


def tall(name, cfg):
    """3:4 for the phone app: brand and name on top, the photo, the boards below."""
    W, H = kit.TALL
    px, py, pw, ph = 100, 620, 1600, 1400
    img = canvas((W, H), (px + 100, py + 100, px + pw - 100, py + ph - 100))
    shot = vignette(fit(photo(name, cfg, cfg.get("tall", cfg["cover"])), cfg["crop"]["tall"], (pw, ph), f"{name} phone cover"))
    img = framed(img, shot, (px, py))
    img = mark(img, 120, (104, 100)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (px, py, px + pw, py + ph))
    C.tracked(d, (96, 262), C.TITLES[name].upper(), C.font("head", 210), (*C.TEXT, 255), tracking=14)
    d.text((104, 500), C.HOOKS[name], font=C.font("body", 54), fill=(*C.TEXT, 245))
    C.tracked(d, (104, 2118), "  /  ".join(h for h, _ in FEATURES), C.font("mono", 34), (*C.CYAN, 255), tracking=4)
    boards(d, 100, 2196, C.font("mono", 38), gap=20, across=True)
    tag(d, (px + 30, py + ph - 30 - 54), C.font("mono", 26))
    return img


def pages(name, cfg):
    """4:3: the same print with four pages on its screen, 2 x 2, and what each page is."""
    W, H = kit.STILL
    gx, gy, gw, gh, gap = 940, 70, 1390, 1660, 26
    tw, th = (gw - gap) // 2, (gh - gap) // 2
    img = canvas((W, H), (gx - 200, gy + 200, gx + gw + 200, gy + gh - 200))
    shots = cfg["pages"][:4]
    for i, (file, label, _) in enumerate(shots):
        t = vignette(fit(photo(name, cfg, file), cfg["crop"]["page"], (tw, th), f"{name} page {label}"), 0.92)
        img = framed(img, t, (gx + (i % 2) * (tw + gap), gy + (i // 2) * (th + gap)), halo=False)
    img = mark(img, 100, (110, 104)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (gx, gy, gx + gw, gy + gh))
    for i, (_, label, _) in enumerate(shots):
        x, y = gx + (i % 2) * (tw + gap), gy + (i // 2) * (th + gap)
        chip(d, (x + 24, y + th - 24 - 62), label.upper(), C.font("head", 32))
    x = 112
    C.tracked(d, (x, 290), f"THE {C.TITLES[name].upper()}, RUNNING", C.font("mono", 32), (*C.CYAN, 255), tracking=9)
    C.tracked(d, (x - 4, 350), "ONE CASE,", C.font("head", 86), (*C.TEXT, 255), tracking=6)
    C.tracked(d, (x - 4, 456), "EVERY PAGE", C.font("head", 86), (*C.TEXT, 255), tracking=6)
    d.text((x, 616), "Glance shows its pages on the board; a", font=C.font("body", 36), fill=(*C.TEXT, 235))
    d.text((x, 662), "swipe goes to the next. One print, four pages.", font=C.font("body", 36), fill=(*C.TEXT, 235))
    fh, fb = C.font("head", 34), C.font("body", 33)
    for i, (_, label, text) in enumerate(shots):
        y = 790 + i * 150
        d.rectangle((x, y + 8, x + 14, y + 22), fill=C.CYAN)
        C.tracked(d, (x + 36, y - 4), label.upper(), fh, (*C.CYAN, 255), tracking=4)
        d.text((x + 36, y + 46), text, font=fb, fill=(*C.TEXT, 240))
    tag(d, (x - 22, 1650), C.font("mono", 26), "PHOTOS OF THE PRINT")
    return img


def build(name):
    """Write the photo pictures of one case. Returns {file name: picture} for compose."""
    cfg = config(name)
    if cfg is None:
        return {}
    out = {"01-cover.jpg": cover(name, cfg), "00-cover-phone-3x4.jpg": tall(name, cfg)}
    if cfg.get("pages"):
        out["02-pages.jpg"] = pages(name, cfg)
    folder = C.ROOT / "makerworld" / name
    for f, img in out.items():
        C.save(img, folder / f)
    print(f"{name}: " + ", ".join(f"makerworld/{name}/{f}" for f in out) + " from the photos")
    return out
