#!/usr/bin/env python3
"""Builds the runtime images from the committed art sources.

    uv run --with pillow python scripts/build-assets.py            # build everything
    uv run --with pillow python scripts/build-assets.py panel icons # only entries whose out/name matches
    uv run --with pillow python scripts/build-assets.py --import    # copy picked raw outputs from art/inbox into art/src first

Raw Codex output lands in art/inbox/<job>/ (git-ignored). `art/assets.json`
says which raw files are kept (the "import" map, copied into art/src/ and
committed) and how each source becomes runtime assets (the "assets" list):

  kind "nine"   9-slice frame: downsampled to `size`, the 9-slice `inset`
                (in output pixels) recorded in img/art.json for the HUD.
  kind "image"  trimmed to its alpha box and fitted into `size` (w, h).
  kind "sheet"  a grid of `cols` x `rows` items, cut into cells, each trimmed
                and fitted into a square per entry in `sizes`; output names are
                "<prefix><name>-<size>".
  kind "sprites" animation frames of one character, cut from pose sheets
                (`sheets`, each `cols` x `rows` cells). Every frame is scaled
                by its sheet's factor (so the `standing` cells are `body`
                pixels from the ground to the top of the head), then placed
                on a `size` canvas with the middle of its feet on `anchor`:
                frames never jump against each other. A frame with `like`
                keeps the pixels of that frame wherever the two hardly
                differ, so only what really moves changes; `dim` makes a
                copy with the visor's light out (a blink).
  kind "png"    full-colour PNG written to `dest` (bezel, hero), optional `size`.
  kind "icns"   macOS icon from a 1024 master, written to `dest`.
  kind "bezel"  board picture with a pure-green screen: cropped, scaled so the
                screen is `screen` (w, h) px, screen made transparent, PNG +
                JSON (screen rect) written to `dest`.
  kind "hero"   painted scene with a green screen; the rendered screen PNG
                `screen` (run the `render` command in the entry first) is
                pasted in; written to `dest`.

UI art is painted greyscale (see art/jobs/_style.txt) and re-coloured at
runtime through a luminance ramp, so "grey" entries are stored as pure grey +
alpha. Cleaning keeps them cheap to stream: alpha is snapped near 0 and 255,
near-black is flattened to one value, and the stretched centre of a 9-slice is
made perfectly flat.

Output: app/Assets/img/<name>.qoi and app/Assets/img/art.json.
"""
import json
import shutil
import struct
import sys
from pathlib import Path

from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ART = ROOT / "art"
SRC = ART / "src"
INBOX = ART / "inbox"
OUT = ROOT / "app" / "Assets" / "img"


# --- QOI encoder (https://qoiformat.org) -------------------------------------

def qoi_encode(img: Image.Image) -> bytes:
    img = img.convert("RGBA")
    w, h = img.size
    px = img.tobytes()
    out = bytearray(b"qoif" + struct.pack(">IIBB", w, h, 4, 0))
    index = [(0, 0, 0, 0)] * 64
    prev = (0, 0, 0, 255)
    run = 0
    n = w * h
    for i in range(n):
        p = (px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3])
        if p == prev:
            run += 1
            if run == 62 or i == n - 1:
                out.append(0xC0 | (run - 1))
                run = 0
            continue
        if run:
            out.append(0xC0 | (run - 1))
            run = 0
        r, g, b, a = p
        slot = (r * 3 + g * 5 + b * 7 + a * 11) % 64
        if index[slot] == p:
            out.append(slot)
        else:
            index[slot] = p
            if a == prev[3]:
                dr = ((r - prev[0] + 128) & 255) - 128
                dg = ((g - prev[1] + 128) & 255) - 128
                db = ((b - prev[2] + 128) & 255) - 128
                drg, dbg = dr - dg, db - dg
                if -2 <= dr <= 1 and -2 <= dg <= 1 and -2 <= db <= 1:
                    out.append(0x40 | (dr + 2) << 4 | (dg + 2) << 2 | (db + 2))
                elif -32 <= dg <= 31 and -8 <= drg <= 7 and -8 <= dbg <= 7:
                    out += bytes((0x80 | (dg + 32), (drg + 8) << 4 | (dbg + 8)))
                else:
                    out += bytes((0xFE, r, g, b))
            else:
                out += bytes((0xFF, r, g, b, a))
        prev = p
    out += b"\x00" * 7 + b"\x01"
    return bytes(out)


# --- image helpers -------------------------------------------------------------

def load(path: Path, key=None) -> Image.Image:
    img = Image.open(path).convert("RGBA")
    if key:
        img = keyed(img, key)
    return img


def keyed(img: Image.Image, key) -> Image.Image:
    """Alpha from a flat backdrop colour, for sources that came back opaque."""
    kr, kg, kb = key
    px = img.load()
    w, h = img.size
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            d = max(abs(r - kr), abs(g - kg), abs(b - kb))
            if d < 40:
                px[x, y] = (0, 0, 0, 0)
            elif d < 90:
                px[x, y] = (r, g, b, a * (d - 40) // 50)
    return img


def resize(img: Image.Image, size) -> Image.Image:
    """Downsample with premultiplied alpha so edges do not pick up the
    transparent colour, then a light sharpen to keep small art crisp."""
    w, h = size
    if img.size == (w, h):
        return img
    pre = img.convert("RGBa")
    # Box-reduce most of the way, finish with Lanczos: smooth and no moire.
    while pre.width >= w * 4 and pre.height >= h * 4:
        pre = pre.reduce(2)
    pre = pre.resize((w, h), Image.LANCZOS)
    out = pre.convert("RGBA")
    if max(w, h) <= 128:
        rgb = out.convert("RGB").filter(ImageFilter.UnsharpMask(radius=0.8, percent=60, threshold=2))
        out = Image.merge("RGBA", (*rgb.split(), out.getchannel("A")))
    return out


def trim(img: Image.Image, threshold=24) -> Image.Image:
    alpha = img.getchannel("A").point(lambda a: 255 if a > threshold else 0)
    box = alpha.getbbox()
    return img.crop(box) if box else img


def fit(img: Image.Image, w: int, h: int, pad: int = 0) -> Image.Image:
    """Scales `img` to fit inside w x h (minus pad) and centres it."""
    scale = min((w - 2 * pad) / img.width, (h - 2 * pad) / img.height)
    nw, nh = max(1, round(img.width * scale)), max(1, round(img.height * scale))
    small = resize(img, (nw, nh))
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    canvas.paste(small, ((w - nw) // 2, (h - nh) // 2))
    return canvas


def clean(img: Image.Image, grey: bool, black: int = 22, levels: int = 64) -> Image.Image:
    """Snaps alpha, flattens near-black and posterises, so flat areas stay
    exactly flat (they compress to nothing on the wire)."""
    img = img.copy()
    px = img.load()
    w, h = img.size
    step = 256 // levels
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if a < 20:
                px[x, y] = (0, 0, 0, 0)
                continue
            if a > 232:
                a = 255
            if grey:
                l = (r * 77 + g * 150 + b * 29) >> 8
                l = black if l <= black else min(255, (l // step) * step + step // 2)
                px[x, y] = (l, l, l, a)
            else:
                px[x, y] = (r, g, b, a)
    return img


def flatten_centre(img: Image.Image, ix: int, iy: int) -> Image.Image:
    """The stretched middle of a 9-slice becomes one colour (its median)."""
    w, h = img.size
    box = (ix, iy, w - ix, h - iy)
    if box[2] <= box[0] or box[3] <= box[1]:
        return img
    centre = img.crop(box)
    raw = centre.tobytes()
    colors = sorted((tuple(raw[i:i + 4]) for i in range(0, len(raw), 4)), key=lambda p: (p[3], p[0]))
    median = colors[len(colors) // 2]
    img = img.copy()
    img.paste(Image.new("RGBA", centre.size, median), box[:2])
    return img


def even_edges(img: Image.Image, ix: int, iy: int) -> Image.Image:
    """Edges between corners get stretched: replace each edge band with one
    representative row/column so stretching never smears a stray detail."""
    w, h = img.size
    img = img.copy()
    mid_col = img.crop((w // 2, 0, w // 2 + 1, h))
    for x in range(ix, w - ix):
        img.paste(mid_col.crop((0, 0, 1, iy)), (x, 0))
        img.paste(mid_col.crop((0, h - iy, 1, h)), (x, h - iy))
    mid_row = img.crop((0, h // 2, w, h // 2 + 1))
    for y in range(iy, h - iy):
        img.paste(mid_row.crop((0, 0, ix, 1)), (0, y))
        img.paste(mid_row.crop((w - ix, 0, w, 1)), (w - ix, y))
    return img


def save_qoi(img: Image.Image, name: str):
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / f"{name}.qoi").write_bytes(qoi_encode(img))
    preview = ART / "work" / "preview"
    preview.mkdir(parents=True, exist_ok=True)
    img.save(preview / f"{name}.png")
    print(f"  {name}.qoi {img.width}x{img.height}")


# --- entry kinds -----------------------------------------------------------------

def crop_box(img: Image.Image, crop):
    if not crop:
        return img
    x, y, w, h = crop
    if all(isinstance(v, float) for v in crop):  # fractions of the source
        x, y, w, h = round(x * img.width), round(y * img.height), round(w * img.width), round(h * img.height)
    return img.crop((x, y, x + w, y + h))


def build_nine(e, meta):
    img = crop_box(load(SRC / e["src"], e.get("key")), e.get("crop"))
    if e.get("trim", True):
        img = trim(img)
    w, h = e["size"]
    out = resize(img, (w, h))
    out = clean(out, e.get("grey", True), black=e.get("black", 22), levels=e.get("levels", 64))
    inset = e["inset"]
    inset_x = e.get("insetX", inset)
    if e.get("even", True):
        out = even_edges(out, inset_x, inset)
    if e.get("flatten", True):
        out = flatten_centre(out, inset_x, inset)
    save_qoi(out, e["out"])
    meta[e["out"]] = {"inset": inset, "insetX": inset_x, "pad": e.get("pad", [inset // 2] * 4)}


def build_image(e, meta):
    img = crop_box(load(SRC / e["src"], e.get("key")), e.get("crop"))
    if e.get("trim", True):
        img = trim(img)
    sizes = e.get("sizes") or {e["out"]: e["size"]}
    for name, size in sizes.items():
        w, h = (size, size) if isinstance(size, int) else size
        out = fit(img, w, h, e.get("pad", 0)) if e.get("fit", True) else resize(img, (w, h))
        save_qoi(clean(out, e.get("grey", True), black=e.get("black", 22), levels=e.get("levels", 64)), name)
        if "meta" in e:
            meta[name] = e["meta"]


def build_sheet(e, meta):
    img = crop_box(load(SRC / e["src"], e.get("key")), e.get("crop"))
    cols, rows = e["cols"], e["rows"]
    cw, ch = img.width / cols, img.height / rows
    margin = e.get("margin", 0.04)
    for i, name in enumerate(e["names"]):
        if not name:
            continue
        c, r = i % cols, i // cols
        box = (round((c + margin) * cw), round((r + margin) * ch), round((c + 1 - margin) * cw), round((r + 1 - margin) * ch))
        cell = trim(img.crop(box))
        for size in e["sizes"]:
            pad = 0 if size <= 16 else 1
            out = clean(fit(cell, size, size, pad), e.get("grey", True), black=e.get("black", 22))
            save_qoi(out, f"{e.get('prefix', '')}{name}-{size}")


def opaque_runs(alpha: Image.Image, level=128):
    """Per row: the widest unbroken run of opaque pixels."""
    px = alpha.load()
    rows = []
    for y in range(alpha.height):
        best = run = 0
        for x in range(alpha.width):
            run = run + 1 if px[x, y] > level else 0
            best = max(best, run)
        rows.append(best)
    return rows


def settle(img: Image.Image, base: Image.Image, tol=12) -> Image.Image:
    """`img` with `base`'s pixels wherever the two hardly differ. Two painted
    frames of "the same pose" never match to the pixel; without this the
    whole figure shimmers when only a finger moves."""
    from PIL import ImageChops
    dl = ImageChops.difference(img.convert("L"), base.convert("L")).point(lambda v: 255 if v > tol else 0)
    da = ImageChops.difference(img.getchannel("A"), base.getchannel("A")).point(lambda v: 255 if v > 2 * tol else 0)
    mask = ImageChops.lighter(dl, da)
    # Drop single-pixel specks, then take a margin round what really changed.
    mask = mask.filter(ImageFilter.MinFilter(3)).filter(ImageFilter.MaxFilter(3)).filter(ImageFilter.MaxFilter(5))
    return Image.composite(img, base, mask)


def dimmed(img: Image.Image, to: int) -> Image.Image:
    """A copy with the visor's light bar out: the brightest wide run of
    pixels in the upper half and what glows round it go down to `to`."""
    w, h = img.size
    px = img.convert("L").load()
    best = (0, 0, 0)
    for y in range(h // 2):
        run = 0
        for x in range(w):
            run = run + 1 if px[x, y] >= 200 else 0
            if run > best[0]:
                best = (run, x - run + 1, y)
    if best[0] == 0:
        return img.copy()
    seen, stack = set(), [(best[1], best[2])]
    while stack:
        x, y = stack.pop()
        # The bar and its bloom; the glass round it is dark and stops the fill.
        if (x, y) in seen or not (0 <= x < w and 0 <= y < h) or px[x, y] < 120:
            continue
        seen.add((x, y))
        stack += [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
    out = img.copy()
    opx = out.load()
    for x, y in seen:
        r, g, b, a = opx[x, y]
        opx[x, y] = (to, to, to, a)
    return out


def build_sprites(e, meta):
    from PIL import ImageChops
    cols, rows = e["cols"], e["rows"]
    width, height = e["size"]
    ax, ay = e["anchor"]
    sheets = {key: load(SRC / path) for key, path in e["sheets"].items()}

    def cell(tag):
        img, i = sheets[tag[0]], int(tag[1:])
        cw, ch = img.width / cols, img.height / rows
        c, r = i % cols, i // cols
        out = img.crop((round(c * cw), round(r * ch), round((c + 1) * cw), round((r + 1) * ch)))
        # One source pixel off the edge: the cut-out's fringe never reaches the sprite.
        out.putalpha(out.getchannel("A").filter(ImageFilter.MinFilter(3)))
        return out

    def body(img):
        """Ground to the top of the head (the antenna is thinner than `head`)."""
        runs = opaque_runs(img.getchannel("A"))
        head = img.width * e.get("head", 0.23)
        top = next(y for y, run in enumerate(runs) if run >= head)
        ground = max(y for y, run in enumerate(runs) if run > 0)
        return ground - top

    scale = {}
    for key in sheets:
        heights = sorted(body(cell(tag)) for tag in e["standing"] if tag[0] == key)
        # `adjust` evens out sheets whose figure was painted with a slightly
        # larger or smaller head for the same height.
        scale[key] = e["body"] / heights[len(heights) // 2] * e.get("adjust", {}).get(key, 1)

    def place(tag, shift=(0, 0), nudge=(0, 0)):
        src = cell(tag)
        s = scale[tag[0]]
        box = src.getchannel("A").point(lambda a: 255 if a > 40 else 0).getbbox()
        feet = src.getchannel("A").point(lambda a: 255 if a > 40 else 0).crop(
            (0, box[3] - max(3, (box[3] - box[1]) // 10), src.width, box[3])).getbbox()
        small = resize(src, (round(src.width * s), round(src.height * s)))
        x = round(ax - (feet[0] + feet[2]) / 2 * s) + shift[0] + nudge[0]
        y = round(ay - box[3] * s) + shift[1] + nudge[1]
        canvas = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        canvas.paste(small, (x, y))
        cut = [side for side, over in (("left", x + box[0] * s < 0), ("top", y + box[1] * s < 0),
                                       ("right", x + box[2] * s > width), ("bottom", y + box[3] * s > height)) if over]
        if cut:
            print(f"  WARNING {tag}: cut off at the {', '.join(cut)}")
        return clean(canvas, True, black=e.get("black", 22), levels=e.get("levels", 64))

    built = {}
    for name, f in e["frames"].items():
        if "dim" in f:
            built[name] = dimmed(built[f["dim"]], f.get("to", 40))
        else:
            shift = tuple(f.get("shift", (0, 0)))
            out = place(f["cell"], shift)
            if "like" in f:
                base = built[f["like"]]
                # Rounding can leave the pair a pixel apart: take the best fit.
                def distance(img):
                    return sum(ImageChops.difference(img.convert("LA"), base.convert("LA")).convert("L").histogram()[24:])
                fits = [(distance(img), img) for img in (place(f["cell"], shift, (dx, dy)) for dx in (-1, 0, 1) for dy in (-1, 0, 1))]
                out = settle(min(fits, key=lambda fit: fit[0])[1], base, e.get("tolerance", 12))
            built[name] = out
        save_qoi(built[name], f"{e['prefix']}{name}")


def build_png(e, meta):
    img = crop_box(load(SRC / e["src"], e.get("key")), e.get("crop"))
    if "size" in e:
        img = resize(img, tuple(e["size"]))
    dest = ROOT / e["dest"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    img.save(dest, optimize=True)
    print(f"  {e['dest']} {img.width}x{img.height}")


def build_icns(e, meta):
    img = load(SRC / e["src"]).resize((1024, 1024), Image.LANCZOS)
    dest = ROOT / e["dest"]
    img.save(dest, format="ICNS", sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    print(f"  {e['dest']}")


def green_box(img: Image.Image):
    """Bounding box of the pure-green screen placeholder the art was painted with."""
    rgb = img.convert("RGB")
    mask = Image.eval(rgb.split()[1], lambda g: 255 if g > 200 else 0)
    r = Image.eval(rgb.split()[0], lambda v: 255 if v < 90 else 0)
    b = Image.eval(rgb.split()[2], lambda v: 255 if v < 90 else 0)
    from PIL import ImageChops
    mask = ImageChops.multiply(ImageChops.multiply(mask, r), b)
    return mask.getbbox()


def build_bezel(e, meta):
    """Board image for the Mac app: cropped to the board, scaled so the screen
    opening is exactly `screen` pixels, the opening made transparent, plus a
    JSON with the screen rect."""
    img = trim(load(SRC / e["src"]))
    x0, y0, x1, y1 = green_box(img)
    sw, sh = e["screen"]
    # The painted opening may not be exactly 4:3: fit the screen inside it.
    scale = min(sw / (x1 - x0), sh / (y1 - y0))
    img = resize(img, (round(img.width * scale), round(img.height * scale)))
    # Detect on the source: resampled edges blur the key colour.
    gx0, gy0, gx1, gy1 = (round(v * scale) for v in (x0, y0, x1, y1))
    x0, y0 = (gx0 + gx1 - sw) // 2, (gy0 + gy1 - sh) // 2
    rect = (x0, y0, x0 + sw, y0 + sh)
    px = img.load()
    for y in range(max(0, gy0 - 2), min(img.height, gy1 + 2)):
        for x in range(max(0, gx0 - 2), min(img.width, gx1 + 2)):
            r, g, b, a = px[x, y]
            if rect[0] <= x < rect[2] and rect[1] <= y < rect[3]:
                px[x, y] = (0, 0, 0, 0)
            elif g > 150 and r < 120 and b < 120:
                px[x, y] = (8, 8, 8, 255)  # leftover placeholder becomes black glass
    dest = ROOT / e["dest"]
    img.save(dest, optimize=True)
    info = {"width": img.width, "height": img.height, "screen": {"x": x0, "y": y0, "width": sw, "height": sh}}
    dest.with_suffix(".json").write_text(json.dumps(info, indent=1) + "\n")
    print(f"  {e['dest']} {img.width}x{img.height}, screen at {x0},{y0} {sw}x{sh}")


def build_hero(e, meta):
    """README hero: the painted scene with a real rendered screen in the
    green placeholder. Render the screen first (see `screen` in the manifest)."""
    shot = ROOT / e["screen"]
    if not shot.exists():
        print(f"  skip: render {e['screen']} first: {e.get('render', '')}")
        return
    img = load(SRC / e["src"]).convert("RGB")
    x0, y0, x1, y1 = green_box(img)
    screen = Image.open(shot).convert("RGB").resize((x1 - x0 + 2, y1 - y0 + 2), Image.LANCZOS)
    img.paste(screen, (x0 - 1, y0 - 1))
    if "size" in e:
        img = img.resize(tuple(e["size"]), Image.LANCZOS)
    dest = ROOT / e["dest"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    img.save(dest, optimize=True)
    print(f"  {e['dest']} {img.width}x{img.height}")


KINDS = {"bezel": build_bezel, "hero": build_hero, "nine": build_nine, "image": build_image, "sheet": build_sheet, "sprites": build_sprites, "png": build_png, "icns": build_icns}


def main():
    args = sys.argv[1:]
    manifest = json.loads((ART / "assets.json").read_text())
    if "--import" in args:
        args.remove("--import")
        for dest, raw in manifest.get("import", {}).items():
            src, target = INBOX / raw, SRC / dest
            if not src.exists():
                print(f"  missing raw {raw}")
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            img = Image.open(src)
            # Sources are kept at most 1024 px on the long side: plenty for
            # 96 px output and keeps the repository small.
            if max(img.size) > 1024 and not dest.startswith(("app-icon", "board")):
                img.thumbnail((1024, 1024), Image.LANCZOS)
            img.save(target, optimize=True)
            print(f"  imported {raw} -> art/src/{dest}")
    meta_path = OUT / "art.json"
    meta = json.loads(meta_path.read_text()) if meta_path.exists() else {}
    for e in manifest["assets"]:
        label = e.get("out") or e.get("dest") or e.get("prefix") or e["src"]
        if args and not any(a in label or a in e["src"] for a in args):
            continue
        if not (SRC / e["src"]).exists():
            print(f"skip {label}: art/src/{e['src']} missing")
            continue
        print(f"{e['kind']} {label}")
        KINDS[e["kind"]](e, meta)
    meta_path.write_text(json.dumps(meta, indent=1, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
