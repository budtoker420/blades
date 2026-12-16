"""Builds the greatsword, the battleaxe and the messer (a one-handed Grosses
Messer) procedurally and exports them.

Run headless from the repo root:
    blender --background --factory-startup --python tools/blender/build_weapons.py -- assets/weapons [--no-render] [--only greatsword|battleaxe|messer]

Writes, per weapon, assets/weapons/<name>/: <name>.glb, manifest.json,
renders/*.png (sheet.png is a contact sheet of the other three) and
<name>.blend (git-ignored). Then run `python tools/blender/gen_install_weapons.py`
to copy the manifests into tools/studio/install_weapons.luau.

Units are metres and the axes are build_longsword.py's: the weapon's long
axis is +Z (tip / head up), the cutting edge faces +X, the flats face +/-Y.
Each weapon is built where it is natural and then moved so that its pivot,
the grip centre between the hands, sits at the origin; the exported meshes
are therefore in pivot space. glTF's Y-up conversion maps Blender (x, y, z)
to Roblox (x, z, -y), so in Roblox axes the tip / head is +Y and the edge
+X. The game's pivot convention (measured on ReplicatedStorage.Assets.Longsword:
PrimaryPart Grip axis-aligned, PivotOffset with LookVector +Y, UpVector +X,
RightVector -Z) is exactly that frame, so the Studio install only has to put
each MeshPart at its manifest offset and give the primary part the same
PivotOffset rotation as the longsword's Grip.

Scale: the longsword in Studio is 0.028215766 studs per FBX centimetre
(Model:GetScale(), and Blade.Size.Y / MeshSize.Y), i.e. 2.8215766 studs per
metre; every stud figure here uses the same factor so all weapons match.

One object per material run, named for what it is (one MeshPart each).
"""

import json
import math
import os
import struct
import sys

import bmesh
import bpy
from mathutils import Vector

STUDS_PER_M = 2.8215766

# name: (sRGB colour, metallic, roughness, Roblox material)
MATERIALS = {
    "BrightSteel": ((172, 175, 181), 1.0, 0.25, "Metal"),
    "DarkSteel": ((108, 110, 115), 1.0, 0.42, "Metal"),
    "Leather": ((28, 22, 20), 0.0, 0.62, "Leather"),
    "WornSteel": ((150, 149, 143), 1.0, 0.48, "Metal"),
    "Wood": ((64, 42, 28), 0.0, 0.70, "Wood"),
    "Iron": ((96, 98, 102), 1.0, 0.50, "Metal"),
}


# ------------------------------------------------------------------ helpers
def lerp(a, b, t):
    return a + (b - a) * t


def clamp01(t):
    return max(0.0, min(1.0, t))


def sample(table, z):
    """Piecewise-linear lookup in a list of (z, value...) rows."""
    if z <= table[0][0]:
        return list(table[0][1:])
    for (z0, *v0), (z1, *v1) in zip(table, table[1:]):
        if z <= z1:
            t = (z - z0) / (z1 - z0)
            return [lerp(a, b, t) for a, b in zip(v0, v1)]
    return list(table[-1][1:])


def lathe_ring(z, rx, ry, sides, phase=0.0, cx=0.0, cy=0.0):
    return [Vector((cx + rx * math.cos(phase + 2 * math.pi * i / sides),
                    cy + ry * math.sin(phase + 2 * math.pi * i / sides), z))
            for i in range(sides)]


def octagon(hu, hv, c=0.3):
    """Chamfered rectangle, 8 (u, v) points, counter-clockwise from +u."""
    return [(hu, hv * (1 - c)), (hu * (1 - c), hv), (-hu * (1 - c), hv), (-hu, hv * (1 - c)),
            (-hu, -hv * (1 - c)), (-hu * (1 - c), -hv), (hu * (1 - c), -hv), (hu, -hv * (1 - c))]


def arc_sampler(points):
    """u in [0, 1] -> point on a 2D polyline at that fraction of its length."""
    pts = [Vector(p) for p in points]
    seg = [(b - a).length for a, b in zip(pts, pts[1:])]
    total = sum(seg)

    def at(u):
        d = clamp01(u) * total
        for a, b, s in zip(pts, pts[1:], seg):
            if d <= s:
                return a.lerp(b, d / s if s > 0 else 0.0)
            d -= s
        return pts[-1].copy()
    return at, total


class Part:
    """Geometry for one MeshPart, gathered in a bmesh."""

    def __init__(self, name, mat, sharp_deg):
        self.name, self.mat, self.sharp_deg = name, mat, sharp_deg
        self.bm = bmesh.new()

    def loft(self, rings, cap_start=True, cap_end=True, tip=None, base=None, sharp_rings=()):
        """Bridge consecutive closed rings of equal vertex count."""
        bm = self.bm
        vs = [[bm.verts.new(Vector(p)) for p in ring] for ring in rings]
        n = len(rings[0])
        for a, b in zip(vs, vs[1:]):
            for i in range(n):
                j = (i + 1) % n
                bm.faces.new((a[i], a[j], b[j], b[i]))
        if base is not None:
            bv = bm.verts.new(Vector(base))
            for i in range(n):
                bm.faces.new((vs[0][(i + 1) % n], vs[0][i], bv))
        elif cap_start:
            bm.faces.new(list(reversed(vs[0])))
        if tip is not None:
            tv = bm.verts.new(Vector(tip))
            for i in range(n):
                bm.faces.new((vs[-1][i], vs[-1][(i + 1) % n], tv))
        elif cap_end:
            bm.faces.new(vs[-1])
        for r in sharp_rings:
            ring = vs[r]
            for i in range(n):
                e = bm.edges.get((ring[i], ring[(i + 1) % n]))
                if e:
                    e.smooth = False
        return vs

    def dome(self, centre, normal, r, h, sides=8, sink=0.0006):
        """A rivet head: a low dome on a surface at centre, facing normal."""
        n = Vector(normal).normalized()
        a = n.orthogonal().normalized()
        b = n.cross(a)
        c = Vector(centre)
        rings = []
        for k, (rr, hh) in enumerate(((r, -sink), (r * 0.97, h * 0.35), (r * 0.75, h * 0.8))):
            rings.append([c + n * hh + (a * math.cos(2 * math.pi * i / sides) + b * math.sin(2 * math.pi * i / sides)) * rr
                          for i in range(sides)])
        self.loft(rings, tip=c + n * h)

    def finish(self, shift, mats):
        bm = self.bm
        bmesh.ops.translate(bm, vec=-shift, verts=bm.verts)
        bm.normal_update()
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
        thr = math.radians(self.sharp_deg)
        for e in bm.edges:
            if len(e.link_faces) == 2 and e.calc_face_angle(0.0) > thr:
                e.smooth = False
        for f in bm.faces:
            f.smooth = True
        bmesh.ops.triangulate(bm, faces=bm.faces[:], quad_method="BEAUTY", ngon_method="BEAUTY")
        lo = Vector([min(v.co[i] for v in bm.verts) for i in range(3)])
        hi = Vector([max(v.co[i] for v in bm.verts) for i in range(3)])
        tris = len(bm.faces)
        mesh = bpy.data.meshes.new(self.name)
        bm.to_mesh(mesh)
        bm.free()
        mesh.materials.append(mats[self.mat])
        obj = bpy.data.objects.new(self.name, mesh)
        bpy.context.scene.collection.objects.link(obj)
        return obj, lo, hi, tris


# --------------------------------------------------------------- greatsword
GS_BLADE = 1.12
GS_RICASSO = 0.138         # unsharpened section, ends at the lugs
GS_SHOULDER = 0.150        # blade at full width and sharp from here
GS_WIDTH = 0.0275          # half of the 5.5 cm widest point
GS_GUARD_HALF = 0.150
GS_GRIP_TOP = -0.034       # leather starts under the ferrule
GS_GRIP_BOTTOM = -0.369
GS_POMMEL_END = -0.4415


def gs_profile(z):
    """(half-width, half-thickness, fuller 0..1, sharpness 0..1) at height z."""
    if z <= GS_RICASSO:
        w, t, sharp = 0.0215, 0.0046, 0.0
    elif z <= GS_SHOULDER:
        k = (z - GS_RICASSO) / (GS_SHOULDER - GS_RICASSO)
        w, t, sharp = lerp(0.0215, GS_WIDTH, k), lerp(0.0046, 0.0044, k), k
    else:
        s = (z - GS_SHOULDER) / (GS_BLADE - GS_SHOULDER)
        w = GS_WIDTH * (1.0 - s ** 1.35)
        t = lerp(0.0044, 0.0011, s ** 0.9)
        sharp = 1.0
    # short fuller in the lower fifth only, starting in the ricasso
    f = clamp01((z - 0.020) / 0.025) * clamp01((0.235 - z) / 0.030)
    return w, t, f, sharp


def gs_section(z):
    w, t, f, sharp = gs_profile(z)
    fw = min(0.0075, w * 0.4)
    e = lerp(t * 0.55, 0.00025, sharp)            # edge half-thickness (blunt on the ricasso)
    b = lerp(0.0022, min(0.0065, w * 0.3), sharp)  # bevel width
    tb = lerp(t * 0.92, t * 0.58, sharp)          # thickness at the bevel line
    sy = t * lerp(0.96, 1.0, f)
    cy = t * lerp(1.0, 0.55, f)
    top = [(w, e), (w - b, tb), (fw, sy), (0.0, cy), (-fw, sy), (-(w - b), tb), (-w, e)]
    bottom = [(x, -y) for x, y in reversed(top)]
    return [Vector((x, y, z)) for x, y in top + bottom]


def gs_blade(p):
    zs = [0.0, 0.020, 0.045, 0.090, 0.128, GS_RICASSO, 0.144, GS_SHOULDER, 0.175, 0.205, 0.235, 0.26]
    zs += [0.30 + i * (1.06 - 0.30) / 9 for i in range(10)] + [1.09, 1.105]
    p.loft([gs_section(z) for z in zs], tip=(0, 0, GS_BLADE),
           sharp_rings=[zs.index(GS_RICASSO), zs.index(GS_SHOULDER)])


def gs_lugs(p):
    # small triangular flukes at the end of the ricasso, pointing out and a
    # little toward the guard: (x, half-height, centre z, half-thickness)
    rows = [(0.0185, 0.019, 0.123, 0.0042), (0.0215, 0.019, 0.123, 0.0042),
            (0.033, 0.0115, 0.118, 0.0036), (0.044, 0.0052, 0.113, 0.0029)]
    for side in (1, -1):
        rings = []
        for x, hz, zc, hy in rows:
            rings.append([Vector((side * x, v, zc + u)) for u, v in octagon(hz, hy, 0.35)])
        p.loft(rings, tip=(side * 0.0515, 0.0, 0.1095))


def gs_guard(p):
    centre_z = -0.004
    rise = 0.028          # quillon tips sweep toward the blade: a shallow V
    k = 0.06              # rounds the bottom of the V
    norm = math.sqrt(1 + k * k) - k
    steps = 16
    rings = []
    stations = [s / steps for s in range(-steps, steps + 1)]
    stations = [-1.018] + stations + [1.018]
    for s in stations:
        a = min(abs(s), 1.0)
        sign = 1 if s >= 0 else -1
        x = s * GS_GUARD_HALF
        z = centre_z + rise * (math.sqrt(a * a + k * k) - k) / norm
        dz = rise * a / math.sqrt(a * a + k * k) / norm / GS_GUARD_HALF * sign
        tangent = Vector((1, 0, dz)).normalized()
        normal = Vector((-tangent.z, 0, tangent.x))
        taper = lerp(1.0, 0.62, min(a / 0.8, 1.0))
        spat = clamp01((a - 0.80) / 0.20)
        h = 0.0115 * taper * (1 + 1.25 * spat ** 1.5)   # widened ...
        d = 0.0100 * lerp(1.0, 0.75, a) * (1 - 0.35 * spat)  # ... and flattened tip
        if abs(s) > 1.0:   # rounded end
            h *= 0.78
            d *= 0.75
        origin = Vector((x, 0, z))
        rings.append([origin + normal * u + Vector((0, v, 0)) for u, v in octagon(h, d, 0.35)])
    p.loft(rings)

    # central block the blade seats into: (z, half-x, half-y)
    block = [(-0.024, 0.020, 0.0135), (-0.019, 0.024, 0.0155), (0.004, 0.026, 0.0155),
             (0.010, 0.025, 0.0100), (0.016, 0.0235, 0.0068)]
    p.loft([[Vector((u, v, z)) for u, v in octagon(hx, hy, 0.3)] for z, hx, hy in block])

    # steel ferrule at the guard end of the grip
    p.loft([lathe_ring(z, r, r * 0.88, 16) for z, r in
            ((-0.016, 0.0168), (-0.0195, 0.0182), (-0.0325, 0.0182), (-0.0365, 0.0170))])


def gs_grip(p):
    sides = 12
    span = GS_GRIP_TOP - GS_GRIP_BOTTOM
    ring_z = GS_GRIP_TOP - span / 3          # raised ring a third of the way down
    n = 44
    uniform = {round(GS_GRIP_TOP - span * i / n, 6): i for i in range(n + 1)}
    extra = {round(ring_z + d, 6): -1 for d in (-0.010, -0.006, -0.003, 0.0, 0.003, 0.006, 0.010)}
    stations = sorted({**uniform, **extra}.items(), key=lambda kv: -kv[0])
    rings = []
    for z, i in stations:
        t = (GS_GRIP_TOP - z) / span
        r = lerp(0.0163, 0.0138, t)          # tapers toward the pommel
        u = abs(z - ring_z) / 0.0105
        if u < 1.0:
            r += 0.0034 * (1 - u * u) ** 1.5
        elif i % 2 == 1 and abs(z - ring_z) > 0.013:
            r += 0.0006                      # leather wrap ribs
        rings.append(lathe_ring(z, r, r * 0.88, sides, phase=t * math.pi * 3.0))
    p.loft(rings)


def gs_pommel(p):
    gb = GS_GRIP_BOTTOM
    profile = [(0.003, 0.0135), (-0.001, 0.0150), (-0.005, 0.0152), (-0.008, 0.0128),
               (-0.016, 0.0150), (-0.026, 0.0200), (-0.036, 0.0238), (-0.045, 0.0250),
               (-0.053, 0.0232), (-0.059, 0.0190), (-0.063, 0.0120), (-0.0645, 0.0072),
               (-0.066, 0.0068), (-0.0700, 0.0060), (-0.0715, 0.0040)]
    rings = [lathe_ring(gb + dz, r, r * 0.96, 16, phase=math.pi / 16) for dz, r in profile]
    p.loft(rings, tip=(0, 0, GS_POMMEL_END))


def build_greatsword():
    parts = [Part("Blade", "BrightSteel", 9), Part("Guard", "DarkSteel", 35), Part("Lugs", "DarkSteel", 35),
             Part("Grip", "Leather", 60), Part("Pommel", "DarkSteel", 40)]
    gs_blade(parts[0])
    gs_guard(parts[1])
    gs_lugs(parts[2])
    gs_grip(parts[3])
    gs_pommel(parts[4])
    pivot = Vector((0, 0, (GS_GRIP_TOP + GS_GRIP_BOTTOM) / 2))
    return {
        "name": "Greatsword", "file": "greatsword", "primary": "Grip", "parts": parts, "pivot": pivot,
        # hits from the blade's root at the guard (as the longsword) to the tip
        "hit": (0.0, GS_BLADE),
        "notes": {"bladeMetres": GS_BLADE, "ricassoMetres": GS_RICASSO,
                  "gripMetres": round(GS_GRIP_TOP - GS_GRIP_BOTTOM, 4),
                  "guardSpanMetres": round(2 * GS_GUARD_HALF * 1.018, 4)},
    }


# ---------------------------------------------------------------- battleaxe
AX_TOP = 1.250            # horn tip
AX_HAFT_TOP = 1.203
AX_PIVOT = 0.200          # grip centre between the hands, above the butt
AX_EYE = (1.106, 1.200)   # socket bottom / top
# blade outline in the XZ plane (x out from the haft axis toward the edge)
AX_TOP_LINE = [(0.022, 1.192), (0.045, 1.193), (0.083, 1.201), (0.120, 1.216), (0.145, 1.231), (0.161, AX_TOP)]
AX_BOTTOM_LINE = [(0.022, 1.130), (0.045, 1.130), (0.074, 1.123), (0.101, 1.106), (0.122, 1.080),
                  (0.138, 1.047), (0.147, 1.017), (0.150, 0.990)]
AX_EDGE = [(0.161, AX_TOP), (0.167, 1.215), (0.170, 1.175), (0.171, 1.130), (0.168, 1.080),
           (0.161, 1.035), (0.150, 0.990)]
AX_BEVEL = 0.885          # fraction of the way to the edge where the edge bevel starts


def ax_haft_radius(z):
    return sample([(0.022, 0.0170), (0.045, 0.0178), (0.075, 0.0182), (0.110, 0.0175), (0.170, 0.0163),
                   (0.250, 0.0160), (0.950, 0.0160), (1.100, 0.0158), (AX_HAFT_TOP, 0.0158)], z)[0]


HAFT_OVAL = 0.92          # y radius / x radius


def ax_haft(p):
    zs = [0.022, 0.045, 0.075, 0.110, 0.170, 0.250, 0.45, 0.65, 0.85, 0.950, 1.100, 1.200]
    rings = [lathe_ring(z, ax_haft_radius(z), ax_haft_radius(z) * HAFT_OVAL, 16) for z in zs]
    r = ax_haft_radius(AX_HAFT_TOP) * 0.93
    rings.append(lathe_ring(AX_HAFT_TOP, r, r * HAFT_OVAL, 16))
    p.loft(rings)


def ax_butt(p):
    rows = [(0.042, 0.0187), (0.0395, 0.0194), (0.0335, 0.0194), (0.031, 0.0188), (0.012, 0.0186),
            (0.005, 0.0168), (0.0015, 0.0118)]
    p.loft([lathe_ring(z, r, r * 0.93, 16) for z, r in rows], tip=(0, 0, 0.0), cap_start=True)


def ax_langets(p):
    """Steel straps down the haft from the socket, front (+X) and back (-X), riveted."""
    top, end = AX_EYE[0] + 0.006, AX_EYE[0] - 0.150 + 0.006
    rows = [(top, 0.0065), (1.04, 0.0065), (end + 0.016, 0.0065), (end + 0.007, 0.0048), (end + 0.002, 0.0022)]
    thick = 0.0024
    for phi0 in (0.0, math.pi):
        rings = []
        for z, hw in rows:
            r = ax_haft_radius(z)
            a = hw / r
            ring = []
            for s, angs in ((0.995, (phi0 - a, phi0, phi0 + a)), (1 + thick / r, (phi0 + a, phi0, phi0 - a))):
                ring += [Vector((r * s * math.cos(t), r * HAFT_OVAL * s * math.sin(t), z)) for t in angs]
            rings.append(ring)
        p.loft(rings, tip=(math.cos(phi0) * ax_haft_radius(end) * 1.04, 0, end))
        for z in (1.075, 1.030, 0.985):
            r = ax_haft_radius(z) + thick
            p.dome((math.cos(phi0) * r, 0, z), (math.cos(phi0), 0, 0), 0.0034, 0.0020)


def ax_blade_point(top, bottom, edge, u, v):
    e0, e1 = edge(0.0), edge(1.0)
    q = top(u).lerp(bottom(u), v) + (edge(v) - e0.lerp(e1, v)) * (u * u)
    return q


def ax_thickness(u):
    if u <= AX_BEVEL:
        return lerp(0.011, 0.0034, (u / AX_BEVEL) ** 0.85)
    return lerp(0.0034, 0.0002, (u - AX_BEVEL) / (1 - AX_BEVEL))


def ax_head(p):
    top, _ = arc_sampler(AX_TOP_LINE)
    bottom, _ = arc_sampler(AX_BOTTOM_LINE)
    edge, _ = arc_sampler(AX_EDGE)
    us = [0.0, 0.06, 0.15, 0.27, 0.40, 0.53, 0.66, 0.78, AX_BEVEL, 0.945, 1.0]
    vs = [0.0, 0.03, 0.12, 0.25, 0.40, 0.55, 0.70, 0.82, 0.92, 0.97, 1.0]
    rings = []
    for u in us:
        t = ax_thickness(u)
        ring = []
        for side, seq in ((1, vs), (-1, list(reversed(vs)))):
            for v in seq:
                q = ax_blade_point(top, bottom, edge, u, v)
                spine = 0.7 if v in (0.0, 1.0) else 1.0
                ring.append(Vector((q.x, side * t * spine, q.y)))
        rings.append(ring)
    p.loft(rings, sharp_rings=[us.index(AX_BEVEL)])

    # eye: a rounded socket wrapped round the haft, with lipped rims
    def eye_ring(z, k):
        pts = []
        for i in range(20):
            th = 2 * math.pi * i / 20
            c, s = math.cos(th), math.sin(th)
            x = 0.00375 + 0.02725 * math.copysign(abs(c) ** 0.8, c)
            y = 0.0195 * math.copysign(abs(s) ** 0.8, s)
            pts.append(Vector((x * k, y * k, z)))
        return pts
    p.loft([eye_ring(z, k) for z, k in ((AX_EYE[0], 0.94), (AX_EYE[0] + 0.005, 1.03), (AX_EYE[0] + 0.012, 1.0),
                                       (AX_EYE[1] - 0.012, 1.0), (AX_EYE[1] - 0.005, 1.03), (AX_EYE[1], 0.95))])

    # short blunt poll, flaring a little toward its flat face, ~4 cm out the back
    zc = 1.160
    rows = [(-0.012, 0.0210, 0.0165), (-0.026, 0.0205, 0.0160), (-0.045, 0.0195, 0.0152),
            (-0.058, 0.0235, 0.0180), (-0.0625, 0.0235, 0.0180), (-0.0645, 0.0212, 0.0160)]
    p.loft([[Vector((x, v, zc + u)) for u, v in octagon(hz, hy, 0.3)] for x, hz, hy in rows])

    # small rounded lug at the back of the eye, under the poll
    c = Vector((-0.0225, 0.0, 1.122))
    rings = []
    for k in range(1, 6):
        a = math.pi * k / 6
        rings.append([c + Vector((0.009 * math.sin(a) * math.cos(2 * math.pi * i / 10) - 0.003 * math.sin(a),
                                  0.0125 * math.sin(a) * math.sin(2 * math.pi * i / 10),
                                  0.011 * math.cos(a))) for i in range(10)])
    p.loft(rings, base=c + Vector((0, 0, 0.011)), tip=c - Vector((0, 0, 0.011)))


def build_battleaxe():
    parts = [Part("Head", "WornSteel", 30), Part("Haft", "Wood", 40), Part("Langets", "Iron", 40),
             Part("ButtCap", "Iron", 40)]
    ax_head(parts[0])
    ax_haft(parts[1])
    ax_langets(parts[2])
    ax_butt(parts[3])
    _, edge_len = arc_sampler(AX_EDGE)
    edge_at, _ = arc_sampler(AX_EDGE)
    mid = edge_at(0.5)
    return {
        "name": "Battleaxe", "file": "battleaxe", "primary": "Haft", "parts": parts,
        "pivot": Vector((0, 0, AX_PIVOT)),
        "hit": None,  # the head's own extent along the haft, measured after the build
        "edge": {"mid": (mid.x, mid.y), "arc": edge_len, "top": AX_EDGE[0][1], "bottom": AX_EDGE[-1][1]},
        "notes": {"haftMetres": AX_HAFT_TOP, "pivotAboveButtMetres": AX_PIVOT,
                  "hornAboveHaftMetres": round(AX_TOP - AX_HAFT_TOP, 4),
                  "edgeOutFromAxisMetres": round(mid.x, 4),
                  "edgeTopToBeardMetres": round(math.dist(AX_EDGE[0], AX_EDGE[-1]), 4),
                  "pollBackFromEyeMetres": 0.041, "langetMetres": 0.150},
    }


# ------------------------------------------------------------------- messer
# A one-handed Grosses Messer: single edge (+X), straight spine (-X) with a
# clipped point, a narrow fuller by the spine, a straight cross with a nagel
# on one flat, a slab grip on a full tang and a beaked steel pommel cap.
MS_BLADE = 0.78            # guard to tip
MS_CLIP = 0.672            # the spine starts to drop to the point here
MS_BELLY = 0.58            # the edge starts to curve up to the point here
MS_TIP_X = -0.0010         # the point, a little toward the spine
MS_FULLER_END = 0.47       # about 60% of the blade
MS_GUARD_HALF = 0.100
MS_GUARD_Z = -0.004        # centre of the cross bar
MS_GRIP_TOP = -0.0115      # under the guard block
MS_POMMEL_TOP = -0.1415    # 0.13 m of grip in between
MS_NAGEL_SIDE = -1         # the nagel sticks out on the -Y flat (Roblox +Z)
MS_NAGEL_OUT = 0.038       # from the blade's centre plane, ~3.5 cm out from the flat


def ms_outline(z):
    """(spine x, edge x) of the blade at height z."""
    if z <= MS_CLIP:
        xs = -0.021
    else:
        c = (z - MS_CLIP) / (MS_BLADE - MS_CLIP)
        xs = lerp(-0.021, MS_TIP_X, c ** 0.92)   # a straight, faintly hollow clip
    edge_belly = 0.021 + 0.0092 * (min(z, MS_BELLY) / MS_BELLY) ** 1.2
    if z <= MS_BELLY:
        xe = edge_belly
    else:
        s = (z - MS_BELLY) / (MS_BLADE - MS_BELLY)
        xe = MS_TIP_X + (edge_belly - MS_TIP_X) * (1 - s ** 1.9)
    return xs, xe


def ms_section(z):
    xs, xe = ms_outline(z)
    w = xe - xs
    if z <= 0.70:
        ts = lerp(0.0030, 0.0013, (z / 0.70) ** 0.9)    # half-thickness at the spine
    else:
        ts = lerp(0.0013, 0.0007, (z - 0.70) / (MS_BLADE - 0.70))
    sharp = clamp01((z - 0.012) / 0.030)
    b = w * 0.16                                       # edge bevel width
    tb = ts * 0.36                                     # half-thickness at the bevel line
    e = lerp(tb * 0.8, 0.00022, sharp)                 # half-thickness at the edge
    f = clamp01((z - 0.022) / 0.025) * clamp01((MS_FULLER_END - z) / 0.045)

    def flat(x):                                       # the wedge from spine to bevel line
        return lerp(ts, tb, (x - xs) / (w - b))
    x_in, x_c, x_out = xs + w * 0.085, xs + w * 0.155, xs + w * 0.225
    ch = min(0.0007, w * 0.05)
    top = [(xe, e), (xe - b, tb), (x_out, flat(x_out)), (x_c, flat(x_c) * lerp(1.0, 0.5, f)),
           (x_in, flat(x_in)), (xs + ch, ts), (xs, ts * 0.65)]
    bottom = [(x, -y) for x, y in reversed(top)]
    return [Vector((x, y, z)) for x, y in top + bottom]


def ms_blade(p):
    zs = [0.0, 0.012, 0.022, 0.032, 0.047, 0.08, 0.13, 0.19, 0.25, 0.31, 0.37, 0.425, 0.47,
          0.50, 0.54, MS_BELLY, 0.615, 0.645, MS_CLIP, 0.69, 0.708, 0.725, 0.741, 0.755, 0.766, 0.774]
    p.loft([ms_section(z) for z in zs], tip=(MS_TIP_X, 0, MS_BLADE), sharp_rings=[zs.index(MS_CLIP)])


def ms_guard(p):
    # straight cross bar along X, its ends turning up a little toward the blade
    steps = 14
    stations = [-1.02] + [s / steps for s in range(-steps, steps + 1)] + [1.02]
    rings = []
    for s in stations:
        a = min(abs(s), 1.0)
        sign = 1 if s >= 0 else -1
        k = clamp01((a - 0.45) / 0.55)
        z = MS_GUARD_Z + 0.011 * k * k
        dz = 0.011 * 2 * k / 0.55 / MS_GUARD_HALF * sign if k > 0 else 0.0
        tangent = Vector((1, 0, dz)).normalized()
        normal = Vector((-tangent.z, 0, tangent.x))
        knob = clamp01((a - 0.86) / 0.14)
        h = lerp(0.0056, 0.0040, a) * (1 + 0.35 * math.sin(math.pi * knob))   # a small swell at the ends
        d = lerp(0.0052, 0.0040, a) * (1 + 0.25 * math.sin(math.pi * knob))
        if abs(s) > 1.0:
            h *= 0.72
            d *= 0.72
        origin = Vector((s * MS_GUARD_HALF, 0, z))
        rings.append([origin + normal * u + Vector((0, v, 0)) for u, v in octagon(h, d, 0.35)])
    p.loft(rings)

    # block the blade seats into, wide enough under it to cap the grip: (z, half-x, half-y)
    block = [(MS_GRIP_TOP, 0.0170, 0.0124), (-0.0088, 0.0205, 0.0128), (-0.0045, 0.0235, 0.0108),
             (0.0040, 0.0238, 0.0086), (0.0080, 0.0230, 0.0058), (0.0105, 0.0224, 0.0043)]
    p.loft([[Vector((u, v, z)) for u, v in octagon(hx, hy, 0.3)] for z, hx, hy in block])

    # the nagel: a short bar out of the block on one flat, its end turned toward the blade
    rings = []
    ys = [0.006, 0.012, 0.018, 0.024, 0.029, 0.033, MS_NAGEL_OUT - 0.0025, MS_NAGEL_OUT - 0.0008]
    for y in ys:
        k = (y - ys[0]) / (MS_NAGEL_OUT - ys[0])
        zc = MS_GUARD_Z + 0.011 * k * k
        hx = lerp(0.0046, 0.0034, k)
        hz = lerp(0.0054, 0.0040, k)
        if y >= MS_NAGEL_OUT - 0.001:
            hx, hz = hx * 0.7, hz * 0.7
        rings.append([Vector((u, MS_NAGEL_SIDE * y, zc + v)) for u, v in octagon(hx, hz, 0.35)])
    p.loft(rings, tip=(0, MS_NAGEL_SIDE * MS_NAGEL_OUT, MS_GUARD_Z + 0.011))


# grip stations: (z, centre x, half-width along X, half-thickness along Y)
MS_GRIP = [(-0.0090, 0.0000, 0.0146, 0.0110), (-0.0200, 0.0000, 0.0149, 0.0113),
           (-0.0450, 0.0000, 0.0143, 0.0110), (-0.0700, 0.0001, 0.0137, 0.0106),
           (-0.0950, 0.0004, 0.0139, 0.0107), (-0.1170, 0.0009, 0.0146, 0.0112),
           (-0.1330, 0.0014, 0.0153, 0.0117), (-0.1460, 0.0018, 0.0157, 0.0119)]
MS_RIVETS = (-0.032, -0.077, -0.120)


def ms_slab(z, cx, hx, hy, sides=16, p=0.55, zs=None, taper=0.0):
    """Rounded-rectangle ring (a superellipse); zs, if given, is (z at -X, z at +X) for a
    slanted ring; taper thins it toward +X (1 - taper at the +X end)."""
    ring = []
    for i in range(sides):
        th = 2 * math.pi * i / sides
        c, s = math.cos(th), math.sin(th)
        u = math.copysign(abs(c) ** p, c)
        v = math.copysign(abs(s) ** p, s) * (1 - taper * max(u, 0.0))
        zz = z if zs is None else lerp(zs[0], zs[1], (u + 1) / 2)
        ring.append(Vector((cx + hx * u, hy * v, zz)))
    return ring


def ms_grip_at(z):
    return sample(MS_GRIP, z)


def ms_grip(p):
    p.loft([ms_slab(z, cx, hx, hy) for z, cx, hx, hy in MS_GRIP])


def ms_pommel(p):
    # the tang, a steel strip between the scales showing along spine and edge
    p.loft([[Vector((cx + u, v, z)) for u, v in octagon(hx + 0.0007, 0.0021, 0.3)]
            for z, cx, hx, hy in MS_GRIP])
    # three rivets through the scales, a head on each flat
    for z in MS_RIVETS:
        cx, hx, hy = ms_grip_at(z)
        for side in (1, -1):
            p.dome((cx, side * hy, z), (0, side, 0), 0.0033, 0.0014)
    # steel cap over the end of the grip, swelling into a beak toward the edge:
    # (z at the spine, z at the edge, centre x, half-width, half-thickness, thinning toward the beak)
    pt = MS_POMMEL_TOP
    rows = [(pt + 0.0005, pt + 0.0005, 0.0018, 0.0165, 0.0124, 0.0),
            (pt - 0.0020, pt - 0.0020, 0.0018, 0.0170, 0.0128, 0.0),
            (pt - 0.0150, pt - 0.0170, 0.0030, 0.0172, 0.0130, 0.05),
            (pt - 0.0270, pt - 0.0330, 0.0068, 0.0206, 0.0128, 0.25),
            (pt - 0.0350, pt - 0.0460, 0.0115, 0.0252, 0.0119, 0.45),
            (pt - 0.0395, pt - 0.0520, 0.0135, 0.0262, 0.0106, 0.55),
            (pt - 0.0420, pt - 0.0535, 0.0130, 0.0236, 0.0080, 0.55)]
    p.loft([ms_slab(0.0, cx, hx, hy, zs=(z0, z1), taper=k) for z0, z1, cx, hx, hy, k in rows])


def build_messer():
    parts = [Part("Blade", "BrightSteel", 9), Part("Guard", "DarkSteel", 35),
             Part("Grip", "Wood", 50), Part("Pommel", "DarkSteel", 40)]
    ms_blade(parts[0])
    ms_guard(parts[1])
    ms_grip(parts[2])
    ms_pommel(parts[3])
    pivot = Vector((0, 0, (MS_GRIP_TOP + MS_POMMEL_TOP) / 2))
    _, belly = ms_outline(MS_BELLY)
    return {
        "name": "Messer", "file": "messer", "primary": "Grip", "parts": parts, "pivot": pivot,
        # hits from the blade's root at the guard to the tip, as the swords
        "hit": (0.0, MS_BLADE),
        # hilt close-up from the nagel's side
        "detail": ((0, 0, 0.03), (0.9, 0.75 * MS_NAGEL_SIDE, 0.3), 0.34, -45),
        "notes": {"bladeMetres": MS_BLADE, "gripMetres": round(MS_GRIP_TOP - MS_POMMEL_TOP, 4),
                  "bladeWidthAtGuardMetres": 0.042, "bladeWidestMetres": round(belly + 0.021, 4),
                  "clipFromTipMetres": round(MS_BLADE - MS_CLIP, 4),
                  "guardSpanMetres": round(2 * MS_GUARD_HALF * 1.02, 4),
                  "nagelOutMetres": MS_NAGEL_OUT, "nagelSide": "Roblox +Z" if MS_NAGEL_SIDE < 0 else "Roblox -Z"},
    }


# ------------------------------------------------------------------- output
def make_materials():
    mats = {}
    for name, (rgb, metallic, rough, _) in MATERIALS.items():
        lin = [((c / 255 + 0.055) / 1.055) ** 2.4 if c / 255 > 0.04045 else c / 255 / 12.92 for c in rgb]
        mat = bpy.data.materials.new(name)
        mat.use_nodes = True
        bsdf = mat.node_tree.nodes.get("Principled BSDF")
        bsdf.inputs["Base Color"].default_value = (*lin, 1.0)
        bsdf.inputs["Metallic"].default_value = metallic
        bsdf.inputs["Roughness"].default_value = rough
        mat.diffuse_color = (*lin, 1.0)
        mats[name] = mat
    return mats


def rbx(v):
    """Blender (pivot space, metres) -> Roblox asset axes, studs."""
    return [round(v.x * STUDS_PER_M, 4) + 0.0, round(v.z * STUDS_PER_M, 4) + 0.0, round(-v.y * STUDS_PER_M, 4) + 0.0]


def rbx_size(v):
    return [round(v.x * STUDS_PER_M, 4), round(v.z * STUDS_PER_M, 4), round(v.y * STUDS_PER_M, 4)]


def read_glb(path):
    """Per mesh node: (bbox centre, size) in glTF axes (metres) and triangle count."""
    with open(path, "rb") as fh:
        data = fh.read()
    magic, _, _ = struct.unpack_from("<III", data, 0)
    assert magic == 0x46546C67, "not a GLB"
    n, kind = struct.unpack_from("<II", data, 12)
    assert kind == 0x4E4F534A
    gltf = json.loads(data[20:20 + n])
    out = {}
    for node in gltf["nodes"]:
        if "mesh" not in node:
            continue
        assert "rotation" not in node and "scale" not in node, "unexpected node transform"
        t = Vector(node.get("translation", [0, 0, 0]))
        lo, hi, tris = Vector((1e9,) * 3), Vector((-1e9,) * 3), 0
        for prim in gltf["meshes"][node["mesh"]]["primitives"]:
            acc = gltf["accessors"][prim["attributes"]["POSITION"]]
            lo = Vector([min(a, b) for a, b in zip(lo, acc["min"])])
            hi = Vector([max(a, b) for a, b in zip(hi, acc["max"])])
            tris += gltf["accessors"][prim["indices"]]["count"] // 3
        out[node["name"]] = ((lo + hi) / 2 + t, hi - lo, tris)
    return out


def render_views(out_dir, length, mid_z, detail):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 40
    scene.cycles.device = "CPU"
    try:
        scene.cycles.use_denoising = True
    except Exception:
        pass
    for attr in dir(scene.render):
        if attr.startswith("use_stamp"):
            try:
                setattr(scene.render, attr, False)
            except Exception:
                pass
    scene.view_settings.view_transform = "Standard"
    world = bpy.data.worlds.new("World")
    world.use_nodes = True
    nt = world.node_tree
    bg = nt.nodes["Background"]
    coord = nt.nodes.new("ShaderNodeTexCoord")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    ramp = nt.nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].position = 0.25
    ramp.color_ramp.elements[0].color = (0.03, 0.03, 0.035, 1)
    ramp.color_ramp.elements[1].position = 0.75
    ramp.color_ramp.elements[1].color = (1, 1, 1, 1)
    mapr = nt.nodes.new("ShaderNodeMapRange")
    mapr.inputs["From Min"].default_value = -1.0
    mapr.inputs["From Max"].default_value = 1.0
    nt.links.new(coord.outputs["Generated"], sep.inputs[0])
    nt.links.new(sep.outputs["X"], mapr.inputs["Value"])
    nt.links.new(mapr.outputs["Result"], ramp.inputs["Fac"])
    nt.links.new(ramp.outputs["Color"], bg.inputs["Color"])
    bg.inputs[1].default_value = 1.0
    scene.world = world
    scene.render.film_transparent = False

    sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
    sun.data.energy = 3.0
    sun.rotation_euler = (math.radians(50), math.radians(10), math.radians(30))
    scene.collection.objects.link(sun)
    cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam"))
    cam.data.type = "ORTHO"
    scene.collection.objects.link(cam)
    scene.camera = cam

    def shoot(name, target, direction, scale, res, roll_deg=0.0):
        d = Vector(direction).normalized()
        cam.location = Vector(target) + d * 4.0
        cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
        cam.rotation_euler.rotate_axis("Z", math.radians(roll_deg))
        if scale is None:
            # fit the whole weapon: its extent across the camera, with a margin
            rot = cam.rotation_euler.to_matrix()
            ax, ay = rot.col[0], rot.col[1]
            xs = [v.dot(ax) for v in verts]
            ys = [v.dot(ay) for v in verts]
            w, h = max(xs) - min(xs), max(ys) - min(ys)
            aspect = res[0] / res[1]
            scale = 1.08 * (max(w, h * aspect) if aspect >= 1 else max(h, w / aspect))
            cam.location = ax * (max(xs) + min(xs)) / 2 + ay * (max(ys) + min(ys)) / 2 + d * 4.0
            print(f"FRAME {name}: extent {w:.3f} x {h:.3f} m, ortho scale {scale:.3f}")
        cam.data.ortho_scale = scale
        scene.render.resolution_x, scene.render.resolution_y = res
        scene.render.resolution_percentage = 100
        path = os.path.join(out_dir, "renders", name)
        scene.render.filepath = path
        bpy.ops.render.render(write_still=True)
        return path

    verts = [o.matrix_world @ v.co for o in scene.objects if o.type == "MESH" for v in o.data.vertices]
    mid = (0, 0, mid_z)
    shots = [
        shoot("full_flat.png", mid, (0.15, -1, 0.1), None, (800, 800), roll_deg=-45),
        shoot("detail.png", detail[0], detail[1], detail[2], (800, 800), roll_deg=detail[3]),
        shoot("full_edge.png", mid, (1, -0.12, 0.05), None, (300, 800)),
    ]
    # contact sheet: the three renders side by side
    imgs = [bpy.data.images.load(p) for p in shots]
    width = sum(i.size[0] for i in imgs)
    height = max(i.size[1] for i in imgs)
    sheet = [0.0] * (width * height * 4)
    x0 = 0
    for img in imgs:
        w, h = img.size
        px = [0.0] * (w * h * 4)
        img.pixels.foreach_get(px)
        for y in range(h):
            sheet[(y * width + x0) * 4:(y * width + x0 + w) * 4] = px[y * w * 4:(y + 1) * w * 4]
        x0 += w
    out = bpy.data.images.new("sheet", width, height, alpha=True)
    out.pixels.foreach_set(sheet)
    out.filepath_raw = os.path.join(out_dir, "renders", "sheet.png")
    out.file_format = "PNG"
    out.save()
    for img in imgs:
        bpy.data.images.remove(img)


def build_weapon(builder, root, do_render):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.unit_settings.system = "METRIC"
    scene.unit_settings.scale_length = 1.0
    mats = make_materials()
    spec = builder()
    out_dir = os.path.join(root, spec["file"])
    os.makedirs(os.path.join(out_dir, "renders"), exist_ok=True)
    pivot = spec["pivot"]

    objs, entries, bounds = [], [], {}
    for part in spec["parts"]:
        obj, lo, hi, tris = part.finish(pivot, mats)
        objs.append(obj)
        bounds[part.name] = (lo, hi)
        rgb, _, _, rbx_mat = MATERIALS[part.mat]
        entries.append({"name": part.name, "material": part.mat, "color": list(rgb), "robloxMaterial": rbx_mat,
                        "offset": rbx((lo + hi) / 2), "size": rbx_size(hi - lo), "tris": tris})
    lo_all = Vector([min(b[0][i] for b in bounds.values()) for i in range(3)])
    hi_all = Vector([max(b[1][i] for b in bounds.values()) for i in range(3)])
    length = hi_all.z - lo_all.z
    S = STUDS_PER_M

    attrs = {}
    if spec.get("hit"):   # a sword: hits along the blade from its root to the tip
        base, tip = (z - pivot.z for z in spec["hit"])
        attrs["BladeBase"] = round(base * S, 4)
        attrs["BladeTip"] = round(tip * S, 4)
        assert abs(bounds["Blade"][1].z - tip) < 1e-6, "blade tip is not where the hit range ends"
    else:
        lo_h, hi_h = bounds["Head"]
        edge = spec["edge"]
        attrs["BladeBase"] = round(lo_h.z * S, 4)
        attrs["BladeTip"] = round(hi_h.z * S, 4)
        attrs["EdgeOffset"] = round(edge["mid"][0] * S, 4)
        attrs["EdgeLength"] = round((edge["top"] - edge["bottom"]) * S, 4)
        # the cutting edge must be the head's outermost +X extent (the Up side)
        print(f"HEAD x {lo_h.x:.4f}..{hi_h.x:.4f} m, edge middle x {edge['mid'][0]:.4f} m, edge arc {edge['arc']:.4f} m")
        assert abs(hi_h.x - max(x for x, _ in AX_EDGE)) < 0.002 and lo_h.x < 0 < hi_h.x

    manifest = {
        "weapon": spec["name"],
        "units": "studs",
        "studsPerMetre": S,
        "axes": "Roblox asset axes (Blender x, z, -y): tip / head +Y, cutting edge +X, flats +/-Z. "
                "Offsets are bounding-box centres relative to the pivot (grip centre).",
        "pivot": {"position": [0, 0, 0], "lookVector": [0, 1, 0], "upVector": [1, 0, 0], "rightVector": [0, 0, -1]},
        "primary": spec["primary"],
        "lengthMetres": round(length, 4),
        "length": round(length * S, 4),
        "tipFromPivot": round(hi_all.z * S, 4),
        "buttFromPivot": round(lo_all.z * S, 4),
        "attributes": attrs,
        "notes": spec["notes"],
        "tris": sum(e["tris"] for e in entries),
        "parts": entries,
    }
    for e in entries:
        print(f"PART {spec['name']}.{e['name']}: {e['tris']} tris, offset {e['offset']}, size {e['size']}")
    print(f"WEAPON {spec['name']}: length {length:.4f} m = {length * S:.4f} studs, tris {manifest['tris']}, attrs {attrs}")

    bpy.ops.object.select_all(action="DESELECT")
    for obj in objs:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    glb = os.path.join(out_dir, spec["file"] + ".glb")
    bpy.ops.export_scene.gltf(filepath=glb, export_format="GLB", use_selection=True, export_apply=True)

    # read the GLB back: every mesh where the manifest says, in Roblox axes
    worst = 0.0
    nodes = read_glb(glb)
    for e in entries:
        c, s, tris = nodes[e["name"]]
        worst = max(worst, max(abs(a * S - b) for a, b in zip(c, e["offset"])),
                    max(abs(a * S - b) for a, b in zip(s, e["size"])))
        assert tris == e["tris"], f"{e['name']}: glb has {tris} tris, built {e['tris']}"
    assert set(nodes) == {e["name"] for e in entries}, f"glb nodes {sorted(nodes)}"
    print(f"GLB CHECK {spec['name']}: {len(nodes)} meshes, worst offset/size difference {worst:.5f} studs")
    assert worst < 1e-3
    manifest["glbCheckWorst"] = round(worst, 6)
    with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8", newline="\n") as fh:
        json.dump(manifest, fh, indent=1)
        fh.write("\n")

    if do_render:
        mid_z = (hi_all.z + lo_all.z) / 2
        if spec.get("detail"):
            detail = spec["detail"]
        elif spec.get("hit"):
            detail = ((0, 0, 0.06), (0.55, -1, 0.35), 0.62, -45)
        else:
            detail = ((0.06, 0, 0.92), (0.45, -1, 0.3), 0.36, 0)
        render_views(out_dir, length, mid_z, detail)
    # renders first, so the PNG metadata carries no file path
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(out_dir, spec["file"] + ".blend"))
    return manifest


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    flags = [a for a in argv if a.startswith("--")]
    paths = [a for a in argv if not a.startswith("--")]
    only = None
    if "--only" in argv:
        only = argv[argv.index("--only") + 1].lower()
        paths = [p for p in paths if p.lower() != only]
    root = os.path.abspath(paths[0]) if paths else os.path.abspath("assets/weapons")
    for builder in (build_greatsword, build_battleaxe, build_messer):
        if only and only not in builder.__name__:
            continue
        build_weapon(builder, root, "--no-render" not in flags)
    print("DONE")


if __name__ == "__main__":
    main()
