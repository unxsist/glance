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
and the pages first in the Printables set too. The layouts are in cards.py.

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
        box = tuple(int(v) for v in box)
        img.paste(img.crop(box).filter(ImageFilter.GaussianBlur(max(8, (box[3] - box[1]) // 2))), box[:2])
    return img


def pages(name, cfg):
    """4:3: the same print with four pages on its screen, 2 x 2, and what each page is."""
    W, H = kit.STILL
    gx, gy, gw, gh, gap = 940, 70, 1390, 1660, 26
    tw, th = (gw - gap) // 2, (gh - gap) // 2
    img = cards.canvas((W, H), (gx - 200, gy + 200, gx + gw + 200, gy + gh - 200))
    shots = cfg["pages"][:4]
    for i, (file, label, _) in enumerate(shots):
        t = cards.vignette(cards.fit(photo(name, cfg, file), cfg["crop"]["page"], (tw, th), f"{name} page {label}"), 0.92)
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
    cards.para(d, (x, 616), "Glance shows its pages on the board; a swipe goes to the next. One print, four pages.",
               C.font("body", 36), 740, (*C.TEXT, 235), 46)
    items = [(label.upper(), text) for _, label, text in shots]
    cards.features(d, x, 790, 150, items, bullet=14)
    cards.tag(d, (x - 22, 1650), C.font("mono", 26), "PHOTOS OF THE PRINT")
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
    folder = C.ROOT / "makerworld" / name
    for f, img in out.items():
        C.save(img, folder / f)
    print(f"{name}: " + ", ".join(f"makerworld/{name}/{f}" for f in out) + " from the photos")
    return out
