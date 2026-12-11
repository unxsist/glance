"""The listing texts, one per site and case, written to <out>/copy/.

Facts come from the case READMEs; this file only arranges them for each
site. Every listing is written twice:
`.md` to read and edit, `.html` to open in a browser and copy from, so the
headings, lists and tables arrive in the sites' rich-text editors.

    hardware/marketing/kit copy
"""
from __future__ import annotations

import html
import re
from pathlib import Path

import kit

REPO_URL = "https://github.com/unxsist/glance"
FLASH_URL = "https://unxsist.github.io/glance/flash/"
BOARD = "ESP32-2432S024"
BOARD_28 = "ESP32-2432S028"
BOARDS = "ESP32-2432S024/S028"                     # both, as titles and first lines name them

# The listing opens with the whole project: the case is one part of Glance.
GLANCE = ("**The {name} is part of Glance, a free, open-source project that turns the 2.4\" and 2.8\" \"Cheap Yellow Display\" "
          "boards into desk displays for your coding agents: this {unit}, the firmware for the board, and a desktop app.** "
          "Your computer draws every page and streams it to the boards over USB or Wi-Fi; the boards send touches back. {angle}")
SOFTWARE = [
    "**Firmware** for both boards, flashed from your browser (desktop Chrome or Edge), from the desktop app, or with "
    "`glanced flash`. Nothing to compile.",
    "**A desktop app for macOS, Windows and Linux** to set up your boards, their pages and the deck's keys, and to pair a "
    "board over Wi-Fi.",
    "**Your coding agents on the board:** every session in one list, most urgent first, and a permission request answered with a tap.",
    "**Pages:** clock faces, a pet that acts out what your agents do, a deck of keys for your computer and your home, your "
    "Bambu Lab printer's job, what is playing, the aircraft overhead, the Game of Life and more. Describe a new page in a "
    "sentence and your coding agent writes it.",
    "**Several boards act as one screen**, with clocks and video running across the bezels.",
]
SOFTWARE_LINKS = f"Free and open source (MIT): {REPO_URL}. Flash a board from your browser: {FLASH_URL}"
HOOK_TAIL = " Free software included: Glance firmware and a desktop app."    # after every case's one-line hook

OPEN = ("**Open.** The source script (Python, build123d), STEP, STL and 3MF are all included, and remixes are welcome. "
        "Change a number in the script and every part follows.")

BOTH = ("**For the 2.4\" ESP32-2432S024 and the 2.8\" ESP32-2432S028(R).** Each size has its own print files; print the set for "
        "the board you have.")

PRINTED = "Printed on a Bambu Lab X1C in [filament]."           # the owner fills in the filament before posting

FITS = ("**Fits.** Two sizes, each with its own files:\n\n"
        "- ESP32-2432S024 (2.4\", silkscreen ESP32-024): PCB 74.3 × 43.0 mm, mounting holes 68.0 × 36.8 mm apart.\n"
        "- ESP32-2432S028 (2.8\"): PCB 86.0 × 50.0 mm, mounting holes 78.0 × 42.0 mm apart. Both revisions: micro-USB only, "
        "and USB-C plus micro-USB.\n\n"
        "Drawn for the resistive R variants. The microSD slot is covered: take the card out.")

BUY = [
    "**The board:** an ESP32-2432S024 (2.4\") or an ESP32-2432S028 (2.8\"), sold as the \"Cheap Yellow Display\" "
    "(320 × 240 touchscreen). Search for `ESP32-2432S024R` or `ESP32-2432S028R` (R is resistive touch, the variant this was "
    "drawn for). The two look alike: print the files for the size you have.",
    "**A USB cable that carries data:** USB-C for the 2.4\"; micro-USB or USB-C for the 2.8\", whichever socket your board "
    "has. Charge-only cables will not flash or stream.",
]

PRINT_COMMON = [
    "0.4 mm nozzle, 0.2 mm layers, 3 walls, 15 % infill. No part needs support.",
    "PLA or PETG (PETG for the click-on parts if PLA latches break).",
    "Light bar (2.4\") or light pipe (2.8\"): clear PETG or PLA, 100 % infill.",
]

SIZES_NOTE = ("Both sizes have the same parts under the same names, each in its own set of files "
              "(the file names start with `2.4in-` or `2.8in-`).")

LIGHT = "A bar in the {where} (2.4\"), a pipe through the cover (2.8\", whose LED is on the back of the board)."

LICENCE_LINE = ("Licence: CC BY-NC 4.0 (Creative Commons Attribution-NonCommercial 4.0 International). Share and remix freely with "
                "credit; do not sell the files or prints. The software is MIT.")

LICENCE_PICK = {
    "makerworld": "In the licence menu pick **\"Creative Commons - Attribution - Noncommercial\"** (CC BY-NC), not the "
                  "\"Standard Digital File License\" the form may offer first, and leave the exclusive and commercial programmes off.",
    "printables": "In the licence menu pick **\"Creative Commons - Attribution - Noncommercial\"** (CC BY-NC 4.0): "
                  "the one without ShareAlike and without NoDerivatives.",
}

CATEGORY = {"makerworld": "Hobby & DIY > Electronics (from the case agent's draft, not checked in the form)",
            "printables": "Hobby & Makers > Electronics (from the case agent's draft, not checked in the form)"}

MULTI = ("Multicolour: import all `{part}` STLs together and answer *Yes* to \"load these files as a single object with multiple "
         "parts\", then give each part its filament. The colours change in the first three layers (0.6 mm) only, so there is little purging.")

LIGHT_STEP = ("2.4\": push the light bar into its slot from the inside of the {where}. 2.8\": push the light pipe through the "
              "round hole in the cover from the inside, until its flange lies flat.")

CASES = {
    "pod": {
        "title": {"makerworld": "Glance Pod: case and dock for ESP32-2432S024/S028",
                  "printables": "Glance Pod: case and dock for ESP32-2432S024/S028 CYD"},
        "hook": "Slim click-together case and dock for the 2.4\" and 2.8\" CYD (ESP32-2432S024/S028): printed-in graphics, no screws.",
        "angle": "One board is a cockpit for every agent you run, with permission requests answered by touch; several side by side act as one screen.",
        "what": "The plain case of the Glance family: a shell round the board, 80 × 49 × 16 mm for the 2.4\" and 92 × 56 × 16 mm "
                "for the 2.8\", and a dock that leans it back at 40°.",
        "points": [
            "No screws, no glue, no supports. The back tilts in and clicks.",
            "The graphics (brackets, hairlines, lettering) are printed into the first three layers of the face: no paint, no stickers, little purging.",
            "A clear part brings the board's RGB LED out: a bar to the front on the 2.4\", a pipe through the back on the 2.8\" "
            "(whose LED is on the back). A window lets the light sensor see the room.",
            "The USB cable leaves on the left; on the 2.8\" it goes into either socket. BOOT and RST stay reachable with a paper clip.",
            "A dock for one pod or for two side by side, with a name plate you can change.",
        ],
        "parts": [("`pod-face`", "black, cyan, white, amber", "Front down."),
                  ("`pod-face-flipped`", "the same", "The right-hand pod of the two-pod dock."),
                  ("`pod-lightbar`", "clear", "Solid. " + LIGHT.format(where="face")), ("`pod-cover`", "black", "Outside down."),
                  ("`dock-1`, `dock-2`", "black", "As it stands. Takes four 10 mm stick-on feet."),
                  ("`name-*`", "cyan, white", "Lettering down. Presses into the front of the dock.")],
        "parts_note": "A pod is about 21 g of filament at 15 % infill (2.8\": about 26 g), its single dock about 34 g (2.8\": about 41 g), "
                      "the wide dock about 63 g (2.8\": about 76 g). One colour works too: load all files "
                      "of a part as one object and give them the same filament.",
        "print": [MULTI.format(part="pod-face"), "Face down on the plate: a textured PEI plate gives a matte front."],
        "assembly": [LIGHT_STEP.format(where="face"),
                     "Lower the board onto the four pins, screen down, the USB socket(s) at the notch.",
                     "Cover: hook the two tabs in on the USB side, then swing it down until three latches click. A pin through the latch windows opens it again.",
                     "Stand the pod in its dock."],
        "after": "In the two-pod dock the right pod stands upside down so both cables leave outwards; in Glance, turn on **Upside down** for that board.",
        "extra_buy": ["Optional: four 10 mm stick-on feet for the dock."],
        "tags": "esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.4 inch, 2.8 inch, case, enclosure, snap fit, no screws, multicolor, ams, touchscreen, desk, dock, glance",
        "photo": "the printed pod in its dock with a board running",
    },
    "link": {
        "title": {"makerworld": "Glance Link: wall frames for ESP32-2432S024/S028",
                  "printables": "Glance Link: keyed wall frames, ESP32-2432S024/S028 CYD"},
        "hook": "Keyed frames that join 2 to 6 CYD boards (2.4\" or 2.8\", ESP32-2432S024/S028) into a row or a wall.",
        "angle": "One board is a cockpit for every agent you run; several side by side act as one screen, with clocks and graphs running across the bezels.",
        "what": "Frames that build several boards into one wall of screens. Each link holds one board; loose keys join it to its neighbours.",
        "points": [
            "One frame part for every position. Bow-tie keys slide in from behind and lock neighbours left-right and top-bottom; three key fits are included.",
            "A constant, known gap: links are 93.2 × 51.5 mm (2.8\": 104.9 × 58.5 mm), and `glancectl wall spacing 20 8` "
            "(2.8\": `16 6.2`) tells Glance to draw straight across them.",
            "A cable bay down the USB side of every link, for an angled USB plug. In a column the bays line up into one duct.",
            "On a desk: four feet lean a row back 18°. On the wall: one screw per link, or adhesive strips on the flat back.",
            "No screws in the case itself, no supports. Hairlines printed into the first three layers run from link to link.",
            "The same click-on back and light bar or pipe as the Glance Pod.",
            "A wall is all one size: 2.4\" and 2.8\" links do not key together.",
        ],
        "parts": [("`link-frame`", "black, cyan, white", "1 per board. Front down."),
                  ("`link-lightbar`", "clear", "1 per board. Solid. " + LIGHT.format(where="frame")),
                  ("`link-cover`", "black", "1 per board. Outside down."),
                  ("`link-key` (or `-tight`, `-loose`)", "black", "2 per joint: 4 for a row of three, 8 for 2 × 2. Standing."),
                  ("`link-foot`", "black", "4 for a row on a desk. On its side.")],
        "parts_note": "A link with its cover is about 31 g of filament at 15 % infill, its share of keys and feet included "
                      "(2.8\": about 37 g). A row of three comes to about 95 g with the purge (2.8\": about 114 g).",
        "print": [MULTI.format(part="link-frame"), "Keys print standing, a handful at once; a brim helps if they let go of the plate."],
        "assembly": [LIGHT_STEP.format(where="frame"),
                     "Plug an angled cable into the board first, then lower the board onto the four pins, screen down, with the plug in the bay.",
                     "Cover: hook the two tabs in on the USB side, then swing it down until three latches click.",
                     "Lay the links face down next to each other and push two keys into every joint from behind.",
                     "Desk: slide a foot into each bottom socket of the first and the last link. Wall: one screw per link (head up to 8 mm, shank up to 4 mm, about 3 mm proud).",
                     "In Glance: `glancectl wall arrange`, then `glancectl wall spacing 20 8` (2.8\": `glancectl wall spacing 16 6.2`)."],
        "after": "Links in the middle of a row need an **angled USB plug** (USB-C; on the 2.8\" micro-USB works too) with a head no "
                 "deeper than about 10.5 mm; a straight plug only fits the leftmost link. Keep every link the same way up (USB on the left).",
        "extra_buy": ["One board and one cable per link, all of one size.",
                      "For links in the middle of a row: cables with an **angled plug**, head no deeper than about 10.5 mm (search for `USB-C 90 degree cable`).",
                      "For the wall: one screw per link, head up to 8 mm, shank up to 4 mm."],
        "tags": "esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.4 inch, 2.8 inch, case, modular, video wall, wall mount, interlocking, snap fit, multicolor, touchscreen, desk, glance",
        "photo": "at least two printed links keyed together with boards running",
    },
    "terminal": {
        "title": {"makerworld": "Glance Terminal: retro case, ESP32-2432S024/S028",
                  "printables": "Glance Terminal: retro case for ESP32-2432S024/S028 CYD"},
        "hook": "A tiny video terminal on a foot for the 2.4\" and 2.8\" CYD (ESP32-2432S024/S028): dark screen mask, no screws.",
        "angle": "One board is a cockpit for every agent you run, with permission requests answered by touch.",
        "what": "A case that makes the board look like what it does when it shows your agents: a small terminal. 106 × 76 mm at "
                "the front, 54 mm deep, 96 mm high on its foot; for the 2.8\" board 121 × 87 mm, 62 mm deep, 108 mm high.",
        "points": [
            "A deep head that narrows to the back, with slits in the top.",
            "The screen sits in a dark mask printed into the front, with a block cursor after the name.",
            "A foot the head slides onto and clicks into, leaning it back 8°.",
            "No screws, no glue, no supports: the board's cover and the back click in.",
            "A straight USB plug enters through the side; an angled one hides inside with the cable leaving at the back.",
            "A light bar (2.4\") or light pipe (2.8\") for the board's RGB LED.",
        ],
        "parts": [("`terminal-head`", "ivory, brown, green", "Front down."),
                  ("`terminal-lightbar`", "clear", "Solid. " + LIGHT.format(where="front")),
                  ("`terminal-cover`", "brown", "Outside down."), ("`terminal-back`", "brown", "Outside down."),
                  ("`terminal-foot`", "brown", "As it stands.")],
        "parts_note": "About 103 g of filament at 15 % infill (2.8\": about 133 g), most of it the head, plus about 3 g of purge.",
        "print": [MULTI.format(part="terminal-head"), "Head front down on the plate: a textured PEI plate gives a matte front."],
        "assembly": [LIGHT_STEP.format(where="head"),
                     "Lower the board through the open back onto the four pins, screen down.",
                     "Cover: hook the two tabs in on the USB side, then swing it down until three latches click.",
                     "Cable in, then press the back in until its four latches click.",
                     "Slide the head onto the foot's rail from the front until it clicks."],
        "after": "",
        "extra_buy": [],
        "tags": "esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.4 inch, 2.8 inch, case, enclosure, retro, terminal, crt, desk, snap fit, no screws, multicolor, touchscreen, glance",
        "photo": "the printed terminal on its foot with a board running",
    },
    "console": {
        "title": {"makerworld": "Glance Console: desk wedge, ESP32-2432S024/S028",
                  "printables": "Glance Console: desk wedge for ESP32-2432S024/S028 CYD"},
        "hook": "A control-desk wedge for the 2.4\" and 2.8\" CYD (ESP32-2432S024/S028) as a key deck: screen at 28°, wood cheeks.",
        "angle": "One of its pages is a deck of keys that run shortcuts and commands.",
        "what": "A case for a board that is mostly pressed: a low wedge like one section of a studio desk. 123 mm wide, 75 mm deep, "
                "44 mm high at the back; for the 2.8\" board 137 mm wide, 88 mm deep, 52 mm high.",
        "points": [
            "The screen lies back at 28°, like a desk you press down on.",
            "Two thick end cheeks slide on from below on dovetail rails. Print them in wood-filled PLA, or any colour.",
            "Four white write-on fields under the four columns of keys, and a level ladder beside the name, printed into the first three layers.",
            "No screws, no glue, no supports.",
            "A straight USB plug enters through the left cheek; an angled one hides inside with the cable leaving under the back.",
            "BOOT and RST reachable from underneath. A light bar (2.4\") or light pipe (2.8\") for the board's RGB LED.",
        ],
        "parts": [("`console-body`", "black, white, amber", "Panel down."),
                  ("`console-lightbar`", "clear", "Solid. " + LIGHT.format(where="panel")), ("`console-cover`", "black", "Outside down."),
                  ("`console-cheek-left`, `console-cheek-right`", "wood", "Outside down.")],
        "parts_note": "About 73 g of filament at 15 % infill (2.8\": about 97 g), plus about 3 g of purge.",
        "print": [MULTI.format(part="console-body"), "Body panel down on the plate: a textured PEI plate gives a matte panel.",
                  "Wood-filled PLA for the cheeks wants a 0.6 mm or a hardened nozzle on many printers."],
        "assembly": [LIGHT_STEP.format(where="body"),
                     "Lower the board onto the four pins, screen down.",
                     "Cover: hook the two tabs in on the USB side, then swing it down until three latches click.",
                     "Push each cheek on from below, at right angles to the panel, until it stops.",
                     "Cable in through the left cheek, or angled inside and out under the back."],
        "after": "",
        "extra_buy": ["Optional: wood-filled PLA for the cheeks (plain brown or black works too)."],
        "tags": "esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.4 inch, 2.8 inch, case, enclosure, macro pad, key deck, control desk, wood, retro, snap fit, multicolor, touchscreen, glance",
        "photo": "the printed console with a board showing the key deck",
    },
    "radio": {
        "title": {"makerworld": "Glance Radio: radio case for ESP32-2432S024/S028",
                  "printables": "Glance Radio: radio case for ESP32-2432S024/S028 CYD"},
        "hook": "A little portable radio for the 2.4\" and 2.8\" CYD (ESP32-2432S024/S028): speaker pocket, tuning scale, carrying bar.",
        "angle": "One of its pages shows what is playing, with the cover art and the controls.",
        "what": "A case for a now-playing page: a portable radio 113 × 68 mm, 83 mm with its carrying bar, 25.5 mm deep; for the "
                "2.8\" board 129 × 80 mm, 97 mm with the bar, 26.5 mm deep.",
        "points": [
            "Grille and screen side by side under a carrying bar; a tuning scale with a red needle above the screen, printed into the first three layers.",
            "Behind the grille, a pocket for a 30 × 20 mm speaker (up to 7 mm thick) on the board's 2-pin speaker connector.",
            "Behind the 2.4\" board, room for a flat 603450 LiPo cell (50 × 34 × 6 mm). The 2.8\" board has no battery connector: its radio runs from USB.",
            "A straight USB plug fits inside; the cable leaves at the back.",
            "No screws, no glue, no supports: the board's cover and the back click in.",
            "BOOT and RST reachable through a slot in the back. A light bar (2.4\") or light pipe (2.8\") for the board's RGB LED.",
        ],
        "parts": [("`radio-body`", "teal, cream, red", "Front down."),
                  ("`radio-lightbar`", "clear", "Solid. " + LIGHT.format(where="front") + " On the 2.8\" it shows through a small window in the back."),
                  ("`radio-cover`", "teal", "Outside down."),
                  ("`radio-back`", "teal", "Outside down.")],
        "parts_note": "About 68 g of filament at 15 % infill (2.8\": about 88 g), plus about 3 g of purge.",
        "print": [MULTI.format(part="radio-body"), "Body front down on the plate: a textured PEI plate gives a matte front."],
        "assembly": [LIGHT_STEP.format(where="body"),
                     "Lay the speaker between the two ribs behind the grille, cone towards the grille.",
                     "Lower the board onto the four pins, screen down, the USB socket(s) towards the grille. Plug the speaker in at the board's bottom edge.",
                     "Cover: hook the two tabs in on the USB side, then swing it down until three latches click.",
                     "USB cable in, led down behind the grille.",
                     "Cell on the cover if you use one (2.4\" only); press the back in until its four latches click, cable in its notch."],
        "after": ("**The speaker and the cell are optional, and Glance's own firmware does not drive the speaker output yet**; "
                  "the pocket is there for firmware that does.\n\n"
                  "**Battery (2.4\" board): read before you buy one.** The 2.4\" board has a 2-pin connector marked BAT; check the "
                  "markings on your own board, and its documentation for whether it charges a cell. Cells with this plug come wired "
                  "both ways round: check polarity against the board before connecting, and use a cell with a protection circuit. "
                  "The 2.8\" board has no battery connector."),
        "extra_buy": ["Optional: a \"2030\" speaker (30 × 20 mm, 8 Ω, up to 7 mm thick) with a 2-pin JST 1.25 plug. Search for `2030 speaker 8 ohm JST 1.25`.",
                      "Optional, 2.4\" only: a 603450 LiPo cell (50 × 34 × 6 mm) with a protection circuit and a 2-pin JST 1.25 plug. Read the battery note first."],
        "tags": "esp32, cyd, cheap yellow display, esp32-2432s024, esp32-2432s028, 2.4 inch, 2.8 inch, case, enclosure, retro, radio, speaker, now playing, snap fit, multicolor, touchscreen, glance",
        "photo": "the printed radio with a board showing the now-playing page",
    },
}

NAMES = {"pod": "Pod", "link": "Link", "terminal": "Terminal", "console": "Console", "radio": "Radio"}

PICTURE_NOTES = {
    "cover": "render, the cover", "cover-phone-3x4": "render, 3:4 cover for the phone app (optional)", "hero": "render, three-quarter view",
    "front": "render, straight front with the size", "back": "render, back with ports and buttons", "exploded": "render, exploded view",
    "colours": "render, four filament sets", "desk": "render, on a desk beside a keyboard (the keyboard, mug and monitor are stand-ins, not part of the files)",
    "print-plate": "render, the parts as they lie on the plate", "feature-light": "render with callouts: light bar, sensor window, printed graphics",
    "feature-print": "render with callouts: how it prints", "assembly": "render, all assembly steps on one sheet",
    "duo": "render, two pods in the wide dock", "grid": "render, four links on a wall", "side": "render, from the side",
    "inside": "render, the inside with the back off",
    "photo-cover": "**photo of the print**, the cover: the logo and the case's words beside the photo",
    "photo-pages": "**photos of the print**, four pages on its screen",
    "photo-side": "**photo of the print** from another side, with what it shows beside it",
    "photo-back": "**photo of the print** from behind, with what it shows beside it",
    "software": "**screenshots of the software**: \"more than a case\", the desktop app and six pages of Glance",
    "2.8in-hero": "render, the 2.8\" version from the cover's side", "2.8in-back": "render with callouts, the 2.8\" version from behind: where its LED shows",
    "2.8in-front": "render, the 2.8\" version straight on with the size",
}


OWNER = ("00", "01", "02", "03", "04")                     # MakerWorld: the cover and the owner's photos


def photographed(case):
    """Whether `kit photos` makes pictures of this case from photos of the print."""
    return (kit.OUT / "photos" / case / "photos.json").exists()


def angles(case):
    """Whether the side and the back photo are there too (`kit photos` makes them from the "views")."""
    folder = kit.OUT / "makerworld" / case
    return (folder / "03-side.jpg").exists() and (folder / "04-back.jpg").exists()


def pictures(site, case):
    """The site's pictures; for MakerWorld only the kit's own, after the owner's slots."""
    d = kit.OUT / site / case
    out = []
    for f in sorted(d.glob("*")):
        if f.suffix not in (".jpg", ".gif", ".png"):
            continue
        if site == "makerworld" and f.name[:2] in OWNER:
            continue
        key = re.sub(r"^\d+-", "", f.stem)
        note = PICTURE_NOTES.get(key)
        if note is None and key.startswith("step-"):
            note = "render, assembly step"
        if f.suffix == ".gif":
            note = ("GIF (render), assembly from loose parts to a lit screen" if "assembly" in key
                    else "GIF (render), the case turning with the screen playing pages")
        out.append((f.name, note or "render"))
    return out


DROP = ("desk", "print-plate", "feature-print", "2.8in-front", "feature-light")   # what goes first when a MakerWorld gallery is over 16


def upload_order(pics):
    """The MakerWorld gallery after the owner's four photos: at most 12 pictures.
    The 2.8" pictures come after the 2.4" ones; over 12, the pictures in DROP go."""
    gallery = [x for x in pics if "assembly.gif" not in x[0]]
    gallery.sort(key=lambda x: ("-2.8in-" in x[0], x[0].endswith(".gif"), x[0]))
    for key in DROP:
        if len(gallery) <= 12:
            break
        gallery = [x for x in gallery if re.sub(r"^\d+-", "", Path(x[0]).stem) != key]
    return gallery[:12]


def sizes_shown(site, case):
    if any("-2.8in-" in f for f, _ in pictures(site, case)):
        return "Renders with 2.8\" in their heading show the 2.8\" version; the other pictures show the 2.4\"."
    return "The pictures show the 2.4\" version; the 2.8\" version is the same case, one size up, with its own files."


def listing(site, case):
    c = CASES[case]
    name = NAMES[case]
    L = []
    A = L.append
    A(f"# {site.capitalize() if site != 'makerworld' else 'MakerWorld'} listing: Glance {name}")
    A("")
    if site == "makerworld" and (kit.OUT / "photos" / case / "photos.json").exists():
        A("> **MakerWorld needs real photos, and the cover should be one.** The cover (`01-cover.jpg`, and `00-cover-phone-3x4.jpg` "
          "for the phone app) and `02-pages.jpg` are photos of the print, made by `hardware/marketing/kit photos "
          f"{case}` from `photos/{case}/`: cropped and scaled, with the logo and the words beside the photo. MakerWorld wants at "
          + ("least three photos from different angles: `03-side.jpg` and `04-back.jpg` are the other two, made the same way. "
             if angles(case) else "least three photos from different angles, and these all show the front: the side and the "
             f"back are still to shoot (`makerworld/{case}/LISTING.md`). ")
          + "The numbered pictures from 05 on are renders without any generated backdrop, each marked as a render. See "
          "`../../SPECS.md`.")
    elif site == "makerworld":
        A("> **MakerWorld needs real photos, and the cover should be one.** At least three photos of the finished print from "
          "different angles, a cover that agrees with them (MakerWorld recommends a photo of the print; a render may lead only if "
          "it closely matches the print), and a photo of a print made with the print profile. See `../../SPECS.md` and "
          f"`../../shot-list.md`. The cover is made from your photo with `makerworld/{case}/cover-template/` "
          f"(`hardware/marketing/kit cover {case} your-photo.jpg`). The numbered pictures in `makerworld/{case}/` are renders "
          "without any generated backdrop, each marked as a render; they go after the photos.")
    else:
        A("> **Printables asks \"Made with generative AI?\"** The upload will not publish without an answer. The geometry was written as "
          "build123d scripts by an AI coding agent, directed by the owner: that is the owner's answer to give. See `../../SPECS.md`.")
    A("")
    A("## Title")
    A("")
    A(c["title"][site])
    A("")
    A("## One-line hook (summary)")
    A("")
    A(c["hook"] + HOOK_TAIL)
    A("")
    A("## Description")
    A("")
    A("<!-- description:start -->")
    A(BOTH)
    A("")
    A(GLANCE.format(name=name, unit="set of frames" if case == "link" else "case", angle=c["angle"]))
    A("")
    for p in SOFTWARE:
        A(f"- {p}")
    A("")
    A(SOFTWARE_LINKS)
    A("")
    A("### The frames" if case == "link" else "### The case")
    A("")
    A(f"**{c['what']}**")
    A("")
    for p in c["points"]:
        A(f"- {p}")
    A("")
    A(OPEN)
    A("")
    A("The case works with any firmware for this board; it is not tied to Glance." if case != "link" else
      "The frames work with any firmware for this board; the spacing numbers are for Glance.")
    A("")
    A(PRINTED)
    A("")
    A(FITS)
    A("")
    if c["after"]:
        A(c["after"])
        A("")
    A("### What to buy")
    A("")
    for b in BUY + c["extra_buy"]:
        A(f"- {b}")
    A("")
    A("### Parts and colours")
    A("")
    A(SIZES_NOTE)
    A("")
    A("| Part | Colours | Notes |")
    A("|---|---|---|")
    for row in c["parts"]:
        A("| " + " | ".join(row) + " |")
    A("")
    A(c["parts_note"] + " Every part comes as STL (one per colour), STEP and a plain 3MF.")
    A("")
    A("### Print settings")
    A("")
    for p in PRINT_COMMON[:2] + c["print"] + PRINT_COMMON[2:]:
        A(f"- {p}")
    A("")
    A("### Assembly")
    A("")
    for i, s in enumerate(c["assembly"], 1):
        A(f"{i}. {s}")
    A("")
    A("### Firmware")
    A("")
    A(f"Flash a board from the browser (a desktop browser with Web Serial, and a USB cable that carries data): {FLASH_URL}")
    A("")
    A("### About the pictures")
    A("")
    shown = pictures(site, case)
    if site == "makerworld":
        shown = upload_order(shown)
    desk = (" The keyboard, mug and monitor in the desk picture are stand-ins."
            if any(re.sub(r"^\d+-", "", Path(f).stem) == "desk" for f, _ in shown) else "")
    A(sizes_shown(site, case))
    A("")
    if photographed(case):
        A(f"The pictures marked \"photo of the print\" are photos of a printed {NAMES[case]}, cropped and lightly vignetted; "
          "the logo and the words sit beside the print, not over it.")
        A("")
    if site == "printables":
        A("Every picture with \"render of the print files\" in its corner is a render, not a photo: the print files themselves, "
          "rendered in Blender (Cycles), with a stand-in for the board and real pages from Glance's simulator on its screen. Nothing "
          "was added to the geometry. The blurred painted backdrop behind the cover, the hero and the desk picture was made with an "
          "AI image model; the product in front of it was not." + desk + " The models are written in build123d (Python).")
    else:
        A("Every picture with \"render of the print files\" in its corner is a render, not a photo: the print files themselves, "
          "rendered in Blender (Cycles), with a stand-in for the board and real pages from Glance's simulator on its screen. Nothing "
          "was added to the geometry, and no picture was made with an AI image model." + desk + " The models are written in "
          "build123d (Python).")
    A("")
    A("The picture headed \"More than a case\" shows screenshots of the Glance software: the desktop app and pages from its simulator.")
    A("")
    A("### Source and licence")
    A("")
    A(f"Parametric source, STEP and STL: {REPO_URL}/tree/main/hardware/cases/{case}")
    A("")
    A(LICENCE_LINE)
    A("<!-- description:end -->")
    A("")
    A("## Tags")
    A("")
    A(c["tags"] + ", desk display, open source")
    A("")
    A("## Category")
    A("")
    A(CATEGORY[site])
    A("")
    A("## Licence")
    A("")
    A(LICENCE_PICK[site])
    A("")
    A("In one sentence: share and remix freely with credit; do not sell the files or prints.")
    A("")
    A("## Pictures, in upload order")
    A("")
    pics = pictures(site, case)
    if site == "makerworld" and photographed(case):
        A(f"1. `makerworld/{case}/01-cover.jpg`: **the cover, a photo of the print**, made by `kit photos {case}` from "
          f"`photos/{case}/` (the phone app's cover beside it: `00-cover-phone-3x4.jpg`).")
        A(f"2. `makerworld/{case}/02-pages.jpg`: **photos of the print**, four pages on its screen, made by `kit photos {case}`.")
        if angles(case):
            A(f"3. `makerworld/{case}/03-side.jpg`: **a photo of the print from another side**, made by `kit photos {case}`.")
            A(f"4. `makerworld/{case}/04-back.jpg`: **a photo of the print from behind**, made by `kit photos {case}`.")
        else:
            A(f"3. and 4. **Two more photos, still to take:** the side and the back (shots B and C in `shot-list.md`), as "
              f"`makerworld/{case}/03-side.jpg` and `04-back.jpg`. MakerWorld wants three photos from different angles; the "
              "photos so far all show the front.")
    if site == "makerworld" and not photographed(case):
        A(f"1. `makerworld/{case}/01-cover.jpg`: **the cover, a photo** (to be taken: shot A in `shot-list.md`, {c['photo']}), "
          f"put into the cover frame with `kit cover {case} your-photo.jpg`. See `makerworld/{case}/cover-template/HOWTO.md`.")
        A("2. to 4. **Three more photos of the print** from different angles (shots B, C and D in `shot-list.md`). Save them as "
          f"`makerworld/{case}/02-…jpg` to `04-…jpg`; the kit leaves those names alone.")
    if site == "makerworld":
        gallery = upload_order(pics)
        for i, (f, note) in enumerate(gallery, 5):
            A(f"{i}. `{site}/{case}/{f}` ({note})")
        if not gallery:
            A("5. (the pictures have not been composed yet: run `hardware/marketing/kit all`)")
        A("")
        left = [f for f, _ in pics if (f, _) not in gallery and "assembly.gif" not in f]
        A(f"That is {4 + len(gallery)} pictures. 16 a model is the reported limit (not confirmed), which is why the single step pictures "
          f"(`makerworld/{case}/steps/`), `{case}-assembly.gif`" + "".join(f", `{f}`" for f in left) + " are not in the list: "
          "put them in the description, where MakerWorld takes pictures too, or leave them out; the assembly sheet shows every step.")
        A("")
        A(f"Not in the gallery unless the print matches it: `makerworld/{case}/cover-template/render-cover-4x3.jpg` (the render cover). "
          "Never upload `guide-*.jpg`.")
    else:
        first = 1
        if not photographed(case):
            A(f"1. **A photo of the print first** (see `shot-list.md`): {c['photo']}. Without one the render cover leads, "
              "which Printables allows as long as the picture matches the files.")
            first = 2
        for i, (f, note) in enumerate(pics, first):
            A(f"{i}. `{site}/{case}/{f}` ({note})")
        if not pics:
            A("2. (the pictures have not been composed yet: run `hardware/marketing/kit all`)")
    A("")
    A("Not in the list: the family pictures (`family/`). They show and name the 2.4\" cases only; recompose them before "
      "using them with a listing that offers both sizes.")
    A("")
    A(f"Video: `video/{case}/{case}-turntable.mp4` and `video/{case}/{case}-assembly.mp4` are for a video site; "
      + ("paste the link into the description (MakerWorld takes videos by URL only)." if site == "makerworld"
         else "link them from the description (a video upload on Printables is not confirmed)."))
    A("")
    A("## Files to upload")
    A("")
    bundle = kit.OUT / "makerworld" / case / "files"
    if bundle.exists():
        A(f"Both sizes, ready in `makerworld/{case}/files/`: `2.4in/` and `2.8in/` hold every `.stl`, `.step` and `.3mf`, each "
          f"name starting with its size; `glance-{case}-2.4in.zip` and `glance-{case}-2.8in.zip` hold the same per size, with "
          "`README.txt` saying which file is which.")
    else:
        A(f"Both sizes: everything in `hardware/cases/{case}/print/` (2.4\") and `hardware/cases/{case}/print/2.8in/` (2.8\"): "
          "every `.stl` (one per colour per part), every `.step`, and the `.3mf` files. The two folders use the same file names: "
          "put the size in front of each (`2.8in-…`), as the Pod's `makerworld/pod/files/` does.")
    A("The 3MFs are plain meshes with colours, not slicer projects.")
    if site == "makerworld":
        A("")
        A(f"Print profile: the Bambu Studio project in `bambu/{case}/` (X1C with AMS, filaments assigned, plates named). Open it in "
          "Bambu Studio, print it, save it, and upload it as the print profile together with a photo of that print. Fallback: "
          "import each part's STLs together as one object with multiple parts, assign filaments, name every plate, slice, save as "
          "3MF. List the board under \"Bill of Materials\". Upload type: Original.")
    A("")
    return "\n".join(L)


# ---- Markdown to HTML, for pasting into a rich-text editor ---------------------------

def inline(t):
    t = html.escape(t, quote=False)
    t = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", t)
    t = re.sub(r"(?<![\w*])\*(.+?)\*(?![\w*])", r"<em>\1</em>", t)
    t = re.sub(r"`(.+?)`", r"<code>\1</code>", t)
    t = re.sub(r"(https?://[^\s<]+[^\s<.,)])", r'<a href="\1">\1</a>', t)
    return t


def to_html(md, title):
    body = md.split("<!-- description:start -->")[1].split("<!-- description:end -->")[0].strip("\n")
    out, mode, table = [], None, []

    def close():
        nonlocal mode, table
        if mode in ("ul", "ol"):
            out.append(f"</{mode}>")
        if mode == "table":
            out.append("<table>")
            for i, row in enumerate(table):
                tag = "th" if i == 0 else "td"
                out.append("<tr>" + "".join(f"<{tag}>{inline(c.strip())}</{tag}>" for c in row) + "</tr>")
            out.append("</table>")
            table = []
        mode = None

    for line in body.split("\n"):
        if line.startswith("### "):
            close()
            out.append(f"<h3>{inline(line[4:])}</h3>")
        elif line.startswith("- "):
            if mode != "ul":
                close()
                out.append("<ul>")
                mode = "ul"
            out.append(f"<li>{inline(line[2:])}</li>")
        elif re.match(r"\d+\. ", line):
            if mode != "ol":
                close()
                out.append("<ol>")
                mode = "ol"
            out.append(f"<li>{inline(line.split('. ', 1)[1])}</li>")
        elif line.startswith("|"):
            if mode != "table":
                close()
                mode = "table"
            cells = line.strip("|").split("|")
            if not all(set(c.strip()) <= set("-:") for c in cells):
                table.append(cells)
        elif not line.strip():
            close()
        else:
            close()
            out.append(f"<p>{inline(line)}</p>")
    close()
    return ("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><title>" + html.escape(title) + "</title>\n"
            "<style>body{font:16px/1.5 system-ui,sans-serif;max-width:46rem;margin:2rem auto;padding:0 1rem}"
            "table{border-collapse:collapse}td,th{border:1px solid #999;padding:.3rem .6rem;text-align:left}"
            "code{background:#eee;padding:0 .2rem}</style></head>\n<body>\n" + "\n".join(out) + "\n</body></html>\n")


FAMILY_TEXT = """# The family: text for a collection, a profile or the README

## One line

Five printable cases for the 2.4" ESP32-2432S024 and the 2.8" ESP32-2432S028 touch displays, each made for one way of using Glance.

## Short

Glance turns the 2.4" and 2.8" "Cheap Yellow Display" into a desk display for your coding agents: approve them by touch, and keep
your keys, printer, music and home beside your keyboard. It is open source (MIT):
https://github.com/unxsist/glance. Flash a board from your browser: https://unxsist.github.io/glance/flash/

These are its cases, each in two sizes with its own files:

- **Pod**: the plain one. A slim shell and a dock, for one board or two.
- **Link**: frames that key into a row or a wall of two to six boards.
- **Terminal**: a small video terminal on a foot, for the agent cockpit.
- **Console**: a control-desk wedge with cheeks, for the key deck.
- **Radio**: a portable-radio block with a speaker pocket, for the now-playing page.

All five hold the board the same way: a click-on cover, no screws, no supports, a light bar (2.4") or light pipe (2.8")
for the board's RGB LED. Open: the source script, STEP, STL and 3MF are included, and remixes are
welcome.

{licence}

## Pictures

The family pictures show the cases at 2.4", side by side at one scale; their words name both boards.

- `family/01-family-poster.jpg` (render with a painted backdrop: Printables, README, social)
- `family/01-family-poster-no-backdrop.jpg` (the same scene with plain lamps: MakerWorld)
- `family/03-family-poster-wide.jpg` (16:9)
- `family/02-which-case.jpg` (which case for whom, at one scale)
- `family/family.gif`, `video/family/family.mp4` (the five together, screens running)

MakerWorld counts the same cover on several models as flooding: use the family pictures at the end of each gallery or
on a collection, never as a model's cover.
"""


def build(cases):
    (kit.OUT / "copy").mkdir(parents=True, exist_ok=True)
    (kit.OUT / "copy" / "family.md").write_text(FAMILY_TEXT.format(licence=LICENCE_LINE))
    for site in ("makerworld", "printables"):
        d = kit.OUT / "copy" / site
        d.mkdir(parents=True, exist_ok=True)
        for case in cases:
            md = listing(site, case)
            title, hook = CASES[case]["title"][site], CASES[case]["hook"]
            assert BOARDS in title and BOARDS in hook, f"{case}: the exact boards must be in the title and the first line"
            assert '2.4"' in hook and '2.8"' in hook, f"{case}: both sizes in the first line"
            # Printables: about 60 (a third-party uploader's notes); MakerWorld: 50 (a forum report). Neither confirmed.
            limit = 60 if site == "printables" else 50
            assert len(hook) <= 120 and len(title) <= limit, f"{case} {site}: title {len(title)}, hook {len(hook)}"
            (d / f"{case}.md").write_text(md)
            (d / f"{case}.description.html").write_text(to_html(md, CASES[case]["title"][site]))
    print(f"copy written for {', '.join(cases)}")
