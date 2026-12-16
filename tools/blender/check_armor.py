"""Coverage check for the armour sets: where does the bare R6 body show?

Run headless from the repo root:
    blender --background --factory-startup --python tools/blender/check_armor.py -- [--sets Plate,Leather] [--no-pose] [--fine 0.04] [--json out.json]

Builds the sets in memory with build_armor.py (nothing is exported), then
samples points over every body part's surface (box faces with their edges
and corners; the head as a 48-sided cylinder, the worst case for the real
rounded head) and casts rays from each point outward over its hemisphere
against the armour and the other body parts. A point is EXPOSED when some
ray escapes: a camera far off in that direction sees bare body there. A
point that can only be seen from below (every escaping ray heads down more
than 15 degrees) is counted separately as UNDERSIDE.

At rest the whole figure is tested. Then each right-hand limb is posed
(the left side is a mirror image) and the moving limb and the parts next
to it are tested again: the arm about its shoulder (pitch/abduction sweep,
plus the third-person grip solve's family: any hand direction, the shoulder
pushed out 0.3 or shrugged in 0.35), the leg about its hip (pitch with the
torso's twist relative to the legs, and some roll), the head about the
neck. For posed limbs it also counts where the moving limb's armour cuts
through a neighbour's armour (triangle pairs that intersect) and how far
the moving body pokes out past the torso's armour around the hips.

Units and axes are build_armor.py's: studs, Z up, facing +Y, right arm +X.
"""

import json
import math
import os
import sys
import time

import bpy
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_armor as BA  # noqa: E402

BOXES = {
    "Torso": (Vector((0, 0, 0)), Vector((1.0, 0.5, 1.0))),
    "Right Arm": (Vector((1.5, 0, 0)), Vector((0.5, 0.5, 1.0))),
    "Left Arm": (Vector((-1.5, 0, 0)), Vector((0.5, 0.5, 1.0))),
    "Right Leg": (Vector((0.5, 0, -2)), Vector((0.5, 0.5, 1.0))),
    "Left Leg": (Vector((-0.5, 0, -2)), Vector((0.5, 0.5, 1.0))),
}
HEAD_C, HEAD_R, HEAD_HH, HEAD_SEG = Vector((0, 0, 1.5)), 0.625, 0.625, 48
EDGE_W = 0.12  # a sample this close to another face counts as on the edge
BELOW_Z = -0.26  # rays heading down steeper than ~15 degrees only see the underside


def fib_dirs(n):
    out = []
    ga = math.pi * (3 - math.sqrt(5))
    for i in range(n):
        z = 1 - 2 * (i + 0.5) / n
        r = math.sqrt(1 - z * z)
        out.append(Vector((r * math.cos(ga * i), r * math.sin(ga * i), z)))
    out.sort(key=lambda d: -d.z)  # upper views first, so an early escape is not underside-only
    return out


# ------------------------------------------------------------------ body
FACE_NAMES = {(0, 1): "+X", (0, -1): "-X", (1, 1): "front", (1, -1): "back", (2, 1): "top", (2, -1): "bottom"}


def side_name(limb, axis, sign):
    n = FACE_NAMES[(axis, sign)]
    if axis == 0 and limb != "Torso":
        outward = (BOXES[limb][0].x > 0) == (sign > 0)
        return ("outer" if outward else "inner") + f"({n})"
    if axis == 0:
        return "right side(+X)" if sign > 0 else "left side(-X)"
    return n


def box_samples(limb, h):
    """[(face_key, point, normal, region)] on the box surface, rest pose."""
    c, half = BOXES[limb]
    out = []
    for axis in range(3):
        for sign in (1, -1):
            u, v = [a for a in range(3) if a != axis]
            nu = max(2, int(math.ceil(2 * half[u] / h)) + 1)
            nv = max(2, int(math.ceil(2 * half[v] / h)) + 1)
            nrm = Vector((0, 0, 0))
            nrm[axis] = sign
            face = side_name(limb, axis, sign)
            for i in range(nu):
                for j in range(nv):
                    p = Vector(c)
                    p[axis] += sign * half[axis]
                    p[u] += -half[u] + 2 * half[u] * i / (nu - 1)
                    p[v] += -half[v] + 2 * half[v] * j / (nv - 1)
                    near = []
                    for a in (u, v):
                        d = p[a] - c[a]
                        if half[a] - abs(d) < EDGE_W:
                            near.append(side_name(limb, a, 1 if d > 0 else -1))
                    if not near:
                        region = face + " face"
                    elif len(near) == 1:
                        region = f"{face}/{near[0]} edge"
                    else:
                        region = "/".join([face] + near) + " corner"
                    out.append(((limb, axis, sign), p, nrm, region))
    return out


def head_ring(k):
    a = 2 * math.pi * k / HEAD_SEG
    return Vector((math.cos(a) * HEAD_R, math.sin(a) * HEAD_R, 0))


def head_samples(h):
    out = []
    zlo, zhi = HEAD_C.z - HEAD_HH, HEAD_C.z + HEAD_HH
    nz = int(math.ceil((zhi - zlo) / h)) + 1
    for k in range(HEAD_SEG):
        a, b = head_ring(k), head_ring(k + 1)
        nrm = ((a + b) / 2).normalized()
        ang = (math.degrees(math.atan2(nrm.y, nrm.x)) + 360) % 360
        sector = ("right" if ang < 45 or ang >= 315 else "front" if ang < 135 else "left" if ang < 225 else "back")
        for i in range(nz):
            z = zlo + (zhi - zlo) * i / (nz - 1)
            rim = " (bottom rim)" if z - zlo < EDGE_W else " (top rim)" if zhi - z < EDGE_W else ""
            p = HEAD_C + (a + b) / 2 + Vector((0, 0, z - HEAD_C.z))
            out.append((("Head", "side", k), p, nrm, f"side {sector}{rim}"))
    n = int(math.ceil(2 * HEAD_R / h)) + 1
    for sign, name in ((1, "top"), (-1, "bottom")):
        nrm = Vector((0, 0, sign))
        for i in range(n):
            for j in range(n):
                x = -HEAD_R + 2 * HEAD_R * i / (n - 1)
                y = -HEAD_R + 2 * HEAD_R * j / (n - 1)
                if math.hypot(x, y) > HEAD_R * 0.985:
                    continue
                out.append((("Head", name, 0), HEAD_C + Vector((x, y, sign * HEAD_HH)), nrm, f"{name} cap"))
    return out


def body_mesh(limb):
    if limb == "Head":
        verts, tris = [], []
        for k in range(HEAD_SEG):
            r = head_ring(k)
            verts += [HEAD_C + r + Vector((0, 0, -HEAD_HH)), HEAD_C + r + Vector((0, 0, HEAD_HH))]
        for k in range(HEAD_SEG):
            a, b = 2 * k, 2 * ((k + 1) % HEAD_SEG)
            tris += [(a, b, b + 1), (a, b + 1, a + 1)]
        for k in range(1, HEAD_SEG - 1):
            tris += [(0, 2 * (k + 1), 2 * k), (1, 2 * k + 1, 2 * (k + 1) + 1)]
        return verts, tris
    c, half = BOXES[limb]
    verts = [c + Vector((sx * half.x, sy * half.y, sz * half.z)) for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]
    quads = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    tris = []
    for a, b, cc, d in quads:
        tris += [(a, b, cc), (a, cc, d)]
    return verts, tris


# ------------------------------------------------------------------ armour
def armour_geometry(set_name, mats):
    """limb -> (verts (world, rest), tris)."""
    objs, entries = BA.build_set(set_name, mats)
    geo, per_obj = {}, {}
    for obj in objs:
        limb = next(e["limb"] for e in entries if e["name"] == obj.name)
        verts, tris = geo.setdefault(limb, ([], []))
        base = len(verts)
        off = Vector(obj.location)  # matrix_world is stale until a depsgraph update
        verts += [v.co + off for v in obj.data.vertices]
        tris += [tuple(base + i for i in p.vertices) for p in obj.data.polygons]
        per_obj[obj.name] = ([v.co + off for v in obj.data.vertices], [tuple(p.vertices) for p in obj.data.polygons])
    for obj in objs:
        me = obj.data
        bpy.data.objects.remove(obj)
        bpy.data.meshes.remove(me)
    return geo, entries, per_obj


LIMB_ORDER = ["Head", "Torso", "Right Arm", "Left Arm", "Right Leg", "Left Leg"]


def scene_bvh(geo, poses):
    verts, tris = [], []
    for limb in LIMB_ORDER:
        M = poses.get(limb)
        for vs, ts in (geo.get(limb, ([], [])), body_mesh(limb)):
            base = len(verts)
            verts += [M @ v for v in vs] if M is not None else list(vs)
            tris += [(a + base, b + base, c + base) for a, b, c in ts]
    return BVHTree.FromPolygons(verts, tris, all_triangles=True)


def limb_bvh(geo, limb, M=None):
    vs, ts = geo.get(limb, ([], []))
    return BVHTree.FromPolygons([M @ v for v in vs] if M is not None else vs, ts, all_triangles=True)


def classify(bvh, samples, poses, dirs):
    """-> list of 0 covered / 1 exposed / 2 underside only, one per sample."""
    out = []
    cache = {}
    for key, p, n, _ in samples:
        M = poses.get(key[0])
        if M is not None:
            p = M @ p
            n = (M.to_3x3() @ n).normalized()
        ck = (key, id(M))
        ds = cache.get(ck)
        if ds is None:
            ds = cache[ck] = [d for d in dirs if d.dot(n) > 0.1]
        o = p + n * 1e-3
        res = 0
        for d in ds:
            if bvh.ray_cast(o, d)[0] is None:
                res = 2 if d.z < BELOW_Z else 1
                break
        out.append(res)
    return out


def intended(set_name, limb, p):
    """Openings the design leaves on purpose (rest-pose body point p)."""
    if set_name == "Hunter":
        # bare head (the wrap only reaches the chin) and bare arms (cowl on
        # the shoulder, bracer on the forearm, skin between and on the hand)
        return limb == "Head" or limb.endswith("Arm")
    if set_name != "Leather":
        return False  # plate: no skin anywhere
    if limb.endswith("Arm"):
        # bare forearm between bracer and sleeve, and the same arm seen up
        # inside the bracer's open top and the sleeve's hem
        return -0.93 < p.z < 0.35
    if limb == "Head":
        q = p - HEAD_C
        ang = (math.degrees(math.atan2(q.y, q.x)) + 360) % 360
        face = 15 < ang < 165 and q.z < 0.3 and abs(q.z) < HEAD_HH - 1e-6  # the flaps open at 38..142 deg
        return face or q.z < -0.27  # the face between the flaps; the neck under them
    return False


def summarise(samples, res, h, set_name=""):
    """{limb: {"exposed": area, "underside": area, "intended": area, "regions": [...]}}"""
    area = h * h
    out = {}
    groups = {}
    for (key, p, _, region), r in zip(samples, res):
        limb = key[0]
        e = out.setdefault(limb, {"exposed": 0.0, "underside": 0.0, "intended": 0.0, "regions": []})
        if r == 0:
            continue
        if intended(set_name, limb, p):
            e["intended"] += area
            continue
        e["exposed" if r == 1 else "underside"] += area
        g = groups.setdefault((limb, region, r), [0, Vector((9, 9, 9)), Vector((-9, -9, -9))])
        g[0] += 1
        q = p - (BOXES[limb][0] if limb in BOXES else HEAD_C)
        for i in range(3):
            g[1][i] = min(g[1][i], q[i])
            g[2][i] = max(g[2][i], q[i])
    for (limb, region, r), (cnt, lo, hi) in groups.items():
        out[limb]["regions"].append({
            "region": region, "kind": "exposed" if r == 1 else "underside", "area": round(cnt * area, 4),
            "from": [round(x, 3) for x in lo], "to": [round(x, 3) for x in hi],
        })
    for e in out.values():
        e["regions"].sort(key=lambda g: -g["area"])
        for k in ("exposed", "underside", "intended"):
            e[k] = round(e[k], 4)
    return out


def coplanar(geo_objs, tol=0.006):
    """Pairs of different armour objects whose surfaces lie within tol of each
    other facing the same way over some area (z-fighting risk)."""
    trees = {name: (BVHTree.FromPolygons(vs, ts, all_triangles=True), vs, ts) for name, (vs, ts) in geo_objs.items()}
    out = []
    names = sorted(trees)
    for a in names:
        bvh_a, vs, ts = trees[a]
        normals = {}
        for t in ts:
            n = (vs[t[1]] - vs[t[0]]).cross(vs[t[2]] - vs[t[0]])
            for i in t:
                normals[i] = normals.get(i, Vector()) + n
        for b in names:
            if b <= a:
                continue
            bvh_b = trees[b][0]
            hits = []
            for i, v in enumerate(vs):
                loc, nb, _, d = bvh_b.find_nearest(v, tol)
                if loc is None:
                    continue
                na = normals.get(i)
                if na is None or na.length < 1e-12:
                    continue
                if na.normalized().dot(nb) > 0.97:  # facing the same way: back faces are culled
                    hits.append(v)
            if len(hits) >= 6:
                lo = [round(min(h[k] for h in hits), 2) for k in range(3)]
                hi = [round(max(h[k] for h in hits), 2) for k in range(3)]
                out.append((a, b, len(hits), lo, hi))
    return out


# ------------------------------------------------------------------ poses
def about(pivot, R, shift=Vector((0, 0, 0))):
    P = Vector(pivot)
    return Matrix.Translation(P + shift) @ R.to_4x4() @ Matrix.Translation(-P)


def rot(axis, deg):
    return Matrix.Rotation(math.radians(deg), 3, axis)


def arm_poses():
    """Right arm. Pivot: R6 Right Shoulder, torso point (1, 0, 0.5)."""
    piv = Vector((1.0, 0, 0.5))
    poses = []
    for pitch in (-60, -30, 0, 30, 60, 90, 120, 150, 180):
        for abd in (0, 30, 60, 90):
            poses.append((f"pitch {pitch} abduct {abd}", about(piv, rot("Y", -abd) @ rot("X", pitch))))
    # third-person grip solve (ThirdPerson.armFrame): rigid arm aimed so the
    # fist is along u, rolled by the shortest turn from "raised forward";
    # the shoulder may push out 0.3 or shrug in 0.35 along the arm
    w = Vector((0.5, 0, -1.3))
    reach = w.length
    rest = rot("X", 90)
    v0 = (rest @ w).normalized()
    for el in (-70, -40, -10, 20, 50, 80):
        for az in (-45, -20, 0, 30, 60, 90, 135):
            u = Vector((math.cos(math.radians(el)) * math.sin(math.radians(az)),
                        math.cos(math.radians(el)) * math.cos(math.radians(az)), math.sin(math.radians(el))))
            hand = piv + u * reach
            if abs(hand.x) < 1.2 and hand.y < 0.95 and -1.2 < hand.z < 1.3:
                continue  # the solve keeps the hands out of the chest
            R = v0.rotation_difference(u).to_matrix() @ rest
            for s in (-0.35, 0.0, 0.3):
                poses.append((f"grip el {el} az {az} shift {s:+.2f}", about(piv, R, u * s)))
    return poses


def leg_poses():
    """Right leg. Pitch about the hip line; the torso's twist on the legs
    (up to 0.7 x 70 degrees) turns the leg about the R6 Right Hip point
    (1, 0, -1); the walk step turns it about the top of the leg."""
    hip, top = Vector((1.0, 0, -1.0)), Vector((0.5, 0, -1.0))
    poses = []
    for pitch in (-60, -40, -20, 0, 20, 40, 60):
        for yaw in (-50, -25, 0, 25, 50):
            poses.append((f"pitch {pitch} twist {yaw}", about(hip, rot("Z", yaw) @ rot("X", pitch))))
    for pitch in (-40, 0, 40):
        for yaw in (-30, 30):
            poses.append((f"step pitch {pitch} turn {yaw}", about(top, rot("Z", yaw) @ rot("X", pitch))))
    for roll in (-20, -10, 10, 20):
        for pitch in (-30, 0, 30):
            poses.append((f"pitch {pitch} roll {roll}", about(hip, rot("Y", roll) @ rot("X", pitch))))
    return poses


def head_poses():
    neck = Vector((0, 0, 1.0))
    return [(f"yaw {y} pitch {p}", about(neck, rot("Z", y) @ rot("X", p)))
            for y in (-80, -40, 0, 40, 80) for p in (-45, -30, 0, 30, 45)]


NEIGHBOURS = {"Right Arm": ["Torso", "Head"], "Right Leg": ["Torso", "Left Leg"], "Head": ["Torso", "Right Arm", "Left Arm"]}


def crossings(geo, limb, M):
    """Armour-through-armour: triangle pairs of the posed limb's armour that
    intersect each neighbour's armour, with the extent of the crossing."""
    mv = limb_bvh(geo, limb, M)
    verts = [M @ v for v in geo[limb][0]]
    tris = geo[limb][1]
    out = {}
    for nb in NEIGHBOURS[limb]:
        pairs = mv.overlap(limb_bvh(geo, nb))
        if not pairs:
            continue
        pts = [sum((verts[i] for i in tris[a]), Vector()) / 3 for a, _ in pairs]
        lo = Vector((min(p[i] for p in pts) for i in range(3)))
        hi = Vector((max(p[i] for p in pts) for i in range(3)))
        out[nb] = {"pairs": len(pairs), "extent": round((hi - lo).length, 3),
                   "from": [round(x, 2) for x in lo], "to": [round(x, 2) for x in hi]}
    return out


def inside_depth(limb, q):
    """How deep rest-pose point q is inside limb's body part (0 outside)."""
    if limb == "Head":
        d = q - HEAD_C
        return max(0.0, min(HEAD_R - math.hypot(d.x, d.y), HEAD_HH - abs(d.z)))
    c, half = BOXES[limb]
    return max(0.0, min(half[i] - abs(q[i] - c[i]) for i in range(3)))


def cut_depths(geo, limb, M):
    """Interpenetration with the posed limb: for each neighbour, the deepest
    that the posed limb's armour reaches into the neighbour's body, and the
    deepest the neighbour's armour reaches into the posed limb's body."""
    Minv = M.inverted()
    out = {}
    for nb in NEIGHBOURS[limb]:
        a = max((inside_depth(nb, M @ v), tuple(round(x, 2) for x in M @ v)) for v in geo[limb][0])
        b = max((inside_depth(limb, Minv @ v), tuple(round(x, 2) for x in v)) for v in geo[nb][0])
        out[nb] = {"into_" + nb: [round(a[0], 3), a[1]], "from_" + nb: [round(b[0], 3), b[1]]}
    return out


# ------------------------------------------------------------------ main
def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    opt = {}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("--sets", "--fine", "--coarse", "--json", "--dirs"):
            opt[a] = argv[i + 1]
            i += 2
        else:
            opt[a] = True
            i += 1
    sets = opt.get("--sets", "Plate,Leather").split(",")
    fine = float(opt.get("--fine", 0.04))
    coarse = float(opt.get("--coarse", 0.07))
    dirs = fib_dirs(int(opt.get("--dirs", 96)))
    pdirs = fib_dirs(48)

    bpy.ops.wm.read_factory_settings(use_empty=True)
    mats = BA.make_materials()
    report = {}
    rest_samples = {limb: (head_samples(fine) if limb == "Head" else box_samples(limb, fine)) for limb in LIMB_ORDER}
    pose_samples = {limb: (head_samples(coarse) if limb == "Head" else box_samples(limb, coarse)) for limb in LIMB_ORDER}

    for set_name in sets:
        t0 = time.time()
        geo, entries, per_obj = armour_geometry(set_name, mats)
        tris = sum(e["tris"] for e in entries)
        biggest = max(entries, key=lambda e: e["tris"])
        print(f"\n===== {set_name}: {len(entries)} meshes, {tris} tris (largest {biggest['name']} {biggest['tris']})")
        out = report[set_name] = {"tris": tris, "rest": {}, "poses": {}}

        allsamples = [s for limb in LIMB_ORDER for s in rest_samples[limb]]
        res = classify(scene_bvh(geo, {}), allsamples, {}, dirs)
        rest = out["rest"] = summarise(allsamples, res, fine, set_name)
        print(f"--- rest (grid {fine}, {len(dirs)} view directions)")
        for limb in LIMB_ORDER:
            e = rest.get(limb, {"exposed": 0, "underside": 0, "intended": 0, "regions": []})
            print(f"  {limb:10s} exposed {e['exposed']:.4f} sq studs, underside-only {e['underside']:.4f}, intended opening {e['intended']:.4f}")
            for g in e["regions"][:8]:
                print(f"      {g['kind']:9s} {g['area']:.4f}  {g['region']}  local {g['from']} .. {g['to']}")
        cp = out["coplanar"] = coplanar(per_obj)
        print(f"  near-coplanar armour surfaces (z-fighting risk): {len(cp)} object pairs")
        for a, b, n, lo, hi in cp:
            print(f"      {a} ~ {b}: {n} verts within 0.006, {lo}..{hi}")
        rc = out["restCross"] = {limb: crossings(geo, limb, Matrix.Identity(4)) for limb in NEIGHBOURS}
        for limb, c in rc.items():
            for nb, v in c.items():
                print(f"  at rest {limb} armour crosses {nb} armour: {v['pairs']} tri pairs over {v['extent']} studs {v['from']}..{v['to']}")
        print(f"  ({time.time() - t0:.1f}s)")

        if "--no-pose" in opt:
            continue
        for limb, poses, tested in (("Right Arm", arm_poses(), ["Right Arm", "Torso"]),
                                    ("Right Leg", leg_poses(), ["Right Leg", "Torso", "Left Leg"]),
                                    ("Head", head_poses(), ["Head", "Torso"])):
            t1 = time.time()
            samples = [s for lb in tested for s in pose_samples[lb]]
            rows = []
            for name, M in poses:
                pz = {limb: M}
                res = classify(scene_bvh(geo, pz), samples, pz, pdirs)
                summ = summarise(samples, res, coarse, set_name)
                row = {"pose": name, "exposed": {lb: summ[lb]["exposed"] for lb in summ if summ[lb]["exposed"] > 0},
                       "underside": {lb: summ[lb]["underside"] for lb in summ if summ[lb]["underside"] > 0},
                       "regions": {lb: summ[lb]["regions"][:4] for lb in summ if summ[lb]["regions"]},
                       "cross": crossings(geo, limb, M)}
                row["cut"] = cut_depths(geo, limb, M)
                rows.append(row)
            out["poses"][limb] = rows
            bad = [r for r in rows if r["exposed"]]
            tot = lambda r: sum(r["exposed"].values())
            print(f"--- {limb} posed: {len(rows)} poses, {len(bad)} with exposed body ({time.time() - t1:.1f}s)")
            for r in sorted(bad, key=lambda r: -tot(r))[:10]:
                print(f"  {tot(r):.4f}  {r['pose']}: " + "; ".join(
                    f"{lb} " + ", ".join(f"{g['region']} {g['area']:.3f} {g['from']}..{g['to']}" for g in gs if g["kind"] == "exposed")
                    for lb, gs in r["regions"].items() if r["exposed"].get(lb)))
            # union of exposed regions across poses
            agg = {}
            for r in bad:
                for lb, gs in r["regions"].items():
                    for g in gs:
                        if g["kind"] == "exposed":
                            k = (lb, g["region"])
                            agg[k] = agg.get(k, 0) + 1
            for (lb, rg), cnt in sorted(agg.items(), key=lambda kv: -kv[1])[:12]:
                print(f"    region {lb} / {rg}: in {cnt} poses")
            und = [r for r in rows if r["underside"]]
            print(f"  underside-only exposure in {len(und)} poses, worst {max((sum(r['underside'].values()) for r in und), default=0):.4f}")
            cr = {}
            for r in rows:
                for nb, c in r["cross"].items():
                    if nb not in cr or c["extent"] > cr[nb][1]["extent"]:
                        cr[nb] = (r["pose"], c)
                    cr.setdefault(nb + "#n", [0])[0] += 1
            for nb in NEIGHBOURS[limb]:
                if nb in cr:
                    pose, c = cr[nb]
                    print(f"  armour crosses {nb} armour in {cr[nb + '#n'][0]} poses; widest at {pose}: {c['pairs']} tri pairs over {c['extent']} studs {c['from']}..{c['to']}")
            base = cut_depths(geo, limb, Matrix.Identity(4))
            for nb in NEIGHBOURS[limb]:
                for key in ("into_" + nb, "from_" + nb):
                    worst = max(rows, key=lambda r: r["cut"][nb][key][0])
                    what = (f"{limb} armour into {nb} body" if key.startswith("into") else f"{nb} armour into {limb} body")
                    print(f"  cut depth, {what}: rest {base[nb][key][0]:.3f}, worst {worst['cut'][nb][key][0]:.3f} at {worst['pose']} {worst['cut'][nb][key][1]}")
        print(f"  ({time.time() - t0:.1f}s total)")

    if "--json" in opt:
        with open(opt["--json"], "w", encoding="utf-8") as fh:
            json.dump(report, fh, indent=1)
    print("CHECK DONE")


if __name__ == "__main__":
    main()
