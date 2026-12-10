"""Put the renders together into what gets uploaded: titles, callouts,
grids, per-site folders, contact sheets. Stills only, with Pillow.

Type follows the app's "Instrument" look: Orbitron for headings only,
Chakra Petch for sentences, Share Tech Mono for data, one cyan accent,
hairlines. Text sits on the picture itself, not on panels.
"""
from __future__ import annotations

import functools
import json
import math
import os
import shutil
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

import kit

FONTS = kit.REPO / "art" / "fonts-src"
CYAN = (79, 216, 238)
TEXT = (232, 240, 246)
DIM = (150, 166, 180)
AMBER = (255, 176, 60)
TITLES = {"pod": "Pod", "link": "Link", "terminal": "Terminal", "console": "Console", "radio": "Radio"}
HOOKS = {
    "pod": "Slim HUD case and dock",
    "link": "Frames that key into a wall",
    "terminal": "A small video terminal",
    "console": "A control-desk wedge",
    "radio": "A portable-radio block",
}
BOARD = "ESP32-2432S024"                                    # the board in the 2.4" pictures
BOARD_28 = "ESP32-2432S028"
BOARD_LINE = f'For the 2.4" {BOARD} and 2.8" {BOARD_28} boards'   # the exact boards, on every cover
# KIT_STILLS=preview composes the low-resolution previews into .work/preview-out, to check layouts.
SRC = os.environ.get("KIT_STILLS", "stills")
ROOT = kit.OUT if SRC == "stills" else kit.WORK / "preview-out"


def font(kind, size):
    size = int(round(size))
    if kind == "head":
        f = ImageFont.truetype(str(FONTS / "Orbitron.ttf"), size)
        try:
            f.set_variation_by_axes([700])
        except Exception:
            pass
        return f
    name = {"body": "ChakraPetch-Medium.ttf", "bold": "ChakraPetch-Bold.ttf", "mono": "ShareTechMono-Regular.ttf"}[kind]
    return ImageFont.truetype(str(FONTS / name), size)


def tracked(draw, xy, text, f, fill, tracking=0.0, anchor="l"):
    """Text with letter spacing (Pillow has none). Returns its width."""
    widths = [draw.textlength(ch, font=f) for ch in text]
    total = sum(widths) + tracking * (len(text) - 1)
    x, y = xy
    if anchor == "r":
        x -= total
    elif anchor == "m":
        x -= total / 2
    for ch, w in zip(text, widths):
        draw.text((x, y), ch, font=f, fill=fill)
        x += w + tracking
    return total


def shadowed(img, paint, blur=10, strength=0.75):
    """Draw with `paint(draw)` and put a soft dark halo under it, so text
    reads on any part of a picture without a box."""
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    paint(ImageDraw.Draw(layer))
    alpha = layer.split()[3]
    halo = Image.new("RGBA", img.size, (0, 0, 0, 0))
    halo.putalpha(alpha.filter(ImageFilter.GaussianBlur(blur)).point(lambda v: int(min(255, v * 2.2) * strength)))
    out = Image.alpha_composite(img.convert("RGBA"), halo)
    return Image.alpha_composite(out, layer)


def load(case, name):
    p = kit.WORK / "pulled" / "out" / case / SRC / f"{name}.png"
    return Image.open(p).convert("RGB") if p.exists() else None


def anchors(case, name, width=2400):
    """Where the render says the callouts' points are, in the pixels of the
    picture as loaded (the file gives them for the full-size picture)."""
    p = kit.WORK / "pulled" / "out" / case / SRC / f"{name}.json"
    if not p.exists():
        return {}
    img = load(case, name)
    k = img.size[0] / width if img else 1.0
    return {key: [v[0] * k, v[1] * k] for key, v in json.loads(p.read_text()).items()}


def grade(img):
    """A light finish: the corners fall off a little, as through a lens."""
    w, h = img.size
    mask = Image.new("L", (w // 8, h // 8), 0)
    d = ImageDraw.Draw(mask)
    d.ellipse((-w // 40, -h // 40, w // 8 + w // 40, h // 8 + h // 40), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(w // 50)).resize((w, h))
    dark = Image.eval(img, lambda v: int(v * 0.82))
    return Image.composite(img, dark, mask)


BRAND = {"icon": kit.REPO / "art" / "src" / "app-icon" / "app_icon.png",       # the app's icon
         "word": kit.REPO / "docs" / "site" / "art" / "wordmark.png"}          # the site's neon wordmark


@functools.lru_cache(maxsize=None)
def _brand(kind):
    im = Image.open(BRAND[kind]).convert("RGBA")
    return im.crop(im.split()[3].getbbox())


def lockup(height):
    """Glance's mark: the app icon with the site's neon wordmark beside it,
    as a see-through picture `height` pixels tall."""
    height = round(height)
    icon = _brand("icon")
    icon = icon.resize((round(icon.width * height / icon.height), height), Image.LANCZOS)
    wh = round(height * 0.56)
    word = _brand("word")
    word = word.resize((round(word.width * wh / word.height), wh), Image.LANCZOS)
    gap = round(height * 0.22)
    out = Image.new("RGBA", (icon.width + gap + word.width, height), (0, 0, 0, 0))
    out.alpha_composite(icon, (0, 0))
    out.alpha_composite(word, (icon.width + gap, (height - wh) // 2))
    return out


def put_mark(img, mark, xy, halo=0.7):
    """A see-through mark on a picture, with a soft dark halo under it so it
    reads on a bright part too."""
    img = img.convert("RGBA")
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    layer.alpha_composite(mark, (round(xy[0]), round(xy[1])))
    if halo:
        a = layer.split()[3].filter(ImageFilter.GaussianBlur(mark.height * 0.3)).point(lambda v: int(min(255, v * 1.8) * halo))
        shade = Image.new("RGBA", img.size, (4, 7, 10, 0))
        shade.putalpha(a)
        img = Image.alpha_composite(img, shade)
    return Image.alpha_composite(img, layer)


def brand_mark(img):
    """The lockup in the top right corner of a gallery picture."""
    w, h = img.size
    m = lockup(w * 0.032)
    pad = w * 0.028
    return put_mark(img, m, (w - pad - m.width, pad)).convert("RGB")


def render_tag(img, text="RENDER OF THE PRINT FILES  /  NOT A PHOTO", logo=True):
    """The render line in the bottom right corner and, unless the picture
    has the title block (which carries it), the logo in the top right."""
    if logo:
        img = brand_mark(img)
    w, h = img.size
    f = font("mono", w * 0.0105)

    # A soft dark patch in the corner, so the line reads over a bright floor too.
    patch = Image.new("L", (w, h), 0)
    ImageDraw.Draw(patch).rectangle((w - w * 0.30, h - w * 0.040, w, h), fill=120)
    patch = patch.filter(ImageFilter.GaussianBlur(w * 0.018))
    img = Image.composite(Image.new("RGB", (w, h), (4, 7, 10)), img.convert("RGB"), patch)

    def paint(d):
        tracked(d, (w - w * 0.022, h - w * 0.030), text, f, (*DIM, 230), tracking=w * 0.0009, anchor="r")
    return shadowed(img, paint, blur=6, strength=0.7).convert("RGB")


def tag_layer(size, k=1.0, text="RENDER OF THE PRINT FILES  /  NOT A PHOTO"):
    """The render line as a see-through layer, for the clips. `k` enlarges
    it for small pictures, where the stills' size would not be readable."""
    w, h = size
    f = font("mono", w * 0.0105 * k)
    patch = Image.new("L", (w, h), 0)
    ImageDraw.Draw(patch).rectangle((w - w * 0.30 * k, h - w * 0.040 * k, w, h), fill=120)
    patch = patch.filter(ImageFilter.GaussianBlur(w * 0.018 * k))
    cloud = Image.new("RGBA", (w, h), (4, 7, 10, 0))
    cloud.putalpha(patch)

    def paint(d):
        tracked(d, (w - w * 0.022 * k, h - w * 0.030 * k), text, f, (*DIM, 235), tracking=w * 0.0009 * k, anchor="r")
    return shadowed(cloud, paint, blur=max(2, int(4 * k)), strength=0.7)


def title_layer(size, case, hook=None, big=1.0):
    """The cover's words as a see-through layer: GLANCE, the name, one line,
    and the exact board. Behind them a soft dark cloud, no box. The same
    layer goes over a render and over a photo of the print."""
    w, h = size
    u = w / 2400 * big
    fh, fb = font("head", 84 * u), font("body", 40 * u)
    x = w * 0.045
    y = h - w * 0.045 - (84 + 14 + 40 + 20 + 28) * u
    mark = lockup(62 * u)
    reach = max(760 * u, ImageDraw.Draw(Image.new("L", (1, 1))).textlength(BOARD_LINE, font=font("body", 30 * u)) + 40 * u)
    patch = Image.new("L", (w, h), 0)
    ImageDraw.Draw(patch).rectangle((-w, y - 46 * u, x + reach, h + w), fill=150)
    patch = patch.filter(ImageFilter.GaussianBlur(w * 0.035))
    cloud = Image.new("RGBA", (w, h), (4, 7, 10, 0))
    cloud.putalpha(patch)

    def paint(d):
        tracked(d, (x - 4 * u, y + 44 * u), TITLES[case].upper(), fh, (*TEXT, 255), tracking=8 * u)
        d.text((x, y + 150 * u), hook or HOOKS[case], font=fb, fill=(*TEXT, 235))
        d.text((x, y + 204 * u), BOARD_LINE, font=font("body", 30 * u), fill=(200, 212, 222, 245))
    layer = shadowed(cloud, paint, blur=int(18 * u), strength=0.8)
    layer.alpha_composite(mark, (round(x), round(y - 40 * u)))
    return layer, (x, y - 46 * u, x + reach, h - w * 0.006)


def title_block(img, case, hook=None, where="bl", big=1.0):
    layer, _ = title_layer(img.size, case, hook, big)
    return Image.alpha_composite(img.convert("RGBA"), layer).convert("RGB")


def callouts(img, items, scale=1.0):
    """items: [(point (x, y) in pixels, heading, body, side)] with side "l" or "r"."""
    w, h = img.size
    u = w / 2400 * scale
    fh, fb = font("head", 34 * u), font("body", 31 * u)
    margin = w * 0.045
    slots = {"l": [], "r": []}
    for pt, head, body, side in items:
        slots[side or ("l" if pt[0] < w / 2 else "r")].append([pt, head, body])
    placed = []
    for side, group in slots.items():
        if group:
            img = scrim(img, side)
        group.sort(key=lambda g: g[0][1])
        y_min = h * 0.17
        for pt, head, body in group:
            y = max(y_min, min(h * 0.88, pt[1] - 40 * u))
            y_min = y + 150 * u
            placed.append((pt, head, body, side, y))

    def paint(d):
        for pt, head, body, side, y in placed:
            tw = d.textlength(head, font=fh) + 5 * u * (len(head) - 1)
            x = margin if side == "l" else w - margin
            tracked(d, (x, y), head, fh, (*CYAN, 255), tracking=5 * u, anchor=side)
            if side == "l":
                d.text((x, y + 50 * u), body, font=fb, fill=(*TEXT, 240))
                x0 = x + tw + 22 * u
            else:
                d.text((x - d.textlength(body, font=fb), y + 50 * u), body, font=fb, fill=(*TEXT, 240))
                x0 = x - tw - 22 * u
            yl = y + 20 * u
            # Hairline: out from the text, then straight to the point.
            knee = x0 + (70 * u if side == "l" else -70 * u)
            lw = max(1, round(2 * u))
            d.line((x0, yl, knee, yl), fill=(*CYAN, 210), width=lw)
            d.line((knee, yl, pt[0], pt[1]), fill=(*CYAN, 210), width=lw)
            r = 9 * u
            d.ellipse((pt[0] - r, pt[1] - r, pt[0] + r, pt[1] + r), outline=(*CYAN, 255), width=max(2, round(2.5 * u)))
            d.ellipse((pt[0] - 2.5 * u, pt[1] - 2.5 * u, pt[0] + 2.5 * u, pt[1] + 2.5 * u), fill=(*TEXT, 255))
    return shadowed(img, paint, blur=int(14 * u), strength=0.85).convert("RGB")


def scrim(img, side, reach=0.42, depth=0.55):
    """Darken one edge of the picture, fading out towards the middle, so
    type laid over a bright part of the scene still reads. No box."""
    w, h = img.size
    n = 256
    ramp = Image.new("L", (n, 1))
    ramp.putdata([int(255 * depth * max(0.0, 1 - i / (n * reach)) ** 1.5) for i in range(n)])
    if side in ("l", "r"):
        mask = ramp.resize((w, h))
        if side == "r":
            mask = mask.transpose(Image.FLIP_LEFT_RIGHT)
    else:
        mask = ramp.rotate(-90, expand=True).resize((w, h))
        if side == "b":
            mask = mask.transpose(Image.FLIP_TOP_BOTTOM)
    return Image.composite(Image.new("RGB", (w, h), (4, 7, 10)), img.convert("RGB"), mask)


def heading(img, title, sub=None, where="tl"):
    img = scrim(img, "t", reach=0.30, depth=0.5)
    w, h = img.size
    u = w / 2400
    fh, fb = font("head", 50 * u), font("body", 32 * u)
    x, y = w * 0.045, (w * 0.04 if where == "tl" else h - w * 0.04 - 100 * u)

    def paint(d):
        tracked(d, (x, y), title.upper(), fh, (*TEXT, 255), tracking=6 * u)
        d.line((x, y + 70 * u, x + 150 * u, y + 70 * u), fill=(*CYAN, 255), width=max(2, round(3 * u)))
        if sub:
            d.text((x, y + 88 * u), sub, font=fb, fill=(204, 214, 224, 245))
    return shadowed(img, paint, blur=int(16 * u), strength=0.8).convert("RGB")


def save(img, path: Path, quality=93):
    """Written fresh by Pillow: no camera, software, time or path fields."""
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = "RGBA" if img.mode == "RGBA" and path.suffix == ".png" else "RGB"
    clean = Image.new(mode, img.size)
    clean.paste(img.convert(mode))
    if path.suffix == ".png":
        clean.save(path, compress_level=3)
    else:
        clean.save(path, quality=quality, subsampling=0)


# ---- Text for the callouts: only what the case scripts and READMEs say ----------------

# What the back of each case has, from its README. A point the camera cannot
# see is left out by the render, and its callout with it.
COVER = ("latch", "CLICK-ON COVER", "Three sprung latches and two tabs, no screws", None)
BACK = {
    "pod": ("Ports and buttons stay reachable", [
        COVER,
        ("usb", "USB-C", "A notch wide enough for the cable's moulding", None),
        ("buttons", "BOOT / RST", "One opening over both buttons", None)]),
    "link": ("One link from behind: cover, cable bay, key sockets in the rim", [
        COVER,
        ("bay", "CABLE BAY", "Room for an angled USB-C plug beside the board", None),
        ("buttons", "BOOT / RST", "One opening over both buttons", None)]),
    "terminal": ("A click-in back; the cable comes in through the side", [
        ("part:terminal-back", "CLICK-IN BACK", "Four latches, no screws", None),
        ("side-usb", "USB-C", "A straight plug enters through the side", None),
        ("part:terminal-foot", "FOOT", "The head slides onto its rail and leans back 8 degrees", None)]),
    "console": ("Cheeks on rails; the cable comes in through the left cheek", [
        ("part:console-cheek-left", "CHEEKS", "Slide on from below on dovetail rails", None),
        ("side-usb", "USB-C", "A straight plug enters through the left cheek", None),
        ("part:console-body", "BODY", "Open underneath: BOOT and RST are reached from below", "l")]),
    "radio": ("A click-in back that holds speaker and cell", [
        ("part:radio-back", "CLICK-IN BACK", "Four latches, no screws", None),
        ("back-buttons", "BOOT / RST", "A slot in the back reaches both buttons", None),
        ("cable", "CABLE NOTCH", "The plug is inside; the cable leaves here", None),
        ("top", "CARRYING BAR", "Printed with the body", None)]),
}


def feature_text(case):
    return {
        "feature-light": ("Light, without wiring", [
            ("bar", "LIGHT BAR", "A clear part carries the board's RGB LED to the front", "r"),
            ("bezel", "PRINTED GRAPHICS", "Colour in the first 0.6 mm: no paint, no stickers", "r"),
            ("sensor", "SENSOR WINDOW", "Open to the board's light sensor", "r"),
        ]),
        "feature-back": BACK[case],
        "feature-print": ("Made to be printed", [
            ("face", "FRONT PRINTS FACE DOWN", "The build plate gives it its finish", "l"),
            ("edge", "0.2 MM LAYERS", "0.4 mm nozzle, no supports", "l"),
        ]),
    }


def pretty(part, case):
    words = part.replace(case + "-", "").replace("-", " ")
    return words.upper()


def exploded(case, img):
    a = anchors(case, "exploded")
    c = kit.Case(case)
    w = img.size[0]
    items = []
    seen = set()
    for key, pt in a.items():
        if key.startswith("board"):
            if "board" in seen:
                continue
            seen.add("board")
            items.append(((pt[0], pt[1]), "BOARD", f"{BOARD}, bought separately", "l" if pt[0] < w / 2 else "r"))
        else:
            cols = ", ".join(c.scene["parts"][key]["colours"])
            items.append(((pt[0], pt[1]), pretty(key, case), f"Printed: {cols}", "l" if pt[0] < w / 2 else "r"))
    n = sum(1 for it in items if it[1] != "BOARD")
    return heading(callouts(img, items, scale=0.9), "Exploded view", f"{n} printed parts and the board")


def variants(case):
    cfg = kit.CONFIG[case]
    tiles = [load(case, f"variant-{i + 1}") for i in range(4)]
    if any(t is None for t in tiles):
        return None
    w, h = tiles[0].size
    gap = 12
    sheet = Image.new("RGB", (2 * w + gap, 2 * h + gap), (6, 8, 11))
    for i, t in enumerate(tiles):
        label, fil = cfg["variants"][i][0], cfg["variants"][i][1]
        u = w / 1200

        def paint(d, label=label, fil=fil, u=u):
            tracked(d, (44 * u, h - 118 * u), label.upper(), font("head", 40 * u), (*TEXT, 255), tracking=5 * u)
            d.text((46 * u, h - 62 * u), fil, font=font("mono", 27 * u), fill=(214, 224, 232, 250))
        t = shadowed(t, paint, blur=10, strength=0.8).convert("RGB")
        sheet.paste(t, ((i % 2) * (w + gap), (i // 2) * (h + gap)))
    return heading(sheet, "Your filament, your colours", "Each colour is its own STL. Four ways to load them.")


def steps(case):
    c = kit.Case(case)
    sts = kit.stages(c)
    out = []
    for i, (phase, title, text, state) in enumerate(sts):
        img = load(case, f"step-{i + 1}")
        if img is None:
            continue
        w, h = img.size
        u = w / 1600

        def paint(d, i=i, title=title, text=text, u=u, h=h):
            tracked(d, (70 * u, h - 250 * u), f"{i:02d}" if i else "00", font("head", 120 * u), (*CYAN, 255), tracking=4 * u)
            tracked(d, (300 * u, h - 228 * u), title.upper(), font("head", 44 * u), (*TEXT, 255), tracking=5 * u)
            d.text((302 * u, h - 162 * u), text, font=font("body", 34 * u), fill=(*TEXT, 235))
        out.append((title, shadowed(img, paint, blur=14, strength=0.85).convert("RGB")))
    return out


def plate(case, img):
    c = kit.Case(case)
    placed, left = kit.plate_parts(c)
    names = []
    for p in placed:
        if p[0] not in names:
            names.append(p[0])
    n_col = sorted({col for n in names for col in c.kit["parts"][n]["colours"]})
    what = "one link" if case == "link" else "one case"
    sub = f"{len(placed)} parts for {what} on a 256 mm plate, as they print  /  filaments: {', '.join(n_col)}"
    if left:
        sub += f"  /  {len(left)} more on a second plate"
    return heading(img, "Print plate", sub)


# ---- Per case -------------------------------------------------------------------------

def case(name):
    master = ROOT / "masters" / name
    sets = {"makerworld": ROOT / "makerworld" / name, "printables": ROOT / "printables" / name}
    for site, d in sets.items():
        if d.exists():
            for f in d.glob("*.jpg"):
                if site == "makerworld" and f.name[:2] in OWNER_SLOTS:
                    continue                                  # the owner's photos and photo cover stay
                if SIZE_TAG in f.name:
                    continue                                  # the 2.8" pictures: size_extras writes them
                f.unlink()
    src = kit.WORK / "pulled" / "out" / name / SRC
    for f in sorted(src.glob("*.png")):
        save(Image.open(f), master / f.name)              # clean, no text, no tag

    cov, lamps, tall = load(name, "cover"), load(name, "cover-lamps"), load(name, "cover-tall")
    # Two covers under one name per site.
    covers = {}
    if cov:
        covers["printables"] = render_tag(title_block(grade(cov), name, big=1.2), logo=False)
    if lamps:
        covers["makerworld"] = render_tag(title_block(grade(lamps), name, big=1.2), logo=False)
    order = []

    def add(key, img, sites=("makerworld", "printables")):
        if img is not None:
            order.append((key, render_tag(img), sites))

    if tall:
        tall_img = render_tag(title_block(grade(tall), name, big=1.25), logo=False)
    a = anchors(name, "back")
    ft = feature_text(name)
    hero_mw, hero_pr = load(name, "hero"), load(name, "hero-plate")
    add("hero", grade(hero_pr) if hero_pr else None, ("printables",))
    add("hero", grade(hero_mw) if hero_mw else None, ("makerworld",))
    for view, title, sub, _ in kit.CONFIG[name].get("extras", []):
        e = load(name, f"extra-{view}")
        add(view.split("-")[0], heading(grade(e), title, sub) if e else None)
    front = load(name, "front")
    add("front", heading(front, "Front", size_line(name)) if front else None)
    back = load(name, "back")
    if back:
        items = [((a[k][0], a[k][1]), h_, b_, s_) for k, h_, b_, s_ in ft["feature-back"][1] if k in a]
        add("back", heading(callouts(back, items), "Back", ft["feature-back"][0]))
    ex = load(name, "exploded")
    add("exploded", exploded(name, ex) if ex else None)
    add("colours", variants(name))
    desk_pr, desk_mw = load(name, "desk"), load(name, "desk-lamps")
    add("desk", grade(desk_pr) if desk_pr else None, ("printables",))
    add("desk", grade(desk_mw) if desk_mw else None, ("makerworld",))
    pl = load(name, "plate")
    add("print-plate", plate(name, pl) if pl else None)
    for key in ("feature-light", "feature-print"):
        img = load(name, key)
        if img is None:
            continue
        an = anchors(name, key)
        title, spec = ft[key]
        items = [((an[k][0], an[k][1]), h_, b_, s_) for k, h_, b_, s_ in spec if k in an]
        add(key, heading(callouts(grade(img), items), title))
    st = steps(name)
    for i, (title, img) in enumerate(st):
        add(f"step-{i}", img)
    if st:
        add("assembly", step_sheet(st, name))

    import photos
    shots = photos.build(name)                               # the owner's photos, framed: MakerWorld's 00 to 02
    for site, folder in sets.items():
        n = 1
        if site == "printables":
            # A photo of the print leads where there is one, then the photo
            # pages; the render cover follows them, or leads without them.
            for f in ("01-cover.jpg", "02-pages.jpg"):
                if f in shots:
                    save(shots[f], folder / f"{n:02d}-{'photo-cover' if 'cover' in f else 'photo-pages'}.jpg")
                    n += 1
            if site in covers:
                save(covers[site], folder / f"{n:02d}-cover.jpg")
                n += 1
        if site == "makerworld":
            # MakerWorld's cover is a photo of the print (cover-template/);
            # 01 is that cover, 02 to 04 the three photos the site asks for.
            n = 5
            cover_template(name, folder / "cover-template", lamps, tall, covers.get(site), tall_img if tall else None)
            if (folder / "steps").exists():
                shutil.rmtree(folder / "steps")
        for key, img, sites in order:
            if site not in sites:
                continue
            if site == "makerworld" and key.startswith("step-"):
                save(img, folder / "steps" / f"{key}.jpg")    # beside the gallery: the sheet shows them all
                continue
            save(img, folder / f"{n:02d}-{key}.jpg")
            n += 1
        # Clips made on the render PC.
        # Clips made on the render PC. The turntable comes twice: before a
        # painted plate (Printables) and before plain lamps (MakerWorld).
        clips = kit.WORK / "pulled" / "out" / name / "clips"
        for f in folder.glob("*.gif"):
            f.unlink()
        for f in sorted(clips.glob("*.gif")):
            lamps_only = f.stem.endswith("-lamps")
            if "turntable" in f.stem and lamps_only != (site == "makerworld"):
                continue
            shutil.copy(f, folder / f.name.replace("-lamps", ""))
    video = ROOT / "video" / name
    video.mkdir(parents=True, exist_ok=True)
    for f in sorted((kit.WORK / "pulled" / "out" / name / "clips").glob("*.mp4")):
        strip_mp4(f, video / f.name)
    write_state(name)
    sheet(name)
    if (kit.WORK / "pulled" / "out" / f"{name}{SIZE_TAG[:-1]}" / SRC).exists():
        size_extras(name, f"{name}{SIZE_TAG[:-1]}")
    print(f"{name}: composed")


# ---- The 2.8" version: a few pictures beside the case's own set ------------------------

SIZE_TAG = "-2.8in-"
SIZE_TEXT = {
    # What the case's README says about its 2.8" version.
    "pod": {
        "hero": ("The 2.8\" Pod", "Its own print files, for the ESP32-2432S028 board"),
        "back": ("The 2.8\" Pod, back", "The board's LED is on its back: a light pipe carries it through the cover", [
            ("part:pod-lightbar", "LIGHT PIPE", "Clear, through the cover: the LED glows on the back", None),
            ("side-usb", "USB", "One opening in the side: micro-USB or USB-C, whichever the board has", None),
            ("buttons", "BOOT / RST", "One opening over both buttons", None)]),
        "front": ("The 2.8\" Pod, front", None),
    },
    "link": {
        "hero": ("The 2.8\" Link", "Its own print files, for the ESP32-2432S028 board: a wall is all one size"),
        "back": ("The 2.8\" Link, back", "The board's LED is on its back: a light pipe through the cover, and it glows behind the link", [
            ("part:link-lightbar", "LIGHT PIPE", "Clear, through the cover: the LED glows behind the link", None),
            ("bay", "CABLE BAY", "Room for an angled plug beside the board", None),
            ("buttons", "BOOT / RST", "One opening over both buttons", None)]),
        "front": ("The 2.8\" Link, front", None),
    },
    "terminal": {
        "hero": ("The 2.8\" Terminal", "Its own print files, for the ESP32-2432S028 board"),
        "back": ("The 2.8\" Terminal, back", "The board's LED is on its back: it glows inside the head, out of the slits in the top", [
            ("part:terminal-back", "CLICK-IN BACK", "Four latches, no screws", None),
            ("side-usb", "USB", "A straight plug enters through the side, into either socket", None),
            ("top", "SLITS", "The LED lights the head from inside; its glow leaves here", None)]),
        "front": ("The 2.8\" Terminal, front", None),
    },
    "console": {
        "hero": ("The 2.8\" Console", "Its own print files, for the ESP32-2432S028 board"),
        "back": ("The 2.8\" Console, back", "The board's LED is on its back: a light pipe through the cover, and it glows under the wedge, on the desk", [
            ("part:console-cheek-left", "CHEEKS", "Slide on from below on dovetail rails", None),
            ("side-usb", "USB", "A straight plug enters through the left cheek, into either socket", None),
            ("part:console-body", "BODY", "Open underneath: BOOT and RST are reached from below", "l")]),
        "front": ("The 2.8\" Console, front", None),
    },
    "radio": {
        "hero": ("The 2.8\" Radio", "Its own print files, for the ESP32-2432S028 board; it runs from USB"),
        "back": ("The 2.8\" Radio, back", "The board's LED is on its back: a light pipe makes it a pilot light in the back", [
            ("back-led", "PILOT LIGHT", "The LED shows in this round window, through a light pipe", None),
            ("part:radio-back", "CLICK-IN BACK", "Four latches, no screws", None),
            ("back-buttons", "BOOT / RST", "A slot in the back reaches both buttons", None),
            ("top", "CARRYING BAR", "Printed with the body", None)]),
        "front": ("The 2.8\" Radio, front", None),
    },
}


def size_extras(name, variant):
    """`kit 2.8in <case>`: compose the 2.8" stills into makerworld/<case>/ after the
    case's own pictures, as NN-2.8in-<shot>.jpg. Masters go to masters/<variant>/."""
    text = SIZE_TEXT.get(name)
    if not text:
        print(f"{name}: no 2.8\" picture texts in SIZE_TEXT")
        return
    folder = ROOT / "makerworld" / name
    for f in folder.glob(f"*{SIZE_TAG}*.jpg"):
        f.unlink()
    taken = [int(f.name[:2]) for f in folder.glob("[0-9][0-9]-*.jpg")]
    n = max(taken + [4]) + 1
    src = kit.WORK / "pulled" / "out" / variant / SRC
    for f in sorted(src.glob("*.png")):
        save(Image.open(f), ROOT / "masters" / variant / f.name)
    for key in kit.SIZE_SHOTS:
        img = load(variant, key)
        if img is None:
            continue
        if key == "back":
            title, sub, spec = text["back"]
            an = anchors(variant, "back")
            items = [((an[k][0], an[k][1]), h_, b_, s_) for k, h_, b_, s_ in spec if k in an]
            img = heading(callouts(grade(img), items), title, sub)
        elif key == "front":
            title, sub = text["front"]
            img = heading(img, title, sub or size_line(variant))
        else:
            title, sub = text[key]
            img = heading(grade(img), title, sub)
        save(render_tag(img), folder / f"{n:02d}{SIZE_TAG}{key}.jpg")
        n += 1
    print(f"{name}: 2.8\" pictures composed into {folder}")


# ---- MakerWorld: the cover is a photo of the print ------------------------------------
#
# MakerWorld recommends a real photo as the cover and wants the cover to
# agree with the three real photos every listing needs. So the kit does
# not hand over a render to lead with: it hands over the frame the photo
# goes into. `guide` shows where the print sits and where the words go,
# `overlay` is the words alone, and `kit cover <case> <photo>` puts them on
# the photo. The render cover is kept beside them as the permitted
# alternative (a render may lead if it matches the print).

OWNER_SLOTS = ("00", "01", "02", "03", "04")                  # files compose never writes or deletes in makerworld/<case>/
PAGES = {"clock": "Clock, digital face", "clock-orbital": "Clock, orbital face", "pulse": "Pulse", "deck": "Deck",
         "wall": "Wall clock, running across the boards", "playing-ambient": "Now playing"}
SETUP = {   # ground, rim light, lights far behind: the same words as in shot-list.md
    "pod": ("black glass or acrylic", "cyan", "cyan and magenta"),
    "link": ("black glass or acrylic", "blue on one side, cyan on the other", "cold blue"),
    "terminal": ("dark wood", "cool blue", "warm amber, one green"),
    "console": ("black glass or dark brushed metal", "orange", "orange and deep blue"),
    "radio": ("walnut or other warm wood", "teal", "warm tungsten"),
}


def cover_cameras(name):
    """The two MakerWorld cover cameras and pages, from the same code that renders them."""
    c = kit.Case(name)
    shots = {s["name"]: s for s in kit.case_shots(c) if s["name"] in ("cover-lamps", "cover-tall")}
    scr = kit.CONFIG[name]["screens"]
    return {"4x3": (shots["cover-lamps"]["camera"], scr["cover"]), "3x4": (shots["cover-tall"]["camera"], scr["tall"])}


def box_of(name, an, size):
    """The rectangle the print itself lands in. The render reports where
    the eight corners of the case's bounding box fall; from those the
    camera's projection is solved, and every vertex of the meshes is put
    through it, so the frame is as tight as the print."""
    c = kit.Case(name)
    hero = c.layout("hero")
    lo, hi = c.bounds(hero)
    world = {f"c{i}": q for i, q in enumerate(kit.corners(lo, hi))}
    keys = [k for k in world if k in an]
    if len(keys) < 6:
        return None
    rows = []
    for k in keys:
        X, (x, y) = np.append(world[k], 1.0), an[k]
        rows.append(np.concatenate([X, np.zeros(4), -x * X]))
        rows.append(np.concatenate([np.zeros(4), X, -y * X]))
    P = np.linalg.svd(np.asarray(rows))[2][-1].reshape(3, 4)
    pts = np.concatenate([kit.apply(o["at"], c.points(o["part"], o["colour"])) for o in hero["objects"]])
    q = np.c_[pts, np.ones(len(pts))] @ P.T
    xy = q[:, :2] / q[:, 2:3]
    w, h = size
    return (max(0.0, float(xy[:, 0].min())), max(0.0, float(xy[:, 1].min())), min(float(w), float(xy[:, 0].max())), min(float(h), float(xy[:, 1].max())))


def cover_guide(img, name, an, cam, page, zone):
    """The render cover with the frame the photo has to repeat drawn on it."""
    w, h = img.size
    u = w / 2400
    base = Image.blend(img.convert("RGB"), Image.new("RGB", (w, h), (8, 10, 14)), 0.18)
    box = box_of(name, an, (w, h))
    layer, _ = title_layer((w, h), name, big=1.2 if w > h else 1.25)
    base = Image.alpha_composite(base.convert("RGBA"), layer)

    def paint(d):
        lw = max(2, round(4 * u))
        for i in (1, 2):                                      # thirds
            d.line((w * i / 3, 0, w * i / 3, h), fill=(255, 255, 255, 46), width=1)
            d.line((0, h * i / 3, w, h * i / 3), fill=(255, 255, 255, 46), width=1)
        if box:
            x0, y0, x1, y1 = box
            k = 110 * u
            for cx, cy, sx, sy in ((x0, y0, 1, 1), (x1, y0, -1, 1), (x0, y1, 1, -1), (x1, y1, -1, -1)):
                d.line((cx, cy, cx + sx * k, cy), fill=(*AMBER, 255), width=lw)
                d.line((cx, cy, cx, cy + sy * k), fill=(*AMBER, 255), width=lw)
            tracked(d, (x0 + 14 * u, y0 - 50 * u), "THE PRINT FILLS THIS FRAME, ALL OF IT IN THE PICTURE", font("mono", 26 * u), (*AMBER, 255), tracking=2 * u)
        if "screen" in an:
            sx, sy = an["screen"]
            r = 26 * u
            d.ellipse((sx - r, sy - r, sx + r, sy + r), outline=(*AMBER, 255), width=lw)
            d.line((sx - 2 * r, sy, sx + 2 * r, sy), fill=(*AMBER, 255), width=max(1, lw // 2))
            d.line((sx, sy - 2 * r, sx, sy + 2 * r), fill=(*AMBER, 255), width=max(1, lw // 2))
        zx0, zy0, zx1, zy1 = zone
        d.rectangle((zx0 - 30 * u, zy0 - 26 * u, zx1 + 30 * u, zy1), outline=(*CYAN, 200), width=max(1, lw // 2))
        tracked(d, (zx0 - 30 * u, zy0 - 66 * u), "TITLE ZONE: KEEP IT DARK AND EMPTY", font("mono", 26 * u), (*CYAN, 255), tracking=2 * u)
        side = "left" if cam["azimuth"] > 0 else "right"
        lines = ["GUIDE  /  NOT FOR UPLOAD",
                 f"Camera {abs(cam['azimuth']):.0f} deg round to your {side}, {cam['elevation']:.0f} deg above the desk, long lens (3x on a phone).",
                 f"Screen lit: {PAGES.get(page, page)}. Focus on the cross. Dark room, soft key light high on the left."]
        tracked(d, (60 * u, 54 * u), lines[0], font("head", 44 * u), (*AMBER, 255), tracking=5 * u)
        d.text((60 * u, 122 * u), lines[1], font=font("body", 32 * u), fill=(*TEXT, 245))
        d.text((60 * u, 166 * u), lines[2], font=font("body", 32 * u), fill=(*TEXT, 245))
    return shadowed(scrim(base.convert("RGB"), "t", reach=0.30, depth=0.6), paint, blur=8, strength=0.8).convert("RGB")


def cover_template(name, folder, lamps, tall, render_43, render_34):
    if folder.exists():
        shutil.rmtree(folder)
    rows = cover_frames(name)
    for ratio, cam, page, box, size in rows:
        img, big, render = (lamps, 1.2, render_43) if ratio == "4x3" else (tall, 1.25, render_34)
        an = anchors(name, "cover-lamps" if ratio == "4x3" else "cover-tall", width=size[0])
        layer, zone = title_layer(img.size, name, big=big)
        save(layer, folder / f"overlay-{ratio}.png")
        save(cover_guide(grade(img), name, an, cam, page, zone), folder / f"guide-{ratio}.jpg")
        if render is not None:
            save(render, folder / f"render-cover-{ratio}.jpg")
        if box and (box[0] < 0.01 * size[0] or box[1] < 0.01 * size[1] or box[2] > 0.99 * size[0] or box[3] > 0.99 * size[1]):
            print(f"WARNING {name} {ratio} cover: the print touches the edge of the frame; a cover must show the whole model")
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "HOWTO.md").write_text(cover_howto(name, rows))


def cover_howto(name, rows):
    ground, rim, behind = SETUP[name]
    t = TITLES[name]
    L = [f"# {t}: the MakerWorld cover is a photo of your print", "",
         "MakerWorld recommends a real photo of the print as the cover, wants the cover to agree with the three real photos "
         "every listing needs, and shows listings with a cover it finds misleading to fewer people (see `SPECS.md`). "
         "So this folder holds the frame for that photo, not a finished cover.", "",
         "| File | What it is |", "|---|---|",
         "| `guide-4x3.jpg` | The render with the frame drawn on it: where the print sits, where to focus, where the words go. Look at it while you shoot. Not for upload. |",
         "| `overlay-4x3.png` | The words alone on a see-through layer, 2400 x 1800, for any image editor. |",
         "| `render-cover-4x3.jpg` | The render cover, labelled as a render. MakerWorld allows a render as the cover only if it closely matches the print in shape, structure, proportions, material look and colour regions; a photo is the safe choice. As a gallery picture it is fine. |",
         "| `guide-3x4.jpg`, `overlay-3x4.png`, `render-cover-3x4.jpg` | The same for the optional 3:4 cover of the phone app (1800 x 2400). |", "",
         "## Make the cover", "",
         "1. Take the photo (shot A in `shot-list.md`), with the numbers below.",
         f"2. `hardware/marketing/kit cover {name} your-photo.jpg` crops it to 4:3, puts the words on it and writes "
         f"`makerworld/{name}/01-cover.jpg` without any metadata. Add `--zoom 1.2` to crop tighter and `--shift 0.05,-0.03` to "
         "move the crop (fractions of the photo, right and down are positive). Add `--tall` for the 3:4 phone cover, "
         f"which is written to `makerworld/{name}/00-cover-phone-3x4.jpg`.",
         "3. Open the result. The whole print must be in the picture and nothing of it under the words.",
         "4. Nothing else is done to the photo: no relighting, no retouching. MakerWorld allows moderate changes to background "
         "and lighting of a real photo, as long as material, colours and structure stay as in your other photos.", "",
         "## The frame", ""]
    for ratio, cam, page, box, size in rows:
        side = "left" if cam["azimuth"] > 0 else "right"
        d = cam["distance"] / 10
        L.append(f"**{ratio.replace('x', ':')}** ({size[0]} x {size[1]})")
        L.append("")
        L.append(f"- Camera: {abs(cam['azimuth']):.0f}° round the case to your {side} from straight in front, {cam['elevation']:.0f}° above the desk "
                 f"(the lens about {math.sin(math.radians(cam['elevation'])) * d:.0f} cm above the desk top).")
        L.append(f"- Lens and distance: the render is at 85 mm (full-frame equivalent) from {d:.0f} cm. With a phone's 3x lens (about 77 mm) "
                 f"stand about {d * 77 / 85:.0f} cm away, with a 2x lens (about 50 mm) about {d * 50 / 85:.0f} cm. If the phone will not focus that "
                 "close, step back along the same line and crop with `--zoom`. Do not use the wide lens up close: it bends the case.")
        if box:
            x0, y0, x1, y1 = box
            L.append(f"- Framing: the print reaches from {x0 / size[0] * 100:.0f} % to {x1 / size[0] * 100:.0f} % of the width and from "
                     f"{y0 / size[1] * 100:.0f} % to {y1 / size[1] * 100:.0f} % of the height (the amber corners in the guide). "
                     "Leave the bottom left corner dark and empty for the words.")
        L.append(f"- Screen: lit, at about 40 % brightness, showing **{PAGES.get(page, page)}**. Light bar on. Focus on the screen.")
        L.append("")
    L += ["## Light and ground", "", f"- Ground: {ground}. Rim light from behind on the right: {rim}. Small lights far behind, out of focus: {behind}.",
          "- Key light: one soft, large, neutral-white light high up on the left. Room dark."]
    if name == "radio":
        L += ["- **Now playing shows other people's names and artwork**: the title, artist, cover art and player of whatever is "
              "playing. Play something that is your own, with no third-party cover art or names, or shoot the cover with the Clock "
              "page instead. MakerWorld can take points away for branded content."]
    L += ["", "Nothing personal and no third-party logo, character or brand name may be readable anywhere in the photo: not on the "
          "screen, not on the desk, not behind it.", ""]
    return "\n".join(L)


def photo_cover(name, photo: Path, tall=False, zoom=1.0, shift=(0.0, 0.0)):
    """A MakerWorld cover from a real photo: cropped to the cover's ratio,
    with the title layer over it. Nothing else is changed in the photo."""
    from PIL import ImageOps
    size = kit.TALL if tall else kit.STILL
    img = ImageOps.exif_transpose(Image.open(photo)).convert("RGB")
    w, h = img.size
    ratio = size[0] / size[1]
    cw, ch = (w, w / ratio) if w / h < ratio else (h * ratio, h)
    cw, ch = cw / max(1.0, zoom), ch / max(1.0, zoom)
    cx = min(max(w / 2 + shift[0] * w, cw / 2), w - cw / 2)
    cy = min(max(h / 2 + shift[1] * h, ch / 2), h - ch / 2)
    img = img.crop((round(cx - cw / 2), round(cy - ch / 2), round(cx + cw / 2), round(cy + ch / 2))).resize(size, Image.LANCZOS)
    if cw < size[0] * 0.75:
        print(f"note: the crop is only {cw:.0f} px wide for a {size[0]} px cover; it will look soft")
    layer, _ = title_layer(size, name, big=1.25 if tall else 1.2)
    out = ROOT / "makerworld" / name / ("00-cover-phone-3x4.jpg" if tall else "01-cover.jpg")
    save(Image.alpha_composite(img.convert("RGBA"), layer), out)
    print(f"{out} written from {photo.name}: open it and check that the whole print shows and nothing of it lies under the words")


def strip_mp4(src, dst):
    """Copy the stream into a fresh container without any tags (no re-encode)."""
    import subprocess
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-map", "0:v", "-c", "copy", "-map_metadata", "-1",
                    "-fflags", "+bitexact", "-movflags", "+faststart", str(dst)], check=True)


def size_line(name):
    c = kit.Case(name)
    lay = c.layout("front" if "front" in c.scene["views"] else "hero")
    lo, hi = c.bounds(lay)
    s = hi - lo
    return f"{s[0]:.0f} x {s[2]:.0f} x {s[1]:.0f} mm as shown"


def step_sheet(st, name):
    """Every step on one sheet. When the grid has a cell left over, the
    first cell names the case instead of leaving a hole at the end."""
    n = len(st)
    cols = 3 if n <= 6 else 4
    rows = -(-n // cols)
    w, h = 800, 600
    gap = 10
    band = 84                                                # room for the "render" line under the pictures
    tiles = [img.resize((w, h), Image.LANCZOS) for _, img in st]
    if rows * cols > n:
        t = Image.new("RGB", (w, h), (9, 13, 18))

        def paint(d):
            tracked(d, (60, 190), "GLANCE", font("mono", 22), (*CYAN, 255), tracking=8)
            d.line((60, 232, 300, 232), fill=(*CYAN, 150), width=2)
            tracked(d, (57, 256), TITLES[name].upper(), font("head", 64), (*TEXT, 255), tracking=6)
            d.text((60, 346), f"Assembly in {n - 1} steps", font=font("body", 32), fill=(*TEXT, 235))
            d.text((60, 392), "Click-fit parts, no screws", font=font("body", 26), fill=(200, 212, 222, 245))
        tiles.insert(0, shadowed(t, paint, blur=8, strength=0.5).convert("RGB"))
    sheet = Image.new("RGB", (cols * w + (cols - 1) * gap, rows * h + (rows - 1) * gap + band), (6, 8, 11))
    for i, t in enumerate(tiles):
        sheet.paste(t, ((i % cols) * (w + gap), (i // cols) * (h + gap)))
    return sheet


def write_state(name):
    """Which model state the pictures show: the hashes of what was rendered."""
    c = kit.Case(name)
    k = c.kit
    lines = [f"# {TITLES[name]}: what the pictures show", "",
             f"Rendered from `hardware/cases/{name}` as exported by `hardware/marketing/export_case.py`.", "",
             "print/ against the scripts at export time: "
             + ", ".join(f"{v} {sum(1 for x in k['print_sync'].values() if x == v)}" for v in sorted(set(k["print_sync"].values()))), "",
             "| File in print/ | sha256 (first 16) |", "|---|---|"]
    lines += [f"| {f} | {h} |" for f, h in k["print_files"].items()]
    lines += ["", "| Assembled STL the pictures use | sha256 (first 16) |", "|---|---|"]
    lines += [f"| {f} | {h} |" for f, h in k["scene_files"].items()]
    (ROOT / "masters" / name).mkdir(parents=True, exist_ok=True)
    (ROOT / "masters" / name / "STATE.md").write_text("\n".join(lines) + "\n")


# ---- Contact sheets ----------------------------------------------------------------------

def sheet(name):
    files = sorted((ROOT / "printables" / name).glob("*.jpg"))
    mw = ROOT / "makerworld" / name
    extra = [f for f in sorted(mw.glob("*.jpg")) if f.name.startswith(("00-", "01-"))]      # the owner's photo covers, once made
    extra += [mw / "cover-template" / n for n in ("guide-4x3.jpg", "guide-3x4.jpg") if (mw / "cover-template" / n).exists()]
    extra += [f for f in sorted(mw.glob("*.jpg")) if f.name.endswith(("-hero.jpg", "-desk.jpg"))]
    files = files + extra
    if not files:
        return
    cols, tw, th, gap = 5, 640, 480, 12
    rows = -(-len(files) // cols)
    top = 120
    img = Image.new("RGB", (cols * tw + (cols + 1) * gap, top + rows * (th + gap + 34) + gap), (8, 10, 14))
    d = ImageDraw.Draw(img)
    tracked(d, (gap + 6, 34), f"GLANCE // {TITLES[name].upper()}", font("head", 46), TEXT, tracking=5)
    d.text((gap + 8 + 700, 50), "contact sheet: Printables set, then MakerWorld's cover guides and its hero and desk renders", font=font("mono", 24), fill=DIM)
    for i, f in enumerate(files):
        t = Image.open(f).convert("RGB")
        t.thumbnail((tw, th), Image.LANCZOS)
        x = gap + (i % cols) * (tw + gap)
        y = top + (i // cols) * (th + gap + 34)
        img.paste(t, (x + (tw - t.width) // 2, y + (th - t.height) // 2))
        site = "mw" if "makerworld" in f.parts else "pr"
        d.text((x + 4, y + th + 6), f"{site}/{f.name}", font=font("mono", 20), fill=DIM)
    save(img, ROOT / "contact" / f"{name}.jpg", quality=88)


def sheets(cases):
    rows = []
    for c in cases:
        d = ROOT / "printables" / c
        pick = [f for f in sorted(d.glob("*.jpg")) if any(k in f.name for k in ("cover", "hero", "back", "exploded", "desk", "assembly"))][:6]
        if pick:
            rows.append((c, pick))
    fam = [f for f in sorted((ROOT / "family").glob("*.jpg"))]
    tw, th, gap = 560, 420, 10
    cols = 6
    top = 110
    h = top + (len(rows) + (1 if fam else 0)) * (th + gap) + gap
    img = Image.new("RGB", (200 + cols * (tw + gap) + gap, h), (8, 10, 14))
    d = ImageDraw.Draw(img)
    tracked(d, (24, 32), "GLANCE CASES // MARKETING KIT", font("head", 44), TEXT, tracking=5)
    y = top
    for c, pick in rows:
        tracked(d, (24, y + th // 2 - 14), TITLES[c].upper(), font("head", 26), CYAN, tracking=3)
        for i, f in enumerate(pick):
            t = Image.open(f).convert("RGB")
            t.thumbnail((tw, th), Image.LANCZOS)
            img.paste(t, (200 + i * (tw + gap) + (tw - t.width) // 2, y + (th - t.height) // 2))
        y += th + gap
    if fam:
        tracked(d, (24, y + th // 2 - 14), "FAMILY", font("head", 26), CYAN, tracking=3)
        for i, f in enumerate(fam[:cols]):
            t = Image.open(f).convert("RGB")
            t.thumbnail((tw, th), Image.LANCZOS)
            img.paste(t, (200 + i * (tw + gap) + (tw - t.width) // 2, y + (th - t.height) // 2))
    save(img, ROOT / "contact" / "overall.jpg", quality=88)
    shot_list_covers(cases)
    print("contact sheets written")


def cover_frames(name):
    """[(ratio, camera, page, box, size)] of the two MakerWorld covers, from the renders that were pulled."""
    cams = cover_cameras(name)
    out = []
    for ratio, shot, size in (("4x3", "cover-lamps", kit.STILL), ("3x4", "cover-tall", kit.TALL)):
        an = anchors(name, shot, width=size[0])
        img = load(name, shot)
        if img is None or not an:
            continue
        k = img.size[0] / size[0]
        box = box_of(name, {key: [v[0] / k, v[1] / k] for key, v in an.items()}, size)
        out.append((ratio, cams[ratio][0], cams[ratio][1], box, size))
    return out


def shot_list_covers(cases):
    """Shot A in shot-list.md, written from the same numbers as the cover
    guides, between two markers, so the list and the templates cannot drift."""
    path = ROOT / "shot-list.md"
    if not path.exists():
        return
    L = ["| Case | Walk round | Height | Distance (3x / 2x phone lens) | The print in the frame, width / height | Page on the screen | Ground | Rim light | Lights far behind |",
         "|---|---|---|---|---|---|---|---|---|"]
    for c in cases:
        for ratio, cam, page, box, size in cover_frames(c):
            if ratio != "4x3":
                continue
            d = cam["distance"] / 10
            side = "left" if cam["azimuth"] > 0 else "right"
            frame = (f"{box[0] / size[0] * 100:.0f} to {box[2] / size[0] * 100:.0f} % / {box[1] / size[1] * 100:.0f} to {box[3] / size[1] * 100:.0f} %"
                     if box else "see the guide")
            ground, rim, behind = SETUP[c]
            L.append(f"| {TITLES[c]} | {abs(cam['azimuth']):.0f}° to your {side} | {cam['elevation']:.0f}° above the desk, lens about "
                     f"{math.sin(math.radians(cam['elevation'])) * d:.0f} cm up | {d * 77 / 85:.0f} cm / {d * 50 / 85:.0f} cm | {frame} | "
                     f"{PAGES.get(page, page)} | {ground} | {rim} | {behind} |")
    text = path.read_text()
    a, b = "<!-- covers:start -->", "<!-- covers:end -->"
    if a in text and b in text:
        text = text.split(a)[0] + a + "\n" + "\n".join(L) + "\n" + b + text.split(b)[1]
        path.write_text(text)
