"""Pictures of the cases, with Blender (written for 5.2; Cycles).

    blender -b -P render.py -- SCENES_DIR SCREENS_DIR OUT_DIR [case[:view] ...] [--samples N] [--gpu NAME]

SCENES_DIR is what `build.py --scenes` wrote: per case a folder with the
assembled STLs and scene.json. SCREENS_DIR holds the pictures shown on the
boards. Each view becomes OUT_DIR/<case>/<view>.jpg.

`--gpu NAME` renders on the graphics card whose name contains NAME (HIP on
AMD, else OptiX, CUDA or Metal); without it Cycles uses the processor.
"""
import json
import math
import sys
from pathlib import Path

import bpy
from mathutils import Matrix, Vector

argv = sys.argv[sys.argv.index("--") + 1:]


def option(name, default=None):
    if name in argv:
        i = argv.index(name)
        value = argv[i + 1]
        del argv[i:i + 2]
        return value
    return default


SAMPLES = int(option("--samples", "160"))
GPU = option("--gpu")
SIZE = tuple(int(v) for v in option("--size", "1600x1100").split("x"))
scenes_dir, screens_dir, out_dir = (Path(a).resolve() for a in argv[:3])
wanted = argv[3:]

EXTRA = {
    "pcb": ((0.75, 0.52, 0.03), 0.4, 0.0),
    "glass": ((0.004, 0.004, 0.005), 0.08, 0.0),
    "desk": ((0.045, 0.05, 0.06), 0.35, 0.0),
    "wall": ((0.42, 0.43, 0.44), 0.8, 0.0),
    "metal": ((0.62, 0.62, 0.6), 0.3, 1.0),
    "socket": ((0.82, 0.82, 0.8), 0.5, 0.0),
    "chip": ((0.02, 0.02, 0.02), 0.5, 0.0),
}
BACK_LOOK = {"usb-c": "metal", "micro-usb": "metal", "microsd": "metal", "esp32-module": "metal", "boot-rst": "chip",
             "between": "chip", "rgb-led": "socket", "light-sensor": "chip", "usb-tabs": "metal"}


def nodes_on(block):
    # Node trees are always on from Blender 5.0; the switch only exists before that.
    try:
        block.use_nodes = True
    except Exception:
        pass


def principled(name):
    m = bpy.data.materials.new(name)
    nodes_on(m)
    return m, m.node_tree.nodes["Principled BSDF"]


def plain(name, colour, rough, metal=0.0):
    m, bsdf = principled(name)
    bsdf.inputs["Base Color"].default_value = (*colour, 1)
    bsdf.inputs["Roughness"].default_value = rough
    bsdf.inputs["Metallic"].default_value = metal
    return m


def glowing(name, colour):
    """The clear light bar, lit by the board's LED."""
    m, bsdf = principled(name)
    bsdf.inputs["Base Color"].default_value = (0.9, 0.95, 1.0, 1)
    bsdf.inputs["Roughness"].default_value = 0.35
    bsdf.inputs["Emission Color"].default_value = (*colour, 1)
    bsdf.inputs["Emission Strength"].default_value = 6.0
    return m


def screen_material(path):
    m, bsdf = principled("screen")
    tex = m.node_tree.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(str(path))
    tex.interpolation = "Closest"
    m.node_tree.links.new(tex.outputs["Color"], bsdf.inputs["Emission Color"])
    bsdf.inputs["Emission Strength"].default_value = 2.4
    bsdf.inputs["Base Color"].default_value = (0, 0, 0, 1)
    bsdf.inputs["Roughness"].default_value = 0.3
    return m


def load(path, mat, matrix):
    bpy.ops.wm.stl_import(filepath=str(path))
    ob = bpy.context.selected_objects[0]
    ob.data.materials.append(mat)
    ob.matrix_world = matrix
    for poly in ob.data.polygons:
        poly.use_smooth = False
    return ob


def box(name, size, mat, matrix):
    bpy.ops.mesh.primitive_cube_add(size=1)
    ob = bpy.context.object
    ob.name = name
    ob.scale = size
    bpy.ops.object.transform_apply(scale=True)
    ob.data.materials.append(mat)
    ob.matrix_world = matrix
    return ob


def plane(name, w, h, mat, matrix):
    bpy.ops.mesh.primitive_plane_add(size=1)
    ob = bpy.context.object
    ob.name = name
    ob.scale = (w, h, 1)
    bpy.ops.object.transform_apply(scale=True)
    ob.data.materials.append(mat)
    ob.matrix_world = matrix
    return ob


def board(spec, mats, place, picture, flipped):
    """The board in a seat: PCB, display, the picture on it, the parts on its back."""
    length, width, thick = spec["pcb"]
    z_pcb = spec["z_pcb_front"]
    at = lambda x, y, z: place @ Matrix.Translation((x, y, z))
    box("pcb", (length, width, thick), mats["pcb"], at(0, 0, z_pcb - thick / 2))
    gw, gh, gt = spec["glass"]
    box("glass", (gw, gh, gt), mats["glass"], at(spec["glass_x"], 0, z_pcb + gt / 2))
    turn = Matrix.Rotation(math.pi, 4, "Z") if flipped else Matrix.Identity(4)
    sw, sh = spec["screen"]
    plane("screen", sw, sh, screen_material(screens_dir / picture), at(spec["screen_x"], 0, z_pcb + gt + 0.02) @ turn)
    for name, x0, x1, y0, y1, h in spec["back"]:
        box(name, (x1 - x0, y1 - y0, h), mats[BACK_LOOK.get(name, "socket")], at((x0 + x1) / 2, (y0 + y1) / 2, z_pcb - thick - h / 2))
    # Beside the glass on the front (the 2.8" board's light sensor and the USB sockets' tabs).
    for name, x0, x1, y0, y1, h in spec.get("front", []):
        box(name, (x1 - x0, y1 - y0, h), mats[BACK_LOOK.get(name, "socket")], at((x0 + x1) / 2, (y0 + y1) / 2, z_pcb + h / 2))


def studio(cam, backdrop):
    scene = bpy.context.scene
    target, distance = Vector(cam["target"]), cam["distance"]
    bpy.ops.object.camera_add()
    ob = bpy.context.object
    az, el = math.radians(cam["azimuth"]), math.radians(cam["elevation"])
    ob.location = target + distance * Vector((math.sin(az) * math.cos(el), math.cos(az) * math.cos(el), math.sin(el)))
    ob.rotation_euler = (target - ob.location).to_track_quat("-Z", "Y").to_euler()
    ob.data.lens = cam.get("lens", 70)
    ob.data.clip_end = 10000
    ob.data.dof.use_dof = True
    ob.data.dof.focus_distance = distance
    ob.data.dof.aperture_fstop = 11
    scene.camera = ob

    k = distance / 300.0                                  # the lights keep their angles and their brightness on the subject

    def area(offset, size, power, colour=(1, 1, 1)):
        # Lights follow the camera round the subject, so the back is lit as well as the front.
        turn = Matrix.Rotation(-az, 4, "Z")
        loc = target + turn @ (Vector(offset) * k)
        loc.z = max(loc.z, 40.0)
        bpy.ops.object.light_add(type="AREA", location=loc)
        light = bpy.context.object
        light.data.size = size * k
        light.data.energy = power * k * k
        light.data.color = colour
        light.rotation_euler = (target - loc).to_track_quat("-Z", "Y").to_euler()

    area((-260, 300, 340), 260, 2.6e6)
    area((340, 120, 160), 200, 0.9e6, (0.55, 0.8, 1.0))
    area((-60, -320, 220), 300, 1.1e6, (1.0, 0.75, 0.55))
    area((120, 380, 60), 240, 0.5e6)

    world = bpy.data.worlds.new("w")
    nodes_on(world)
    bg = world.node_tree.nodes["Background"]
    bg.inputs["Color"].default_value = (0.012, 0.014, 0.018, 1) if backdrop != "wall" else (0.05, 0.05, 0.055, 1)
    bg.inputs["Strength"].default_value = 1.0
    scene.world = world


def use_gpu(name):
    prefs = bpy.context.preferences.addons["cycles"].preferences
    for kind in ("HIP", "OPTIX", "CUDA", "METAL", "ONEAPI"):
        try:
            prefs.compute_device_type = kind
        except TypeError:
            continue
        prefs.get_devices()
        found = [d for d in prefs.devices if d.type == kind and name.lower() in d.name.lower()]
        if found:
            for d in prefs.devices:
                d.use = d in found
            bpy.context.scene.cycles.device = "GPU"
            print("render device:", kind, [d.name for d in found])
            return
    print("render device: no graphics card named", name, "- using the processor")


def render(path, exposure=0.0):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    if GPU:
        use_gpu(GPU)
    scene.cycles.samples = SAMPLES
    scene.cycles.use_denoising = True
    scene.render.resolution_x, scene.render.resolution_y = SIZE
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "JPEG"
    scene.render.image_settings.quality = 90
    scene.render.filepath = str(path)
    scene.view_settings.exposure = exposure
    bpy.ops.render.render(write_still=True)


def picture(folder, scene, name, view):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    mats = {k: plain(k, v["rgb"], v["rough"]) for k, v in scene["palette"].items()}
    mats.update({k: plain(k, *v) for k, v in EXTRA.items()})
    factor = view.get("explode", 0.0)
    for item in view["items"]:
        part = scene["parts"][item["part"]]
        ex = Vector(part["explode"]) * factor
        matrix = Matrix(item["at"]) @ Matrix.Translation(ex)
        for colour in part["colours"]:
            mat = mats[colour]
            if colour == "clear":
                mat = glowing("glow", tuple(item.get("glow", (0.1, 0.8, 1.0))))
            load(folder / f"{item['part']}.{colour}.stl", mat, matrix)
    for b in view.get("boards", []):
        # A view may show boards of both sizes: each can bring its own description.
        board(b.get("board", scene["board"]), mats, Matrix(b["at"]), b["screen"], b.get("flipped", False))
    for prop in view.get("props", []):
        x, y, z, w, h, d = prop["box"]
        ex = Vector(prop.get("explode", (0, 0, 0))) * factor
        box("prop", (w, h, d), mats[prop["colour"]], Matrix(prop["at"]) @ Matrix.Translation(Vector((x, y, z)) + ex))
    plane("desk", 6000, 6000, mats["desk"], Matrix.Identity(4))
    if view.get("backdrop") == "wall":
        # A wall right behind the parts: they are drawn with their back at y = -depth.
        back = view.get("wall_y", -16.0)
        plane("wall", 6000, 3000, mats["wall"], Matrix.Translation((0, back, 1500)) @ Matrix.Rotation(math.radians(-90), 4, "X"))
    studio(view["camera"], view.get("backdrop"))
    render(out_dir / scene["case"] / f"{name}.jpg", view.get("exposure", 0.0))


for folder in sorted(p for p in scenes_dir.iterdir() if (p / "scene.json").exists()):
    scene = json.loads((folder / "scene.json").read_text())
    for name, view in scene["views"].items():
        if wanted and scene["case"] not in wanted and f"{scene['case']}:{name}" not in wanted:
            continue
        print("picture", scene["case"], name, flush=True)
        picture(folder, scene, name, view)
