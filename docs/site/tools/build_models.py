#!/usr/bin/env python3
"""The cases as web models: assembled print files -> one GLB per case.

    uv run --with numpy --with pillow python docs/site/tools/build_models.py SCENES_DIR OUT_DIR [case ...]

SCENES_DIR is what `hardware/cases/build.py --no-write --scenes SCENES_DIR`
writes: per case the assembled STLs (one per part and colour) and scene.json.
Nothing is modelled here: the meshes are the print files' own solids, placed
as the scene's "hero" view places them. The board (PCB, display, the picture
on it, the parts on its back) is built from the same numbers the case scripts
use, the way hardware/cases/common/render.py builds it for the renders.

Per case this writes OUT_DIR/<case>.glb, OUT_DIR/<case>-shadow.png (what the
case hides of the desk, seen from above, for the contact shadow) and
OUT_DIR/<case>.json (sizes and the camera of the hero view).

The GLB: a root node that turns the scene (millimetres, Z up, viewer on +Y)
into glTF's (metres, Y up, viewer on +Z); under it one node per part with the
part's place, `extras.explode` (how far it moves in the exploded view, in its
own axes, mm) and one mesh per filament colour. Materials are named after the
filament colours of `glance_case.PALETTE`; `lightbar` is the clear bar,
`screen` the picture (a quad with UVs; the page draws on it).
"""
from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

CREASE_DEG = 32.0          # faces that meet flatter than this are shaded as one curved surface
VIEW = "hero"

# Looks of what is not a filament, as in hardware/cases/common/render.py (linear RGB, roughness, metal).
EXTRA = {
    "pcb": ((0.75, 0.52, 0.03), 0.4, 0.0),
    "glass": ((0.004, 0.004, 0.005), 0.08, 0.0),
    "metal": ((0.62, 0.62, 0.6), 0.3, 1.0),
    "socket": ((0.82, 0.82, 0.8), 0.5, 0.0),
    "chip": ((0.02, 0.02, 0.02), 0.5, 0.0),
}
# as render.py's BACK_LOOK: the parts on the board's back, and the few beside the glass on its front
BACK_LOOK = {"usb-c": "metal", "micro-usb": "metal", "microsd": "metal", "esp32-module": "metal", "boot-rst": "chip",
             "between": "chip", "rgb-led": "socket", "light-sensor": "chip", "usb-tabs": "metal"}


def read_stl(path: Path) -> np.ndarray:
    """Triangles of a binary STL as (n, 3, 3) float64."""
    data = path.read_bytes()
    n = struct.unpack_from("<I", data, 80)[0]
    if len(data) != 84 + 50 * n:
        raise SystemExit(f"{path}: not a binary STL")
    rec = np.frombuffer(data, dtype=np.dtype([("n", "<f4", 3), ("v", "<f4", (3, 3)), ("a", "<u2")]), count=n, offset=84)
    return rec["v"].astype(np.float64)


def shade(tris: np.ndarray, crease_deg: float = CREASE_DEG):
    """Indexed vertices with normals: flat across edges sharper than the crease
    angle, smooth across the rest (fillets and cylinders are many flat strips in
    an STL). Returns positions (m, 3), normals (m, 3), indices (k, 3)."""
    keys = np.round(tris.reshape(-1, 3) * 2000).astype(np.int64)          # weld at 0.5 micron
    uniq, inv = np.unique(keys, axis=0, return_inverse=True)
    inv = inv.reshape(-1, 3)
    e1, e2 = tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0]
    fn = np.cross(e1, e2)
    area = np.linalg.norm(fn, axis=1)
    keep = area > 1e-9
    tris, inv, fn, area = tris[keep], inv[keep], fn[keep], area[keep]
    fn = fn / area[:, None]
    # corner angles: the weight of a face at a vertex
    ang = np.zeros((len(tris), 3))
    for c in range(3):
        a = tris[:, (c + 1) % 3] - tris[:, c]
        b = tris[:, (c + 2) % 3] - tris[:, c]
        cosv = np.einsum("ij,ij->i", a, b) / np.maximum(np.linalg.norm(a, axis=1) * np.linalg.norm(b, axis=1), 1e-12)
        ang[:, c] = np.arccos(np.clip(cosv, -1, 1))
    # faces round each welded vertex
    order = np.argsort(inv.reshape(-1), kind="stable")
    flat_face = np.repeat(np.arange(len(tris)), 3)[order]
    flat_corner = np.tile(np.arange(3), len(tris))[order]
    flat_vert = inv.reshape(-1)[order]
    starts = np.searchsorted(flat_vert, np.arange(len(uniq)))
    ends = np.searchsorted(flat_vert, np.arange(len(uniq)), side="right")
    cos_crease = np.cos(np.radians(crease_deg))
    normals = np.zeros((len(tris), 3, 3))
    for v in range(len(uniq)):
        s, e = starts[v], ends[v]
        if s == e:
            continue
        faces, corners = flat_face[s:e], flat_corner[s:e]
        ns = fn[faces]
        w = ang[faces, corners]
        dots = ns @ ns.T
        mask = dots > cos_crease
        summed = (mask * w[None, :]) @ ns
        summed /= np.maximum(np.linalg.norm(summed, axis=1, keepdims=True), 1e-12)
        normals[faces, corners] = summed
    pos = tris.reshape(-1, 3)
    nor = normals.reshape(-1, 3)
    key = np.concatenate([np.round(pos * 2000), np.round(nor * 127)], axis=1).astype(np.int64)
    uniq2, first, inv2 = np.unique(key, axis=0, return_index=True, return_inverse=True)
    return pos[first].astype(np.float32), nor[first].astype(np.float32), inv2.reshape(-1, 3).astype(np.uint32)


def box(x0, x1, y0, y1, z0, z1):
    """An axis-aligned box as flat-shaded triangles."""
    p = np.array([[x0, y0, z0], [x1, y0, z0], [x1, y1, z0], [x0, y1, z0], [x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]], dtype=np.float64)
    quads = [(0, 3, 2, 1), (4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)]
    tris = []
    for a, b, c, d in quads:
        tris += [[p[a], p[b], p[c]], [p[a], p[c], p[d]]]
    return np.array(tris)


def outline(length, width, corner, notch=None, steps=6):
    """The PCB's outline, counter-clockwise: a rectangle with rounded corners and,
    on the 2.8" board, the notch under the module's aerial (x0, x1, y0, y1)."""
    hx, hy, r = length / 2, width / 2, max(0.0, corner)
    pts = []
    for cx, cy, a0 in ((hx - r, -hy + r, -90), (hx - r, hy - r, 0), (-hx + r, hy - r, 90), (-hx + r, -hy + r, 180)):
        for k in range(steps + 1):
            a = np.radians(a0 + 90 * k / steps)
            pts.append((cx + r * np.cos(a), cy + r * np.sin(a)) if r else (np.sign(cx) * hx, np.sign(cy) * hy))
            if not r:
                break
        if notch and cx > 0 and cy < 0:
            x0, _, y0, y1 = notch                                     # cut in from the +x edge
            pts += [(hx, y0), (x0, y0), (x0, y1), (hx, y1)]
    return np.array(pts)


def extrude(poly, z0, z1):
    """A flat polygon (counter-clockwise, simple) as a slab: ear-clipped caps and walls."""
    n = len(poly)
    idx, caps = list(range(n)), []
    cross = lambda o, a, b: (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    guard = 0
    while len(idx) > 3 and guard < 10000:
        guard += 1
        for k in range(len(idx)):
            i0, i1, i2 = idx[k - 1], idx[k], idx[(k + 1) % len(idx)]
            a, b, c = poly[i0], poly[i1], poly[i2]
            if cross(a, b, c) <= 1e-9:
                continue
            if any(cross(a, b, poly[j]) >= 0 and cross(b, c, poly[j]) >= 0 and cross(c, a, poly[j]) >= 0 for j in idx if j not in (i0, i1, i2)):
                continue
            caps.append((i0, i1, i2))
            idx.pop(k)
            break
    caps.append(tuple(idx))
    tris = []
    for i0, i1, i2 in caps:
        tris.append([[*poly[i0], z1], [*poly[i1], z1], [*poly[i2], z1]])
        tris.append([[*poly[i0], z0], [*poly[i2], z0], [*poly[i1], z0]])
    for i in range(n):
        a, b = poly[i], poly[(i + 1) % n]
        tris += [[[*a, z0], [*b, z0], [*b, z1]], [[*a, z0], [*b, z1], [*a, z1]]]
    return np.array(tris, dtype=np.float64)


class Glb:
    """Just enough of glTF 2.0 to write nodes, meshes and plain materials."""

    def __init__(self):
        self.bin = bytearray()
        self.views, self.accessors, self.meshes, self.materials, self.nodes = [], [], [], [], []
        self.material_index = {}

    def _view(self, data: bytes, target: int) -> int:
        while len(self.bin) % 4:
            self.bin.append(0)
        self.views.append({"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data), "target": target})
        self.bin += data
        return len(self.views) - 1

    def _accessor(self, array: np.ndarray, kind: str, target: int, bounds=False) -> int:
        comp = {np.dtype("float32"): 5126, np.dtype("uint32"): 5125, np.dtype("uint16"): 5123}[array.dtype]
        acc = {"bufferView": self._view(array.tobytes(), target), "componentType": comp, "count": int(array.size if kind == "SCALAR" else len(array)), "type": kind}
        if bounds:
            acc["min"], acc["max"] = array.min(axis=0).tolist(), array.max(axis=0).tolist()
        self.accessors.append(acc)
        return len(self.accessors) - 1

    def material(self, name, rgb, rough, metal=0.0, emissive=None):
        if name not in self.material_index:
            m = {"name": name, "pbrMetallicRoughness": {"baseColorFactor": [*map(float, rgb), 1.0], "roughnessFactor": float(rough), "metallicFactor": float(metal)}}
            if emissive:
                m["emissiveFactor"] = list(map(float, emissive))
            self.material_index[name] = len(self.materials)
            self.materials.append(m)
        return self.material_index[name]

    def mesh(self, name, pos, nor, idx, material, uv=None) -> int:
        attrs = {"POSITION": self._accessor(pos, "VEC3", 34962, bounds=True), "NORMAL": self._accessor(nor, "VEC3", 34962)}
        if uv is not None:
            attrs["TEXCOORD_0"] = self._accessor(uv.astype(np.float32), "VEC2", 34962)
        flat = idx.reshape(-1)
        flat = flat.astype(np.uint16) if len(pos) < 65535 else flat.astype(np.uint32)
        self.meshes.append({"name": name, "primitives": [{"attributes": attrs, "indices": self._accessor(flat, "SCALAR", 34963), "material": material}]})
        return len(self.meshes) - 1

    def node(self, name, matrix=None, mesh=None, children=None, extras=None) -> int:
        n = {"name": name}
        if matrix is not None:
            n["matrix"] = [float(matrix[r][c]) for c in range(4) for r in range(4)]      # column-major
        if mesh is not None:
            n["mesh"] = mesh
        if children:
            n["children"] = children
        if extras:
            n["extras"] = extras
        self.nodes.append(n)
        return len(self.nodes) - 1

    def write(self, path: Path, root: int, extras: dict):
        while len(self.bin) % 4:
            self.bin.append(0)
        doc = {
            "asset": {"version": "2.0", "generator": "glance docs/site/tools/build_models.py",
                      "copyright": "Glance printable cases, CC BY-NC 4.0, https://creativecommons.org/licenses/by-nc/4.0/"},
            "scene": 0, "scenes": [{"nodes": [root], "extras": extras}], "nodes": self.nodes, "meshes": self.meshes,
            "materials": self.materials, "accessors": self.accessors, "bufferViews": self.views, "buffers": [{"byteLength": len(self.bin)}],
        }
        text = json.dumps(doc, separators=(",", ":")).encode()
        text += b" " * (-len(text) % 4)
        total = 12 + 8 + len(text) + 8 + len(self.bin)
        path.write_bytes(struct.pack("<III", 0x46546C67, 2, total) + struct.pack("<II", len(text), 0x4E4F534A) + text + struct.pack("<II", len(self.bin), 0x004E4942) + bytes(self.bin))


def place(matrix, pts):
    m = np.array(matrix, dtype=np.float64)
    return pts @ m[:3, :3].T + m[:3, 3]


def shadow(world_tris: np.ndarray, path: Path, margin: float = 46.0, px_per_mm: float = 1.6):
    """What the case hides of the desk, from straight above: a wide soft part
    for everything, a tight dark part for what is within a centimetre of it."""
    xy = world_tris[:, :, :2]
    lo, hi = xy.reshape(-1, 2).min(axis=0) - margin, xy.reshape(-1, 2).max(axis=0) + margin
    size = np.ceil((hi - lo) * px_per_mm).astype(int)
    wide, tight = Image.new("L", tuple(size), 0), Image.new("L", tuple(size), 0)
    dw, dt = ImageDraw.Draw(wide), ImageDraw.Draw(tight)
    zmin = world_tris[:, :, 2].min(axis=1)
    for tri, z in zip(xy, zmin):
        pts = [((p[0] - lo[0]) * px_per_mm, (hi[1] - p[1]) * px_per_mm) for p in tri]
        dw.polygon(pts, fill=255)
        if z < 10.0:
            dt.polygon(pts, fill=255)
    wide = np.asarray(wide.filter(ImageFilter.GaussianBlur(15 * px_per_mm)), dtype=np.float32) / 255
    tight = np.asarray(tight.filter(ImageFilter.GaussianBlur(3.2 * px_per_mm)), dtype=np.float32) / 255
    both = np.clip(0.5 * wide + 0.62 * tight, 0, 1)
    Image.fromarray((both * 255).astype(np.uint8), "L").save(path, optimize=True)
    return {"min": lo.tolist(), "max": hi.tolist()}                       # scene mm: x, y


def build(folder: Path, out: Path):
    scene = json.loads((folder / "scene.json").read_text())
    name, view = scene["case"], scene["views"][VIEW]
    glb = Glb()
    for colour, look in scene["palette"].items():
        if colour != "clear":
            glb.material(colour, look["rgb"], look["rough"])
    for extra, (rgb, rough, metal) in EXTRA.items():
        glb.material(extra, rgb, rough, metal)
    glb.material("lightbar", scene["palette"]["clear"]["rgb"], scene["palette"]["clear"]["rough"], emissive=(1, 1, 1))
    glb.material("screen", (0, 0, 0), 0.3, emissive=(1, 1, 1))

    children, world, triangles, cache = [], [], 0, {}
    for i, item in enumerate(view["items"]):
        part = scene["parts"][item["part"]]
        kids = []
        for colour in part["colours"]:
            key = (item["part"], colour)
            if key not in cache:
                tris = read_stl(folder / f"{item['part']}.{colour}.stl")
                pos, nor, idx = shade(tris)
                mat = glb.material_index["lightbar" if colour == "clear" else colour]
                cache[key] = (glb.mesh(f"{item['part']}.{colour}", pos, nor, idx, mat), tris)
            mesh, tris = cache[key]
            kids.append(glb.node(f"{item['part']}.{colour}", mesh=mesh))
            world.append(place(item["at"], tris.reshape(-1, 3)).reshape(-1, 3, 3))
            triangles += len(tris)
        children.append(glb.node(item["part"], matrix=item["at"], children=kids, extras={"explode": part["explode"], "kind": "part"}))

    spec = scene["board"]
    length, width, thick = spec["pcb"]
    z_pcb = spec["z_pcb_front"]
    gw, gh, gt = spec["glass"]
    sw, sh = spec["screen"]
    for b, board in enumerate(view.get("boards", [])):
        kids = []

        def solid(label, tris, look):
            pos, nor, idx = shade(tris, 1.0)
            kids.append(glb.node(label, mesh=glb.mesh(label, pos, nor, idx, glb.material_index[look])))
            return tris

        solid("pcb", extrude(outline(length, width, spec.get("corner", 0.0), spec.get("notch")), z_pcb - thick, z_pcb), "pcb")
        gx = spec["glass_x"]
        solid("glass", box(gx - gw / 2, gx + gw / 2, -gh / 2, gh / 2, z_pcb, z_pcb + gt), "glass")
        for label, x0, x1, y0, y1, h in spec["back"]:
            solid(label, box(x0, x1, y0, y1, z_pcb - thick - h, z_pcb - thick), BACK_LOOK.get(label, "socket"))
        for label, x0, x1, y0, y1, h in spec.get("front", []):
            solid(label, box(x0, x1, y0, y1, z_pcb, z_pcb + h), BACK_LOOK.get(label, "socket"))
        sx, z = spec["screen_x"], z_pcb + gt + 0.02
        turn = -1.0 if board.get("flipped") else 1.0
        pos = np.array([[sx - sw / 2, -sh / 2, z], [sx + sw / 2, -sh / 2, z], [sx + sw / 2, sh / 2, z], [sx - sw / 2, sh / 2, z]], dtype=np.float32)
        uv = np.array([[0, 1], [1, 1], [1, 0], [0, 0]], dtype=np.float32)
        if turn < 0:
            uv = 1 - uv
        nor = np.tile(np.array([[0, 0, 1]], dtype=np.float32), (4, 1))
        idx = np.array([[0, 1, 2], [0, 2, 3]], dtype=np.uint32)
        kids.append(glb.node("screen", mesh=glb.mesh("screen", pos, nor, idx, glb.material_index["screen"], uv=uv)))
        children.append(glb.node(f"board-{b}" if b else "board", matrix=board["at"], children=kids, extras={"explode": [0, 0, 0], "kind": "board", "page": board.get("screen")}))

    # scene (mm, Z up, viewer on +Y) -> glTF (m, Y up, viewer on +Z)
    s = 0.001
    conv = [[-s, 0, 0, 0], [0, 0, s, 0], [0, s, 0, 0], [0, 0, 0, 1]]
    world = np.concatenate(world)
    lo, hi = world.reshape(-1, 3).min(axis=0), world.reshape(-1, 3).max(axis=0)
    cam = view["camera"]
    facts = {
        "case": name, "triangles": int(triangles),
        "bounds": {"min": lo.tolist(), "max": hi.tolist()},               # scene mm
        "camera": cam,                                                      # the hero view of the renders
        "shadow": shadow(world, out / f"{name}-shadow.png"),
        "glow": list(view["items"][1].get("glow", (0.1, 0.8, 1.0))) if len(view["items"]) > 1 else [0.1, 0.8, 1.0],
        "board": spec.get("key"), "size": spec.get("size"),
        # the board's RGB LED: through a light bar in the front (2.4") or a light pipe in the back cover (2.8")
        "led_front": bool(spec.get("led_front", True)),
    }
    root = glb.node(name, matrix=conv, children=children)
    glb.write(out / f"{name}.glb", root, {"case": name, "licence": "CC BY-NC 4.0"})
    (out / f"{name}.json").write_text(json.dumps(facts, indent=1) + "\n")
    print(f"{name}: {triangles} triangles, {(out / (name + '.glb')).stat().st_size / 1024:.0f} KB")


def main(argv):
    if len(argv) < 2:
        raise SystemExit(__doc__)
    scenes, out = Path(argv[0]), Path(argv[1])
    out.mkdir(parents=True, exist_ok=True)
    wanted = argv[2:]
    for folder in sorted(p for p in scenes.iterdir() if (p / "scene.json").exists()):
        if not wanted or folder.name in wanted:
            build(folder, out)


if __name__ == "__main__":
    main(sys.argv[1:])
