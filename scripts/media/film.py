#!/usr/bin/env python3
"""Films a running Glance engine for the README: grabs screenshots from the
control API at a steady rate while a timed script of glancectl commands
drives the boards. Nothing is staged in the picture: every frame is what the
engine sent its (virtual) boards.

    film.py SCRIPT.json OUT_DIR

SCRIPT.json:
  {"url": "/v1/wall/screenshot?scale=1&bezels=1", "fps": 10, "seconds": 20,
   "glancectl": "/path/to/glancectl",
   "actions": [{"at": 2.0, "run": ["wall", "page", "wall-matrix"]},
               {"at": 5.0, "run": ["agent", "permission", ...], "background": true},
               {"at": 7.5, "tap": [100, 212], "board": "@prompt"}]}

A tap's "board" is a board name or id, or "@ROLE" for the wall board that has
that role at the moment (@prompt: the one showing a request).

An action may carry "cwd": glancectl's agent commands report the directory
they run in as the session's project.

Frames are written as OUT_DIR/00000.png ... at the given rate (a slow grab
repeats the previous frame, so the timing stays true). Taps are logged to
OUT_DIR/taps.json with the frame they happened on, so a touch mark can be
drawn there afterwards. The control config comes from GLANCE_CONTROL_CONFIG.
"""
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request

script = json.load(open(sys.argv[1]))
out = sys.argv[2]
os.makedirs(out, exist_ok=True)
control = json.load(open(os.environ["GLANCE_CONTROL_CONFIG"]))
base = control["url"].rstrip("/")
token = control["token"]
fps = float(script.get("fps", 10))
seconds = float(script["seconds"])
url = base + script["url"]
ctl = script["glancectl"]


def api(path):
    req = urllib.request.Request(base + path, headers={"Authorization": "Bearer " + token})
    with urllib.request.urlopen(req, timeout=5) as r:
        return json.loads(r.read())


def grab():
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token})
    with urllib.request.urlopen(req, timeout=5) as r:
        return r.read()


start = time.monotonic()
taps = []


def run_actions():
    for a in sorted(script.get("actions", []), key=lambda a: a["at"]):
        delay = start + a["at"] - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        if "tap" in a:
            x, y = a["tap"]
            board, rect = a.get("board"), None
            if board and board.startswith("@"):  # the wall board with this role, e.g. @prompt
                for b in api("/v1/wall")["wall"]["boards"]:
                    if b["role"] == board[1:]:
                        board, rect = b["id"], b["rect"]
            cmd = [ctl] + (["--board", board] if board else []) + ["tap", str(x), str(y)]
            taps.append({"at": a["at"], "frame": round(a["at"] * fps), "x": x, "y": y, "board": board, "rect": rect})
        else:
            cmd = [ctl] + a["run"]
        if a.get("background"):
            subprocess.Popen(cmd, cwd=a.get("cwd"), stdout=open(os.path.join(out, "bg-%s.log" % a["at"]), "a"), stderr=subprocess.STDOUT)
        else:
            subprocess.run(cmd, cwd=a.get("cwd"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


threading.Thread(target=run_actions, daemon=True).start()
n = 0
total = int(seconds * fps)
last = None
while n < total:
    due = start + n / fps
    now = time.monotonic()
    if now < due:
        time.sleep(due - now)
    try:
        data = grab()
        last = data
    except Exception as e:  # keep the clock true: repeat the last frame
        print("grab failed:", e, file=sys.stderr)
        data = last
    # Catch up if a grab took longer than a frame: repeat this one.
    while n < total and time.monotonic() >= start + n / fps and data is not None:
        with open(os.path.join(out, "%05d.png" % n), "wb") as f:
            f.write(data)
        n += 1
        if time.monotonic() < start + n / fps:
            break
json.dump(taps, open(os.path.join(out, "taps.json"), "w"), indent=1)
if "wall" in script["url"]:
    json.dump(api("/v1/wall"), open(os.path.join(out, "wall.json"), "w"))
print("%d frames" % n)
