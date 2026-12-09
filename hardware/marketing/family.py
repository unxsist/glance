"""The family: one poster with every case, one comparison picture, one clip.

The poster and the clip are one scene with all hero layouts standing
together; the comparison is put together from each case's `lineup` render,
brought to one scale.

    hardware/marketing/kit family
"""
from __future__ import annotations

import json
import math
import shutil

import numpy as np
from PIL import Image

import compose
import kit

# Where each case stands, in mm (X runs to the viewer's left, Y towards the viewer),
# and how far it is turned towards the middle.
PLACES = {
    "link": ((0, -165), 0),
    "terminal": ((182, -30), -14),
    "radio": ((-178, -36), 14),
    "console": ((82, 92), -8),
    "pod": ((-84, 96), 10),
}
FOR_WHOM = {
    "pod": ("The plain one", "A first print. One or two boards beside the keyboard.", "80 x 49 x 16 mm, in a dock"),
    "link": ("The wall", "Two to six boards keyed into one screen, on a desk or a wall.", "93 x 52 x 16 mm a link"),
    "terminal": ("The cockpit", "Your agents at eye level, on a foot.", "106 x 76 x 54 mm, 96 mm high"),
    "console": ("The key deck", "A board that is mostly pressed, lying back at 28 degrees.", "123 x 75 x 44 mm"),
    "radio": ("The player", "The now-playing page, with a pocket for a speaker.", "113 x 83 x 26 mm"),
}
CLIP = (1280, 720)
CLIP_FRAMES = 144


def scene(cases):
    objs, boards = [], []
    lo, hi = np.full(3, 1e9), np.full(3, -1e9)
    first = None
    for name in cases:
        if name not in PLACES:
            continue
        c = kit.Case(name)
        first = first or c
        cfg = kit.CONFIG[name]
        h = c.layout("hero")
        hlo, hhi = c.bounds(h)
        mid = (hlo + hhi) / 2
        (x, y), turn = PLACES[name]
        m = kit.T([x, y, 0]) @ kit.rot_z(turn) @ kit.T([-mid[0], -mid[1], 0])
        lay = c.layout("hero", offset=m)
        seq = {"dir": f"screens/seq/{name}-turntable", "count": kit.TURN_FRAMES}
        o, b = kit.finish(c, lay, cfg, seq, lit=True)
        objs += o
        boards += b
        blo, bhi = c.bounds(lay)
        lo, hi = np.minimum(lo, blo), np.maximum(hi, bhi)
    return first, objs, boards, lo, hi


def jobs(cases):
    first, objs, boards, lo, hi = scene(cases)
    r = kit.radius(lo, hi)
    focus = [0.0, 40.0, 30.0]
    base = {"palette": kit.palette(first), "board": kit.board_spec(first), "objects": objs, "boards": boards}

    def with_set(cam, backdrop):
        s = kit.make_set("instrument", cam, r, backdrop=backdrop)
        if "backdrop" in s:
            s["backdrop"]["image"] = "plates/family_skyline.png"
        return s

    def still(name, size, fit, backdrop="plate"):
        cam = kit.camera(lo, hi, 6, 17, lens=70, size=size, fit=fit, fstop=9, focus=focus, lift=0.25 * float(hi[2]))
        return dict(base, name=name, out=f"out/family/stills/{name}.png", size=list(size), samples=420, camera=cam,
                    set=with_set(cam, backdrop))

    cam_a = kit.camera(lo, hi, 15, 16, lens=70, size=CLIP, fit=0.92, fstop=9, focus=focus, lift=0.2 * float(hi[2]))
    cam_b = kit.camera(lo, hi, -9, 13, lens=70, size=CLIP, fit=1.04, fstop=9, focus=focus, lift=0.2 * float(hi[2]))
    n = CLIP_FRAMES
    clip = dict(base, name="family-clip", out="out/family/frames/clip", size=list(CLIP), samples=72, noise=0.03, camera=cam_a,
                set=with_set(cam_a, "plate"),
                anim={"frames": n, "fps": kit.FPS, "camera_keys": drift(cam_a, cam_b, n),
                      "preview_frames": [1, n // 2 + 1]})
    return {"shots": [still("family", kit.STILL, 0.90), still("family-lamps", kit.STILL, 0.90, backdrop="lamps"),
                      still("family-wide", (3200, 1800), 0.80), clip]}


def drift(a, b, n):
    """The camera eases from `a` to `b` and back, one key on every frame.

    The scene keys the camera's rotation as Euler angles, and between two
    far-apart keys those can run the long way round; with a key on every
    frame nothing is left to interpolate."""
    keys = []
    for f in range(1, n + 2):
        t = (1 - math.cos(2 * math.pi * (f - 1) / n)) / 2
        cam = dict(a)
        for k in ("azimuth", "elevation", "distance"):
            cam[k] = a[k] + (b[k] - a[k]) * t
        for k in ("target", "focus"):
            if k in a and k in b:
                cam[k] = [x + (y - x) * t for x, y in zip(a[k], b[k])]
        keys.append([f, cam])
    return keys


def clip_job():
    return {"out": "out/family/clips/family", "fps": kit.FPS, "size": list(CLIP),
            "parts": [{"dir": "out/family/frames/clip", "count": CLIP_FRAMES, "repeat": 2}],
            "gif": {"size": [640, 360], "fps": 12, "every": 2, "once": True}}


def poster(img, wide=False):
    """The family's name over the picture, and the cases' names along the bottom."""
    img = compose.scrim(compose.grade(img), "b", reach=0.34, depth=0.6)
    w, h = img.size
    u = w / 2400

    def paint(d):
        x, y = w * 0.045, h - 300 * u
        compose.tracked(d, (x, y), "GLANCE", compose.font("mono", 30 * u), (*compose.CYAN, 255), tracking=11 * u)
        d.line((x + 205 * u, y + 16 * u, x + 460 * u, y + 16 * u), fill=(*compose.CYAN, 150), width=max(1, round(2 * u)))
        compose.tracked(d, (x - 4 * u, y + 46 * u), "FIVE CASES, TWO BOARDS", compose.font("head", 76 * u), (*compose.TEXT, 255), tracking=7 * u)
        d.text((x, y + 150 * u), f'Printable cases for the 2.4" {compose.BOARD} and 2.8" {compose.BOARD_28}: Pod, Link, Terminal, Console, Radio',
               font=compose.font("body", 36 * u), fill=(*compose.TEXT, 235))
        d.text((x, y + 202 * u), "No screws, no supports. Source script, STEP, STL and 3MF included.",
               font=compose.font("body", 30 * u), fill=(204, 214, 224, 240))
    return compose.render_tag(compose.shadowed(img, paint, blur=int(18 * u), strength=0.8).convert("RGB"))


def trim(img):
    box = img.split()[3].point(lambda v: 255 if v > 8 else 0).getbbox()
    return img.crop(box) if box else img


def comparison(cases):
    """Which case for whom: every case at the same scale, with one line each."""
    dist, pics = {}, {}
    for name in cases:
        job = kit.STAGE / f"{name}.stills.json"
        p = kit.WORK / "pulled" / "out" / name / compose.SRC / "lineup.png"
        if not job.exists() or not p.exists():
            continue
        shot = next(s for s in json.loads(job.read_text())["shots"] if s["name"] == "lineup")
        dist[name] = shot["camera"]["distance"]
        pics[name] = Image.open(p).convert("RGBA")
    if not pics:
        return None
    W, H = 2400, 1800
    far = max(dist.values())
    scaled = {}
    for name, im in pics.items():
        k = dist[name] / far * (1200 / im.width)             # the same millimetres per pixel for all
        scaled[name] = trim(im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.LANCZOS))
    # Fit: the top row holds four, the bottom row the widest (the row of links) and its words.
    top = [n for n in ("pod", "terminal", "console", "radio") if n in scaled]
    wide = "link" if "link" in scaled else None
    col = (W - 2 * 108) / max(1, len(top))
    grow = min([col * 0.86 / scaled[n].width for n in top] + [430 / max(scaled[n].height for n in top)]
               + ([1150 / scaled[wide].width] if wide else []))
    for n in scaled:
        im = scaled[n]
        scaled[n] = im.resize((round(im.width * grow), round(im.height * grow)), Image.LANCZOS)

    # Ground: blue-black, a soft pool of light under the cases, hairlines.
    bg = Image.new("RGB", (W, H), (7, 10, 14))
    glow = Image.new("L", (W // 8, H // 8), 0)
    from PIL import ImageDraw, ImageFilter
    g = ImageDraw.Draw(glow)
    g.ellipse((W // 8 * 0.1, H // 8 * 0.18, W // 8 * 0.9, H // 8 * 0.95), fill=70)
    glow = glow.filter(ImageFilter.GaussianBlur(26)).resize((W, H))
    bg = Image.composite(Image.new("RGB", (W, H), (20, 44, 58)), bg, glow)
    canvas = bg.convert("RGBA")

    def put(name, cx, base_y):
        im = scaled[name]
        shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        sd = ImageDraw.Draw(shadow)
        sd.ellipse((cx - im.width * 0.48, base_y - 16, cx + im.width * 0.48, base_y + 22), fill=(0, 0, 0, 150))
        shadow = shadow.filter(ImageFilter.GaussianBlur(18))
        canvas.alpha_composite(shadow)
        canvas.alpha_composite(im, (round(cx - im.width / 2), round(base_y - im.height)))

    row1, row2 = 720, 1560
    for i, n in enumerate(top):
        put(n, 108 + col * (i + 0.5), row1)
    if wide:
        put(wide, 108 + scaled[wide].width / 2 + 10, row2)
    img = canvas.convert("RGB")

    fh, fs, fb, fm = compose.font("head", 40), compose.font("head", 24), compose.font("body", 30), compose.font("mono", 24)

    def words(d, name, x, y, width):
        kind, who, size = FOR_WHOM[name]
        compose.tracked(d, (x, y), compose.TITLES[name].upper(), fh, (*compose.TEXT, 255), tracking=5)
        compose.tracked(d, (x, y + 56), kind.upper(), fs, (*compose.CYAN, 255), tracking=4)
        yy = y + 100
        line = ""
        for word in who.split():
            if d.textlength(line + " " + word, font=fb) > width and line:
                d.text((x, yy), line, font=fb, fill=(*compose.TEXT, 240))
                yy += 38
                line = word
            else:
                line = (line + " " + word).strip()
        d.text((x, yy), line, font=fb, fill=(*compose.TEXT, 240))
        d.text((x, yy + 48), size, font=fm, fill=(190, 204, 216, 240))
        c = kit.Case(name)
        cols = sorted({col_ for p, info in c.kit["parts"].items() if info["assembled"] for col_ in info["colours"]})
        d.text((x, yy + 82), ", ".join(cols), font=fm, fill=(*compose.DIM, 240))

    def paint(d):
        for i, n in enumerate(top):
            x = 108 + col * i + col * 0.07
            d.line((x, row1 + 62, x + col * 0.86, row1 + 62), fill=(*compose.CYAN, 90), width=2)
            words(d, n, x, row1 + 84, col * 0.86)
        if wide:
            x = 108 + 1150 + 110
            d.line((x, row2 - 322, x + 760, row2 - 322), fill=(*compose.CYAN, 90), width=2)
            words(d, wide, x, row2 - 300, 760)
        d.text((108, H - 162), "All five come for both boards and hold them the same way: a click-on cover, no screws, no supports, a clear part "
               "for the RGB LED, and a fit test to print first.", font=compose.font("body", 28), fill=(204, 214, 224, 240))
        d.text((108, H - 118), 'Shown at one scale, at 2.4". The 2.8" versions are a little larger.', font=fm, fill=(*compose.DIM, 240))
    img = compose.shadowed(img, paint, blur=10, strength=0.5).convert("RGB")
    img = compose.heading(img, "Which case?", f'Five cases for the 2.4" and 2.8" boards, each made for one way of using Glance')
    return compose.render_tag(img)


def build(cases, preview=None, render=True):
    cases = [c for c in cases if c in PLACES]
    out = compose.ROOT / "family"
    if render:
        kit.cmd_jobs(cases, motion=False)
        kit.write_job("family.json", jobs(cases)["shots"])
        kit.cmd_push()
        kit.cmd_render("family", preview, None, False)
        if not preview:
            import motion
            motion.encode("family", [clip_job()])
        kit.cmd_pull("out/family/preview" if preview else "out/family/stills", kit.WORK / "pulled")
    src = kit.WORK / "pulled" / "out" / "family" / compose.SRC
    for name, key in (("family", "01-family-poster"), ("family-lamps", "01-family-poster-no-backdrop"), ("family-wide", "03-family-poster-wide")):
        p = src / f"{name}.png"
        if p.exists():
            im = Image.open(p).convert("RGB")
            compose.save(im, compose.ROOT / "masters" / "family" / f"{name}.png")
            compose.save(poster(im, wide=name.endswith("wide")), out / f"{key}.jpg")
    cmp_ = comparison(cases)
    if cmp_:
        compose.save(cmp_, out / "02-which-case.jpg")
    clips = kit.WORK / "pulled" / "out" / "family" / "clips"
    video = compose.ROOT / "video" / "family"
    for f in sorted(clips.glob("*.gif")):
        out.mkdir(parents=True, exist_ok=True)
        shutil.copy(f, out / f.name)
    for f in sorted(clips.glob("*.mp4")):
        video.mkdir(parents=True, exist_ok=True)
        compose.strip_mp4(f, video / f.name)
    print("family: composed")
