"""Turn rendered frames into a clip, on the render PC, with Blender only.

    blender -b --factory-startup -P encode.py -- clip.json

clip.json: {"out": "out/pod/turntable", "fps": 24, "parts": [{"dir": ..., "count": N, "repeat": 1}],
            "size": [1280, 960], "gif": {"size": [640, 480], "fps": 12, "every": 2}}
Writes <out>.mp4 (H.264, no sound) through Blender's sequencer and
<out>.gif through gifenc.py.
"""
import json
import sys
from pathlib import Path

import bpy
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import gifenc  # noqa: E402

job_path = Path(sys.argv[sys.argv.index("--") + 1]).resolve()
JOB = json.loads(job_path.read_text())
BASE = job_path.parent


def frames_of(job):
    out = []
    for part in job["parts"]:
        d = BASE / part["dir"]
        names = [d / f"{i:04d}.png" for i in range(1, part["count"] + 1)]
        missing = [n for n in names if not n.exists()]
        if missing:
            sys.exit(f"missing frames, first: {missing[0]}")
        for _ in range(part.get("repeat", 1)):
            out += names
        out += [names[-1]] * part.get("hold", 0)
    return out


def mp4(job, files):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    w, h = job["size"]
    r = scene.render
    r.resolution_x, r.resolution_y, r.resolution_percentage = w, h, 100
    r.fps = job["fps"]
    se = scene.sequence_editor_create()
    start = 1
    # One strip per run of frames from the same folder.
    i = 0
    while i < len(files):
        j = i
        while j + 1 < len(files) and files[j + 1].parent == files[i].parent and int(files[j + 1].stem) == int(files[j].stem) + 1:
            j += 1
        strip = se.strips.new_image(f"s{start}", str(files[i]), 1, start)
        for f in files[i + 1:j + 1]:
            strip.elements.append(f.name)
        start += j - i + 1
        i = j + 1
    scene.frame_start, scene.frame_end = 1, start - 1
    lab = job.get("label", {}).get("mp4")
    if lab and (BASE / lab).exists():                        # the render line, over every frame
        top = se.strips.new_image("label", str(BASE / lab), 2, 1)
        for attr, value in (("frame_final_end", start), ("frame_final_duration", start - 1), ("duration", start - 1)):
            try:
                setattr(top, attr, value)
                break
            except Exception:
                continue
        top.blend_type = "ALPHA_OVER"
        end = getattr(top, "frame_final_end", None)
        print("[encode] label strip ends at", end, "of", start - 1)
    scene.view_settings.view_transform = "Standard"          # the frames are finished pictures
    r.image_settings.media_type = "VIDEO"
    r.image_settings.file_format = "FFMPEG"
    r.ffmpeg.format = "MPEG4"
    r.ffmpeg.codec = "H264"
    r.ffmpeg.constant_rate_factor = "HIGH"
    r.ffmpeg.ffmpeg_preset = "GOOD"
    r.ffmpeg.gopsize = job["fps"]
    r.ffmpeg.audio_codec = "NONE"
    r.use_file_extension = False
    r.use_stamp = False
    out = BASE / (job["out"] + ".mp4")
    out.parent.mkdir(parents=True, exist_ok=True)
    r.filepath = str(out)
    bpy.ops.render.render(animation=True)
    print("[encode] wrote", out)


def read_small(path, size):
    import OpenImageIO as oiio
    src = oiio.ImageBuf(str(path))
    dst = oiio.ImageBufAlgo.resize(src, roi=oiio.ROI(0, size[0], 0, size[1], 0, 1, 0, 3))
    px = dst.get_pixels(oiio.UINT8)
    return np.asarray(px).reshape(size[1], size[0], -1)[..., :3].copy()


def gif(job, files):
    g = job.get("gif")
    if not g:
        return
    if job.get("gif_parts"):
        files = frames_of({"parts": job["gif_parts"]})
    picked = files[::g.get("every", 2)]
    frames = [read_small(p, g["size"]) for p in picked]
    lab = job.get("label", {}).get("gif")
    if lab and (BASE / lab).exists():                        # the render line, over every frame
        import OpenImageIO as oiio
        px = np.asarray(oiio.ImageBuf(str(BASE / lab)).get_pixels(oiio.FLOAT)).reshape(g["size"][1], g["size"][0], -1)
        rgb, al = px[..., :3] * 255.0, px[..., 3:4]
        frames = [np.clip(f * (1 - al) + rgb * al, 0, 255).astype(np.uint8) for f in frames]
    out = BASE / (job["out"] + ".gif")
    out.parent.mkdir(parents=True, exist_ok=True)
    gifenc.write_gif(str(out), frames, fps=g.get("fps", 12))
    print("[encode] wrote", out, f"{out.stat().st_size / 1e6:.1f} MB")


files = frames_of(JOB)
gif(JOB, files)
mp4(JOB, files)
