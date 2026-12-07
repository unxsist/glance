# glance: interval=60 title="Disks"
#
# Free space on the mounted disks, from `df`. Plain Python, no helper: a
# widget only has to print one JSON list of draw commands per line.

import json
import os
import subprocess

SKIP = ("tmpfs", "devtmpfs", "overlay", "squashfs", "efivarfs", "devfs", "map ", "none")


def disks():
    out = subprocess.run(["df", "-kP"], capture_output=True, text=True, timeout=10).stdout
    seen, rows = set(), []
    for line in out.splitlines()[1:]:
        parts = line.split()
        # "map auto_home" (macOS autofs) is two words, so test the whole line.
        if line.startswith(SKIP) or len(parts) < 6:
            continue
        source, total, used, avail, mount = parts[0], int(parts[1]), int(parts[2]), int(parts[3]), parts[5]
        if source.startswith(SKIP) or total < 1024 * 1024 or mount.startswith(("/boot", "/snap", "/dev", "/run", "/sys", "/proc", "/System/Volumes/VM", "/private/var/vm")):
            continue
        if source in seen:  # btrfs subvolumes and APFS volumes share a device
            continue
        seen.add(source)
        rows.append((mount, total * 1024, (used) * 1024, avail * 1024))
    return rows[:5]


def size(n):
    for unit in ("B", "K", "M", "G", "T"):
        if n < 1024 or unit == "T":
            return f"{n:.0f}{unit}" if unit in ("B", "K") else f"{n:.1f}{unit}"
        n /= 1024


page = [{"op": "background"}, {"op": "header", "title": "DISKS", "trailing": os.uname().nodename.upper()[:16]}]
rows = disks()
if not rows:
    page.append({"op": "text", "text": "NO DISKS FOUND", "x": 160, "y": 110, "font": "titleLarge", "color": "dim", "align": "center"})
for i, (mount, total, used, avail) in enumerate(rows):
    y = 30 + i * 41
    frac = used / total if total else 0
    tone = "danger" if frac > 0.9 else "warn" if frac > 0.75 else "ok"
    name = "/" if mount == "/" else mount.rstrip("/").split("/")[-1] or mount
    page += [
        {"op": "text", "text": name.upper()[:20], "x": 12, "y": y, "font": "labelBold", "color": "text"},
        {"op": "text", "text": f"{size(avail)} FREE", "x": 308, "y": y + 2, "font": "small", "color": tone, "align": "right"},
        {"op": "bar", "x": 12, "y": y + 20, "w": 296, "h": 10, "value": round(frac, 3), "tone": tone},
        {"op": "text", "text": f"{size(used)} of {size(total)} · {frac * 100:.0f}%", "x": 12, "y": y + 31, "font": "tiny", "color": "dim"},
    ]
print(json.dumps(page))
