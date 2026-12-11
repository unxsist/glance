"""`kit post <case>`: one folder and one zip to post a case on MakerWorld.

For each case it writes, under the kit's output folder:

- makerworld/<case>/files/: the print files of both sizes as the repository
  has them, the size in front of every name (2.4in-..., 2.8in-...), a zip per
  size with README.txt in it, README.txt and SHA256SUMS.txt.
- makerworld/<case>/upload/: the renders for the gallery, numbered in upload
  order after the owner's four photos (05-...).
- makerworld/<case>/LISTING.md: the owner's checklist, then every field of the
  form, ready to paste.
- makerworld/glance-<case>-makerworld.zip: what goes into MakerWorld's form,
  one folder per section (ZIP): the gallery, the app cover, the raw files
  (README.txt and a zip per size), the print profiles (the Bambu projects, one
  per size); then LISTING.md with the zip's paths, the description as HTML,
  and extras/ (cover template, shot list, SHA256SUMS.txt).

The listing text comes from copy/makerworld/<case>.md: run `kit copy` first.
The print files must be committed: what is posted is what the repository has.
"""
from __future__ import annotations

import hashlib
import json
import re
import shutil
import subprocess
import sys
import textwrap
import zipfile
from pathlib import Path

import kit
import listings

sys.path.insert(0, str(kit.CASES_DIR))
import bambu  # noqa: E402  (hardware/cases/bambu.py: the plates of the Bambu projects)

EXT = (".stl", ".step", ".3mf")
SIZES = (("2.4in", ""), ("2.8in", "2.8in"))
DATE = (1980, 1, 1, 0, 0, 0)                              # zips carry no build date: the same files give the same zip
OWNER = ("00", "01", "02", "03", "04")                    # the owner's photos and covers
PROFILE = {"2.4in": "2.4\" board (ESP32-2432S024)", "2.8in": "2.8\" board (ESP32-2432S028)"}   # print-profile names


def kit_paths(case):
    """Where LISTING.md finds things in the kit's output folder."""
    return {"pics": f"makerworld/{case}/upload/", "app": f"makerworld/{case}/", "raw": f"makerworld/{case}/files/",
            "prof": f"bambu/{case}/", "tpl": f"makerworld/{case}/cover-template/",
            "desc": f"copy/makerworld/{case}.description.html", "shots": "shot-list.md",
            "sums": f"makerworld/{case}/files/SHA256SUMS.txt"}


# The upload zip: a folder per section of the form, in its order, and extras/ for the owner.
ZIP = {"pics": "1-pictures/", "app": "2-app-cover/", "raw": "3-raw-files/", "prof": "4-print-profiles/",
       "tpl": "extras/cover-template/", "desc": "description.html", "shots": "extras/shot-list.md",
       "sums": "extras/SHA256SUMS.txt"}

NAMES = listings.NAMES
UNIT = {"pod": "pod", "link": "link", "terminal": "case", "console": "case", "radio": "case"}
SUBJECT = {"pod": "the pod in its dock", "link": "the row of links on their feet", "terminal": "the terminal on its foot",
           "console": "the console", "radio": "the radio"}            # what photo A shows

# The Bill of Materials beyond the board and its cable, from each case's README.
BOM = {
    "pod": [("Stick-on feet, 10 mm", "4 per dock", "Optional. In the recesses under the dock.")],
    "link": [("Screw, head up to 8 mm, shank up to 4 mm", "1 per link", "Optional, to hang the links on a wall.")],
    "terminal": [],
    "console": [("Stick-on rubber feet", "4", "Optional, under the cheeks, for a smooth desk.")],
    "radio": [("Speaker, \"2030\": 30 × 20 mm, up to 7 mm thick, 8 Ω, 2-pin JST 1.25 plug", "1", "Optional. Lies behind the grille, in both sizes."),
              ("LiPo cell 603450: 50 × 34 × 6 mm, 3.7 V, protection circuit, 2-pin JST 1.25 plug", "1",
               "Optional, 2.4\" only (the 2.8\" board has no battery connector). Check the polarity against the board.")],
}
CABLE_NOTE = {
    "pod": "USB-C for the 2.4\"; micro-USB or USB-C for the 2.8\". Charge-only cables do not work.",
    "link": "An **angled** plug for every link in the middle of a row, head no deeper than about 10.5 mm from the board's edge; "
            "a straight plug only fits the leftmost link. USB-C for the 2.4\"; micro-USB or USB-C for the 2.8\". Charge-only cables do not work.",
    "terminal": "A straight plug enters through the side; an angled one fits inside. USB-C for the 2.4\"; micro-USB or USB-C for the 2.8\".",
    "console": "A straight plug enters through the left cheek; an angled one fits inside. USB-C for the 2.4\"; micro-USB or USB-C for the 2.8\".",
    "radio": "Straight, up to 24 mm long from the board's edge: it fits inside. USB-C for the 2.4\"; micro-USB or USB-C for the 2.8\".",
}


def sha(p: Path):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def plain(md: str):
    """Markdown to the plain text of a README.txt."""
    md = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", md)
    return md.replace("`", "").replace("**", "").replace("×", "x")


def write_zip(path: Path, entries):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for name, src in entries:
            info = zipfile.ZipInfo(name, date_time=DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            zf.writestr(info, src.read_bytes(), compresslevel=9)
    with zipfile.ZipFile(path) as zf:                     # read back: every entry is the file it came from
        got = {i.filename: hashlib.sha256(zf.read(i)).hexdigest() for i in zf.infolist()}
    for name, src in entries:
        assert got[name] == sha(src), f"{path.name}: {name} differs from {src}"


def committed(path: Path):
    r = subprocess.run(["git", "-C", str(kit.REPO), "status", "--porcelain", "--", str(path)], capture_output=True, text=True, check=True)
    if r.stdout.strip():
        raise SystemExit(f"{path} has changes that are not committed:\n{r.stdout}")


# ---- The print files ------------------------------------------------------------------

def parts_table(case):
    """The README's parts table as rows of {header: cell}."""
    text = (kit.CASES_DIR / case / "README.md").read_text()
    lines = text.split("\n")
    start = next(i for i, l in enumerate(lines) if l.startswith("| Part | Files |"))
    head = [c.strip() for c in lines[start].strip("|").split("|")]
    rows = []
    for l in lines[start + 2:]:
        if not l.startswith("|"):
            break
        rows.append(dict(zip(head, [c.strip() for c in l.strip("|").split("|")])))
    return head, rows


def files_readme(case):
    name = NAMES[case]
    head, rows = parts_table(case)
    s24 = next(h for h in head if "2.4" in h)
    s28 = next(h for h in head if "2.8" in h)
    last = head[-1]
    W = 78

    def wrap(t, indent):                                  # a number stays with its unit
        t = re.sub(r"(\d) (g|mm|%)", "\\1\x00\\2", t)
        return textwrap.fill(t, W, initial_indent=indent, subsequent_indent=indent).replace("\x00", " ")

    title = f"Glance {name}: print files"
    L = [title, "=" * len(title), "",
         "Two sizes, each with its own zip. Pick the one for your board:", "",
         f"  glance-{case}-2.4in.zip   ESP32-2432S024, the 2.4\" \"Cheap Yellow Display\"",
         f"  glance-{case}-2.8in.zip   ESP32-2432S028(R), the 2.8\" \"Cheap Yellow Display\"",
         " " * (len(f"  glance-{case}-2.8in.zip   ")) + "(micro-USB only, or USB-C and micro-USB)", "",
         "Bambu Studio users: the listing's print profiles hold every part on named",
         "plates with the filaments set; pick the profile for your board.", "",
         "Every file name starts with its size: 2.4in-... or 2.8in-...",
         "All parts are already turned the way they print, lowest point on the bed.", "",
         "The software: free and included", "-------------------------------", "",
         "This case is made for Glance, free open-source software that turns the board",
         "into a desk display for your coding agents. Nothing to buy, nothing to compile:", "",
         "  1. Flash the board from your browser (desktop Chrome or Edge):",
         f"     {listings.FLASH_URL}",
         "  2. Get the desktop app for macOS, Windows or Linux:",
         f"     {listings.FLASH_URL.removesuffix('flash/')}#get",
         "  3. Connect the board by USB, or pair it over Wi-Fi in the app.", "",
         f"Source code (MIT): {listings.REPO_URL}", "",
         "Three formats per part", "----------------------", "",
         "  <part>.<colour>.stl  One STL per colour. Select all STLs of one part, import",
         "                       them together and answer Yes to \"load these files as a",
         "                       single object with multiple parts\". Then give each part",
         "                       its filament: the colour is in the file name.",
         "  <part>.step          The same part for CAD, every colour as its own solid.",
         "  <part>.3mf           The same part as a plain 3MF, one object per colour.",
         "                       A mesh file, not a slicer project.", "",
         "The parts", "---------", ""]
    for r in rows:
        L.append(f"  {plain(r['Part'])}: {plain(r['Files'])}")
        L.append(wrap(f"On the bed (mm): 2.4\" {plain(r[s24])}; 2.8\" {plain(r[s28])}.", "      "))
        if r.get(last):
            L.append(wrap(plain(r[last]), "      "))
        L.append("")
    note = plain(listings.CASES[case]["parts_note"])
    if "One colour" not in note:
        note += " One colour works too: give all files of a part the same filament."
    L += [wrap(note, ""), "",
          wrap("Settings: 0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill, no supports. PLA or PETG "
               "(PETG for the click-on parts if PLA latches break). The light bar (2.4\") or light pipe (2.8\"): "
               "clear PETG or PLA, 100 % infill.", ""), "",
          wrap("Licence: CC BY-NC 4.0. Share and remix freely with credit; do not sell the files or prints.", ""),
          f"Source: {listings.REPO_URL}/tree/main/hardware/cases/{case}", ""]
    return "\n".join(L)


def bundle(case):
    """makerworld/<case>/files/: both sizes, a zip per size, README.txt, SHA256SUMS.txt."""
    src = kit.CASES_DIR / case / "print"
    committed(src)
    out = kit.OUT / "makerworld" / case / "files"
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    readme = out / "README.txt"
    readme.write_text(files_readme(case))
    sums, counts = [], {}
    for size, sub in SIZES:
        folder = src / sub if sub else src
        dst = out / size
        dst.mkdir()
        files = sorted(f for f in folder.iterdir() if f.is_file() and f.suffix in EXT)
        for f in files:
            shutil.copyfile(f, dst / f"{size}-{f.name}")
            assert sha(dst / f"{size}-{f.name}") == sha(f)
        z = out / f"glance-{case}-{size}.zip"
        top = f"glance-{case}-{size}"
        write_zip(z, [(f"{top}/README.txt", readme)] + [(f"{top}/{p.name}", p) for p in sorted(dst.iterdir())])
        counts[size] = len(files)
        sums += [f"{sha(p)}  {size}/{p.name}" for p in sorted(dst.iterdir())] + [f"{sha(z)}  {z.name}"]
    (out / "SHA256SUMS.txt").write_text("\n".join(sums) + "\n")
    return counts


# ---- The gallery ----------------------------------------------------------------------

def gallery(case):
    """[(upload name, source name, note)] in upload order, numbered after the owner's four photos."""
    pics = [p for p in listings.pictures("makerworld", case) if p[0][:2] not in OWNER]
    out = []
    for i, (f, note) in enumerate(listings.upload_order(pics), 5):
        out.append((f"{i:02d}-{re.sub(r'^[0-9]+-', '', f)}", f, note))
    return out, [f for f, _ in pics if f not in {g[1] for g in out}]


def stage_upload(case, gal):
    folder = kit.OUT / "makerworld" / case
    up = folder / "upload"
    if up.exists():
        shutil.rmtree(up)
    up.mkdir()
    for name, src, _ in gal:
        shutil.copyfile(folder / src, up / name)
    for name in owner_photos(case).values():                 # the cover and the owner's photos, as far as they exist
        shutil.copyfile(folder / name, up / name)
    return up


# ---- The owner's photos ---------------------------------------------------------------

def owner_photos(case):
    """The owner's pictures that exist in makerworld/<case>/, by slot: {"01": "01-cover.jpg", ...}."""
    return {f.name[:2]: f.name for f in sorted((kit.OUT / "makerworld" / case).glob("0[0-4]-*.jpg"))}


def framed(case):
    """Whether `kit photos` makes the cover and the pages from photos/<case>/."""
    return (kit.OUT / "photos" / case / "photos.json").exists()


def owner_rows(case, P):
    """Rows 1 to 4 of the picture table: what is there, and what is still to shoot."""
    have, pages = owner_photos(case), framed(case) and "02-pages.jpg" in owner_photos(case).values()
    want = {"01": ("01-cover.jpg", "**Cover**: your photo A, framed by `kit cover`"),
            "02": ("02-….jpg", "your photo B"), "03": ("03-….jpg", "your photo C"), "04": ("04-….jpg", "your photo D")}
    if pages:
        want["03"] = ("03-side.jpg", "your photo B, the side: **still to shoot**")
        want["04"] = ("04-back.jpg", "your photo C, the back: **still to shoot**")
    made = {"01-cover.jpg": "**Cover**: photo of the print with the logo and the case's words beside it (`kit photos`)"
                            if framed(case) else "**Cover**: your photo A, framed by `kit cover`",
            "02-pages.jpg": "Four photos of the print, one per page on its screen (`kit photos`)",
            "03-side.jpg": "Photo of the print from another side, with what it shows beside it (`kit photos`)",
            "04-back.jpg": "Photo of the print from behind, with what it shows beside it (`kit photos`)"}
    rows = []
    for slot, (missing, what) in want.items():
        f = have.get(slot)
        note = made.get(f, "your photo") if f else what
        rows.append(f"| {int(slot)} | `{P['pics'] + f if f else f'makerworld/{case}/' + missing}` | {note} |")
    return rows


def ready(case):
    """One line on whether the listing can go up: MakerWorld wants a cover and three angles of the real print."""
    have = owner_photos(case).values()
    missing = [f for f in ("01-cover.jpg", "02-pages.jpg", "03-side.jpg", "04-back.jpg") if f not in have]
    if missing:
        return (f"> **Not ready to post yet:** MakerWorld wants a cover and at least three photos of the print from different "
                f"angles. Still missing: {', '.join(f'`{f}`' for f in missing)} (part 1, Photos).")
    size = (json.loads((kit.OUT / "photos" / case / "photos.json").read_text()).get("size") if framed(case) else None)
    profiles = (f"The {PROFILE[size]} print profile can go up with one of these photos, which show that size. "
                f"Add the other one once you have a photo of a print made with it; until then its users print from the raw "
                "files." if size in PROFILE else
                "Add a print profile once you have a photo of a print made with it (part 1); until then Bambu users print "
                "from the raw files.")
    return f"> **Ready to post** with the raw files: the cover and three angles of the real print are here. {profiles}"


def photo_steps(case, name, a43, a34, extra, P):
    """Part 1's photo items: the whole shoot, or what is left once `kit photos` has the cover."""
    have = owner_photos(case).values()
    if framed(case) and "02-pages.jpg" in have:
        done = ["`01-cover.jpg`", "`00-cover-phone-3x4.jpg` (the phone app's cover)", "`02-pages.jpg` (four pages)"]
        done += [f"`{f}`" for f in ("03-side.jpg", "04-back.jpg") if f in have]
        todo = []
        if "03-side.jpg" not in have:
            todo.append("    - **B:** three-quarter view from the other side, 35° right, about 20° up. Save as "
                        f"`photos/{case}/side.jpg` and add it under \"views\" in `photos.json` (the Terminal's has one).")
        if "04-back.jpg" not in have:
            todo.append("    - **C:** the back, from behind, 25° off to the cable side, about 15° up, brighter exposure. Save as "
                        f"`photos/{case}/back.jpg`, a \"view\" too.")
        todo.append("    - **E:** for each print profile you upload, a photo of a print made with it (the parts on the build "
                    "plate straight after printing will do). MakerWorld asks for one per profile.")
        why = ("because the photos so far all show the front from one angle. Same desk, light and print:"
               if len(todo) > 1 else "for the print profiles:")
        todo = "\n".join(todo)
        return f"""- [ ] **Photos** (MakerWorld: a cover plus at least three photos of the real print from different angles; no AI
      pictures).
  - **Done:** {", ".join(done[:-1])} and {done[-1]}, made by
    `hardware/marketing/kit photos {case}` from the photos in `photos/{case}/`, as `photos/{case}/photos.json` says.
    The photos are cropped, scaled and lightly vignetted, nothing else; the logo and the words sit beside the print.
  - **Still to shoot**, {why}
{todo}
  - {"Optional, if you shoot more of the " + name if len(todo.splitlines()) == 1 else "For the " + name + " in particular"}: {extra[:1].lower() + extra[1:]}
  - Nothing third-party or personal readable anywhere (screen, desk, wall). Remove location data:
    `exiftool -all= photo.jpg`. Then run `kit post {case}` again: it puts them in `upload/`.
- [ ] **Look at the cover again after any change** to `photos/{case}/`: `kit photos {case}` makes it anew."""
    return f"""- [ ] **Photos** (MakerWorld: a cover plus at least three photos of the real print from different angles; no AI
      pictures). The full setup is in `{P['shots']}`; in short, dark room, soft light high on the left, rim
      light behind on the right, board running at about 40 % brightness, 2x or 3x phone lens:
  - **A, cover:** {SUBJECT[case]}, {a43}. Keep the bottom-left corner dark and empty for
    the title. `{P['tpl']}guide-4x3.jpg` shows the frame, `HOWTO.md` beside it has all numbers.
  - **B:** three-quarter view from the other side, 35° right, about 20° up. Save as `makerworld/{case}/02-side.jpg`.
  - **C:** the back, from behind, 25° off to the cable side, about 15° up, brighter exposure. Save as `03-back.jpg`.
  - **D:** straight front at screen height, 3x lens, at least half a metre away. Save as `04-front.jpg`.
  - **E:** the parts on the build plate straight after printing, one per size: the print-profile photos.
  - For the {name} in particular: {extra[:1].lower() + extra[1:]}
  - Optional, for the 3:4 phone cover: a portrait photo, {a34}.
  - Nothing third-party or personal readable anywhere (screen, desk, wall). Remove location data:
    `exiftool -all= photo.jpg`.
- [ ] **Frame the cover with `kit cover`**, from the repository (`~/code/glance`):

      ```sh
      hardware/marketing/kit cover {case} photo-A.jpg            # writes makerworld/{case}/01-cover.jpg (4:3)
      hardware/marketing/kit cover {case} photo-tall.jpg --tall  # writes makerworld/{case}/00-cover-phone-3x4.jpg
      ```

      `--zoom 1.2` crops tighter, `--shift 0.05,-0.03` moves the crop. Open the result: the whole print in the frame,
      nothing of it under the words. Without the kit, lay `{P['tpl']}overlay-4x3.png` or `overlay-3x4.png`
      over your photo in any editor."""


# ---- LISTING.md -----------------------------------------------------------------------

def copy_parts(case):
    md = (kit.OUT / "copy" / "makerworld" / f"{case}.md").read_text()

    def section(name):
        return md.split(f"## {name}\n\n", 1)[1].split("\n\n## ", 1)[0].strip()
    desc = md.split("<!-- description:start -->\n", 1)[1].split("\n<!-- description:end -->", 1)[0].strip()
    return section("Title"), section("One-line hook (summary)"), desc, section("Tags")


def per_case_shots(case):
    text = (kit.OUT / "shot-list.md").read_text()
    m = re.search(rf"^- \*\*{NAMES[case]}\.\*\* (.+?)(?=^- \*\*|^## |\Z)", text, re.S | re.M)
    return " ".join(m.group(1).split()) if m else ""


def cover_numbers(case):
    import compose
    rows = {r[0]: r for r in compose.cover_frames(case)}

    def words(ratio):
        _, cam, page, _, _ = rows[ratio]
        side = "left" if cam["azimuth"] > 0 else "right"
        d = cam["distance"] / 10
        return (f"{abs(cam['azimuth']):.0f}° round to your {side}, {cam['elevation']:.0f}° above the desk, about "
                f"{d * 77 / 85:.0f} cm away with the 3x lens, screen on *{compose.PAGES.get(page, page)}*")
    return words("4x3"), words("3x4")


def filaments(case, size="2.4in"):
    plan = bambu.plates(case, size)
    folder = kit.CASES_DIR / case / "print" / bambu.BOARDS_BY_SIZE[size]
    return plan, folder, bambu.filament_order(plan, folder)


def fallback_table(case):
    plan, folder, _ = filaments(case)
    rows = ["| Plate | Import together as one object | Filaments |", "|---|---|---|"]
    for plate in plan:
        first, seen = True, set()
        for it in plate.items:
            if it.part in seen:
                continue
            seen.add(it.part)
            cols = list(bambu.colour_files(folder, it.part))
            files = f"`{it.part}.{cols[0]}.stl`" if len(cols) == 1 else f"`{it.part}." + "/.".join(cols) + ".stl`"
            if it.settings:
                files += " (100 % infill on this object)"
            n = sum(1 for x in plate.items if x.part == it.part)
            if n > 1:
                files += f", {n} times"
            fil = ", ".join(cols)
            rows.append(f"| {'`' + plate.name + '`' if first else ''} | {files} | {fil} |")
            first = False
    return "\n".join(rows)


def example_filament(case):
    _, _, cols = filaments(case)
    pla = [c for c in cols if "PLA Basic" in bambu.FILAMENT[c][0]]
    wood = [c for c in cols if "Wood" in bambu.FILAMENT[c][0]]
    t = "matte PLA in " + (", ".join(pla[:-1]) + " and " + pla[-1] if len(pla) > 1 else pla[0])
    if wood:
        t += ", wood-filled PLA for the cheeks"
    return t + ", with clear PETG for the light bar"


def bom(case):
    unit = UNIT[case]
    per = f"1 per {unit}" if unit != "case" else "1"
    rows = ["| Item | Qty | Note |", "|---|---|---|",
            f"| ESP32-2432S024 2.4\" touch display board (\"Cheap Yellow Display\") **or** ESP32-2432S028(R) 2.8\" | {per} | "
            "Print the files for the size you have. R = resistive touch." + (" A wall is all one size." if case == "link" else "") + " |",
            f"| USB data cable | {per} | {CABLE_NOTE[case]} |"]
    rows += [f"| {a} | {b} | {c} |" for a, b, c in BOM[case]]
    return "\n".join(rows)


def plate_list(case):
    """The plates of both projects; a plate named differently in the 2.8" project says so."""
    a, b = bambu.plates(case, "2.4in"), bambu.plates(case, "2.8in")
    if len(a) != len(b):                                  # laid out differently: each project on its own
        return "\n\n".join(f"      {size}:\n\n" + "\n".join(f"      {i}. {x.name}" for i, x in enumerate(plan, 1))
                           for size, plan in (('2.4"', a), ('2.8"', b)))
    return "\n".join(f"      {i}. {x.name}" + ("" if x.name == y.name else f" (2.8\": {y.name})")
                     for i, (x, y) in enumerate(zip(a, b), 1))


def listing(case, gal, left, P, zipped=False):
    name, unit = NAMES[case], UNIT[case]
    title, hook, desc, tags = copy_parts(case)
    a43, a34 = cover_numbers(case)
    extra = per_case_shots(case)
    p24 = f"{P['prof']}{case}-2.4in-x1c.3mf"
    p28 = f"{P['prof']}{case}-2.8in-x1c.3mf"
    z24, z28 = f"glance-{case}-2.4in.zip", f"glance-{case}-2.8in.zip"
    rows = owner_rows(case, P)
    rows += [f"| {int(n[:2])} | `{P['pics']}{n}` | {note} |" for n, _, note in gal]
    app = "00-cover-phone-3x4.jpg" in owner_photos(case).values()
    where = (f"""The folders follow the form: `1-pictures/` is the gallery in upload order{", `2-app-cover/` the app's cover" if app else ""};
`3-raw-files/` and `4-print-profiles/` are the files; `extras/` is for you. Part 2's paths are relative to this
folder. The `kit` steps in part 1 run in the repository and write to the kit's output folder
(`~/code/glance-marketing/`)."""
             if zipped else
             f"""Paths are relative to `~/code/glance-marketing/`. `makerworld/glance-{case}-makerworld.zip` holds what goes into
the form, a folder per section, with its own copy of this file.""")
    total = 4 + len(gal)
    new28 = [n for n, _, _ in gal if "-2.8in-" in n]
    first28 = int(new28[0][:2]) if new28 else None
    T = f"""# Glance {name} on MakerWorld: post from this file

Everything for the {name}'s MakerWorld page in one place, 2.4" and 2.8" in one listing. Part 1 is for you only;
part 2 is what goes into the form. Written by `hardware/marketing/kit post {case}`.

{where}

{ready(case)}

## 1. Before you post (not part of the listing)

- [ ] **Print once with each print profile.** The print profiles are Bambu Studio projects, one per board size,
      for an X1C with an AMS, the filaments assigned:

      - `{p24}`
      - `{p28}`

      Their plates:

{plate_list(case)}

      MakerWorld takes a print profile only **with a photo of a print made with it** (shot E below; the parts on
      the build plate are enough, no board needed). So print a plate of each size once, the first is enough. A
      profile stays out of the form until it has its photo; meanwhile those users print from the raw files.
      Check that the AMS slots match the filaments it asks for. If you change anything before printing, save
      the project (File > Save Project) and upload that file instead.

      Fallback if a project will not open: per object, select the STLs together, import them, answer *Yes* to
      "load these files as a single object with multiple parts", and set the filaments; then name the plates,
      slice and save as 3MF. Files from `{P['raw']}{z24}` (and `{z28}`).

{textwrap.indent(fallback_table(case), "      ")}

      Settings: 0.4 mm nozzle, 0.20 mm layers, 3 walls, 15 % infill, no supports, light bar at 100 % infill;
      PLA or PETG (PETG for the click-on parts if PLA latches break); textured PEI plate for a matte front.
{photo_steps(case, name, a43, a34, extra, P)}
- [ ] **Fill in the filament.** The description has one line for you: `{listings.PRINTED}`
      Replace `[filament]`, brackets included (for example "{example_filament(case)}"), in the form after pasting.
- [ ] **No test status in the public text.** Part 2 has none; keep it that way when you edit.
- [ ] **Raw files:** `{P['raw']}` (see part 2, *Files*).

## 2. Paste into the form, in this order

### Title

```
{title}
```

({len(title)} characters. A forum post reports a 50-character limit on MakerWorld titles; not confirmed by MakerWorld.)

### Summary

```
{hook}
```

### Description

Rich-text editor: open `{P['desc']}` in a browser, select all, copy, paste into the
editor; headings, lists and the table come along. Then replace `[filament]`. The same text as Markdown:

````markdown
{desc}
````

### Tags

```
{tags}
```

### Category

Hobby & DIY > Electronics. That is MakerWorld's category for enclosures and development-board cases as
third-party mirrors of its list give it; check the name in the form.

### Bill of Materials

{bom(case)}

### Licence

**CC BY-NC** (Creative Commons Attribution-NonCommercial 4.0). Not the "Standard Digital File License" the form may
offer first. If the menu words it differently, pick Attribution + NonCommercial, without ShareAlike and without
NoDerivatives. Leave MakerWorld's exclusive and commercial-licence programmes off.

### Upload type

Original.

### Pictures, in upload order ({total})

`{P['pics']}` holds the pictures in this order: your photos and the cover as far as they exist, then the renders.

| # | File | What |
|---|---|---|
{chr(10).join(rows)}

App cover (3:4, optional, its own field): `{P['app']}00-cover-phone-3x4.jpg`, from {"`kit photos " + case + "`" if framed(case) else "`kit cover … --tall`"}.

Not uploaded, to stay at {total}: {", ".join(f"`{f}`" for f in left)}, `steps/`. The render covers
(`{P['tpl']}render-cover-4x3.jpg`, `render-cover-3x4.jpg`) only if your print matches them; never the
`guide-*.jpg`.{f" Pictures {first28} to {total} are the 2.8{chr(34)} renders." if first28 else ""}

### Files

- **Raw files**, all three from `{P['raw']}`:
  - `README.txt`
  - `{z24}`
  - `{z28}`

  One zip per board size, each with every part as STL, STEP and 3MF and the README; the size is in front of
  every file name. `{P['sums']}` is for you; the copies were checked against the repository.
- **Print profiles**, one per board size, each with the photo of a print made with it (part 1):

  | Profile name | File |
  |---|---|
  | `{PROFILE["2.4in"]}` | `{p24}` |
  | `{PROFILE["2.8in"]}` | `{p28}` |

  The plates are named already. Users with a Bambu printer pick the profile for their board and print.
"""
    assert total <= 16, f"{case}: {total} pictures"
    assert "{" not in re.sub(r"`[^`]*`", "", T.split("````markdown")[0]), "unfilled placeholder"
    return T


# ---- The upload zip -------------------------------------------------------------------

def upload_zip(case, text):
    """The zip a folder per section of the form (ZIP), with LISTING.md in the zip's paths."""
    o = kit.OUT
    top = f"glance-{case}-makerworld"
    mw = o / "makerworld" / case
    for s, _ in SIZES:                                    # the projects are the repository's
        a, b = o / "bambu" / case / f"{case}-{s}-x1c.3mf", kit.CASES_DIR / case / "bambu" / f"{case}-{s}-x1c.3mf"
        if sha(a) != sha(b):
            raise SystemExit(f"{a} is not the repository's {b.name}: copy it again before posting")
    staged = kit.WORK / "post" / case / "LISTING.md"
    staged.parent.mkdir(parents=True, exist_ok=True)
    staged.write_text(text)
    pics = sorted((mw / "upload").iterdir())
    entries = [("LISTING.md", staged), (ZIP["desc"], o / "copy" / "makerworld" / f"{case}.description.html")]
    entries += [(ZIP["pics"] + p.name, p) for p in pics if not p.name.startswith("00-")]
    entries += [(ZIP["app"] + p.name, p) for p in pics if p.name.startswith("00-")]
    entries += [(ZIP["raw"] + n, mw / "files" / n) for n in ("README.txt", f"glance-{case}-2.4in.zip", f"glance-{case}-2.8in.zip")]
    entries += [(ZIP["prof"] + f"{case}-{s}-x1c.3mf", o / "bambu" / case / f"{case}-{s}-x1c.3mf") for s, _ in SIZES]
    entries += [(ZIP["tpl"] + p.name, p) for p in sorted((mw / "cover-template").iterdir()) if p.is_file()]
    entries += [(ZIP["shots"], o / "shot-list.md"), (ZIP["sums"], mw / "files" / "SHA256SUMS.txt")]
    z = o / "makerworld" / f"{top}.zip"
    write_zip(z, [(f"{top}/{n}", p) for n, p in entries])
    return z


def build(cases):
    for case in cases:
        counts = bundle(case)
        gal, left = gallery(case)
        stage_upload(case, gal)
        (kit.OUT / "makerworld" / case / "LISTING.md").write_text(listing(case, gal, left, kit_paths(case)))
        z = upload_zip(case, listing(case, gal, left, ZIP, zipped=True))
        print(f"{case}: files {counts['2.4in']} + {counts['2.8in']}, {4 + len(gal)} pictures, "
              f"{z.relative_to(kit.OUT)} {z.stat().st_size / 1e6:.1f} MB")
