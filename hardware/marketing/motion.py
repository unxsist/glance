"""Clips: encode the rendered frames on the render PC and bring the results home."""
from __future__ import annotations

import json
import subprocess
from pathlib import Path

import kit


def clips(case):
    c = kit.Case(case)
    a = [s for s in kit.stages(c) if s[0] == "A"]
    na = 14 + (len(a) - 1) * (8 + 22) + 14
    return [
        {"out": f"out/{case}/clips/{case}-turntable", "fps": kit.FPS, "size": list(kit.CLIP),
         "parts": [{"dir": f"out/{case}/frames/turntable", "count": kit.TURN_FRAMES, "repeat": 2}],
         "gif": {"size": [640, 480], "fps": 12, "every": 2, "once": True}},
        {"out": f"out/{case}/clips/{case}-assembly", "fps": kit.FPS, "size": list(kit.CLIP),
         "parts": [{"dir": f"out/{case}/frames/assembly-a", "count": na, "hold": 6},
                   {"dir": f"out/{case}/frames/assembly-b", "count": 96, "hold": 36}],
         "gif": {"size": [640, 480], "fps": 12, "every": 2}},
        {"out": f"out/{case}/clips/{case}-turntable-lamps", "fps": kit.FPS, "size": list(kit.CLIP),
         "parts": [{"dir": f"out/{case}/frames/turntable-lamps", "count": kit.TURN_FRAMES, "repeat": 2}],
         "gif": {"size": [640, 480], "fps": 12, "every": 2, "once": True}},
    ]


def label(size, k):
    """The render line for a clip of this size, staged and sent along."""
    import compose
    name = f"label-{size[0]}x{size[1]}.png"
    compose.tag_layer(tuple(size), k).save(kit.STAGE / name)
    kit.beast(["push", str(kit.STAGE / name), kit.REMOTE + "/"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return name


def encode(case, jobs=None):
    jobs = jobs or clips(case)
    for i, job in enumerate(jobs):
        # Every clip says in its corner that it is a render.
        job = dict(job, label={"mp4": label(job["size"], 1.25)})
        if job.get("gif"):
            job["label"]["gif"] = label(job["gif"]["size"], 1.9)
        if job.get("gif", {}).get("once"):
            # The GIF loops by itself: one turn is enough there.
            job = dict(job)
            job["gif_parts"] = [dict(job["parts"][0], repeat=1)]
        name = f"clip-{case}-{i}.json"
        (kit.STAGE / name).write_text(json.dumps(job, indent=1))
        kit.beast(["push", str(kit.STAGE / name), kit.REMOTE + "/"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        kit.beast(["push", str(kit.HERE / "blender" / "encode.py"), str(kit.HERE / "blender" / "gifenc.py"), kit.REMOTE + "/blender/"],
                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ps = (f"cd '{kit.REMOTE}'; & '{kit.BLENDER}' -b --factory-startup -P blender/encode.py -- {name} 2>&1 "
              "| ForEach-Object { [string]$_ } | Select-String -Pattern '^\\[encode|Error|Traceback|missing|line \\d+'; exit $LASTEXITCODE")
        kit.beast(["run", ps])
    kit.cmd_pull(f"out/{case}/clips", kit.WORK / "pulled")
