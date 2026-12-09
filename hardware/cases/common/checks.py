"""CAD checks that run for every case (build.py --check)."""
from __future__ import annotations

import numpy as np
from build123d import Pos

import glance_case as gc

BED = 256.0
MIN_WALL = 1.2
LAYER = 0.2                                     # the layers the slicers print
LINE = 0.42                                     # a line, 0.4 mm nozzle


def volume(shape) -> float:
    if shape is None:
        return 0.0
    try:
        return float(sum(s.volume for s in shape.solids()))
    except Exception:
        return 0.0


def overlap(a, b) -> float:
    """Shared volume of two shapes, mm3."""
    ba, bb = a.bounding_box(), b.bounding_box()
    if (ba.max.X < bb.min.X or bb.max.X < ba.min.X or ba.max.Y < bb.min.Y or bb.max.Y < ba.min.Y
            or ba.max.Z < bb.min.Z or bb.max.Z < ba.min.Z):
        return 0.0
    try:
        return volume(a & b)
    except Exception:
        return float("nan")


def mesh_of(solid):
    import trimesh
    verts, tris = solid.tessellate(0.03, 0.25)
    return trimesh.Trimesh(np.array([(v.X, v.Y, v.Z) for v in verts]), np.array(tris), process=True)


def min_wall(solid, thin_ok=(), samples: int = 6000, seed: int = 1):
    """Thinnest wall: the shortest way through the material between two
    faces that face away from each other (within 25 degrees), sampled over
    the surface. Sharp edges where two faces meet at an angle are not walls
    and are left out, as are the slabs in `thin_ok` (graphics). Returns
    (thickness, point)."""
    import trimesh
    mesh = mesh_of(solid)
    rng = np.random.default_rng(seed)
    # Area-weighted samples, plus every triangle's centre so small faces are not missed.
    pts, idx = trimesh.sample.sample_surface(mesh, samples, seed=rng)
    pts = np.vstack([pts, mesh.triangles_center])
    idx = np.concatenate([idx, np.arange(len(mesh.faces))])
    normals = mesh.face_normals[idx]
    origins = pts - normals * 1e-3
    hits, ray, tri = mesh.ray.intersects_location(origins, -normals, multiple_hits=False)
    if len(ray) == 0:
        return float("inf"), None
    dist = np.linalg.norm(hits - origins[ray], axis=1)
    facing = np.einsum("ij,ij->i", normals[ray], mesh.face_normals[tri])
    ok = facing < -0.906
    for z0, z1 in thin_ok:
        z_a, z_b = pts[ray][:, 2], hits[:, 2]
        ok &= ~((z_a >= z0 - 1e-6) & (z_a <= z1 + 1e-6) & (z_b >= z0 - 1e-6) & (z_b <= z1 + 1e-6))
    if not ok.any():
        return float("inf"), None
    d = np.where(ok, dist, np.inf)
    i = int(np.argmin(d))
    return float(d[i]), tuple(round(float(v), 2) for v in pts[ray][i])


def floating_starts(solids, layer: float = LAYER, line: float = LINE):
    """Where a printed part starts in mid-air, tested the way Bambu Studio
    and OrcaSlicer find "floating regions": slice it in the middle of every
    layer, keep what is at least a line wide (thinner slivers do not
    print), and every piece of that must touch what is kept of the layer
    below it or of the one below that. Returns [(z, area, (x, y))]."""
    import trimesh
    from shapely.ops import unary_union
    mesh = trimesh.util.concatenate([mesh_of(s) for s in solids])
    top = mesh.bounds[1][2]
    heights = np.arange(layer / 2, top, layer)
    sections = mesh.section_multiplane(plane_origin=(0, 0, 0), plane_normal=(0, 0, 1), heights=heights)
    found, below = [], [None, None]
    for z, sec in zip(heights, sections):
        polys = list(sec.polygons_full) if sec is not None else []
        here = unary_union(polys).buffer(0) if polys else None
        kept = here.intersection(here.buffer(-line / 2).buffer(line)) if here is not None else None
        if kept is not None and not kept.is_empty and below[0] is not None:
            for piece in getattr(kept, "geoms", [kept]):
                if piece.is_empty or piece.area < 1e-3:
                    continue
                grown = piece.buffer(0.1 * line)
                if not any(b is not None and grown.intersects(b) for b in below):
                    c = piece.representative_point()
                    found.append((round(float(z), 2), round(piece.area, 2), (round(c.x, 1), round(c.y, 1))))
        below = [kept if kept is not None and not kept.is_empty else None, below[0]]
    return found


def meshes_closed(solid) -> bool:
    """The solid meshed as write_3mf meshes it is closed and manifold (two
    cuts that share an edge exactly make a solid OpenCascade accepts but
    whose mesh the 3MF writer refuses)."""
    import warnings
    from build123d import Mesher, Unit
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            Mesher(unit=Unit.MM).add_shape(solid, linear_deflection=0.02, angular_deflection=0.2)
        return True
    except RuntimeError:
        return False


def check_case(case: gc.Case, walls: bool = True):
    """Every check for one case, as (name, ok, detail) rows."""
    rows = []
    seat = case.seat

    # 1. Each part: valid, one solid, lowest point on the bed, fits the bed.
    for part in case.parts:
        printed = part.printed()
        body = next(iter(printed.values()))
        n = len(body.solids())
        rows.append((f"{part.name}: one valid solid", bool(body.is_valid) and n == 1, f"{n} solid(s), valid={body.is_valid}"))
        for colour, solid in list(printed.items())[1:]:
            if not solid.is_valid:
                rows.append((f"{part.name}.{colour}: valid", False, "invalid inlay"))
        box = gc.Compound(children=list(printed.values())).bounding_box()
        fits = abs(box.min.Z) < 1e-6 and max(box.size.X, box.size.Y) <= BED and box.size.Z <= BED
        rows.append((f"{part.name}: on the bed, within {BED:.0f} mm", fits,
                     f"{box.size.X:.1f} x {box.size.Y:.1f} x {box.size.Z:.1f}, z0={box.min.Z:.3f}"))
        bad = [colour for colour, solid in printed.items() if not meshes_closed(solid)]
        rows.append((f"{part.name}: every colour meshes closed (as the 3MF needs)", not bad, ", ".join(bad) or "yes"))
        floating = floating_starts(list(printed.values()))
        rows.append((f"{part.name}: every layer rests on the one below (nothing starts in mid-air)", not floating,
                     "; ".join(f"z {z} mm, {a} mm2 at {xy}" for z, a, xy in floating[:3]) or "yes"))
        if walls:
            t, where = min_wall(body, part.thin_ok)
            rows.append((f"{part.name}: walls >= {MIN_WALL} mm", t >= MIN_WALL - 0.011, f"thinnest {t:.2f} mm at {where}"))

    # 2. Nothing overlaps in the assembled position: parts with each other, parts with every board.
    placed = []
    for part in case.parts:
        if not part.assembled:
            continue
        spots = part.at or (gc.Location(),)
        for i, loc in enumerate(spots):
            for colour, solid in part.solids.items():
                placed.append((f"{part.name}{'#' + str(i) if len(spots) > 1 else ''}.{colour}", part.name, loc * solid))
    worst, pairs = 0.0, 0
    for i in range(len(placed)):
        for j in range(i + 1, len(placed)):
            v = overlap(placed[i][2], placed[j][2])
            pairs += 1
            if not v <= 0.01:
                rows.append((f"overlap {placed[i][0]} / {placed[j][0]}", False, f"{v:.3f} mm3"))
            worst = max(worst, v if v == v else 1e9)
    rows.append((f"no overlap between parts ({pairs} pairs)", worst <= 0.01, f"largest {worst:.4f} mm3"))

    model = gc.board_model(seat)
    worst, pairs = 0.0, 0
    for b, where in enumerate(case.boards):
        for name, solid in model.items():
            s = where * solid
            for label, _, shape in placed:
                v = overlap(s, shape)
                pairs += 1
                if not v <= 0.01:
                    rows.append((f"overlap board{b} {name} / {label}", False, f"{v:.3f} mm3"))
                worst = max(worst, v if v == v else 1e9)
    rows.append((f"no overlap with the board model ({len(case.boards)} board(s), {pairs} pairs)", worst <= 0.01,
                 f"largest {worst:.4f} mm3"))

    # 3. What is latched stays: moved 0.8 mm out it must run into what holds it.
    for moving, holder, direction in case.holds:
        a, b = case.part(moving).body, case.part(holder).body
        still = overlap(a, b)
        dx, dy, dz = (0.8 * v for v in direction)
        moved = overlap(Pos(dx, dy, dz) * a, b)
        rows.append((f"{moving} held by {holder}", still <= 0.01 and moved > 0.05,
                     f"0 mm: {still:.3f} mm3, moved 0.8 mm out: {moved:.2f} mm3"))

    rows.append(latches_clear(seat))
    rows.extend(plugs_clear(case, placed))
    rows.append(sensor_clear(case, placed))
    rows.append(buttons_reachable(case, placed))
    if case.extra_checks:
        rows.extend(case.extra_checks())
    return rows


def latches_clear(seat):
    """No latch or tab of the cover, nor the window it clicks into, sits
    where a plug, a card or a tool must reach the board's edge."""
    b = seat.board
    half = (gc.LATCH_LEN + 0.8) / 2
    spots = [(l.edge, l.at) for l in b.latches] + list(b.tabs)
    worst, clash = 99.0, []
    for part in b.back:
        if not part.enters:
            continue
        lo, hi = (part.x0, part.x1) if part.enters in ("top", "bottom") else (part.y0, part.y1)
        for edge, at in spots:
            if edge != part.enters:
                continue
            gap = max(lo - (at + half), (at - half) - hi)
            worst = min(worst, gap)
            if gap < 0.5:
                clash.append(f"{edge} {at} / {part.name}")
    return ("latches and tabs clear of every connector, the card slot and the buttons", not clash,
            f"nearest {worst:.1f} mm" + (": " + ", ".join(clash) if clash else ""))


def _hits(shape, placed, skip=()):
    """Parts in `placed` that `shape` runs into, by label."""
    out = []
    for label, name, solid in placed:
        if name in skip:
            continue
        v = overlap(shape, solid)
        if not v <= 0.01:
            out.append(f"{label} {v:.2f} mm3")
    return out


def plugs_clear(case, placed):
    """A straight plug in every USB socket of the board (each revision's,
    one at a time) hits nothing, for every board a case says takes one.
    `case.plugs` lists (board index, plug length); the default is a 24 mm
    plug on every board."""
    seat = case.seat
    plugs = case.plugs if case.plugs is not None else [(i, 24.0) for i in range(len(case.boards))]
    rows = []
    for port in seat.board.ports:
        clash, boards = [], []
        for i, length in plugs:
            shape = case.boards[i] * gc.plug(seat, port, length)
            clash += [f"board{i}: {h}" for h in _hits(shape, placed)]
            boards.append(f"{i}:{length:g}")
        rev = {"micro": ", original revision", "2usb": ", USB-C revision"}.get(port.rev, "")
        rows.append((f"straight {port.name} plug in its socket ({port.plug[0]:g} x {port.plug[1]:g} mm{rev})", not clash,
                     ("boards " + ", ".join(boards) + " mm") + (": " + "; ".join(clash) if clash else "")))
    return rows


def sensor_clear(case, placed):
    """The light sensor sees out: a 1.6 mm rod straight forwards from it
    through the front hits nothing."""
    seat, b = case.seat, case.seat.board
    x, y = b.sensor
    rod = gc.Pos(x, y, seat.z_pcb_front + 0.6) * gc.Cylinder(0.8, -seat.z_pcb_front + 4.0, align=(gc.Align.CENTER, gc.Align.CENTER, gc.Align.MIN))
    clash = []
    for i, where in enumerate(case.boards):
        clash += [f"board{i}: {h}" for h in _hits(where * rod, placed)]
    return ("light sensor not covered (a 1.6 mm rod forwards from it)", not clash, "; ".join(clash) or f"{len(case.boards)} board(s) clear")


def buttons_reachable(case, placed):
    """BOOT and RST can be pressed with a pin (1.0 mm) from behind, 12 mm
    straight back from each button, without taking off any part the case's
    README does not say to take off (`case.button_access_off`)."""
    seat, b = case.seat, case.seat.board
    pins = None
    part = b.part("boot-rst")
    for x, y in b.buttons:
        pin = gc.Pos(x, y, seat.z_pcb_back - part.height - 12.0) * gc.Cylinder(0.5, 12.0 - 0.3, align=(gc.Align.CENTER, gc.Align.CENTER, gc.Align.MIN))
        pins = pin if pins is None else pins + pin
    skip = tuple(case.button_access_off)
    clash = []
    for i, where in enumerate(case.boards):
        clash += [f"board{i}: {h}" for h in _hits(where * pins, placed, skip)]
    how = "from behind" + (f", with {', '.join(skip)} off" if skip else "")
    return (f"BOOT and RST reachable with a pin {how}", not clash, "; ".join(clash) or "clear")
