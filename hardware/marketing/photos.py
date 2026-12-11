"""`kit photos <case>`: the pictures made from photos of a real print.

The photos and how to crop them live beside the pictures, in
<kit output>/photos/<case>/photos.json (the photos are the owner's, so they
stay out of the repository):

    {
      "size": "2.4in",                         which board size the photos show
      "cover": "clock.jpg",                    the cover's photo
      "crop": {"cover": [x0, y0, x1, y1],      what must be in each frame, in the photo's
               "tall": [...],                  pixels; widened about its middle to the
               "page": [...] or                frame's ratio ("page": one box for every
                       {"clock.jpg": [...]}},  page photo, or one per photo)
      "pages": [["clock.jpg", "CLOCK", "The time, ..."], ...],   the pages sheet, 2 x 2
      "views": [{"file": "side.jpg", "out": "03-side.jpg",       more angles, each a picture
                 "crop": [...], "left": false,                    of its own: the photo on the
                 "kicker": "...", "head": ["LINE", "LINE"],       right (or left), the words
                 "text": "...", "items": [["HEAD", "Body"], ...]}],   beside it
      "hide": {"clock.jpg": [[x0, y0, x1, y1, r]]}               blurred (r: the radius, default
    }                                                             half the height): a third-party
                                                                  mark, or anything private

It writes, in makerworld/<case>/: 01-cover.jpg (4:3), 00-cover-phone-3x4.jpg
(the phone app's 3:4 cover), 02-pages.jpg and one picture per view (03-side.jpg,
04-back.jpg). `compose.case` puts the cover and the pages first in the
Printables set too. The layouts are in cards.py.

MakerWorld allows "moderate enhancements to the background, lighting, and
similar elements of a real printed photo" on a cover, as long as material,
colours and structure stay as printed (see SPECS.md). So the photo itself
gets a crop, a scale and a light vignette, and nothing else, except a blur
over a region listed under "hide". Everything around it (the dark panel, the
type, the logo) is laid beside the photo, not over the print.
"""
from __future__ import annotations

import json

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps

import cards
import compose as C
import kit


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
        (x0, y0, x1, y1), r = (int(v) for v in box[:4]), (box[4:] or [max(8, (box[3] - box[1]) // 2)])[0]
        pad = 2 * r                                       # the blur fades out round the box, never into it
        area = (max(0, x0 - pad), max(0, y0 - pad), min(img.width, x1 + pad), min(img.height, y1 + pad))
        inner = (x0 - area[0], y0 - area[1], x1 - area[0], y1 - area[1])
        hard = Image.new("L", (area[2] - area[0], area[3] - area[1]), 0)
        ImageDraw.Draw(hard).rectangle(inner, fill=255)
        mask = ImageChops.lighter(hard, hard.filter(ImageFilter.GaussianBlur(r)).point(lambda v: min(255, v * 2)))
        img.paste(img.crop(area).filter(ImageFilter.GaussianBlur(r)), area[:2], mask)
    return img


def pages(name, cfg):
    """4:3: the same print with four pages on its screen, 2 x 2, and what each page is."""
    W, H = kit.STILL
    gx, gy, gw, gh, gap = 940, 70, 1390, 1660, 26
    tw, th = (gw - gap) // 2, (gh - gap) // 2
    img = cards.canvas((W, H), (gx - 200, gy + 200, gx + gw + 200, gy + gh - 200))
    shots = cfg["pages"][:4]
    crop = cfg["crop"]["page"]
    for i, (file, label, _) in enumerate(shots):
        box = crop[file] if isinstance(crop, dict) else crop
        t = cards.vignette(cards.fit(photo(name, cfg, file), box, (tw, th), f"{name} page {label}"), 0.92)
        img = cards.framed(img, t, (gx + (i % 2) * (tw + gap), gy + (i // 2) * (th + gap)), halo=False)
    img = cards.mark(img, 100, (110, 104)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    cards.brackets(d, (gx, gy, gx + gw, gy + gh))
    for i, (_, label, _) in enumerate(shots):
        x, y = gx + (i % 2) * (tw + gap), gy + (i // 2) * (th + gap)
        cards.chip(d, (x + 24, y + th - 24 - 62), label.upper(), C.font("head", 32))
    x = 112
    cards.kicker(d, x, 290, f"THE {C.TITLES[name].upper()}, RUNNING")
    C.tracked(d, (x - 4, 350), "ONE CASE,", C.font("head", 86), (*C.TEXT, 255), tracking=6)
    C.tracked(d, (x - 4, 456), "EVERY PAGE", C.font("head", 86), (*C.TEXT, 255), tracking=6)
    cards.para(d, (x, 616), "Glance, the free software that comes with the case, draws every page on the board; a "
                            "swipe goes to the next.", C.font("body", 36), 740, (*C.TEXT, 235), 46)
    items = [(label.upper(), text) for _, label, text in shots]
    cards.features(d, x, 840, 150, items, bullet=14)
    cards.tag(d, (x - 22, 1650), C.font("mono", 26), "PHOTOS OF THE PRINT")
    return img


def view(name, cfg, v):
    """4:3: one more angle of the print, the photo on one side and what it shows on the other."""
    W, H = kit.STILL
    left = v.get("left", False)
    pw, ph = cards.COVER_PANEL[2:]
    px, py = (70 if left else cards.COVER_PANEL[0]), cards.COVER_PANEL[1]
    shot = cards.vignette(cards.fit(photo(name, cfg, v["file"]), v["crop"], (pw, ph), f"{name} {v['out']}"))
    img = cards.canvas((W, H), (px - 200, py + 200, px + pw + 200, py + ph - 200))
    img = cards.framed(img, shot, (px, py))
    x = px + pw + 130 if left else 112
    img = cards.mark(img, 100, (x - 2, 104)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    cards.brackets(d, (px, py, px + pw, py + ph))
    cards.kicker(d, x, 290, v["kicker"], end=x + 640)
    for i, line in enumerate(v["head"]):
        C.tracked(d, (x - 4, 350 + i * 106), line, C.font("head", 86), (*C.TEXT, 255), tracking=6)
    y = cards.para(d, (x, 350 + len(v["head"]) * 106 + 54), v["text"], C.font("body", 36), 740, (*C.TEXT, 235), 46)
    cards.features(d, x, y + 74, 150, v["items"], bullet=14)
    C.tracked(d, (x, 1462), "FITS", C.font("mono", 28), (*C.DIM, 255), tracking=8)
    cards.boards(d, x, 1506, C.font("mono", 40))
    cards.tag(d, (px + 30, py + ph - 30 - 54), C.font("mono", 26), cards.PHOTO)
    return img


def build(name):
    """Write the photo pictures of one case. Returns {file name: picture} for compose."""
    cfg = config(name)
    if cfg is None:
        return {}
    pw, ph = cards.COVER_PANEL[2:]
    shot = cards.vignette(cards.fit(photo(name, cfg, cfg["cover"]), cfg["crop"]["cover"], (pw, ph), f"{name} cover"))
    tall = cards.vignette(cards.fit(photo(name, cfg, cfg.get("tall", cfg["cover"])), cfg["crop"]["tall"], cards.TALL_PANEL[2:],
                                    f"{name} phone cover"))
    out = {"01-cover.jpg": cards.cover(name, shot, cards.PHOTO), "00-cover-phone-3x4.jpg": cards.tall(name, tall, cards.PHOTO)}
    if cfg.get("pages"):
        out["02-pages.jpg"] = pages(name, cfg)
    for v in cfg.get("views", []):
        if (kit.OUT / "photos" / name / v["file"]).exists():
            out[v["out"]] = view(name, cfg, v)
        else:
            print(f"{name}: {v['out']} waits for photos/{name}/{v['file']}")
    folder = C.ROOT / "makerworld" / name
    for f, img in out.items():
        C.save(img, folder / f)
    print(f"{name}: " + ", ".join(f"makerworld/{name}/{f}" for f in out) + " from the photos")
    return out
