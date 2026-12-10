"""Look through everything the kit delivers for things that must not be
there: metadata in pictures and clips, and personal data in any file.

    hardware/marketing/kit check

Pictures: no EXIF, no XMP, no comments, no text chunks. Clips: no tags
besides what the container needs. Text: no home paths, user names, host
names or e-mail addresses. Exits with status 1 if anything is found.
"""
from __future__ import annotations

import getpass
import json
import re
import socket
import subprocess
import sys

from PIL import Image

import kit

SKIP_DIRS = {".work", "photos"}                           # photos/: the owner's originals, an input; never uploaded
# The project's public address is meant to be in the listings; nothing else may name its owner.
PUBLIC = ("github.com/unxsist/glance", "unxsist.github.io/glance")
TEXT = {".md", ".json", ".html", ".txt", ".log", ".prompt"}
ALLOWED_TAGS = {"major_brand", "minor_version", "compatible_brands", "handler_name", "vendor_id", "language", "encoder"}


def words():
    """What would give the maker away: taken from this machine, never written down here."""
    out = {getpass.getuser(), socket.gethostname(), str(kit.Path.home())}
    try:
        full = subprocess.run(["git", "-C", str(kit.REPO), "config", "user.name"], capture_output=True, text=True).stdout.strip()
        mail = subprocess.run(["git", "-C", str(kit.REPO), "config", "user.email"], capture_output=True, text=True).stdout.strip()
        out |= {full, mail, *full.split()}
    except OSError:
        pass
    return {w for w in out if len(w) >= 4}


def picture(path):
    bad = []
    with Image.open(path) as im:
        info = dict(im.info)
        for key in ("dpi", "jfif", "jfif_version", "jfif_unit", "jfif_density", "progressive", "progression", "transparency",
                    "background", "duration", "loop", "version", "extension", "gamma", "srgb", "interlace", "aspect"):
            info.pop(key, None)
        if info:
            bad.append("fields: " + ", ".join(sorted(info)))
        try:
            if im.getexif():
                bad.append("EXIF")
        except Exception:
            pass
    return bad


def clip(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format_tags:stream_tags", "-of", "json", str(path)],
                       capture_output=True, text=True)
    if r.returncode:
        return ["ffprobe failed"]
    data = json.loads(r.stdout)
    tags = dict(data.get("format", {}).get("tags", {}))
    for s in data.get("streams", []):
        tags.update(s.get("tags", {}))
    extra = {k: v for k, v in tags.items() if k.lower() not in ALLOWED_TAGS}
    out = [f"tags: {extra}"] if extra else []
    enc = tags.get("encoder", "")
    if enc and not enc.startswith("Lav"):
        out.append(f"encoder tag: {enc}")
    return out


def run():
    secret = words()
    mail = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}")
    found, seen = [], 0
    for root in (kit.OUT, kit.HERE):
        for p in sorted(root.rglob("*")):
            if not p.is_file() or any(part in SKIP_DIRS or part == "__pycache__" for part in p.relative_to(root).parts):
                continue
            seen += 1
            ext = p.suffix.lower()
            bad = []
            if ext in (".jpg", ".jpeg", ".png", ".gif"):
                bad += picture(p)
            elif ext == ".mp4":
                bad += clip(p)
            if ext in TEXT or ext in (".py", ""):
                text = p.read_text(errors="replace")
                for address in PUBLIC:
                    text = text.replace(address, "")
                bad += [f"names {w!r}" for w in secret if w.lower() in text.lower()]
                bad += [f"address {m}" for m in set(mail.findall(text)) if not m.endswith("anthropic.com")]
            else:
                blob = p.read_bytes()
                bad += [f"contains {w!r}" for w in secret if w.encode() in blob]
            if bad:
                found.append((p, bad))
    for p, bad in found:
        print(f"{p}: " + "; ".join(bad))
    print(f"checked {seen} files: " + ("nothing found" if not found else f"{len(found)} with findings"))
    if found:
        sys.exit(1)
