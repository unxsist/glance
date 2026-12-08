"""Blender scene for pictures of the case.

    blender -b -P hardware/case/tools/render.py -- OUT_DIR SCREEN.png RENDER_DIR [view ...]

Reads the STLs `case.py` wrote and places them as assembled.
"""
import json
import math
import sys
from pathlib import Path

import bpy
from mathutils import Matrix, Vector

args = sys.argv[sys.argv.index("--") + 1:]
out, screen_png, render_dir = Path(args[0]), args[1], Path(args[2])
views = args[3:] or ["hero"]

LAYOUT = json.loads((out / "assembly" / "layout.json").read_text())
POD = LAYOUT["pod"]
FACE, STACK = POD["face"], POD["stack"]

COLOURS = {
    "black": ((0.012, 0.013, 0.016), 0.55, 0.0),
    "cover": ((0.012, 0.013, 0.016), 0.55, 0.0),
    "cyan": ((0.0, 0.62, 0.78), 0.45, 0.0),
    "white": ((0.85, 0.85, 0.83), 0.5, 0.0),
    "amber": ((0.95, 0.42, 0.02), 0.45, 0.0),
    "pcb": ((0.75, 0.52, 0.03), 0.4, 0.0),
    "glass": ((0.004, 0.004, 0.005), 0.08, 0.0),
    "desk": ((0.045, 0.05, 0.06), 0.35, 0.0),
}


def material(name, glow=None):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]
    if name == "clear":
        bsdf.inputs["Base Color"].default_value = (0.9, 0.95, 1.0, 1)
        bsdf.inputs["Roughness"].default_value = 0.35
        colour = glow or (0.1, 0.8, 1.0)
        bsdf.inputs["Emission Color"].default_value = (*colour, 1)
        bsdf.inputs["Emission Strength"].default_value = 6.0
        return m
    colour, rough, metal = COLOURS[name]
    bsdf.inputs["Base Color"].default_value = (*colour, 1)
    bsdf.inputs["Roughness"].default_value = rough
    bsdf.inputs["Metallic"].default_value = metal
    return m


def screen_material(path):
    m = bpy.data.materials.new("screen")
    m.use_nodes = True
    nt = m.node_tree
    bsdf = nt.nodes["Principled BSDF"]
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(path)
    tex.interpolation = "Closest"
    nt.links.new(tex.outputs["Color"], bsdf.inputs["Emission Color"])
    bsdf.inputs["Emission Strength"].default_value = 2.4
    bsdf.inputs["Base Color"].default_value = (0, 0, 0, 1)
    bsdf.inputs["Roughness"].default_value = 0.3
    return m


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def load(path, mat, matrix):
    bpy.ops.wm.stl_import(filepath=str(path))
    ob = bpy.context.selected_objects[0]
    ob.data.materials.append(mat)
    ob.matrix_world = matrix
    # Flat facets with a bevel-ish look: split sharp edges.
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


def plane_with_uv(name, w, h, mat, matrix):
    bpy.ops.mesh.primitive_plane_add(size=1)
    ob = bpy.context.object
    ob.name = name
    ob.scale = (w, h, 1)
    bpy.ops.object.transform_apply(scale=True)
    ob.data.materials.append(mat)
    ob.matrix_world = matrix
    return ob


def pod(mats, screen, place, explode=0.0, glow_mat=None, flipped=False):
    """The assembled pod: `place` maps the pod's frame (mm) into the scene."""
    T = lambda z: place @ Matrix.Translation((0, 0, z))
    asm = out / "assembly"
    stem = "pod-flipped" if flipped else "pod"
    for colour in ("black", "cyan", "white", "amber"):
        load(asm / f"{stem}.{colour}.stl", mats[colour], T(explode * 2.0))
    load(asm / "pod.clear.stl", glow_mat or mats["clear"], T(explode * 1.0))
    load(asm / "pod.cover.stl", mats["cover"], T(-explode * 1.6))
    length, width, thick = POD["pcb"]
    z_pcb = -(FACE + STACK)
    box("pcb", (length, width, thick), mats["pcb"], place @ Matrix.Translation((0, 0, z_pcb - thick / 2)))
    box("glass", (60.3, 42.7, STACK - 0.5), mats["glass"],
        place @ Matrix.Translation((POD["screen_x"] - 0.65, 0, z_pcb + (STACK - 0.5) / 2)))
    turn = Matrix.Rotation(math.pi, 4, "Z") if flipped else Matrix.Identity(4)
    plane_with_uv("screen", 48.96, 36.72, screen,
                  place @ Matrix.Translation((POD["screen_x"], 0, z_pcb + STACK - 0.5 + 0.02)) @ turn)
    box("usb", (7.3, 8.9, 3.2), mats["white"],
        place @ Matrix.Translation((-length / 2 + 3.6, POD["usb_y"], z_pcb - thick - 1.6)))


def in_dock(count=1, index=0, flipped=False):
    """Where a pod sits in a dock, as a matrix from pod frame to scene."""
    spot = LAYOUT["dock"][str(count)]["pods"][index]
    up, front = Vector(spot["up"]), Vector(spot["front"])
    right = up.cross(front)
    m = Matrix((right, up, front)).transposed().to_4x4()
    m.translation = Vector(spot["centre"])
    if flipped:
        m = m @ Matrix.Rotation(math.pi, 4, "Z")
    return m


def names(mats, count, stems):
    """Name plates in the dock's toe, lettering outwards (+Y)."""
    lay = LAYOUT["dock"][str(count)]
    for (x, y, z), stem in zip(lay["names"], stems):
        # Printed lettering down: stand it up with the lettering flush with the toe, facing +Y.
        m = Matrix.Translation((x, y, z)) @ Matrix.Rotation(math.pi, 4, "Y") @ Matrix.Rotation(math.radians(90), 4, "X")
        for colour in ("cyan", "white"):
            load(out / f"{stem}.{colour}.stl", mats[colour], m)


def studio(target, distance, azimuth, elevation, lens=70):
    scene = bpy.context.scene
    bpy.ops.object.camera_add()
    cam = bpy.context.object
    az, el = math.radians(azimuth), math.radians(elevation)
    cam.location = Vector(target) + distance * Vector((math.sin(az) * math.cos(el), math.cos(az) * math.cos(el), math.sin(el)))
    direction = Vector(target) - cam.location
    cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    cam.data.lens = lens
    cam.data.clip_end = 5000
    cam.data.dof.use_dof = True
    cam.data.dof.focus_distance = distance
    cam.data.dof.aperture_fstop = 11
    scene.camera = cam

    def area(loc, size, power, colour=(1, 1, 1)):
        bpy.ops.object.light_add(type="AREA", location=loc)
        light = bpy.context.object
        light.data.size = size
        light.data.energy = power
        light.data.color = colour
        light.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()

    t = Vector(target)
    area(t + Vector((-260, 300, 340)), 260, 2.6e6)
    area(t + Vector((340, 120, 160)), 200, 0.9e6, (0.55, 0.8, 1.0))
    area(t + Vector((-60, -320, 220)), 300, 1.1e6, (1.0, 0.75, 0.55))

    world = bpy.data.worlds.new("w")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Color"].default_value = (0.012, 0.014, 0.018, 1)
    world.node_tree.nodes["Background"].inputs["Strength"].default_value = 1.0
    scene.world = world


def render(name, size=(1600, 1100), samples=128):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = samples
    scene.cycles.use_denoising = True
    scene.render.resolution_x, scene.render.resolution_y = size
    scene.view_settings.view_transform = "Filmic" if "Filmic" in [v.name for v in bpy.types.ColorManagedViewSettings.bl_rna.properties["view_transform"].enum_items] else "AgX"
    scene.render.filepath = str(render_dir / f"{name}.png")
    bpy.ops.render.render(write_still=True)


def desk(mats):
    plane_with_uv("desk", 4000, 4000, mats["desk"], Matrix.Identity(4))


def scene(view):
    clear_scene()
    mats = {name: material(name) for name in COLOURS}
    mats["clear"] = material("clear")
    amber_glow = material("clear", glow=(1.0, 0.35, 0.02))
    screen = screen_material(screen_png)
    screen2 = screen_material(str(Path(screen_png).with_name("deck.png")))
    if view in ("hero", "side", "back"):
        desk(mats)
        load(out / "dock-1.black.stl", mats["black"], Matrix.Identity(4))
        pod(mats, screen, in_dock())
        names(mats, 1, ["name-glance-01"])
        if view == "hero":
            studio((0, -8, 24), 300, 28, 24)
        elif view == "side":
            studio((0, -14, 22), 330, 90, 4, lens=90)
        else:
            studio((0, -18, 22), 300, 205, 24)
    elif view == "duo":
        desk(mats)
        load(out / "dock-2.black.stl", mats["black"], Matrix.Identity(4))
        # Seen from the front +X is on the left, so the left pod is index 1.
        # The right pod stands upside down: both USB-C sockets face outwards.
        pod(mats, screen, in_dock(2, 1))
        pod(mats, screen2, in_dock(2, 0, flipped=True), glow_mat=amber_glow, flipped=True)
        names(mats, 2, ["name-deck", "name-agents"])
        studio((0, -8, 24), 430, 20, 26)
    elif view == "front":
        place = Matrix(((-1, 0, 0, 0), (0, 0, 1, 0), (0, 1, 0, 40), (0, 0, 0, 1)))
        desk(mats)
        pod(mats, screen, place)
        studio((0, 0, 40), 300, 0, 2, lens=100)
    elif view == "exploded":
        place = Matrix(((-1, 0, 0, 0), (0, 0, 1, 0), (0, 1, 0, 60), (0, 0, 0, 1)))
        desk(mats)
        pod(mats, screen, place, explode=14.0)
        studio((0, -4, 58), 340, 52, 18)
    elif view == "parts":
        # Every printed part as it lies on the bed.
        desk(mats)
        x = -150.0
        def lay(stem, colours, dx):
            nonlocal x
            for c in colours:
                load(out / f"{stem}.{c}.stl", mats.get(c, mats["black"]), Matrix.Translation((x, 0, 0)))
            x += dx
        lay("pod-face", ("black", "cyan", "white", "amber"), 75)
        lay("pod-cover", ("black",), 55)
        lay("pod-lightbar", ("clear",), 45)
        lay("dock-1", ("black",), 85)
        lay("name-glance-01", ("cyan", "white"), 0)
        studio((-30, 0, 5), 520, 200, 52, lens=80)
    render(view)


for v in views:
    scene(v)
