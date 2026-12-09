"""Render one marketing job with Blender (Cycles).

    blender -b --factory-startup -P scene.py -- job.json [--preview N] [--only name,name] [--force]

A job is written by ../kit.py: a list of shots, each a complete description
of what stands where (STL files with a 4x4 in millimetres), which board
shows which screen, the set (floor, lights, backdrop) and the camera. This
script only executes it, so every creative choice lives in kit.py.

Scene frame: millimetres in the job, Z up, the viewer on +Y. Blender works
in metres here (objects carry a 0.001 scale), so lens, aperture and light
power behave like the real thing.
"""
import json
import math
import sys
import time
from pathlib import Path

import bpy
from mathutils import Matrix, Vector

MM = 0.001
BAR = 2.2                                     # how bright the lit light bar is
argv = sys.argv[sys.argv.index("--") + 1:]
JOB_PATH = Path(argv[0]).resolve()
JOB = json.loads(JOB_PATH.read_text())
BASE = JOB_PATH.parent
PREVIEW = float(argv[argv.index("--preview") + 1]) if "--preview" in argv else 1.0
ONLY = set(argv[argv.index("--only") + 1].split(",")) if "--only" in argv else None
FORCE = "--force" in argv


def P(rel):
    """A path from the job, relative to the job file."""
    p = Path(rel)
    return p if p.is_absolute() else BASE / p


# ---- Nodes -------------------------------------------------------------------

class G:
    """A small helper to write node graphs without the noise."""

    def __init__(self, tree):
        self.t = tree
        self.n = tree.nodes
        self.n.clear()

    def node(self, kind, **props):
        n = self.n.new(kind)
        for k, v in props.items():
            setattr(n, k, v)
        return n

    def link(self, a, b):
        self.t.links.new(a, b)

    def val(self, v):
        n = self.node("ShaderNodeValue")
        n.outputs[0].default_value = v
        return n.outputs[0]

    def vec(self, v):
        n = self.node("ShaderNodeCombineXYZ")
        for i in range(3):
            n.inputs[i].default_value = v[i]
        return n.outputs[0]

    def _in(self, sock, v):
        if hasattr(v, "node"):
            self.link(v, sock)
        else:
            sock.default_value = v

    def math(self, op, a, b=None, c=None, clamp=False):
        n = self.node("ShaderNodeMath", operation=op, use_clamp=clamp)
        self._in(n.inputs[0], a)
        if b is not None:
            self._in(n.inputs[1], b)
        if c is not None:
            self._in(n.inputs[2], c)
        return n.outputs[0]

    def vmath(self, op, a, b=None):
        n = self.node("ShaderNodeVectorMath", operation=op)
        self._in(n.inputs[0], a)
        if b is not None:
            self._in(n.inputs[1], b)
        return n.outputs["Value"] if op in ("DOT_PRODUCT", "LENGTH", "DISTANCE") else n.outputs["Vector"]

    def smooth(self, x, lo, hi):
        n = self.node("ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
        self._in(n.inputs["Value"], x)
        n.inputs["From Min"].default_value = lo
        n.inputs["From Max"].default_value = hi
        return n.outputs["Result"]

    def mix(self, f, a, b):
        n = self.node("ShaderNodeMix", data_type="RGBA")
        self._in(n.inputs["Factor"], f)
        self._in(n.inputs["A"], a)
        self._in(n.inputs["B"], b)
        return n.outputs["Result"]

    def noise(self, vector, scale, detail=2.0, rough=0.5):
        n = self.node("ShaderNodeTexNoise")
        self.link(vector, n.inputs["Vector"])
        n.inputs["Scale"].default_value = scale
        n.inputs["Detail"].default_value = detail
        n.inputs["Roughness"].default_value = rough
        return n.outputs["Fac"], n.outputs["Color"]

    def principled(self, **inputs):
        n = self.node("ShaderNodeBsdfPrincipled")
        for k, v in inputs.items():
            sock = n.inputs[k]
            if hasattr(v, "node"):
                self.link(v, sock)
            elif isinstance(v, (tuple, list)) and len(v) == 3 and sock.type == "RGBA":
                sock.default_value = (*v, 1.0)
            else:
                sock.default_value = v
        return n

    def out(self, shader, volume=None):
        o = self.node("ShaderNodeOutputMaterial")
        self.link(shader, o.inputs["Surface"])
        if volume is not None:
            self.link(volume, o.inputs["Volume"])
        return o


def new_material(name):
    m = bpy.data.materials.new(name)
    try:
        m.use_nodes = True
    except Exception:
        pass
    return m, G(m.node_tree)


_MATS = {}


def perpendicular(d):
    d = Vector(d).normalized()
    a = Vector((1, 0, 0)) if abs(d.x) < 0.9 else Vector((0, 1, 0))
    t = d.cross(a).normalized()
    b = d.cross(t).normalized()
    return (t + b).normalized()           # 45 degrees: how a top surface is usually filled


def plastic(colour, rough, axis, layer=0.2, bevel=0.25, amount=1.0):
    """Printed filament: matte, with the ridges of its layers on the walls,
    the lines of the nozzle on the top and the grain of a textured plate on
    the face that lay on the bed. `axis` is the print's upward direction in
    the mesh's own frame (millimetres)."""
    key = ("plastic", tuple(round(c, 4) for c in colour), round(rough, 3), tuple(round(a, 3) for a in axis), layer, amount)
    if key in _MATS:
        return _MATS[key]
    m, g = new_material("plastic")
    d = Vector(axis).normalized()
    tc = g.node("ShaderNodeTexCoord")
    pos = tc.outputs["Object"]
    geo = g.node("ShaderNodeNewGeometry")
    nobj = g.node("ShaderNodeVectorTransform", vector_type="NORMAL", convert_from="WORLD", convert_to="OBJECT")
    g.link(geo.outputs["True Normal"], nobj.inputs["Vector"])
    nd = g.vmath("DOT_PRODUCT", nobj.outputs["Vector"], g.vec(d))
    side = g.math("SUBTRACT", 1.0, g.smooth(g.math("ABSOLUTE", nd), 0.55, 0.92))
    top = g.smooth(nd, 0.9, 0.995)
    bottom = g.smooth(g.math("MULTIPLY", nd, -1.0), 0.9, 0.995)

    h = g.vmath("DOT_PRODUCT", pos, g.vec(d))
    phase = g.math("MULTIPLY", h, 1.0 / layer)
    ridge = g.math("POWER", g.math("ABSOLUTE", g.math("SINE", g.math("MULTIPLY", phase, math.pi))), 0.6)
    u = g.vmath("DOT_PRODUCT", pos, g.vec(perpendicular(d)))
    lines = g.math("POWER", g.math("ABSOLUTE", g.math("SINE", g.math("MULTIPLY", u, math.pi / 0.44))), 0.6)
    grain, _ = g.noise(pos, 5.5, 3.0, 0.65)
    wobble, _ = g.noise(pos, 0.035, 2.0, 0.5)             # walls are never perfectly even

    height = g.math("ADD", g.math("ADD",
                                  g.math("MULTIPLY", g.math("MULTIPLY", side, ridge), 0.030 * amount),
                                  g.math("MULTIPLY", g.math("MULTIPLY", top, lines), 0.016 * amount)),
                    g.math("ADD", g.math("MULTIPLY", g.math("MULTIPLY", bottom, grain), 0.05 * amount),
                           g.math("MULTIPLY", wobble, 0.012 * amount)))
    bev = g.node("ShaderNodeBevel", samples=6)
    bev.inputs["Radius"].default_value = bevel * MM
    bump = g.node("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 1.0
    bump.inputs["Distance"].default_value = MM
    g.link(height, bump.inputs["Height"])
    g.link(bev.outputs["Normal"], bump.inputs["Normal"])

    # A little change of shade from layer to layer, as on any real print.
    rnd = g.node("ShaderNodeTexWhiteNoise", noise_dimensions="1D")
    g.link(g.math("FLOOR", phase), rnd.inputs["W"])
    shade = g.math("ADD", 1.0, g.math("MULTIPLY", g.math("MULTIPLY", g.math("SUBTRACT", rnd.outputs["Value"], 0.5), side), 0.10 * amount))
    base = g.node("ShaderNodeVectorMath", operation="SCALE")
    base.inputs[0].default_value = colour
    g.link(shade, base.inputs["Scale"])

    var, _ = g.noise(pos, 0.08, 2.0, 0.5)
    r = g.math("ADD", g.math("ADD", rough - 0.05, g.math("MULTIPLY", var, 0.10)),
               g.math("ADD", g.math("MULTIPLY", bottom, 0.12), g.math("MULTIPLY", g.math("MULTIPLY", side, ridge), -0.06)), clamp=True)
    dworld = g.node("ShaderNodeVectorTransform", vector_type="VECTOR", convert_from="OBJECT", convert_to="WORLD")
    dworld.inputs["Vector"].default_value = d
    tangent = g.vmath("CROSS_PRODUCT", geo.outputs["Normal"], dworld.outputs["Vector"])
    b = g.principled(**{"Base Color": base.outputs["Vector"], "Roughness": r, "Normal": bump.outputs["Normal"],
                        "Anisotropic": g.math("MULTIPLY", side, 0.45 * amount), "Tangent": tangent,
                        "Specular IOR Level": 0.45})
    g.out(b.outputs["BSDF"])
    _MATS[key] = m
    return m


def clear_plastic(glow, lit, led, axis):
    """The light bar: clear filament printed solid, which is never glass
    but a milky block, lit from the LED behind it."""
    m, g = new_material("clear")
    tc = g.node("ShaderNodeTexCoord")
    pos = tc.outputs["Object"]
    dist = g.vmath("DISTANCE", pos, g.vec(led))
    fall = g.math("ADD", 0.30, g.math("MULTIPLY", g.math("POWER", 2.718, g.math("MULTIPLY", dist, -1 / 7.0)), 1.6))
    h = g.vmath("DOT_PRODUCT", pos, g.vec(Vector(axis).normalized()))
    ridge = g.math("ABSOLUTE", g.math("SINE", g.math("MULTIPLY", h, math.pi / 0.2)))
    bump = g.node("ShaderNodeBump")
    bump.inputs["Distance"].default_value = MM
    g.link(g.math("MULTIPLY", ridge, 0.02), bump.inputs["Height"])
    em = g.node("ShaderNodeVectorMath", operation="SCALE")
    em.inputs[0].default_value = glow
    g.link(fall, em.inputs["Scale"])
    b = g.principled(**{"Base Color": (0.82, 0.88, 0.92), "Roughness": 0.38, "Transmission Weight": 0.75,
                        "Subsurface Weight": 0.0, "IOR": 1.46, "Normal": bump.outputs["Normal"],
                        "Emission Color": em.outputs["Vector"], "Emission Strength": BAR if lit else 0.0})
    g.out(b.outputs["BSDF"])
    return m, b.inputs["Emission Strength"]


def simple(name, colour, rough, metal=0.0, coat=0.0, emission=None, strength=0.0, bevel=0.0):
    key = ("simple", name, tuple(colour), rough, metal, coat, emission, strength)
    if key in _MATS:
        return _MATS[key]
    m, g = new_material(name)
    kw = {"Base Color": tuple(colour), "Roughness": rough, "Metallic": metal, "Coat Weight": coat}
    if emission:
        kw["Emission Color"] = tuple(emission)
        kw["Emission Strength"] = strength
    if bevel:
        bev = g.node("ShaderNodeBevel", samples=4)
        bev.inputs["Radius"].default_value = bevel * MM
        kw["Normal"] = bev.outputs["Normal"]
    b = g.principled(**kw)
    g.out(b.outputs["BSDF"])
    _MATS[key] = m
    return m


def load_image(path, seq=None):
    img = bpy.data.images.load(str(path), check_existing=True)
    return img


def screen_material(spec, lit):
    """The panel: the frame the board shows as light, under a glossy touch
    surface. `spec` is a PNG or {"dir", "count"} for a numbered sequence."""
    m, g = new_material("screen")
    tex = g.node("ShaderNodeTexImage", interpolation="Linear", extension="EXTEND")
    if isinstance(spec, dict):
        first = P(spec["dir"]) / (spec.get("pattern", "%04d.png") % 1)
        tex.image = bpy.data.images.load(str(first))
        tex.image.source = "SEQUENCE"
        tex.image_user.frame_duration = spec["count"]
        tex.image_user.frame_start = 1
        tex.image_user.frame_offset = 0
        tex.image_user.use_auto_refresh = True
        tex.image_user.use_cyclic = True
    else:
        tex.image = bpy.data.images.load(str(P(spec)))
    # A panel's black is not black: a little of the backlight comes through.
    col = g.mix(0.985, (0.55, 0.62, 0.8, 1.0), tex.outputs["Color"])
    b = g.principled(**{"Base Color": (0.006, 0.006, 0.008), "Roughness": 0.09, "Specular IOR Level": 0.14,
                        "Emission Color": col, "Emission Strength": 1.0 if lit else 0.0})
    g.out(b.outputs["BSDF"])
    return m, b.inputs["Emission Strength"]


# ---- Geometry -----------------------------------------------------------------

def place(ob, matrix_mm, parent=None):
    """Put an object whose mesh is in millimetres where a 4x4 in millimetres says."""
    m = Matrix(matrix_mm)
    m.translation *= MM
    ob.matrix_world = m @ Matrix.Diagonal((MM, MM, MM, 1.0))
    if parent is not None:
        world = ob.matrix_world.copy()
        ob.parent = parent
        ob.matrix_parent_inverse = parent.matrix_world.inverted()
        ob.matrix_world = world


_MESHES = {}


def load_stl(path):
    path = str(path)
    if path not in _MESHES:
        bpy.ops.wm.stl_import(filepath=path)
        ob = bpy.context.selected_objects[0]
        me = ob.data
        for poly in me.polygons:
            poly.use_smooth = False
        _MESHES[path] = me
        bpy.data.objects.remove(ob)
    ob = bpy.data.objects.new(Path(path).stem, _MESHES[path])
    bpy.context.scene.collection.objects.link(ob)
    return ob


def box(name, x0, x1, y0, y1, z0, z1, mat):
    me = bpy.data.meshes.new(name)
    v = [(x, y, z) for x in (x0, x1) for y in (y0, y1) for z in (z0, z1)]
    f = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    me.from_pydata(v, [], f)
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def cylinder(name, x, y, z0, z1, r, mat, segs=32):
    me = bpy.data.meshes.new(name)
    v, f = [], []
    for i in range(segs):
        a = 2 * math.pi * i / segs
        v += [(x + r * math.cos(a), y + r * math.sin(a), z0), (x + r * math.cos(a), y + r * math.sin(a), z1)]
    for i in range(segs):
        j = (i + 1) % segs
        f.append((2 * i, 2 * j, 2 * j + 1, 2 * i + 1))
    f.append(tuple(2 * i for i in reversed(range(segs))))
    f.append(tuple(2 * i + 1 for i in range(segs)))
    me.from_pydata(v, [], f)
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def plane_uv(name, w, h, mat, z=0.0):
    me = bpy.data.meshes.new(name)
    me.from_pydata([(-w / 2, -h / 2, z), (w / 2, -h / 2, z), (w / 2, h / 2, z), (-w / 2, h / 2, z)], [], [(0, 1, 2, 3)])
    uv = me.uv_layers.new(name="UVMap")
    for i, co in enumerate([(0, 0), (1, 0), (1, 1), (0, 1)]):
        uv.data[i].uv = co
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def build_board(spec, b):
    """A stand-in for the ESP32-2432S024 from the case scripts' own table of
    its measurements: PCB, display module, the parts on the back as blocks.
    Returns its objects (meshes in the seat's frame) and the screen's
    emission socket."""
    length, width, thick = b["pcb"]
    zf = b["z_pcb_front"]
    zb = zf - thick
    pcb_mat = simple("pcb", (0.80, 0.50, 0.015), 0.32, coat=0.6, bevel=0.12)
    steel = simple("steel", (0.62, 0.62, 0.60), 0.28, metal=1.0, bevel=0.15)
    shell = simple("can", (0.50, 0.50, 0.50), 0.36, metal=1.0, bevel=0.2)
    white = simple("nylon", (0.82, 0.80, 0.74), 0.5, bevel=0.15)
    dark = simple("chip", (0.02, 0.02, 0.022), 0.4, bevel=0.1)
    frame = simple("module", (0.70, 0.70, 0.68), 0.4, metal=0.6, bevel=0.15)
    glass = simple("glass", (0.004, 0.004, 0.006), 0.14, coat=0.4, bevel=0.1)
    obs = []
    pcb = box("pcb", -length / 2, length / 2, -width / 2, width / 2, zb, zf, pcb_mat)
    obs.append(pcb)
    for sx in (-1, 1):
        for sy in (-1, 1):
            # Plated holes: a dark ring reads as a hole without cutting the mesh.
            x, y = sx * b.get("hole_pitch", [68.0, 36.8])[0] / 2, sy * b.get("hole_pitch", [68.0, 36.8])[1] / 2
            obs.append(cylinder("hole-ring", x, y, zb - 0.02, zf + 0.02, 2.4, steel))
            obs.append(cylinder("hole", x, y, zb - 0.04, zf + 0.04, 1.5, dark))
    gw, gh, gt = b["glass"]
    gx = b["glass_x"]
    obs.append(box("module", gx - gw / 2, gx + gw / 2, -gh / 2, gh / 2, zf, zf + gt - 0.6, frame))
    obs.append(box("glass", gx - gw / 2, gx + gw / 2, -gh / 2, gh / 2, zf + gt - 0.6, zf + gt, glass))
    sw, sh = b["screen"]
    mat, strength = screen_material(spec["screen"], spec.get("lit", True))
    scr = plane_uv("screen", sw, sh, mat, z=zf + gt + 0.02)
    turn = Matrix.Rotation(math.pi, 4, "Z") if spec.get("flipped") else Matrix.Identity(4)
    scr["local"] = [list(r) for r in (Matrix.Translation((b["screen_x"], 0, 0)) @ turn)]
    obs.append(scr)
    for name, x0, x1, y0, y1, hgt in b["back"]:
        mat_ = {"usb-c": steel, "microsd": steel, "esp32-module": shell, "boot-rst": dark, "between": dark}.get(name, white)
        obs.append(box(name, x0, x1, y0, y1, zb - hgt, zb, mat_))
    led = b.get("led", [33.2, 12.6])
    if b.get("led_front", True):                    # on the 2.8" board the LED is on the back, among the `back` parts
        obs.append(box("led", led[0] - 0.8, led[0] + 0.8, led[1] - 0.8, led[1] + 0.8, zf, zf + 1.0, white))
    return obs, strength


# ---- Sets -----------------------------------------------------------------------

def floor_material(spec):
    kind = spec.get("type", "gloss")
    m, g = new_material("floor-" + kind)
    tc = g.node("ShaderNodeTexCoord")
    pos = tc.outputs["Object"]                      # metres
    colour = spec.get("colour", (0.012, 0.014, 0.018))
    rough = spec.get("rough", 0.16)
    if kind == "gloss":
        # Dark polished stone or acrylic: wiped, never perfectly clean.
        n1, _ = g.noise(pos, 9.0, 4.0, 0.6)
        n2, _ = g.noise(pos, 180.0, 2.0, 0.5)
        r = g.math("ADD", rough, g.math("ADD", g.math("MULTIPLY", n1, 0.14), g.math("MULTIPLY", n2, 0.03)))
        bump = g.node("ShaderNodeBump")
        bump.inputs["Distance"].default_value = 0.00002
        g.link(n2, bump.inputs["Height"])
        b = g.principled(**{"Base Color": tuple(colour), "Roughness": r, "Normal": bump.outputs["Normal"],
                            "Specular IOR Level": 0.6, "Coat Weight": spec.get("coat", 0.0), "Coat Roughness": 0.03})
    elif kind == "mat":
        # A desk mat: woven, soaks up light.
        n1, _ = g.noise(pos, 2600.0, 2.0, 0.6)
        n2, _ = g.noise(pos, 14.0, 3.0, 0.6)
        bump = g.node("ShaderNodeBump")
        bump.inputs["Distance"].default_value = 0.00012
        g.link(n1, bump.inputs["Height"])
        r = g.math("ADD", rough, g.math("MULTIPLY", n2, 0.12))
        b = g.principled(**{"Base Color": tuple(colour), "Roughness": r, "Normal": bump.outputs["Normal"],
                            "Sheen Weight": 0.25, "Sheen Roughness": 0.4, "Specular IOR Level": 0.3})
    elif kind == "wood":
        # Oiled wood: long grain along X, darker pores.
        st = g.node("ShaderNodeMapping")
        st.inputs["Scale"].default_value = (1.2, 22.0, 22.0)
        g.link(pos, st.inputs["Vector"])
        n1, _ = g.noise(st.outputs["Vector"], 4.0, 6.0, 0.62)
        n2, _ = g.noise(st.outputs["Vector"], 60.0, 3.0, 0.6)
        rings = g.math("FRACT", g.math("MULTIPLY", n1, 9.0))
        f = g.math("ADD", g.math("MULTIPLY", rings, 0.55), g.math("MULTIPLY", n2, 0.45))
        dark = tuple(c * 0.38 for c in colour) + (1.0,)
        col = g.mix(f, dark, tuple(colour) + (1.0,))
        bump = g.node("ShaderNodeBump")
        bump.inputs["Distance"].default_value = 0.00006
        g.link(n2, bump.inputs["Height"])
        r = g.math("ADD", rough, g.math("MULTIPLY", f, 0.18))
        b = g.principled(**{"Base Color": col, "Roughness": r, "Normal": bump.outputs["Normal"],
                            "Coat Weight": spec.get("coat", 0.15), "Coat Roughness": 0.25})
    elif kind == "plate":
        # A textured steel build plate.
        n1, _ = g.noise(pos, 3200.0, 3.0, 0.7)
        n2, _ = g.noise(pos, 30.0, 2.0, 0.5)
        bump = g.node("ShaderNodeBump")
        bump.inputs["Distance"].default_value = 0.00009
        g.link(n1, bump.inputs["Height"])
        r = g.math("ADD", rough, g.math("MULTIPLY", n2, 0.08))
        b = g.principled(**{"Base Color": tuple(colour), "Roughness": r, "Metallic": 0.85, "Normal": bump.outputs["Normal"]})
    else:                                           # "paper": a matte sweep
        n2, _ = g.noise(pos, 900.0, 2.0, 0.5)
        bump = g.node("ShaderNodeBump")
        bump.inputs["Distance"].default_value = 0.00003
        g.link(n2, bump.inputs["Height"])
        b = g.principled(**{"Base Color": tuple(colour), "Roughness": max(rough, 0.6), "Normal": bump.outputs["Normal"]})
    g.out(b.outputs["BSDF"])
    return m


def emission_material(name, colour, strength, image=None, blur=None):
    m, g = new_material(name)
    e = g.node("ShaderNodeEmission")
    e.inputs["Strength"].default_value = strength
    if image:
        tex = g.node("ShaderNodeTexImage", extension="EXTEND")
        tex.image = bpy.data.images.load(str(image))
        mul = g.node("ShaderNodeVectorMath", operation="MULTIPLY")
        g.link(tex.outputs["Color"], mul.inputs[0])
        mul.inputs[1].default_value = colour
        g.link(mul.outputs["Vector"], e.inputs["Color"])
    else:
        e.inputs["Color"].default_value = (*colour, 1.0)
    # Seen by the camera and by glossy reflections; kept out of diffuse light
    # so a bright backdrop does not wash the product.
    g.out(e.outputs["Emission"])
    return m


def look_at(ob, loc, target, roll=0.0):
    ob.location = loc
    q = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y")
    ob.rotation_euler = q.to_euler()


def polar(target, dist, az, el):
    a, e = math.radians(az), math.radians(el)
    return Vector(target) + dist * Vector((math.sin(a) * math.cos(e), math.cos(a) * math.cos(e), math.sin(e)))


def build_set(spec, target_mm, cam_loc_mm):
    scene = bpy.context.scene
    t = Vector(target_mm)
    floor = spec.get("floor")
    if floor:
        me = bpy.data.meshes.new("floor")
        s = floor.get("size", 6000.0) * MM
        z = floor.get("z", 0.0) * MM
        me.from_pydata([(-s, -s, z), (s, -s, z), (s, s, z), (-s, s, z)], [], [(0, 1, 2, 3)])
        me.materials.append(floor_material(floor))
        ob = bpy.data.objects.new("floor", me)
        scene.collection.objects.link(ob)
        if floor.get("turn"):
            ob.rotation_euler = (0, 0, math.radians(floor["turn"]))
    for i, L in enumerate(spec.get("lights", [])):
        data = bpy.data.lights.new(f"light{i}", "AREA")
        data.shape = "RECTANGLE" if "size_y" in L else "DISK" if L.get("disk") else "SQUARE"
        data.size = L["size"] * MM
        if "size_y" in L:
            data.size_y = L["size_y"] * MM
        data.energy = L["power"]
        data.color = L.get("colour", (1, 1, 1))
        if "spread" in L:
            data.spread = math.radians(L["spread"])
        ob = bpy.data.objects.new(f"light{i}", data)
        scene.collection.objects.link(ob)
        loc = polar(t, L["dist"], L["az"], L["el"]) if "az" in L else t + Vector(L["at"])
        aim = t + Vector(L.get("aim", (0, 0, 0)))
        look_at(ob, loc * MM, aim * MM)
        if L.get("hide_glossy"):
            ob.visible_glossy = False
        if L.get("hide_camera", True):
            ob.visible_camera = False
    # Small lamps far behind the product: they turn into soft discs out of focus.
    for i, pr in enumerate(spec.get("practicals", [])):
        mat = emission_material(f"lamp{i}", pr["colour"], pr["strength"])
        if pr.get("strip"):
            w, h = pr["strip"]
            ob = box(f"lamp{i}", -w / 2, w / 2, -1, 1, -h / 2, h / 2, mat)
        else:
            ob = cylinder(f"lamp{i}", 0, 0, -1, 1, pr.get("r", 6.0), mat, segs=24)
            ob.rotation_euler = (math.radians(90), 0, 0)
        loc = t + Vector(pr["at"])
        ob.matrix_world = Matrix.Translation(loc * MM) @ ob.rotation_euler.to_matrix().to_4x4() @ Matrix.Diagonal((MM, MM, MM, 1))
        ob.visible_diffuse = False
        ob.visible_shadow = False
    bd = spec.get("backdrop")
    if bd:
        # A painted plate standing behind the product, square to the camera's heading.
        cam = Vector(cam_loc_mm)
        heading = (t - cam)
        heading.z = 0
        heading.normalize()
        centre = t + heading * bd.get("dist", 900.0)
        w = bd.get("width", 2600.0)
        h = w * bd.get("aspect", 1024 / 1536)
        mat = emission_material("backdrop", bd.get("tint", (1, 1, 1)), bd.get("strength", 1.0), image=P(bd["image"]))
        ob = plane_uv("backdrop", w, h, mat)
        right = heading.cross(Vector((0, 0, 1))).normalized()
        up = Vector((0, 0, 1))
        m = Matrix((right, up, -heading)).transposed().to_4x4()
        m.translation = (centre + Vector((0, 0, bd.get("lift", -40.0) + h / 2)) + right * bd.get("shift", 0.0)) * MM
        ob.matrix_world = m @ Matrix.Diagonal((MM, MM, MM, 1))
        ob.visible_diffuse = bd.get("lights_scene", False)
        ob.visible_shadow = False
    world = bpy.data.worlds.new("world")
    try:
        world.use_nodes = True
    except Exception:
        pass
    nt = world.node_tree
    nt.nodes.clear()
    bg = nt.nodes.new("ShaderNodeBackground")
    out = nt.nodes.new("ShaderNodeOutputWorld")
    w = spec.get("world", {"colour": (0.010, 0.012, 0.016), "strength": 1.0})
    if w.get("gradient"):
        # A soft sky: one colour overhead, another at the horizon.
        tc = nt.nodes.new("ShaderNodeTexCoord")
        sep = nt.nodes.new("ShaderNodeSeparateXYZ")
        ramp = nt.nodes.new("ShaderNodeMix")
        ramp.data_type = "RGBA"
        mr = nt.nodes.new("ShaderNodeMapRange")
        mr.inputs["From Min"].default_value = -0.1
        mr.inputs["From Max"].default_value = 0.7
        nt.links.new(tc.outputs["Generated"], sep.inputs[0])
        nt.links.new(sep.outputs["Z"], mr.inputs["Value"])
        nt.links.new(mr.outputs["Result"], ramp.inputs["Factor"])
        ramp.inputs["A"].default_value = (*w["gradient"][0], 1)
        ramp.inputs["B"].default_value = (*w["gradient"][1], 1)
        nt.links.new(ramp.outputs["Result"], bg.inputs["Color"])
    else:
        bg.inputs["Color"].default_value = (*w["colour"], 1.0)
    bg.inputs["Strength"].default_value = w.get("strength", 1.0)
    nt.links.new(bg.outputs["Background"], out.inputs["Surface"])
    scene.world = world


# ---- Props for the desk pictures: plain things of known size ---------------------

def prop_keyboard(spec):
    """A 60 percent keyboard without legends: 19.05 mm key pitch, which is
    what gives the picture its scale."""
    obs = []
    case = simple("kb-case", spec.get("case", (0.02, 0.022, 0.026)), 0.45, metal=0.6, bevel=1.2)
    cap = simple("kb-cap", spec.get("caps", (0.05, 0.055, 0.06)), 0.55, bevel=1.0)
    accent = simple("kb-accent", spec.get("accent", (0.0, 0.45, 0.6)), 0.5, bevel=1.0)
    u = 19.05
    rows = [[1] * 14, [1.5] + [1] * 12 + [1.5], [1.75] + [1] * 11 + [2.25], [2.25] + [1] * 10 + [2.75], [1.25, 1.25, 1.25, 6.25, 1.25, 1.25, 1.25, 1.25]]
    w = 15 * u
    obs.append(box("kb-case", -w / 2 - 6, w / 2 + 6, -5 * u / 2 - 6, 5 * u / 2 + 6, 0, 14, case))
    for r, row in enumerate(rows):
        x = -w / 2
        y = 5 * u / 2 - (r + 0.5) * u
        if r == 0:
            row = row + [1]                                  # a 15 u top row keeps the block square
        for i, k in enumerate(row):
            kw = k * u
            m = accent if (r, i) in ((0, 0), (2, len(row) - 1)) else cap
            cx = x + kw / 2
            # A cap narrows towards its top.
            me = bpy.data.meshes.new("cap")
            a, b_, top = kw / 2 - 0.5, u / 2 - 0.5, 3.0
            v = [(cx - a, y - b_, 14), (cx + a, y - b_, 14), (cx + a, y + b_, 14), (cx - a, y + b_, 14),
                 (cx - a + top, y - b_ + top * 0.6, 23), (cx + a - top, y - b_ + top * 0.6, 23),
                 (cx + a - top, y + b_ - top, 23.6), (cx - a + top, y + b_ - top, 23.6)]
            f = [(0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7), (4, 5, 6, 7)]
            me.from_pydata(v, [], f)
            me.materials.append(m)
            ob = bpy.data.objects.new("cap", me)
            bpy.context.scene.collection.objects.link(ob)
            obs.append(ob)
            x += kw
    return obs


def prop_mug(spec):
    """A plain mug, 82 mm across and 95 mm tall."""
    mat = simple("mug", spec.get("colour", (0.03, 0.032, 0.036)), 0.3, coat=0.3)
    bpy.ops.mesh.primitive_cylinder_add(vertices=64, radius=41, depth=95, location=(0, 0, 47.5))
    ob = bpy.context.object
    ob.data.materials.append(mat)
    for p in ob.data.polygons:
        p.use_smooth = len(p.vertices) == 4
    inner = simple("coffee", (0.02, 0.012, 0.008), 0.08)
    top = cylinder("coffee", 0, 0, 86, 95.2, 37.5, inner, segs=64)
    bpy.ops.mesh.primitive_torus_add(major_radius=26, minor_radius=6, location=(46, 0, 48), rotation=(math.radians(90), 0, 0))
    handle = bpy.context.object
    handle.data.materials.append(mat)
    for p in handle.data.polygons:
        p.use_smooth = True
    return [ob, top, handle]


def prop_slab(spec):
    """A plain block: a notebook, a monitor's foot, a shelf."""
    x, y, z = spec["size"]
    mat = simple("slab", spec.get("colour", (0.03, 0.03, 0.035)), spec.get("rough", 0.5), metal=spec.get("metal", 0.0), bevel=spec.get("bevel", 1.0))
    return [box("slab", -x / 2, x / 2, -y / 2, y / 2, 0, z, mat)]


def prop_monitor(spec):
    """A monitor seen from far behind the product, out of focus: a dark
    slab with a lit picture."""
    w, h = spec.get("size", (600.0, 340.0))
    mat = emission_material("monitor", spec.get("tint", (1, 1, 1)), spec.get("strength", 2.0), image=P(spec["image"]))
    scr = plane_uv("monitor", w, h, mat)
    back = simple("monitor-body", (0.01, 0.01, 0.012), 0.4)
    body = box("monitor-body", -w / 2 - 8, w / 2 + 8, -8, -1, -h / 2 - 8, h / 2 + 8, back)
    grp = bpy.data.objects.new("monitor-grp", None)
    bpy.context.scene.collection.objects.link(grp)
    # Keep both in one frame: the plane stands up, the body is behind it.
    # Stand it up facing the viewer (+Y), the picture the right way round.
    scr.data.transform(Matrix.Rotation(math.pi, 4, "Z") @ Matrix.Rotation(math.radians(90), 4, "X"))
    for ob in (scr, body):
        ob.data.transform(Matrix.Translation((0, 0, spec.get("lift", 120.0) + h / 2)))
    scr.visible_shadow = False
    return [scr, body]


def prop_cable(spec):
    """A USB-C cable: plug, strain relief and a cable through given points (mm, scene frame)."""
    pts = spec["points"]
    cu = bpy.data.curves.new("cable", "CURVE")
    cu.dimensions = "3D"
    sp = cu.splines.new("NURBS")
    sp.points.add(len(pts) - 1)
    for p, co in zip(sp.points, pts):
        p.co = (co[0], co[1], co[2], 1.0)
    sp.use_endpoint_u = True
    sp.order_u = 4
    cu.bevel_depth = spec.get("r", 1.7)
    cu.bevel_resolution = 6
    cu.resolution_u = 24
    cu.materials.append(simple("cable", spec.get("colour", (0.015, 0.015, 0.018)), 0.55))
    ob = bpy.data.objects.new("cable", cu)
    bpy.context.scene.collection.objects.link(ob)
    return [ob]


def prop_plate(spec):
    """A textured steel build plate, with the grain of the coating."""
    s_ = spec["size"]
    m = floor_material({"type": "plate", "colour": tuple(spec.get("colour", (0.055, 0.050, 0.040))), "rough": 0.52})
    ob = box("plate", -s_ / 2, s_ / 2, -s_ / 2, s_ / 2, -2.0, 0.0, m)
    return [ob]


PROPS = {"plate": prop_plate, "keyboard": prop_keyboard, "mug": prop_mug, "slab": prop_slab, "monitor": prop_monitor, "cable": prop_cable}


# ---- Camera, render ----------------------------------------------------------------

def gpu():
    prefs = bpy.context.preferences.addons["cycles"].preferences
    try:
        prefs.compute_device_type = "HIP"
        prefs.get_devices()
        found = False
        for d in prefs.devices:
            d.use = d.type == "HIP" and "RX" in d.name
            found = found or d.use
        bpy.context.scene.cycles.device = "GPU" if found else "CPU"
        print("device:", [d.name for d in prefs.devices if d.use] or "CPU")
    except Exception as e:                                   # a machine without HIP still renders
        print("no HIP device:", e)
        bpy.context.scene.cycles.device = "CPU"


def setup_compositor(scene, spec):
    """Bloom on the scene-linear picture, so the lit screen and the light
    bar glow the way a lens makes them glow."""
    if not spec or not spec.get("strength"):
        return
    try:
        tree = bpy.data.node_groups.new("comp", "CompositorNodeTree")
        scene.compositing_node_group = tree
        tree.interface.new_socket("Image", in_out="OUTPUT", socket_type="NodeSocketColor")
        rl = tree.nodes.new("CompositorNodeRLayers")
        glare = tree.nodes.new("CompositorNodeGlare")
        out = tree.nodes.new("NodeGroupOutput")
        for key, value in (("Type", "Bloom"), ("Quality", "High"), ("Threshold", spec.get("threshold", 1.0)),
                           ("Smoothness", 0.3), ("Strength", spec["strength"]), ("Saturation", 1.0),
                           ("Size", spec.get("size", 0.45))):
            if key in glare.inputs:
                try:
                    glare.inputs[key].default_value = value
                except Exception as e:
                    print("glare input", key, e)
        tree.links.new(rl.outputs["Image"], glare.inputs["Image"])
        tree.links.new(glare.outputs["Image"], out.inputs[0])
        scene.render.use_compositing = True
        scene.render.compositor_device = "GPU"
    except Exception as e:
        print("compositor not set up:", e)


def render_settings(shot):
    scene = bpy.context.scene
    r = scene.render
    r.engine = "CYCLES"
    gpu()
    c = scene.cycles
    w, h = shot["size"]
    r.resolution_x, r.resolution_y = int(w * PREVIEW), int(h * PREVIEW)
    r.resolution_percentage = 100
    c.samples = max(16, int(shot.get("samples", 256) * (PREVIEW ** 1.5 if PREVIEW < 1 else 1)))
    c.use_adaptive_sampling = True
    c.adaptive_threshold = shot.get("noise", 0.015)
    c.use_denoising = True
    try:
        c.denoiser = "OPENIMAGEDENOISE"
        c.denoising_use_gpu = True
    except Exception:
        pass
    c.max_bounces = 10
    c.transmission_bounces = 8
    c.glossy_bounces = 6
    c.caustics_reflective = False
    c.caustics_refractive = False
    c.sample_clamp_indirect = 8.0
    c.filter_width = 1.5
    r.film_transparent = bool(shot.get("transparent"))
    vs = scene.view_settings
    vs.view_transform = "AgX"
    try:
        vs.look = shot.get("look", "AgX - High Contrast")
    except Exception:
        try:
            vs.look = "Medium High Contrast"
        except Exception as e:
            print("look:", e)
    vs.exposure = shot.get("exposure", 0.0)
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA" if shot.get("transparent") else "RGB"
    r.image_settings.color_depth = "8"
    r.image_settings.compression = 30
    r.use_stamp = False
    setup_compositor(scene, shot.get("bloom", {"strength": 0.25}))


def add_camera(cam):
    scene = bpy.context.scene
    data = bpy.data.cameras.new("cam")
    ob = bpy.data.objects.new("cam", data)
    scene.collection.objects.link(ob)
    target = Vector(cam["target"])
    loc = polar(target, cam["distance"], cam["azimuth"], cam["elevation"])
    look_at(ob, loc * MM, target * MM)
    data.lens = cam.get("lens", 85)
    data.sensor_width = 36
    data.clip_start = 0.005
    data.clip_end = 100
    if cam.get("shift"):
        data.shift_x, data.shift_y = cam["shift"]
    if cam.get("fstop"):
        data.dof.use_dof = True
        focus = Vector(cam.get("focus", cam["target"]))
        data.dof.focus_distance = ((focus - loc).length) * MM
        data.dof.aperture_fstop = cam["fstop"]
        data.dof.aperture_blades = 9
    scene.camera = ob
    return ob, loc


def project(cam, point_mm, size):
    from bpy_extras.object_utils import world_to_camera_view
    v = world_to_camera_view(bpy.context.scene, cam, Vector(point_mm) * MM)
    return [v.x * size[0], (1 - v.y) * size[1], v.z]


def visible_points(cam, parts, size, nx=160):
    """For each named part, the middle of the largest patch of it the camera
    sees, in pixels: where a callout's hairline can end without pointing at
    something that hides it. Rays through a coarse grid, then the cell
    furthest from anything else."""
    scene = bpy.context.scene
    dg = bpy.context.evaluated_depsgraph_get()
    tr, br, bl, tl = [cam.matrix_world @ v for v in cam.data.view_frame(scene=scene)]
    o = cam.matrix_world.translation
    ny = max(2, round(nx * size[1] / size[0]))
    grid = []
    for j in range(ny):
        v = (j + 0.5) / ny
        row = []
        for i in range(nx):
            u = (i + 0.5) / nx
            p = tl.lerp(tr, u).lerp(bl.lerp(br, u), v)
            hit, _, _, _, ob, _ = scene.ray_cast(dg, o, (p - o).normalized())
            row.append(ob.get("part") if hit and ob is not None else None)
        grid.append(row)
    out = {}
    big = nx + ny
    for part in parts:
        d = [[big if grid[j][i] == part else 0 for i in range(nx)] for j in range(ny)]
        for j in range(ny):                                  # the frame's edge counts as "something else"
            for i in range(nx):
                if d[j][i]:
                    d[j][i] = min(d[j][i], i + 1, j + 1, nx - i, ny - j)
        for j in range(ny):
            for i in range(nx):
                if d[j][i]:
                    a = d[j - 1][i] if j else 0
                    b = d[j][i - 1] if i else 0
                    d[j][i] = min(d[j][i], a + 1, b + 1)
        best, at = 0, None
        for j in range(ny - 1, -1, -1):
            for i in range(nx - 1, -1, -1):
                if d[j][i]:
                    a = d[j + 1][i] if j < ny - 1 else 0
                    b = d[j][i + 1] if i < nx - 1 else 0
                    d[j][i] = min(d[j][i], a + 1, b + 1)
                    if d[j][i] > best:
                        best, at = d[j][i], (i, j)
        if at:
            out[part] = [(at[0] + 0.5) / nx * size[0], (at[1] + 0.5) / ny * size[1], best / nx]
    return out


def build_shot(shot):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    _MATS.clear()
    _MESHES.clear()
    scene = bpy.context.scene
    render_settings(shot)
    anim = shot.get("anim")
    frames = anim["frames"] if anim else 1
    scene.frame_start, scene.frame_end = 1, frames
    scene.render.fps = anim.get("fps", 24) if anim else 24
    scene.frame_set(1)

    cam, cam_loc = add_camera(shot["camera"])
    build_set(shot["set"], shot["camera"]["target"], cam_loc)

    pivot = None
    if anim and anim.get("turntable"):
        pivot = bpy.data.objects.new("turntable", None)
        scene.collection.objects.link(pivot)
        c = anim.get("pivot", shot["camera"]["target"])
        pivot.location = (c[0] * MM, c[1] * MM, 0)
        bpy.context.view_layer.update()

    palette = shot["palette"]
    animated = []                                            # (object, base 4x4 mm, keys)
    for item in shot["objects"]:
        ob = load_stl(P(item["stl"]))
        colour = item["colour"]
        axis = item.get("axis", (0, 0, 1))
        if colour == "clear":
            led = item.get("led", (33.2, 12.6, -6.0))
            mat, sock = clear_plastic(tuple(item.get("glow", (0.1, 0.8, 1.0))), item.get("lit", True), led, axis)
            ob["emit"] = 1
            if item.get("lit_keys"):
                for f, on in item["lit_keys"]:
                    sock.default_value = BAR * on
                    sock.keyframe_insert("default_value", frame=f)
        else:
            pal = palette[colour]
            mat = plastic(tuple(pal["rgb"]), pal["rough"], axis, amount=shot.get("layers", 1.0))
        ob.data = ob.data.copy() if ob.data.materials else ob.data
        ob.data.materials.clear()
        ob.data.materials.append(mat)
        place(ob, item["at"], pivot)
        if item.get("part"):
            ob["part"] = item["part"]
        if item.get("keys"):
            animated.append((ob, item["at"], item["keys"]))
        if item.get("shadow_only"):
            ob.visible_camera = False

    for bi, bspec in enumerate(shot.get("boards", [])):
        obs, strength = build_board(bspec, shot["board"])
        for ob in obs:
            ob["part"] = f"board-{bi}"
            local = Matrix(ob["local"]) if "local" in ob else Matrix.Identity(4)
            place(ob, Matrix(bspec["at"]) @ local, pivot)
            if bspec.get("keys"):
                animated.append((ob, [list(r) for r in (Matrix(bspec["at"]) @ local)], bspec["keys"], local))
        base = bspec.get("strength", 1.0)
        strength.default_value = base if bspec.get("lit", True) else 0.0
        if bspec.get("lit_keys"):
            for f, on in bspec["lit_keys"]:
                strength.default_value = base * on
                strength.keyframe_insert("default_value", frame=f)

    for pr in shot.get("props", []):
        obs = PROPS[pr["type"]](pr)
        m = Matrix.Translation(Vector(pr.get("at", (0, 0, 0)))) @ Matrix.Rotation(math.radians(pr.get("turn", 0)), 4, "Z")
        for ob in obs:
            if pr["type"] == "cable":
                ob.matrix_world = Matrix.Diagonal((MM, MM, MM, 1))
            else:
                place(ob, m)

    # Movement: offsets in the item's own frame, at given frames.
    for entry in animated:
        ob, base, keys = entry[0], Matrix(entry[1]), entry[2]
        for f, off in keys:
            if len(entry) == 4:                              # a board object: its base already holds its local part
                m = Matrix(entry[1])
                m = Matrix(m) @ entry[3].inverted() @ Matrix.Translation(off) @ entry[3]
            else:
                m = base @ Matrix.Translation(off)
            mm = m.copy()
            mm.translation *= MM
            world = mm @ Matrix.Diagonal((MM, MM, MM, 1))
            ob.matrix_world = world
            ob.keyframe_insert("location", frame=f)
            ob.keyframe_insert("rotation_euler", frame=f)
    if pivot is not None:
        pivot.rotation_euler = (0, 0, math.radians(anim.get("start", 0)))
        pivot.keyframe_insert("rotation_euler", frame=1)
        pivot.rotation_euler = (0, 0, math.radians(anim.get("start", 0)) + math.radians(anim.get("turn", 360)))
        pivot.keyframe_insert("rotation_euler", frame=frames + 1)
        make_linear(pivot)
    if anim and anim.get("camera_keys"):
        for f, c in anim["camera_keys"]:
            target = Vector(c["target"])
            loc = polar(target, c["distance"], c["azimuth"], c["elevation"])
            look_at(cam, loc * MM, target * MM)
            cam.keyframe_insert("location", frame=f)
            cam.keyframe_insert("rotation_euler", frame=f)
            if cam.data.dof.use_dof:
                cam.data.dof.focus_distance = (Vector(c.get("focus", c["target"])) - loc).length * MM
                cam.data.dof.keyframe_insert("focus_distance", frame=f)
    scene.frame_set(1)
    return cam


def make_linear(ob):
    try:
        act = ob.animation_data.action
        curves = []
        if hasattr(act, "fcurves") and len(getattr(act, "fcurves", [])):
            curves = list(act.fcurves)
        else:                                                # layered actions (Blender 4.4 and later)
            for layer in act.layers:
                for strip in layer.strips:
                    for bag in strip.channelbags:
                        curves += list(bag.fcurves)
        for fc in curves:
            for kp in fc.keyframe_points:
                kp.interpolation = "LINEAR"
    except Exception as e:
        print("linear:", e)


def run():
    for shot in JOB["shots"]:
        name = shot["name"]
        if ONLY and name not in ONLY:
            continue
        out = P(shot["out"])
        if PREVIEW < 1:                                      # previews never overwrite finished pictures
            out = P(shot["out"].replace("/stills/", "/preview/").replace("/frames/", "/preview-frames/"))
        anim = shot.get("anim")
        scene = None
        t0 = time.time()
        want = shot.get("stamp", "")
        mark = (out / "stamp.txt") if anim else out.with_suffix(".stamp")
        fresh = mark.exists() and mark.read_text().strip() == want
        if anim:
            out.mkdir(parents=True, exist_ok=True)
            if PREVIEW >= 1 and not fresh:                   # what the frames were made from has changed
                for old in out.glob("*.png"):
                    old.unlink()
                mark.write_text(want)
            todo = [f for f in range(1, anim["frames"] + 1) if FORCE or not (out / f"{f:04d}.png").exists()]
            if PREVIEW < 1 and anim.get("preview_frames"):
                todo = [f for f in anim["preview_frames"]]
            if not todo:
                print(f"[{name}] all frames present")
                continue
            build_shot(shot)
            scene = bpy.context.scene
            scene.render.use_persistent_data = True
            for f in todo:
                scene.frame_set(f)
                scene.render.filepath = str(out / f"{f:04d}.png")
                bpy.ops.render.render(write_still=True)
                print(f"[{name}] frame {f}/{anim['frames']} {time.time() - t0:.0f}s", flush=True)
        else:
            if out.exists() and fresh and not FORCE and PREVIEW >= 1:
                print(f"[{name}] present")
                continue
            cam = build_shot(shot)
            scene = bpy.context.scene
            out.parent.mkdir(parents=True, exist_ok=True)
            scene.render.filepath = str(out)
            bpy.ops.render.render(write_still=True)
            size = (scene.render.resolution_x / PREVIEW, scene.render.resolution_y / PREVIEW)
            if shot.get("anchors"):
                an = shot["anchors"]
                pts = {k: project(cam, v, size) for k, v in an.items() if not isinstance(v, dict)}
                seen = [v["part"] for v in an.values() if isinstance(v, dict)]
                if seen:
                    vis = visible_points(cam, seen, size)
                    for k, v in an.items():
                        if isinstance(v, dict) and v["part"] in vis:
                            pts[k] = vis[v["part"]]
                out.with_suffix(".json").write_text(json.dumps(pts, indent=1))
            if PREVIEW >= 1:
                mark.write_text(want)
            print(f"[{name}] done in {time.time() - t0:.0f}s", flush=True)


run()
