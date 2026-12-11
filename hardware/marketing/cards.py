"""The designed pictures: a dark panel with the logo and the words beside a
framed picture, never over the print.

- `cover`, `tall`: a case's cover (4:3) and the phone app's cover (3:4),
  around a photo of the print (photos.py) or a render (`render_covers`).
- `software`: "more than a case", the desktop app and six pages of Glance,
  so a case's listing shows the whole project. Screenshots only: the app's
  Deck view and pages from the simulator, none of them with a third-party
  name on it.

Each picture says what it shows: "photo of the print", "render of the print
files" or "screenshots of the software".
"""
from __future__ import annotations

from PIL import Image, ImageDraw, ImageFilter

import compose as C
import kit

BG = (6, 9, 13)
GRID = (12, 18, 24)
PHOTO = "PHOTO OF THE PRINT"
RENDER = "RENDER OF THE PRINT FILES"
SCREENS = "SCREENSHOTS OF THE SOFTWARE"

# What a cover says the case has: only what its README and listing say.
FEATURES = {
    "pod": [("CLICK-ON COVER", "Sprung latches and tabs, no screws"),
            ("PRINTED GRAPHICS", "In the print's colours: no paint, no stickers"),
            ("LIGHT BAR", "Carries the board's RGB LED to the front")],
    "link": [("KEYED FRAMES", "Bow-tie keys join 2 to 6 boards"),
             ("ONE SCREEN", "Glance draws across the bezels"),
             ("DESK OR WALL", "Feet for a desk, one screw per link")],
    "terminal": [("DEEP HEAD", "Narrows to the back, slits in the top"),
                 ("SCREEN MASK", "Printed in, with a block cursor"),
                 ("CLICK-ON FOOT", "Slides on, clicks, leans back 8 degrees")],
    "console": [("KEY DECK", "The screen lies back at 28 degrees"),
                ("WOOD CHEEKS", "Slide on from below on rails"),
                ("WRITE-ON FIELDS", "Four white fields under the keys")],
    "radio": [("PORTABLE RADIO", "Grille, tuning scale, carrying bar"),
              ("NOW PLAYING", "Made for the page that shows your music"),
              ("NO SCREWS", "The cover and the back click in")],
}
KICKER = {"link": "PRINTABLE FRAMES"}
# The software picture: the app, then six pages (docs/img/screens), none naming a third party.
APP = kit.REPO / "docs" / "img" / "desktop" / "deck.png"
PAGES = [("pet", "PET PAGE"), ("radar", "RADAR PAGE"), ("deck", "DECK PAGE"), ("deck-home", "DECK, HOME KEYS"),
         ("pulse", "PULSE PAGE"), ("life", "LIFE PAGE")]
SOFTWARE = [("FIRMWARE", "Flash a board from your browser"),
            ("DESKTOP APP", "macOS, Windows, Linux; USB or Wi-Fi"),
            ("YOUR AGENTS", "One list on the board; approve by touch"),
            ("PAGES", "A pet, keys, clocks, music and more")]
# Every cover says the software comes with the case: the case is one part of Glance.
INCLUDED = ("FREE SOFTWARE INCLUDED", "Glance firmware and a desktop app for macOS, Windows and Linux. Open source.")


# ---- Pictures in a frame ------------------------------------------------------------------

def fit(img, box, size, what, keep=None):
    """The crop around `box`, widened (or made taller) about its middle to the
    ratio of `size`, kept inside the picture, then scaled to `size`. `keep`
    (default `box`) must stay whole: a warning says when it does not."""
    x0, y0, x1, y1 = box
    ratio = size[0] / size[1]
    w, h = x1 - x0, y1 - y0
    w, h = (h * ratio, h) if w / h < ratio else (w, w / ratio)
    W, H = img.size
    k = min(1.0, W / w, H / h)
    w, h = w * k, h * k
    cx = min(max((x0 + x1) / 2, w / 2), W - w / 2)
    cy = min(max((y0 + y1) / 2, h / 2), H - h / 2)
    kx0, ky0, kx1, ky1 = keep or box
    if kx0 < cx - w / 2 - 1 or ky0 < cy - h / 2 - 1 or kx1 > cx + w / 2 + 1 or ky1 > cy + h / 2 + 1:
        print(f"WARNING {what}: part of the print falls outside the frame; a cover must show it whole")
    if w < size[0] * 0.8:
        print(f"note {what}: {w:.0f} px of picture for {size[0]} px; a larger original would be sharper")
    return img.crop((round(cx - w / 2), round(cy - h / 2), round(cx + w / 2), round(cy + h / 2))).resize(size, Image.LANCZOS)


def vignette(img, depth=0.9):
    w, h = img.size
    mask = Image.new("L", (w // 8, h // 8), 0)
    ImageDraw.Draw(mask).ellipse((-w // 24, -h // 24, w // 8 + w // 24, h // 8 + h // 24), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(w // 40)).resize((w, h))
    return Image.composite(img, Image.eval(img, lambda v: int(v * depth)), mask)


def render_shot(name, still, margin=0.12):
    """A cover render, the box its print fills (from the corners the render
    reported, `compose.box_of`) with some room round it, and the tight box.
    The painted cover shares the lamps cover's camera."""
    img = C.load(name, still)
    if img is None:
        return None, None, None
    an = C.anchors(name, "cover-tall" if still == "cover-tall" else "cover-lamps", width=img.size[0])
    box = C.box_of(name, an, img.size) if an else None
    if box is None:
        whole = (0, 0, img.size[0], img.size[1])
        return img, whole, whole
    x0, y0, x1, y1 = box
    mx, my = (x1 - x0) * margin, (y1 - y0) * margin
    return img, (x0 - mx, y0 - my, x1 + mx, y1 + my), box


# ---- The parts of a layout --------------------------------------------------------------

def canvas(size, glow):
    """Near black with a faint grid, and a cyan light behind where the picture goes."""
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
    """A picture on the canvas, with a cyan glow round it and a hairline."""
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


def tag(d, xy, f, text):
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


def features(d, x, y, step, items, fh=None, fb=None, bullet=14):
    fh, fb = fh or C.font("head", 34), fb or C.font("body", 33)
    for i, (head, body) in enumerate(items):
        yy = y + i * step
        d.rectangle((x, yy + 8, x + bullet, yy + 8 + bullet), fill=C.CYAN)
        C.tracked(d, (x + bullet + 22, yy - 4), head, fh, (*C.CYAN, 255), tracking=4)
        d.text((x + bullet + 22, yy + 46), body, font=fb, fill=(*C.TEXT, 240))


def included(d, box, fh=None, fb=None, lead=None):
    """The box that says the software comes with the case: a cyan edge, the claim, and what it is."""
    fh, fb = fh or C.font("head", 34), fb or C.font("body", 31)
    x0, y0, x1, y1 = box
    d.rounded_rectangle(box, radius=18, fill=(*C.CYAN, 26), outline=(*C.CYAN, 210), width=3)
    d.rounded_rectangle((x0, y0, x0 + 12, y1), radius=6, fill=(*C.CYAN, 255))
    pad = 40
    C.tracked(d, (x0 + pad, y0 + 26), INCLUDED[0], fh, (*C.CYAN, 255), tracking=4)
    lead = lead or round(fb.size * 1.32)
    para(d, (x0 + pad, y0 + 26 + round(fh.size * 1.6)), INCLUDED[1], fb, x1 - x0 - pad - 28, (*C.TEXT, 245), lead)


def para(d, xy, text, f, width, fill, lead):
    """Text wrapped to `width` pixels. Returns the y under it."""
    x, y = xy
    line = ""
    for word in text.split():
        t = (line + " " + word).strip()
        if line and d.textlength(t, font=f) > width:
            d.text((x, y), line, font=f, fill=fill)
            y += lead
            line = word
        else:
            line = t
    if line:
        d.text((x, y), line, font=f, fill=fill)
        y += lead
    return y


def title_size(d, text, width, size):
    """The largest Orbitron size up to `size` at which `text` is no wider than `width`."""
    while size > 60:
        f = C.font("head", size)
        if sum(d.textlength(ch, font=f) for ch in text) + size * 0.064 * (len(text) - 1) <= width:
            break
        size -= 4
    return size


def title(d, xy, text, width, size, centre=None):
    """The case's name, fitted to `width`; `centre` keeps a smaller name on the same middle line."""
    k = title_size(d, text, width, size)
    y = xy[1] + ((size - k) * 0.55 if centre else 0)
    C.tracked(d, (xy[0], y), text, C.font("head", k), (*C.TEXT, 255), tracking=k * 0.064)
    return k


def kicker(d, x, y, text, end=720):
    k = C.tracked(d, (x, y), text, C.font("mono", 32), (*C.CYAN, 255), tracking=9)
    if x + k + 30 < end:
        d.line((x + k + 30, y + 18, end, y + 18), fill=(*C.CYAN, 120), width=2)


# ---- The pictures -----------------------------------------------------------------------

COVER_PANEL = (940, 70, 1390, 1660)                           # x, y, width, height of the picture on a 4:3 cover
WIDE_PANEL = (70, 70, 2260, 1110)                             # the same for a wide print: picture on top, words below
TALL_PANEL = (100, 620, 1600, 1400)


def wide(box):
    """Whether a print this shape needs the wide cover to be seen whole."""
    return (box[2] - box[0]) / (box[3] - box[1]) > 1.25


def cover(name, shot, label):
    """4:3: the brand and the case's words on the left, the picture on the right.
    `shot` is the picture, already fitted to the panel."""
    W, H = kit.STILL
    px, py, pw, ph = COVER_PANEL
    img = canvas((W, H), (px - 200, py + 200, px + pw + 200, py + ph - 200))
    img = framed(img, shot, (px, py))
    img = mark(img, 116, (110, 104)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (px, py, px + pw, py + ph))
    x = 112
    kicker(d, x, 302, KICKER.get(name, "PRINTABLE CASE"))
    title(d, (x - 8, 350), C.TITLES[name].upper(), 760, 250, centre=True)
    d.text((x, 650), C.HOOKS[name], font=C.font("body", 54), fill=(*C.TEXT, 245))
    features(d, x, 790, 140, FEATURES[name])
    included(d, (x - 6, 1196, 866, 1396))
    C.tracked(d, (x, 1462), "FITS", C.font("mono", 28), (*C.DIM, 255), tracking=8)
    boards(d, x, 1506, C.font("mono", 40))
    tag(d, (px + 30, py + ph - 30 - 54), C.font("mono", 26), label)
    return img


def cover_wide(name, shot, label):
    """4:3 for a print wider than it is tall (a row of links, a wedge, a radio):
    the picture across the top, the brand, the name and the claims below it."""
    W, H = kit.STILL
    px, py, pw, ph = WIDE_PANEL
    img = canvas((W, H), (px + 200, py + 100, px + pw - 200, py + ph - 100))
    img = framed(img, shot, (px, py))
    img = mark(img, 92, (112, 1236)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (px, py, px + pw, py + ph))
    x = 112
    title(d, (x - 6, 1372), C.TITLES[name].upper(), 820, 150, centre=True)
    d.text((x, 1580), C.HOOKS[name], font=C.font("body", 46), fill=(*C.TEXT, 245))
    features(d, 1010, 1250, 128, FEATURES[name], C.font("head", 30), C.font("body", 30))
    C.tracked(d, (1730, 1252), "FITS", C.font("mono", 28), (*C.DIM, 255), tracking=8)
    boards(d, 1730, 1300, C.font("mono", 36))
    included(d, (1724, 1470, 2330, 1650), C.font("head", 28), C.font("body", 27))
    tag(d, (px + 30, py + ph - 30 - 54), C.font("mono", 26), label)
    return img


def tall(name, shot, label):
    """3:4 for the phone app: brand and name on top, the picture, the boards below."""
    W, H = kit.TALL
    px, py, pw, ph = TALL_PANEL
    img = canvas((W, H), (px + 100, py + 100, px + pw - 100, py + ph - 100))
    img = framed(img, shot, (px, py))
    img = mark(img, 120, (104, 100)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (px, py, px + pw, py + ph))
    title(d, (96, 262), C.TITLES[name].upper(), 1600, 210, centre=True)
    d.text((104, 500), C.HOOKS[name], font=C.font("body", 54), fill=(*C.TEXT, 245))
    included(d, (98, 2072, 1702, 2214), C.font("head", 36), C.font("body", 33))
    boards(d, 100, 2250, C.font("mono", 38), gap=20, across=True)
    tag(d, (px + 30, py + ph - 30 - 54), C.font("mono", 26), label)
    return img


def render_covers(name):
    """The covers from the renders, for a case without photos and for MakerWorld's
    cover template: {"printables": painted backdrop, "4x3", "3x4": plain lamps}."""
    out = {}
    for key, still in (("printables", "cover"), ("4x3", "cover-lamps")):
        img, box, tight = render_shot(name, still)
        if img is not None:
            layout, panel = (cover_wide, WIDE_PANEL) if wide(tight) else (cover, COVER_PANEL)
            out[key] = layout(name, fit(img, box, panel[2:], f"{name} {still}", keep=tight), RENDER)
    img, box, tight = render_shot(name, "cover-tall")
    if img is not None:
        out["3x4"] = tall(name, fit(img, box, TALL_PANEL[2:], f"{name} cover-tall", keep=tight), RENDER)
    return out


def software(name=None):
    """4:3, "more than a case": the desktop app and six pages, with what Glance
    is beside them. `name` puts the case in the words; None is for the family."""
    W, H = kit.STILL
    gx, gy, gw = 940, 0, 1390
    gap = 24
    app = Image.open(APP).convert("RGB")
    ah = round(gw * app.height / app.width)
    tw = (gw - 2 * gap) // 3
    th = round(tw * 3 / 4)
    lab = 46                                                  # the label line under each picture
    total = ah + 2 * th + 3 * lab + 2 * gap
    gy = (H - total) // 2
    img = canvas((W, H), (gx - 200, gy + 200, gx + gw + 200, gy + total - 200))
    img = framed(img, app.resize((gw, ah), Image.LANCZOS), (gx, gy))
    labels = [(gx, gy + ah + 12, "DESKTOP APP  /  MACOS, WINDOWS, LINUX")]
    for i, (page, label) in enumerate(PAGES):
        scr = Image.open(kit.REPO / "docs" / "img" / "screens" / f"{page}.png").convert("RGB").resize((tw, th), Image.LANCZOS)
        x, y = gx + (i % 3) * (tw + gap), gy + ah + lab + gap + (i // 3) * (th + lab + gap)
        img = framed(img, scr, (x, y), halo=False)
        labels.append((x, y + th + 12, label))
    img = mark(img, 100, (110, 104)).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")
    brackets(d, (gx, gy, gx + gw, gy + total))
    for x, y, label in labels:
        C.tracked(d, (x, y), label, C.font("mono", 24), (*C.CYAN, 255), tracking=4)
    x = 112
    kicker(d, x, 290, f"THE {C.TITLES[name].upper()} RUNS GLANCE" if name else "FIVE CASES, ONE PROJECT")
    C.tracked(d, (x - 4, 350), "MORE THAN", C.font("head", 86), (*C.TEXT, 255), tracking=6)
    C.tracked(d, (x - 4, 456), "A CASE" if name else "CASES", C.font("head", 86), (*C.TEXT, 255), tracking=6)
    who = f"The {C.TITLES[name]} is" if name else "Every case is"
    y = para(d, (x, 612), f"{who} made for Glance: free, open-source software that turns these boards into desk "
                          "displays for your coding agents.", C.font("body", 36), 740, (*C.TEXT, 235), 46)
    features(d, x, y + 70, 150, SOFTWARE)
    tag(d, (x - 22, 1650), C.font("mono", 26), SCREENS)
    return img
