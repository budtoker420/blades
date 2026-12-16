"""Builds the plate, leather and hunter armour sets for the R6 avatar and exports them.

Run headless:
    blender --background --factory-startup --python tools/blender/build_armor.py -- <out_dir> [--no-render] [--only=Hunter]

--only=<Set>[,<Set>] builds just those sets: their .glb files, their entries in
manifest.json (the other sets' entries are kept) and renders named
<set>_front.png and so on.

Units are studs (1 Blender unit = 1 stud). The figure stands at rest with the
Torso centre at the origin, +Z up, facing +Y, its right arm at +X; glTF's
Y-up conversion then lands it in Roblox facing -Z with the right arm at +X.

Every piece belongs to one R6 limb and is rigid with it. There is one object
per limb and material, named <Set>_<Limb>_<Material>, with its origin at the
limb's centre. manifest.json lists, for each object, where its bounding box
sits relative to the limb centre (Roblox axes), so the Studio import can put
each MeshPart back exactly and weld it to the limb with no offset guessing.
After a build, `python tools/blender/gen_install.py` copies the manifest into
tools/studio/install_armor.luau.

Each limb's armour must hide its own body part at rest and in motion (the
neighbours that hide some faces at rest move away). tools/blender/check_armor.py
measures that: run it after any shape change. Corner radii of the tubes that
wrap a body box are held down by `cover` so the box's edges stay inside.
"""

import json
import math
import os
import random
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector

LIMBS = {
    "Head": Vector((0.0, 0.0, 1.5)),
    "Torso": Vector((0.0, 0.0, 0.0)),
    "Right Arm": Vector((1.5, 0.0, 0.0)),
    "Left Arm": Vector((-1.5, 0.0, 0.0)),
    "Right Leg": Vector((0.5, 0.0, -2.0)),
    "Left Leg": Vector((-0.5, 0.0, -2.0)),
}

# name: (sRGB colour, metallic, roughness, Roblox material)
MATERIALS = {
    "Steel": ((176, 181, 189), 1.0, 0.30, "Metal"),
    "Etched": ((92, 96, 104), 1.0, 0.45, "Metal"),
    "Brass": ((176, 138, 62), 1.0, 0.40, "Metal"),
    "Mail": ((104, 108, 114), 1.0, 0.55, "Metal"),
    "Void": ((8, 8, 10), 0.0, 0.9, "SmoothPlastic"),
    "Strap": ((70, 44, 26), 0.0, 0.7, "Leather"),
    "Leather": ((30, 27, 28), 0.0, 0.6, "Leather"),
    "Red": ((128, 22, 24), 0.0, 0.85, "Fabric"),
    "Patch": ((98, 98, 104), 0.0, 0.9, "Fabric"),
    "Fur": ((52, 48, 46), 0.0, 1.0, "Fabric"),
    "Pelt": ((46, 43, 42), 0.0, 1.0, "Fabric"),
    "PeltLight": ((126, 120, 112), 0.0, 1.0, "Fabric"),
    "Cowl": ((62, 96, 138), 0.0, 0.9, "Fabric"),
    "CowlShade": ((40, 66, 100), 0.0, 0.9, "Fabric"),
    "Hide": ((38, 28, 22), 0.0, 0.6, "Leather"),
    "Buckskin": ((164, 120, 72), 0.0, 0.7, "Leather"),
    "Boot": ((128, 104, 70), 0.0, 0.7, "Leather"),
    "Hose": ((100, 72, 48), 0.0, 0.9, "Fabric"),
    "HoseBand": ((158, 130, 92), 0.0, 0.9, "Fabric"),
}
FLAT_SHADED = {"Mail", "Fur", "Pelt", "PeltLight"}

X_AXES = Matrix(((0, 0, 1), (1, 0, 0), (0, 1, 0)))  # tube runs along world X; theta 0 = front, 90 = up
Y_AXES = Matrix(((0, 1, 0), (0, 0, 1), (1, 0, 0)))  # tube runs along world Y; theta 0 = up, 90 = +X

PARTS = {}  # (limb, material) -> bmesh, for the set being built


def target(tgt):
    if tgt not in PARTS:
        PARTS[tgt] = bmesh.new()
    return PARTS[tgt]


def commit(tgt, bm):
    me = bpy.data.meshes.new("tmp")
    bm.to_mesh(me)
    bm.free()
    target(tgt).from_mesh(me)
    bpy.data.meshes.remove(me)


def solidify(bm, t):
    """Give an open shell an inner wall t studs inside, and close the rims."""
    bm.normal_update()
    faces = list(bm.faces)
    verts = list(bm.verts)
    rim = []
    for e in bm.edges:
        if len(e.link_faces) == 1:
            for loop in e.link_faces[0].loops:
                if loop.edge == e:
                    rim.append((loop.vert, loop.link_loop_next.vert))
    dup = {v: bm.verts.new(v.co - v.normal * t) for v in verts}
    for f in faces:
        bm.faces.new([dup[v] for v in reversed(f.verts)])
    for a, b in rim:
        bm.faces.new((b, a, dup[a], dup[b]))


def add_grid(tgt, rows, closed, thick=0.0, cap_lo=False, cap_hi=False):
    """rows[v][u] of points; u runs counter-clockwise seen from the far end."""
    bm = bmesh.new()
    vr = [[bm.verts.new(p) for p in row] for row in rows]
    n = len(rows[0])
    for a, b in zip(vr, vr[1:]):
        for i in range(n if closed else n - 1):
            j = (i + 1) % n
            bm.faces.new((a[i], a[j], b[j], b[i]))
    if thick > 0:
        solidify(bm, thick)
    if cap_lo:
        bm.faces.new(list(reversed(vr[0])))
    if cap_hi:
        bm.faces.new(vr[-1])
    commit(tgt, bm)


def dome(tgt, p, n, r, h=None, sides=6):
    """A rivet or stud: a low dome sitting on the surface at p."""
    h = r * 0.8 if h is None else h
    n = n.normalized()
    u = n.orthogonal().normalized()
    v = n.cross(u)
    rows = []
    for rad, up in ((r, -0.01), (r, h * 0.25), (r * 0.62, h * 0.8)):
        rows.append([p + n * up + (u * math.cos(2 * math.pi * k / sides) + v * math.sin(2 * math.pi * k / sides)) * rad
                     for k in range(sides)])
    bm = bmesh.new()
    vr = [[bm.verts.new(q) for q in row] for row in rows]
    for a, b in zip(vr, vr[1:]):
        for i in range(sides):
            j = (i + 1) % sides
            bm.faces.new((a[i], a[j], b[j], b[i]))
    tip = bm.verts.new(p + n * h)
    for i in range(sides):
        bm.faces.new((vr[-1][i], vr[-1][(i + 1) % sides], tip))
    commit(tgt, bm)


def strip(tgt, frames, width, height, sink=0.015, taper=0.75, closed=False, heights=None):
    """A raised band following surface frames [(point, normal), ...]."""
    n = len(frames)
    rows = []
    for i, (p, nr) in enumerate(frames):
        if closed:
            t = frames[(i + 1) % n][0] - frames[i - 1][0]
        else:
            t = frames[min(i + 1, n - 1)][0] - frames[max(i - 1, 0)][0]
        b = nr.cross(t)
        if b.length < 1e-9:
            b = nr.orthogonal()
        b.normalize()
        h = height * (heights(i / max(n - 1, 1)) if heights else 1.0)
        w = width / 2
        rows.append([p - b * w - nr * sink, p + b * w - nr * sink,
                     p + b * w * taper + nr * h, p - b * w * taper + nr * h])
    bm = bmesh.new()
    vr = [[bm.verts.new(q) for q in row] for row in rows]
    pairs = list(zip(vr, vr[1:])) + ([(vr[-1], vr[0])] if closed else [])
    for a, b in pairs:
        for i in range(4):
            j = (i + 1) % 4
            bm.faces.new((a[i], a[j], b[j], b[i]))
    if not closed:
        bm.faces.new(list(reversed(vr[0])))
        bm.faces.new(vr[-1])
    commit(tgt, bm)


def S(z, hx, hy=None, hyb=None, r=0.2, cx=0.0, cy=0.0, bulge=0.0, ridge=0.0, rw=0.3, bulgeb=0.0):
    hy = hx if hy is None else hy
    hyb = hy if hyb is None else hyb
    return dict(z=z, hx=hx, hyf=hy, hyb=hyb, r=r, cx=cx, cy=cy, bulge=bulge, ridge=ridge, rw=rw, bulgeb=bulgeb)


def corner_cap(hx, hy, a, b, m):
    """The largest corner radius for which a rounded rectangle of half-size
    hx x hy still holds the point (a, b) at least m inside its corner arc."""
    dx, dy = a - hx, b - hy
    s = dx + dy + m
    disc = s * s - (dx * dx + dy * dy - m * m)
    return max(-s + math.sqrt(disc), 0.0) if disc >= 0 else 0.0


class Tube:
    """A lofted tube of rounded-rectangle (or elliptical) sections along its
    local Z. theta is in degrees: 0 = local +X, 90 = local +Y. With the
    default axes local = world, so 90 is the figure's front and, on a right
    limb, 0 is its outer side."""

    KEYS = ("hx", "hyf", "hyb", "r", "cx", "cy", "bulge", "ridge", "rw", "bulgeb")

    def __init__(self, stations, origin=(0, 0, 0), axes=None, linear=False, ell=False, warp=None, rib=None, cover=None):
        self.st = sorted(stations, key=lambda s: s["z"])
        self.origin = Vector(origin)
        self.axes = axes or Matrix.Identity(3)
        self.linear = linear
        self.ell = ell
        self.warp = warp
        self.rib = rib
        # cover=(a, b, margin, z0, z1): between local z0 and z1 the corner radius
        # is held down so the section still contains a body box of half-size
        # a x b (centred on the tube) with that margin at its corners: the
        # limb's vertical box edges stay inside the steel
        self.cover = cover
        self.z0 = self.st[0]["z"]
        self.z1 = self.st[-1]["z"]
        zs = [s["z"] for s in self.st]
        self.tan = []
        for i in range(len(zs)):
            a, b = max(i - 1, 0), min(i + 1, len(zs) - 1)
            self.tan.append({k: (self.st[b][k] - self.st[a][k]) / (zs[b] - zs[a]) if b > a else 0.0 for k in self.KEYS})

    def params(self, z):
        st = self.st
        z = min(max(z, self.z0), self.z1)
        i = 0
        while i < len(st) - 2 and z > st[i + 1]["z"]:
            i += 1
        a, b = st[i], st[i + 1]
        d = b["z"] - a["z"]
        t = (z - a["z"]) / d
        if self.linear:
            return {k: a[k] + (b[k] - a[k]) * t for k in self.KEYS}
        t2, t3 = t * t, t * t * t
        h00, h10, h01, h11 = 2 * t3 - 3 * t2 + 1, t3 - 2 * t2 + t, -2 * t3 + 3 * t2, t3 - t2
        return {k: h00 * a[k] + h10 * d * self.tan[i][k] + h01 * b[k] + h11 * d * self.tan[i + 1][k] for k in self.KEYS}

    def local(self, th, z):
        p = self.params(z)
        c, s = math.cos(math.radians(th)), math.sin(math.radians(th))
        hx = p["hx"]
        hy = p["hyf"] if s >= 0 else p["hyb"]
        ca, sa = abs(c), abs(s)
        if self.ell:
            rho = 1.0 / math.sqrt((ca / hx) ** 2 + (sa / hy) ** 2)
        else:
            r = max(min(p["r"], hx, hy), 0.0)
            if self.cover and self.cover[3] <= z <= self.cover[4]:
                r = min(r, corner_cap(hx, hy, *self.cover[:3]))
            rho = None
            if ca > 1e-9 and hx / ca * sa <= hy - r:
                rho = hx / ca
            elif sa > 1e-9 and hy / sa * ca <= hx - r:
                rho = hy / sa
            else:
                kx, ky = hx - r, hy - r
                b = ca * kx + sa * ky
                rho = b + math.sqrt(max(b * b - (kx * kx + ky * ky - r * r), 0.0))
        if self.rib:
            period, amp = self.rib
            rho += amp * (abs(((z / period) % 1.0) - 0.5) * 2.0 - 0.5)
        x, y = rho * c, rho * s
        shape = math.cos(math.pi / 2 * min(1.0, abs(x) / hx)) ** 1.3
        if s >= 0:
            y += p["bulge"] * shape + p["ridge"] * max(0.0, 1.0 - abs(x) / p["rw"])
        else:
            y -= p["bulgeb"] * shape
        v = Vector((x + p["cx"], y + p["cy"], z))
        if self.warp:
            v = self.warp(v, th)
        return v

    def pt(self, th, z):
        return self.origin + self.axes @ self.local(th, z)

    def frame(self, th, z):
        dz = 0.004
        a = self.pt(th + 0.5, z) - self.pt(th - 0.5, z)
        b = self.pt(th, min(z + dz, self.z1)) - self.pt(th, max(z - dz, self.z0))
        n = a.cross(b)
        if n.length < 1e-12:
            n = self.axes @ Vector((math.cos(math.radians(th)), math.sin(math.radians(th)), 0))
        return self.pt(th, z), n.normalized()

    def frames(self, path, step_deg=6.0, step_z=0.07):
        out = []
        for (t0, z0), (t1, z1) in zip(path, path[1:]):
            n = max(1, int(math.ceil(max(abs(t1 - t0) / step_deg, abs(z1 - z0) / step_z))))
            for k in range(n):
                f = k / n
                out.append(self.frame(t0 + (t1 - t0) * f, z0 + (z1 - z0) * f))
        out.append(self.frame(*path[-1]))
        return out

    def rings(self, nz):
        zs = {round(s["z"], 5) for s in self.st}
        if not self.linear:
            zs |= {round(self.z0 + (self.z1 - self.z0) * k / nz, 5) for k in range(nz + 1)}
        zs = sorted(zs)
        keep = [zs[0]]
        for z in zs[1:]:
            if z - keep[-1] > 0.012 or z == zs[-1]:
                if z == zs[-1] and z - keep[-1] <= 0.012 and len(keep) > 1:
                    keep[-1] = z
                else:
                    keep.append(z)
        return keep

    def corner_knots(self, z, step):
        """Per quadrant, how parameter angles 0..90 map onto the section's true
        angles so that a vertex lands on each corner arc's start, middle and
        end: [(t, theta), ...] measured from the quadrant's X-axis edge."""
        p = self.params(z)
        out = []
        for hy in (p["hyf"], p["hyf"], p["hyb"], p["hyb"]):
            hx = p["hx"]
            r = max(min(p["r"], hx, hy), 0.0)
            if self.cover and self.cover[3] <= z <= self.cover[4]:
                r = min(r, corner_cap(hx, hy, *self.cover[:3]))
            k = math.sqrt(0.5)
            a = math.degrees(math.atan2(hy - r + r * k, hx - r + r * k))
            s = math.degrees(math.atan2(hy - r, hx))
            e = math.degrees(math.atan2(hy, hx - r))
            if e - s > 1.0 and 0 < s and e < 90:
                out.append([(0, 0.0), (45 - step, s), (45, a), (45 + step, e), (90, 90.0)])
            else:
                out.append([(0, 0.0), (45, a), (90, 90.0)])
        return out

    def shell(self, tgt, th0=0.0, th1=360.0, nth=28, nz=8, thick=0.0, cap_lo=False, cap_hi=False, zr=None):
        """zr=(z0, z1) builds only that stretch of the tube."""
        closed = th1 - th0 >= 359.999
        count = nth if closed else nth + 1
        zs = self.rings(nz)
        if zr:
            zs = [zr[0]] + [z for z in zs if zr[0] + 0.012 < z < zr[1] - 0.012] + [zr[1]]
        if closed and self.cover and not self.ell and nth % 8 == 0:
            # put vertices on every corner arc (start, middle, end), ring by
            # ring, so no chord cuts across a corner the cover keeps outside
            # the body box
            step = 360.0 / nth

            def along(knots, f):
                for (t0, a0), (t1, a1) in zip(knots, knots[1:]):
                    if f <= t1 + 1e-9:
                        return a0 + (a1 - a0) * (f - t0) / (t1 - t0)
                return 90.0

            rows = []
            for z in zs:
                kn = self.corner_knots(z, step)
                ths = []
                for i in range(count):
                    t = 360.0 * i / nth
                    q = int(t // 90) % 4
                    f = t - 90 * q
                    if q == 0:
                        th = along(kn[0], f)
                    elif q == 1:
                        th = 180.0 - along(kn[1], 90.0 - f)
                    elif q == 2:
                        th = 180.0 + along(kn[2], f)
                    else:
                        th = 360.0 - along(kn[3], 90.0 - f)
                    ths.append(th)
                rows.append([self.pt(th0 + th, z) for th in ths])
        else:
            rows = [[self.pt(th0 + (th1 - th0) * i / nth, z) for i in range(count)] for z in zs]
        add_grid(tgt, rows, closed, thick, cap_lo, cap_hi)

    def band(self, tgt, z, width, height, th0=0.0, th1=360.0, step=8.0, **kw):
        if th1 - th0 >= 359.999:
            n = int(round(360 / step))
            strip(tgt, [self.frame(th0 + 360.0 * k / n, z) for k in range(n)], width, height, closed=True, **kw)
        else:
            strip(tgt, self.frames([(th0, z), (th1, z)], step_deg=step), width, height, **kw)

    def line(self, tgt, path, width, height, **kw):
        strip(tgt, self.frames(path), width, height, **kw)

    def plate(self, tgt, th, z, w, h, height, **kw):
        strip(tgt, self.frames([(th, z - h / 2), (th, z + h / 2)]), w, height, **kw)

    def rivet(self, tgt, th, z, r=0.028, h=None, sides=6):
        p, n = self.frame(th, z)
        dome(tgt, p, n, r, h, sides)

    def rivets(self, tgt, z, ths, r=0.028, h=None):
        for th in ths:
            self.rivet(tgt, th, z, r, h)


def span(a, b, n):
    return [a + (b - a) * k / (n - 1) for k in range(n)] if n > 1 else [(a + b) / 2]


def frame_from(direction):
    z = Vector(direction).normalized()
    x = z.orthogonal().normalized()
    y = z.cross(x)
    return Matrix((x, y, z)).transposed()


# =========================================================================
# PLATE: full harness after the references (close helm with a beaked visor,
# gorget, globose breastplate with etched bands, laminated pauldrons with
# haute-pieces, fauld over a mail skirt, cuisses, poleyns, greaves, sabatons)
# =========================================================================
TORSO_COVER = (1.0, 0.5, 0.03, -1.0, 1.0)  # torso box half-size, margin, z range
LIMB_COVER = (0.5, 0.5, 0.015, -9.0, 9.0)  # arm and leg boxes, about the tube axis


def plate_head():
    L = "Head"
    skull = Tube([
        S(1.10, 0.78, 0.80), S(1.16, 0.73, 0.75), S(1.30, 0.71, 0.74), S(1.60, 0.73, 0.78),
        S(1.90, 0.73, 0.78), S(2.10, 0.70, 0.75), S(2.24, 0.54, 0.59), S(2.33, 0.30, 0.34), S(2.37, 0.09, 0.11),
    ], ell=True)
    skull.shell((L, "Steel"), nth=28, nz=14, thick=0.04, cap_hi=True)
    # comb running front to back over the crown
    comb = skull.frames([(90, 2.0), (90, 2.32)], step_z=0.04) + skull.frames([(270, 2.32), (270, 1.62)], step_z=0.05)
    strip((L, "Steel"), comb, 0.085, 0.10, taper=0.3, heights=lambda t: 0.35 + 0.65 * math.sin(math.pi * min(1.0, t * 1.15)))
    # eye slit: dark band on the skull, framed by the brow plate and the visor
    skull.band((L, "Void"), 1.945, 0.13, 0.012, 26, 154)
    brow = Tube([S(1.985, 0.765, 0.83), S(2.05, 0.76, 0.82), S(2.13, 0.725, 0.78)], ell=True)
    brow.shell((L, "Steel"), 8, 172, nth=16, nz=3, thick=0.035)
    brow.band((L, "Etched"), 2.0, 0.035, 0.012, 10, 170)
    # visor: sparrow-beak prow with breaths
    visor = Tube([
        S(1.46, 0.765, 0.82, bulge=0.02), S(1.60, 0.775, 0.83, bulge=0.14, ridge=0.25, rw=0.36),
        S(1.76, 0.775, 0.83, bulge=0.08, ridge=0.12, rw=0.36), S(1.905, 0.765, 0.825, bulge=0.01, ridge=0.02, rw=0.34),
    ], ell=True)
    visor.shell((L, "Steel"), 10, 170, nth=24, nz=8, thick=0.04)
    visor.band((L, "Etched"), 1.885, 0.035, 0.012, 12, 168)
    visor.band((L, "Etched"), 1.48, 0.035, 0.012, 12, 168)
    for side in (-1, 1):
        for off in (20, 29, 38, 47):
            visor.line((L, "Void"), [(90 + side * off, 1.55), (90 + side * off, 1.70)], 0.028, 0.012)
        visor.rivet((L, "Brass"), 90 + side * 74, 1.86, r=0.06, sides=8)
        visor.rivets((L, "Brass"), 1.52, [90 + side * a for a in (30, 60)], r=0.022)
    # bevor under the visor, neck lame and rolled rim
    bevor = Tube([S(1.15, 0.775, 0.795), S(1.30, 0.745, 0.775), S(1.50, 0.76, 0.81)], ell=True)
    bevor.shell((L, "Steel"), -8, 188, nth=22, nz=4, thick=0.03)
    skull.band((L, "Etched"), 1.125, 0.05, 0.03)
    skull.band((L, "Etched"), 1.32, 0.03, 0.012, 190, 350)
    skull.rivets((L, "Brass"), 1.22, span(200, 340, 7), r=0.022)
    # neck lining: a steel cup closing the helm round the bottom of the head
    # (the gorget alone leaves it bare as soon as the head tips), flaring out
    # into the skull's wall above the gorget's top
    Tube([S(0.85, 0.66, 0.66), S(1.13, 0.66, 0.66), S(1.17, 0.69, 0.712), S(1.21, 0.705, 0.728)], ell=True,
         linear=True).shell((L, "Steel"), nth=32, nz=1, cap_lo=True)


def plate_torso():
    L = "Torso"
    # The torso box's vertical edges (x +-1, y +-0.5) must stay inside the
    # steel: the arms hide them only at rest. TORSO_COVER holds the corner
    # radii down wherever the section would otherwise round off inside them.
    body = Tube([
        S(-0.66, 1.03, 0.57, 0.56, r=0.22),
        S(-0.50, 1.05, 0.59, 0.57, r=0.24, bulge=0.05, ridge=0.02),
        S(-0.15, 1.06, 0.62, 0.59, r=0.28, bulge=0.13, ridge=0.04),
        S(0.30, 1.06, 0.63, 0.60, r=0.30, bulge=0.16, ridge=0.045, bulgeb=0.06),
        S(0.70, 1.06, 0.61, 0.60, r=0.28, bulge=0.10, ridge=0.02, bulgeb=0.06),
        S(0.97, 1.05, 0.57, 0.57, r=0.10, bulge=0.02),
        S(1.04, 1.03, 0.56, 0.56, r=0.10),
        S(1.075, 0.80, 0.51, 0.51, r=0.24),
        S(1.09, 0.64, 0.47, 0.47, r=0.30),
    ], cover=TORSO_COVER)
    body.shell((L, "Steel"), nth=40, nz=12, thick=0.04)
    # etched bands: one down the keel, two converging from the shoulders
    body.line((L, "Etched"), [(90, -0.62), (90, 0.96)], 0.17, 0.012)
    for side in (-1, 1):
        body.line((L, "Etched"), [(90 + side * 44, 0.97), (90 + side * 30, 0.3), (90 + side * 9, -0.62)], 0.10, 0.012)
        body.line((L, "Etched"), [(270 + side * 40, 0.97), (270 + side * 12, -0.62)], 0.10, 0.012)
        body.rivets((L, "Brass"), 0.9, [90 + side * a for a in (16, 30)], r=0.024)
    body.line((L, "Etched"), [(270, -0.62), (270, 0.96)], 0.14, 0.012)
    body.band((L, "Etched"), 1.0, 0.06, 0.014)
    # lance rest on the right breast
    body.plate((L, "Steel"), 58, 0.42, 0.10, 0.26, 0.11, taper=0.6)
    body.rivets((L, "Brass"), 0.42, [52, 64], r=0.022)
    # gorget: a collar lying over the top of the breastplate, its top tucked
    # up under the helm's rim; wide enough all round to clear the helm's neck
    # lining (r 0.66), so the head can turn inside it
    gorget = Tube([S(0.88, 0.94, 0.74), S(0.97, 0.86, 0.735), S(1.04, 0.78, 0.72), S(1.12, 0.71, 0.71)], ell=True)
    gorget.shell((L, "Steel"), nth=32, nz=5, thick=0.03)
    gorget.band((L, "Etched"), 0.905, 0.045, 0.018)
    gorget.rivets((L, "Brass"), 1.0, span(0, 330, 12), r=0.022)
    # mail collar over the torso's top face inside the gorget: what shows in
    # place of the bare torso when the head tips
    Tube([S(1.012, 0.79, 0.71), S(1.03, 0.775, 0.705)], ell=True, linear=True).shell((L, "Mail"), nth=32, nz=1, cap_hi=True)

    # fauld: four lames over a mail skirt, arched at the groin. Layers at the
    # hip, inside out: leg mail (x 1.03), skirt, cuisse top, lames.
    def arch(v, th):
        if v.y > 0:
            v.z += max(0.0, -0.98 - v.z) * 0.85 * max(0.0, 1.0 - (v.x / 0.46) ** 2)
        return v

    Tube([S(-1.44, 1.065, 0.60, 0.59, r=0.2), S(-1.0, 1.062, 0.58, 0.57, r=0.2), S(-0.62, 1.06, 0.58, 0.57, r=0.2)],
         rib=(0.07, 0.014), cover=TORSO_COVER).shell((L, "Mail"), nth=32, nz=12, thick=0.02)
    # mail lid under the torso, inside the skirt: shows instead of the bare
    # torso bottom when a leg swings away
    Tube([S(-1.032, 1.052, 0.57, 0.56, r=0.2), S(-1.02, 1.052, 0.57, 0.56, r=0.2)], linear=True,
         cover=(1.0, 0.5, 0.03, -1.1, -0.9)).shell((L, "Mail"), nth=32, nz=1, cap_lo=True)
    for k in range(4):
        zt = -0.60 - 0.19 * k
        lame = Tube([S(zt - 0.27, 1.125 + 0.022 * k, 0.665 + 0.036 * k, 0.645 + 0.03 * k, r=0.26),
                     S(zt, 1.11 + 0.02 * k, 0.63 + 0.032 * k, 0.615 + 0.028 * k, r=0.24)], linear=True, warp=arch, cover=TORSO_COVER)
        lame.shell((L, "Steel"), nth=40, nz=2, thick=0.035)
        for side in (-1, 1):
            lame.line((L, "Etched"), [(90 + side * 40, zt - 0.25), (90 + side * 40, zt - 0.02)], 0.10, 0.012)
            lame.rivets((L, "Brass"), zt - 0.2, [90 + side * a for a in (56, 72)] + [270 + side * a for a in (20, 55)], r=0.022)
        lame.line((L, "Etched"), [(270, zt - 0.25), (270, zt - 0.02)], 0.14, 0.012)
        if k == 0:  # waist belt over the top lame
            lame.band((L, "Strap"), -0.655, 0.11, 0.028)
            lame.plate((L, "Brass"), 78, -0.655, 0.13, 0.15, 0.045)


def plate_arm():
    L = "Right Arm"
    o = (1.5, 0, 0)
    Tube([S(-0.62, 0.53, r=0.03), S(1.01, 0.53, r=0.03)], o, rib=(0.07, 0.012), cover=LIMB_COVER).shell((L, "Mail"), nth=32, nz=24, cap_hi=True)

    # pauldron: a dome over the shoulder, turned about the joint so it stays
    # put on the shoulder however the arm swings
    cop = Tube([
        S(0.97, 0.66, 0.68, r=0.40), S(1.30, 0.70, 0.72, r=0.44), S(1.70, 0.71, 0.72, r=0.44),
        S(2.00, 0.68, 0.68, r=0.42), S(2.16, 0.54, 0.52, r=0.36), S(2.24, 0.30, 0.28, r=0.2),
    ], (0, 0, 0.5), X_AXES)
    cop.shell((L, "Steel"), -24, 204, nth=30, nz=10, thick=0.03, cap_hi=True)
    cop.band((L, "Etched"), 1.95, 0.07, 0.014, -22, 202)
    cop.band((L, "Etched"), 1.02, 0.06, 0.014, -22, 202)
    cop.rivets((L, "Brass"), 1.80, span(0, 180, 7), r=0.024)
    # haute-piece: upstanding guard along the neck side
    haute = cop.frames([(10, 1.16), (170, 1.16)], step_deg=10)
    strip((L, "Steel"), haute, 0.07, 0.26, taper=0.45, heights=lambda t: 0.15 + 0.85 * math.sin(math.pi * t) ** 0.7)

    for k in range(3):
        zt = 0.38 - 0.15 * k
        lame = Tube([S(zt - 0.2, 0.625, r=0.22), S(zt, 0.585, r=0.2)], o, linear=True)
        lame.shell((L, "Steel"), nth=24, nz=2, thick=0.03)
        lame.rivets((L, "Brass"), zt - 0.15, [0, 60, 90, 270, 300], r=0.02)
        lame.line((L, "Etched"), [(0, zt - 0.19), (0, zt - 0.02)], 0.12, 0.01)

    couter = Tube([S(-0.50, 0.58), S(-0.42, 0.63, r=0.26), S(-0.31, 0.675, r=0.3), S(-0.20, 0.63, r=0.26), S(-0.12, 0.58)], o)
    couter.shell((L, "Steel"), nth=24, nz=8, thick=0.03)
    p, n = couter.frame(0, -0.31)
    dome((L, "Steel"), p, n, 0.24, 0.10, sides=12)
    dome((L, "Brass"), p + n * 0.09, n, 0.05, 0.04, sides=8)
    couter.band((L, "Etched"), -0.31, 0.05, 0.012, 40, 320)

    vam = Tube([S(-0.82, 0.575), S(-0.62, 0.60, r=0.24), S(-0.44, 0.58)], o)
    vam.shell((L, "Steel"), nth=24, nz=5, thick=0.03)
    vam.line((L, "Etched"), [(0, -0.80), (0, -0.46)], 0.12, 0.012)
    vam.rivets((L, "Brass"), -0.63, [90, 270], r=0.022)

    cuff = Tube([S(-0.82, 0.59, r=0.22), S(-0.56, 0.70, r=0.3)], o, linear=True)
    cuff.shell((L, "Steel"), nth=24, nz=2, thick=0.03)
    cuff.band((L, "Etched"), -0.585, 0.05, 0.014)
    cuff.rivets((L, "Brass"), -0.68, span(0, 315, 8), r=0.02)
    hand = Tube([S(-1.04, 0.56, r=0.2), S(-0.99, 0.60, r=0.22), S(-0.80, 0.59, r=0.22)], o)
    hand.shell((L, "Steel"), nth=24, nz=4, cap_lo=True)
    for z in (-0.86, -0.92, -0.98):
        hand.band((L, "Steel"), z, 0.055, 0.022, -115, 115, taper=0.5)
    hand.rivets((L, "Brass"), -0.83, span(-60, 60, 4), r=0.024)


def plate_leg():
    L = "Right Leg"
    o = (0.5, 0, 0)
    # mail, capped at the top just inside the torso so no slit opens at the
    # hip; r 0.05 keeps the two legs' mail from lying flat on each other
    # where they overlap between the legs
    Tube([S(-2.3, 0.53, r=0.05), S(-0.98, 0.53, r=0.05)], o, rib=(0.07, 0.012), cover=LIMB_COVER).shell((L, "Mail"), nth=32, nz=20, cap_hi=True)

    cuisse = Tube([S(-1.93, 0.57, r=0.2), S(-1.78, 0.585, 0.60, r=0.24), S(-1.42, 0.61, 0.64, 0.61, r=0.26, bulge=0.02),
                   S(-1.12, 0.61, 0.63, 0.62, r=0.22)], o)
    cuisse.shell((L, "Steel"), nth=24, nz=7, thick=0.03)
    cuisse.line((L, "Etched"), [(90, -1.92), (90, -1.14)], 0.14, 0.012)
    cuisse.band((L, "Etched"), -1.52, 0.07, 0.012)
    cuisse.rivets((L, "Brass"), -1.52, [45, 135, 0], r=0.022)

    poleyn = Tube([S(-2.26, 0.585, 0.59), S(-2.17, 0.62, 0.68, 0.61, r=0.26), S(-2.05, 0.64, 0.75, 0.62, r=0.3, ridge=0.03),
                   S(-1.94, 0.62, 0.68, 0.61, r=0.26), S(-1.86, 0.585, 0.59)], o)
    poleyn.shell((L, "Steel"), nth=24, nz=8, thick=0.03)
    p, n = poleyn.frame(0, -2.05)
    dome((L, "Steel"), p, n, 0.25, 0.09, sides=12)
    dome((L, "Brass"), p + n * 0.08, n, 0.05, 0.04, sides=8)
    poleyn.band((L, "Etched"), -2.24, 0.04, 0.012, 20, 160)
    poleyn.band((L, "Etched"), -1.88, 0.04, 0.012, 20, 160)

    greave = Tube([S(-2.84, 0.57), S(-2.66, 0.575, 0.58, 0.59, r=0.22, ridge=0.02), S(-2.42, 0.59, 0.60, 0.65, r=0.26, ridge=0.03),
                   S(-2.20, 0.575, 0.585, r=0.22)], o)
    greave.shell((L, "Steel"), nth=24, nz=7, thick=0.03)
    greave.line((L, "Etched"), [(90, -2.82), (90, -2.22)], 0.13, 0.012)
    greave.band((L, "Etched"), -2.80, 0.05, 0.012)
    greave.rivets((L, "Brass"), -2.5, [0], r=0.024)
    greave.rivets((L, "Brass"), -2.7, [0], r=0.024)

    # sabaton: ankle lames and a pointed, laminated toe
    for k in range(2):  # the lower one runs on 0.03 under the foot as a sole
        zt = -2.80 - 0.09 * k
        Tube([S(zt - 0.11 - 0.03 * k, 0.615, r=0.22), S(zt, 0.59, r=0.2)], o, linear=True).shell(
            (L, "Steel"), nth=24, nz=2, thick=0.03, cap_lo=k == 1)
    toe = Tube([
        S(0.38, 0.150, 0.585, r=0.12, cx=-2.850), S(0.62, 0.145, 0.565, r=0.12, cx=-2.855),
        S(0.80, 0.120, 0.47, r=0.11, cx=-2.880), S(0.94, 0.085, 0.33, r=0.08, cx=-2.915),
        S(1.03, 0.045, 0.15, r=0.04, cx=-2.955),
    ], o, Y_AXES)
    toe.shell((L, "Steel"), nth=20, nz=8, cap_hi=True)
    for y in (0.60, 0.72, 0.84, 0.95):
        toe.band((L, "Steel"), y, 0.05, 0.02, -88, 88, taper=0.4)
    toe.line((L, "Etched"), [(0, 0.52), (0, 1.0)], 0.10, 0.01)
    toe.rivets((L, "Brass"), 0.66, [-60, 60], r=0.02)


# =========================================================================
# LEATHER: studded jerkin after the reference (layered shoulder flaps with
# red edging, red tunic and quilted breeches, mail showing at the waist,
# brass plates, wide belt with a tasset, bracers, fur-topped strapped boots)
# =========================================================================
def leather_head():
    L = "Head"
    cap = Tube([S(1.74, 0.70, 0.745), S(1.95, 0.71, 0.75), S(2.11, 0.68, 0.72), S(2.23, 0.50, 0.54), S(2.30, 0.18, 0.20)], ell=True)
    cap.shell((L, "Leather"), nth=24, nz=9, thick=0.03, cap_hi=True)
    Tube([S(1.742, 0.632, 0.632), S(1.755, 0.685, 0.73)], ell=True, linear=True).shell((L, "Leather"), nth=24, nz=1)  # brim lining
    seam = cap.frames([(90, 1.80), (90, 2.25)], step_z=0.05) + cap.frames([(270, 2.25), (270, 1.80)], step_z=0.05)
    strip((L, "Red"), seam, 0.07, 0.018)
    cap.band((L, "Strap"), 1.80, 0.11, 0.02)
    cap.rivets((L, "Steel"), 1.80, span(0, 340, 18), r=0.028, h=0.045)  # standing clear of the strap
    # cheek and neck flaps, open at the face
    flaps = Tube([S(1.22, 0.74, 0.77), S(1.45, 0.715, 0.75), S(1.78, 0.71, 0.75)], ell=True)
    flaps.shell((L, "Leather"), 142, 398, nth=22, nz=5, thick=0.03)
    flaps.band((L, "Red"), 1.245, 0.05, 0.016, 143, 397)
    for th in (143.5, 396.5):
        flaps.line((L, "Red"), [(th, 1.24), (th, 1.76)], 0.05, 0.016)
    # lining across the flaps' lower edge, hugging the head: closes the gap
    # under the flaps (the neck below it is meant to show)
    Tube([S(1.222, 0.632, 0.632), S(1.235, 0.725, 0.755)], ell=True, linear=True).shell((L, "Leather"), 142, 398, nth=22, nz=1)
    for th in (165, 195, 345, 375):
        flaps.rivets((L, "Steel"), 1.36, [th], r=0.026)
        flaps.rivets((L, "Steel"), 1.58, [th], r=0.026)


def leather_torso():
    L = "Torso"
    # red tunic: shows only in the jerkin's chest slit and neck hole, so its
    # sides stay inside the torso box, clear of the mail and jerkin walls; its
    # hem flares into the mail's wall so no gap runs up to the slit
    Tube([S(-0.22, 0.95, 0.565, r=0.03), S(-0.10, 0.95, 0.53, r=0.03), S(1.005, 0.95, 0.53, r=0.03), S(1.045, 0.70, 0.50, r=0.2), S(1.065, 0.5, 0.42, r=0.25)],
         linear=True).shell((L, "Red"), nth=28, cap_hi=True)  # closed at the neck: inside the head unless it tips
    # mail shirt, ending under the jerkin's hem; it and the jerkin keep the
    # torso box's edges inside (the mail with a thinner margin than
    # TORSO_COVER, so its corners stay inside the belt's and flaps' walls)
    Tube([S(-1.34, 1.03, 0.575, r=0.16), S(-0.04, 1.03, 0.575, r=0.16)], rib=(0.07, 0.014),
         cover=(1.0, 0.5, 0.02, -1.0, 1.0)).shell((L, "Mail"), nth=32, nz=19, thick=0.02)
    Tube([S(-1.032, 1.02, 0.56, r=0.16), S(-1.02, 1.02, 0.56, r=0.16)], linear=True,
         cover=(1.0, 0.5, 0.012, -1.1, -0.9)).shell((L, "Mail"), nth=32, nz=1, cap_lo=True)  # lid under the torso

    jerkin = Tube([S(-0.06, 1.035, 0.625, r=0.2), S(0.5, 1.035, 0.645, r=0.22, bulge=0.02), S(0.98, 1.045, 0.60, r=0.1),
                   S(1.045, 1.03, 0.575, r=0.1), S(1.085, 0.78, 0.52, r=0.22), S(1.10, 0.62, 0.48, r=0.26)], cover=TORSO_COVER)
    jerkin.shell((L, "Leather"), 100, 440, nth=40, nz=8, thick=0.04)
    for th in (102.5, 77.5):
        jerkin.line((L, "Red"), [(th, -0.06), (th, 0.99)], 0.055, 0.016)
    jerkin.band((L, "Red"), -0.035, 0.055, 0.016, 101, 439)
    jerkin.band((L, "Red"), 1.09, 0.05, 0.02, 101, 439)
    for z in (0.22, 0.44, 0.66, 0.86):
        strip((L, "Steel"), jerkin.frames([(106, z + 0.03), (90, z - 0.03), (74, z + 0.03)], step_deg=4), 0.03, 0.014)
        jerkin.rivets((L, "Steel"), z + 0.03, [110, 70], r=0.03)
    jerkin.rivets((L, "Steel"), 0.07, span(125, 415, 16), r=0.028)
    for side in (-1, 1):  # stud lines running up to the shoulders
        for z in span(0.25, 0.9, 5):
            jerkin.rivet((L, "Steel"), 90 + side * (30 + (z - 0.25) * 22), z, r=0.026)
            jerkin.rivet((L, "Steel"), 270 + side * (24 + (z - 0.25) * 26), z, r=0.026)

    # brass plates over the mail, under the jerkin's hem
    plates = Tube([S(-0.36, 1.04, 0.60, r=0.2), S(0.0, 1.04, 0.60, r=0.2)])
    for th in (90 - 52, 90 - 20, 90 + 20, 90 + 52, 270 - 50, 270 - 17, 270 + 17, 270 + 50):
        plates.plate((L, "Brass"), th, -0.17, 0.27, 0.2, 0.03, taper=0.8)
    plates.band((L, "Brass"), -0.33, 0.045, 0.02)

    belt = Tube([S(-0.76, 1.06, 0.635, r=0.22), S(-0.50, 1.06, 0.635, r=0.22)])  # clear of the mail's sides
    belt.shell((L, "Strap"), nth=36, nz=2, thick=0.035)
    belt.rivets((L, "Steel"), -0.63, [a for a in span(0, 345, 24) if abs(a - 90) > 20], r=0.028)
    belt.plate((L, "Steel"), 90, -0.63, 0.34, 0.34, 0.03, taper=0.8)
    p, n = belt.frame(90, -0.63)
    dome((L, "Steel"), p + n * 0.025, n, 0.11, 0.07, sides=10)
    for dx, dz in ((-0.12, 0.12), (0.12, 0.12), (-0.12, -0.12), (0.12, -0.12)):
        dome((L, "Brass"), p + n * 0.025 + Vector((dx, 0, dz)), n, 0.026)

    # hanging flaps: groin tasset, seat, and hips
    for thc, half, zb in ((90, 24, -1.42), (270, 26, -1.36), (90 - 58, 15, -1.2), (90 + 58, 15, -1.2)):
        def rounded(v, th, thc=thc, half=half, zb=zb):
            d = min(1.0, abs(th - thc) / half)
            v.z += max(0.0, (zb + 0.22) - v.z) * d * d * 0.75
            return v
        flap = Tube([S(zb, 1.065, 0.71, r=0.24), S(-0.72, 1.06, 0.655, r=0.22)], linear=True, warp=rounded)
        flap.shell((L, "Leather"), thc - half, thc + half, nth=10, nz=6, thick=0.04)
        edge = [(thc - half + 1.5, -0.74)] + [(thc + half * f, zb + 0.02) for f in (-0.94, -0.5, 0, 0.5, 0.94)] + [(thc + half - 1.5, -0.74)]
        flap.line((L, "Red"), edge, 0.05, 0.016)
        for z in span(-0.86, zb + 0.2, 3 if zb < -1.3 else 2):
            flap.rivets((L, "Steel"), z, [thc - half * 0.45, thc + half * 0.45], r=0.028)

    # sheathed dagger slung across the left hip
    top = Vector((-0.18, 0.74, -0.72))
    axis = Vector((-0.62, 0.035, -0.62))
    M = frame_from(axis)
    ln = axis.length
    Tube([S(0, 0.055, 0.03, r=0.02), S(ln * 0.92, 0.035, 0.022, r=0.015), S(ln, 0.012, 0.012, r=0.01)], top, M,
         linear=True).shell((L, "Red"), nth=10, cap_lo=True, cap_hi=True)
    Tube([S(ln * 0.8, 0.045, 0.03, r=0.02), S(ln * 1.03, 0.014, 0.014, r=0.01)], top, M, linear=True).shell((L, "Brass"), nth=10, cap_lo=True, cap_hi=True)
    Tube([S(-0.03, 0.065, 0.038, r=0.02), S(0.06, 0.065, 0.038, r=0.02)], top, M, linear=True).shell((L, "Brass"), nth=10, cap_lo=True, cap_hi=True)
    Tube([S(-0.06, 0.12, 0.022, r=0.015), S(-0.03, 0.12, 0.022, r=0.015)], top, M, linear=True).shell((L, "Steel"), nth=10, cap_lo=True, cap_hi=True)
    Tube([S(-0.26, 0.03, 0.03, r=0.03), S(-0.06, 0.034, 0.03, r=0.03)], top, M, linear=True).shell((L, "Leather"), nth=10, cap_lo=True, cap_hi=True)
    Tube([S(-0.32, 0.02, 0.02, r=0.02), S(-0.29, 0.048, 0.048, r=0.048), S(-0.26, 0.03, 0.03, r=0.03)], top, M,
         linear=True).shell((L, "Brass"), nth=10, cap_lo=True, cap_hi=True)


def leather_arm():
    L = "Right Arm"
    o = (1.5, 0, 0)
    sleeve = Tube([S(0.12, 0.555, r=0.14), S(0.6, 0.545, r=0.14), S(1.0, 0.545, r=0.14), S(1.03, 0.4, r=0.14)], o, linear=True,
                  cover=(0.5, 0.5, 0.015, -9.0, 1.0))
    sleeve.shell((L, "Red"), nth=24, cap_hi=True)
    sleeve.band((L, "Brass"), 0.15, 0.06, 0.02)
    # hem lining from the arm out to the sleeve: no looking up the sleeve
    Tube([S(0.118, 0.512, r=0.03), S(0.128, 0.553, r=0.12)], o, linear=True, cover=LIMB_COVER).shell((L, "Red"), nth=24, nz=1)

    # three layered shoulder flaps, widest at the bottom, kicked up at the tip
    for k, xe in enumerate((2.26, 2.02, 1.78)):
        hup = 0.585 + 0.06 * k
        hfb = 0.625 + 0.022 * k
        drop = lambda x: 0.10 - 0.14 * (x - 0.97)  # cy: high at the neck, falling outward
        flap = Tube([S(0.97, hfb, hup, r=0.2, cy=drop(0.97)), S(xe - 0.3, hfb, hup, r=0.2, cy=drop(xe - 0.3)),
                     S(xe, hfb + 0.04, hup + 0.02, r=0.22, cy=drop(xe) - 0.05)], (0, 0, 0.5), X_AXES, linear=True)
        flap.shell((L, "Leather"), -20, 200, nth=22, nz=6, thick=0.04)
        flap.band((L, "Red"), xe - 0.03, 0.06, 0.018, -19, 199)
        for th in (-18.5, 198.5):
            flap.line((L, "Red"), [(th, 1.0), (th, xe - 0.03)], 0.05, 0.018)
        flap.rivets((L, "Steel"), xe - 0.13, span(4, 176, 7), r=0.03)
        if k == 0:
            for x in span(1.2, xe - 0.35, 4):
                flap.rivets((L, "Steel"), x, [0, 180], r=0.028)

    bracer = Tube([S(-0.93, 0.575), S(-0.45, 0.585, r=0.22), S(-0.30, 0.65, r=0.26)], o)
    bracer.shell((L, "Leather"), nth=24, nz=6, thick=0.035)
    panel = Tube([S(-0.93, 0.578), S(-0.45, 0.588, r=0.22)], o, linear=True)
    panel.plate((L, "Mail"), 0, -0.68, 0.52, 0.38, 0.012, taper=0.95)
    for th in (-27, 27):
        panel.line((L, "Red"), [(th, -0.89), (th, -0.47)], 0.045, 0.02)
    for z in (-0.88, -0.48):
        panel.band((L, "Red"), z, 0.045, 0.02, -27, 27)
    bracer.rivets((L, "Steel"), -0.35, span(0, 330, 12), r=0.03, h=0.05)
    bracer.rivets((L, "Steel"), -0.68, [90, 180, 270], r=0.028)
    bracer.band((L, "Strap"), -0.80, 0.06, 0.018, 60, 300)
    Tube([S(-1.04, 0.55, r=0.2), S(-1.0, 0.57, r=0.2), S(-0.90, 0.565, r=0.2)], o, cover=LIMB_COVER).shell(
        (L, "Leather"), nth=24, nz=3, cap_lo=True)


def leather_leg():
    L = "Right Leg"
    o = (0.5, 0, 0)
    rows = 6
    st = [S(-0.97, 0.555, r=0.14)]  # starts just inside the torso: no rim at the hip
    for k in range(rows):
        zt = -1.0 - 1.38 * k / rows
        st += [S(zt, 0.555, r=0.14), S(zt - 0.115, 0.59, r=0.22)]
    st.append(S(-2.38, 0.555, r=0.14))
    breeches = Tube(st, o, cover=LIMB_COVER)
    breeches.shell((L, "Red"), nth=24, nz=1, cap_hi=True)
    for th, z, w in ((96, -1.36, 0.34), (0, -1.82, 0.3), (180, -1.59, 0.3), (266, -1.36, 0.34), (275, -2.05, 0.3), (84, -2.05, 0.3)):
        breeches.plate((L, "Patch"), th, z, w, 0.19, 0.008, sink=0.05, taper=0.95)

    boot = Tube([S(-3.03, 0.59, r=0.2), S(-2.9, 0.595, r=0.2), S(-2.6, 0.585, r=0.2), S(-2.3, 0.60, r=0.22)], o)
    boot.shell((L, "Leather"), nth=24, nz=5, cap_lo=True)  # soled, 0.03 under the foot
    toe = Tube([S(0.38, 0.170, 0.575, r=0.15, cx=-2.830), S(0.66, 0.165, 0.555, r=0.15, cx=-2.835),
                S(0.80, 0.135, 0.46, r=0.13, cx=-2.865), S(0.88, 0.075, 0.30, r=0.07, cx=-2.925)], o, Y_AXES)
    toe.shell((L, "Leather"), nth=20, nz=7, cap_hi=True)
    toe.band((L, "Strap"), 0.62, 0.07, 0.02, -88, 88)
    for z in (-2.56, -2.78):
        boot.band((L, "Strap"), z, 0.08, 0.022)
        boot.plate((L, "Steel"), 0, z, 0.14, 0.13, 0.035, taper=0.7)
        boot.rivets((L, "Steel"), z, [60, 120], r=0.024)

    def shaggy(v, th):
        k = 1.0 + 0.03 * math.sin(math.radians(th) * 11 + v.z * 37) + 0.02 * math.sin(math.radians(th) * 23 + v.z * 61)
        v.x *= k
        v.y *= k
        return v
    fur = Tube([S(-2.44, 0.61, r=0.3), S(-2.38, 0.655, r=0.32), S(-2.28, 0.665, r=0.32), S(-2.21, 0.60, r=0.3)], o, warp=shaggy)
    fur.shell((L, "Fur"), nth=28, nz=6, thick=0.06)


# =========================================================================
# HUNTER: a second leather set, same protection, after the reference (bare
# head and arms, a blue cowl over the shoulders and up round the chin, a
# long shaggy pelt vest laced down the front, wide belt with a double-ring
# buckle, baldric and satchel, studded bracers, wrapped hose, tall boots)
# =========================================================================
def vest_stations(g=0.0):
    return [
        S(-1.50, 1.17 + g, 0.745 + g, 0.725 + g, r=0.28),
        S(-1.25, 1.145 + g, 0.715 + g, 0.695 + g, r=0.26),
        S(-1.00, 1.12 + g, 0.68 + g, 0.665 + g, r=0.24),
        S(-0.80, 1.06 + g, 0.615 + g, 0.60 + g, r=0.22),
        S(-0.50, 1.06 + g, 0.615 + g, 0.60 + g, r=0.22),
        S(-0.20, 1.06 + g, 0.635 + g, 0.61 + g, r=0.24),
        S(0.40, 1.06 + g, 0.65 + g, 0.62 + g, r=0.26, bulge=0.02),
        S(0.90, 1.06 + g, 0.63 + g, 0.61 + g, r=0.2),
        S(1.00, 1.055 + g, 0.60 + g, 0.60 + g, r=0.12),
        S(1.05, 1.02 + g, 0.57 + g, 0.57 + g, r=0.12),
        S(1.09, 0.72 + g, 0.50 + g, r=0.24),
    ]


def pelt_amp(z):
    """How shaggy the pelt is at height z: flat under the belt and the cowl."""
    a = 1.0
    if -0.86 < z < -0.44:
        a = 0.15
    elif -0.96 < z <= -0.86:
        a = 0.15 + 0.85 * (-0.86 - z) / 0.10
    elif -0.44 <= z < -0.34:
        a = 0.15 + 0.85 * (z + 0.44) / 0.10
    if z > 0.15:
        a = min(a, max(0.2, 1.0 - (z - 0.15) / 0.2 * 0.8))
    return a


def pelt_warp(v, th):
    """Rows of tufts, each standing out furthest at its lower end; ragged hem."""
    a = math.radians(th)
    t = ((-v.z + 0.045 * math.sin(a * 9)) / 0.17) % 1.0
    d = 0.045 * t - 0.012 + 0.012 * math.sin(a * 17 + v.z * 29) + 0.008 * math.sin(a * 31 - v.z * 53)
    d *= pelt_amp(v.z)
    r = math.hypot(v.x, v.y) or 1.0
    v.x += v.x / r * d
    v.y += v.y / r * d
    if v.z < -1.38:
        v.z += 0.08 * abs(math.sin(a * 14)) * min(1.0, (-1.38 - v.z) / 0.1)
    return v


def hunter_head():
    L = "Head"

    def wound(v, th):  # the wrap sits higher over the chin than at the nape
        if v.z > 1.0 and v.y < 0:
            v.z -= (v.z - 1.0) * 0.45 * min(1.0, -v.y / 0.5)
        return v
    wrap = Tube([S(0.92, 0.66, 0.68), S(1.05, 0.71, 0.74), S(1.20, 0.72, 0.75), S(1.36, 0.71, 0.74), S(1.50, 0.675, 0.70)],
                ell=True, warp=wound)
    wrap.shell((L, "Cowl"), nth=28, nz=8, thick=0.04)
    for z in (1.33, 1.41):
        wrap.band((L, "CowlShade"), z, 0.025, 0.012)
    wrap.band((L, "Cowl"), 1.37, 0.07, 0.028, taper=0.5)  # a roll of cloth between the creases
    wrap.band((L, "CowlShade"), 1.485, 0.04, 0.014)


def hunter_torso():
    L = "Torso"
    vest = Tube(vest_stations(), warp=pelt_warp, cover=(1.0, 0.5, 0.05, -1.0, 1.0))
    vest.shell((L, "Pelt"), nth=48, nz=40, cap_hi=True, zr=(-1.0, 1.09))  # closed at the neck: under the head and cowl
    vest.shell((L, "Pelt"), nth=48, nz=40, thick=0.04, zr=(-1.5, -1.0))  # the skirt, hanging free of the legs
    Tube([S(-1.032, 1.02, 0.56, r=0.16), S(-1.02, 1.02, 0.56, r=0.16)], linear=True,
         cover=(1.0, 0.5, 0.012, -1.1, -0.9)).shell((L, "Pelt"), nth=32, nz=1, cap_lo=True)  # lid under the torso
    # floor from the torso out to the skirt: no looking up between them at the bare waist
    Tube([S(-1.02, 1.0, 0.52, r=0.05), S(-1.0, 1.10, 0.67, 0.655, r=0.24)], linear=True).shell((L, "Pelt"), nth=32, nz=1, thick=0.02)
    over = Tube(vest_stations(0.04))  # smooth, just clear of the pelt: what lies over it follows this

    # lighter tufts through the pelt, kept off the lacing, the belt and the satchel
    rnd = random.Random(11)
    made = 0
    while made < 130:
        th, z = rnd.uniform(0, 360), rnd.uniform(-1.26, 0.34)
        if -0.84 < z < -0.30 or (abs(th - 90) < 19 and z > -0.5) or (abs(th - 52) < 26 and z < -0.7):
            continue
        ln = rnd.uniform(0.13, 0.20)
        vest.line((L, "PeltLight"), [(th, z), (th + rnd.uniform(-3, 3), z - ln)], rnd.uniform(0.06, 0.09), 0.03,
                  sink=0.02, taper=0.4, heights=lambda t: 0.35 + 0.65 * t)
        made += 1

    # laced front: a dark leather panel from the belt up under the cowl
    over.line((L, "Hide"), [(90, -0.50), (90, 0.80)], 0.36, 0.03, sink=0.03)
    for side in (-1, 1):
        over.line((L, "Strap"), [(90 + side * 14, -0.50), (90 + side * 14, 0.80)], 0.045, 0.04, sink=0.02)
    zs = span(-0.44, 0.66, 8)
    for z0, z1 in zip(zs, zs[1:]):
        for side in (-1, 1):
            over.line((L, "Buckskin"), [(90 - side * 10, z0), (90 + side * 10, z1)], 0.026, 0.046, sink=-0.03, taper=0.6)

    # baldric: left shoulder to right hip, front and back, tucked under the belt
    for hy, flip in ((0.67, 1), (0.65, -1)):
        path = [(math.degrees(math.atan2(flip * hy, x)) % 360, z) for x, z in zip(span(-0.62, 0.52, 8), span(0.84, -0.50, 8))]
        over.line((L, "Strap"), path, 0.14, 0.05, sink=-0.01, taper=0.85)
        for k in (2, 3, 4, 5):
            p, n = over.frame(*path[k])
            dome((L, "Steel"), p + n * 0.045, n, 0.026)

    belt = Tube([S(-0.78, 1.11, 0.67, 0.655, r=0.24), S(-0.52, 1.11, 0.67, 0.655, r=0.24)], linear=True)
    belt.shell((L, "Strap"), nth=36, nz=1, thick=0.035)
    for z in (-0.755, -0.545):
        belt.band((L, "Hide"), z, 0.03, 0.01)
    # double-ring buckle
    front = Vector((0, 1, 0))
    for cx in (-0.10, 0.10):
        ring = [(Vector((cx + 0.10 * math.cos(2 * math.pi * k / 14), 0.67, -0.65 + 0.15 * math.sin(2 * math.pi * k / 14))), front)
                for k in range(14)]
        strip((L, "Steel"), ring, 0.05, 0.045, sink=0.005, taper=0.6, closed=True)
    strip((L, "Steel"), [(Vector((-0.2, 0.67, -0.65)), front), (Vector((0.03, 0.67, -0.65)), front)], 0.03, 0.06, sink=0.0, taper=0.6)

    # satchel on the right hip, hung from the belt
    o = (0.60, 0.925, 0)
    bag = Tube([S(-1.44, 0.25, 0.10, r=0.08), S(-1.36, 0.29, 0.125, r=0.1), S(-0.96, 0.28, 0.125, r=0.1), S(-0.87, 0.25, 0.10, r=0.08)], o)
    bag.shell((L, "Buckskin"), nth=20, nz=6, cap_lo=True, cap_hi=True)
    flap = Tube([S(-1.16, 0.30, 0.145, r=0.1), S(-0.98, 0.295, 0.14, r=0.1), S(-0.86, 0.26, 0.115, r=0.09)], o)
    flap.shell((L, "Buckskin"), -4, 184, nth=14, nz=4, thick=0.02, cap_hi=True)
    flap.band((L, "Strap"), -1.145, 0.045, 0.012, -3, 183)
    flap.line((L, "Strap"), [(90, -1.20), (90, -0.95)], 0.07, 0.016, sink=0.03)
    p, n = flap.frame(90, -1.16)
    dome((L, "Steel"), p + n * 0.012, n, 0.035, sides=8)
    for x in (0.44, 0.76):
        strip((L, "Strap"), [(Vector((x, 0.675, -0.56)), front), (Vector((x, 0.72, -0.74)), front), (Vector((x, 0.80, -0.93)), front)],
              0.07, 0.03, sink=0.0, taper=0.85)

    # cowl: the middle of the mantle (the shoulders' share rides on the arms),
    # rolled up round the neck outside the head's wrap
    def drape(v, th):
        if v.z < 0.95:
            f = min(1.0, (0.95 - v.z) / 0.75)
            k = 1.0 + 0.022 * f * math.sin(math.radians(th) * 7 + 1.3)  # folds, deeper toward the hem
            v.x *= k
            v.y *= k
            if v.y > 0:  # hem hangs lowest left of centre, rising to the shoulders
                lift = 0.42 * min(1.0, abs(v.x + 0.22) / 1.1) ** 1.4
            else:
                lift = 0.36 * min(1.0, abs(v.x)) ** 2
            v.z += f * f * lift
        return v
    mantle = Tube([
        S(0.20, 0.985, 0.80, 0.76, r=0.16), S(0.80, 0.985, 0.785, 0.75, r=0.16), S(1.00, 0.985, 0.76, 0.73, r=0.2),
        S(1.09, 0.95, 0.77, 0.75, r=0.5), S(1.17, 0.88, 0.80, 0.80, r=0.8), S(1.24, 0.85, 0.83, 0.83, r=0.85),
        S(1.29, 0.82, 0.82, 0.82, r=0.82),
    ], warp=drape)
    mantle.shell((L, "Cowl"), nth=40, nz=12, thick=0.045)
    mantle.band((L, "CowlShade"), 0.225, 0.05, 0.014)
    mantle.band((L, "CowlShade"), 1.275, 0.035, 0.014)
    mantle.band((L, "CowlShade"), 1.11, 0.03, 0.012)
    for th, d in ((60, 6), (78, -4), (104, 5), (124, -6), (236, 5), (262, -4), (284, 4), (306, -5)):
        mantle.line((L, "CowlShade"), [(th, 1.04), (th + d, 0.36)], 0.03, 0.012)


def hunter_arm():
    L = "Right Arm"
    o = (1.5, 0, 0)
    # the cowl's shoulder: a cap over the arm's top that turns with the arm
    cap = Tube([S(0.97, 0.665, 0.60, r=0.3), S(1.55, 0.67, 0.60, r=0.3), S(1.95, 0.66, 0.59, r=0.3), S(2.08, 0.62, 0.54, r=0.3),
                S(2.15, 0.50, 0.40, r=0.28), S(2.19, 0.30, 0.22, r=0.2)], (0, 0, 0.5), X_AXES)
    cap.shell((L, "Cowl"), -14, 194, nth=24, nz=10, thick=0.04, cap_hi=True)
    for th in (-12.5, 192.5):
        cap.line((L, "CowlShade"), [(th, 1.0), (th, 2.05)], 0.05, 0.014)
    cap.band((L, "CowlShade"), 1.5, 0.025, 0.01, 20, 160)  # one soft fold over the top

    bracer = Tube([S(-0.93, 0.575), S(-0.45, 0.585, r=0.22), S(-0.30, 0.61, r=0.24)], o)
    bracer.shell((L, "Leather"), nth=24, nz=6, thick=0.035)
    # lining at both ends, from the arm out to the leather: no looking inside
    Tube([S(-0.305, 0.512, r=0.03), S(-0.295, 0.60, r=0.22)], o, linear=True, cover=LIMB_COVER).shell((L, "Leather"), nth=24, nz=1)
    Tube([S(-0.935, 0.57, r=0.2), S(-0.925, 0.512, r=0.03)], o, linear=True, cover=LIMB_COVER).shell((L, "Leather"), nth=24, nz=1)
    bracer.band((L, "Steel"), -0.90, 0.06, 0.02)
    bracer.band((L, "Steel"), -0.335, 0.06, 0.02)
    for z, off in ((-0.47, 0), (-0.62, 22.5), (-0.77, 0)):
        bracer.rivets((L, "Steel"), z, [off + a for a in span(0, 315, 8)], r=0.034, h=0.045)


def hunter_leg():
    L = "Right Leg"
    o = (0.5, 0, 0)
    hose = Tube([S(-2.30, 0.555, r=0.14), S(-0.97, 0.555, r=0.14)], o, linear=True, cover=LIMB_COVER)
    hose.shell((L, "Hose"), nth=24, nz=1, cap_hi=True)  # starts just inside the torso: no rim at the hip
    for z in span(-1.10, -2.12, 7):  # the lighter turns of the wrapping
        hose.band((L, "HoseBand"), z, 0.085, 0.014, step=15.0, taper=0.9)

    boot = Tube([S(-3.03, 0.59, r=0.2), S(-2.9, 0.595, r=0.2), S(-2.6, 0.585, r=0.2), S(-2.30, 0.60, r=0.22)], o)
    boot.shell((L, "Boot"), nth=24, nz=5, cap_lo=True)  # soled, 0.03 under the foot
    cuff = Tube([S(-2.44, 0.625, r=0.24), S(-2.22, 0.65, r=0.26)], o, linear=True)  # turned-down top
    cuff.shell((L, "Boot"), nth=24, nz=1, thick=0.03)
    Tube([S(-2.225, 0.557, r=0.14), S(-2.215, 0.64, r=0.25)], o, linear=True, cover=LIMB_COVER).shell((L, "Boot"), nth=24, nz=1)
    cuff.band((L, "Strap"), -2.42, 0.04, 0.012)
    toe = Tube([S(0.38, 0.170, 0.575, r=0.15, cx=-2.830), S(0.66, 0.165, 0.555, r=0.15, cx=-2.835),
                S(0.80, 0.135, 0.46, r=0.13, cx=-2.865), S(0.88, 0.075, 0.30, r=0.07, cx=-2.925)], o, Y_AXES)
    toe.shell((L, "Boot"), nth=20, nz=7, cap_hi=True)
    boot.band((L, "Strap"), -2.95, 0.05, 0.014, sink=0.008)  # sole welt
    boot.line((L, "Strap"), [(90, -2.84), (90, -2.46)], 0.03, 0.012)  # front seam
    for z in (-2.56, -2.70, -2.84):  # ties down the outer side
        boot.plate((L, "Strap"), 0, z, 0.20, 0.05, 0.018)
        boot.rivets((L, "Buckskin"), z, [-9, 9], r=0.03)


SETS = {
    "Plate": (plate_head, plate_torso, plate_arm, plate_leg),
    "Leather": (leather_head, leather_torso, leather_arm, leather_leg),
    "Hunter": (hunter_head, hunter_torso, hunter_arm, hunter_leg),
}


# ------------------------------------------------------------------ output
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


def build_set(set_name, mats):
    PARTS.clear()
    for fn in SETS[set_name]:
        fn()
    for (limb, mat), bm in list(PARTS.items()):
        if limb.startswith("Right "):
            me = bpy.data.meshes.new("tmp")
            bm.to_mesh(me)
            mirror = bmesh.new()
            mirror.from_mesh(me)
            bpy.data.meshes.remove(me)
            for v in mirror.verts:
                v.co.x = -v.co.x
            bmesh.ops.reverse_faces(mirror, faces=mirror.faces)
            PARTS[("Left " + limb[6:], mat)] = mirror
    objs, entries = [], []
    for (limb, mat), bm in sorted(PARTS.items()):
        centre = LIMBS[limb]
        bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
        for v in bm.verts:
            v.co -= centre
        bmesh.ops.triangulate(bm, faces=bm.faces)
        name = f"{set_name}_{limb.replace(' ', '')}_{mat}"
        mesh = bpy.data.meshes.new(name)
        bm.to_mesh(mesh)
        lo = Vector((min(v.co[i] for v in bm.verts) for i in range(3)))
        hi = Vector((max(v.co[i] for v in bm.verts) for i in range(3)))
        tris = len(bm.faces)
        bm.free()
        smooth = mat not in FLAT_SHADED
        for poly in mesh.polygons:
            poly.use_smooth = smooth
        if smooth:
            try:
                mesh.set_sharp_from_angle(angle=math.radians(38))
            except AttributeError:
                pass
        mesh.materials.append(mats[mat])
        obj = bpy.data.objects.new(name, mesh)
        obj.location = centre
        bpy.context.scene.collection.objects.link(obj)
        objs.append(obj)
        c, s = (lo + hi) / 2, hi - lo
        entries.append({
            "name": name, "limb": limb, "material": mat,
            "color": list(MATERIALS[mat][0]), "robloxMaterial": MATERIALS[mat][3],
            # Roblox axes: x = x, y = up, z = -forward
            "offset": [round(c.x, 4), round(c.z, 4), round(-c.y, 4)],
            "size": [round(s.x, 4), round(s.z, 4), round(s.y, 4)],
            "tris": tris,
        })
    PARTS.clear()
    return objs, entries


def mannequin(dx):
    mat = bpy.data.materials.get("Dummy") or bpy.data.materials.new("Dummy")
    mat.use_nodes = True
    mat.node_tree.nodes.get("Principled BSDF").inputs["Base Color"].default_value = (0.42, 0.33, 0.27, 1)
    objs = []
    for limb, c in LIMBS.items():
        bm = bmesh.new()
        if limb == "Head":
            bmesh.ops.create_cone(bm, cap_ends=True, segments=24, radius1=0.625, radius2=0.625, depth=1.25)
        else:
            bmesh.ops.create_cube(bm, size=1.0)
            sx = 2.0 if limb == "Torso" else 1.0
            for v in bm.verts:
                v.co.x *= sx
                v.co.z *= 2.0
        mesh = bpy.data.meshes.new("Dummy" + limb)
        bm.to_mesh(mesh)
        bm.free()
        mesh.materials.append(mat)
        obj = bpy.data.objects.new("Dummy" + limb, mesh)
        obj.location = c + Vector((dx, 0, 0))
        bpy.context.scene.collection.objects.link(obj)
        objs.append(obj)
    return objs


def render_views(out_dir, sets, shots):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 40
    scene.cycles.device = "CPU"
    try:
        scene.cycles.use_denoising = True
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
    ramp.color_ramp.elements[0].position = 0.2
    ramp.color_ramp.elements[0].color = (0.05, 0.05, 0.06, 1)
    ramp.color_ramp.elements[1].position = 0.8
    ramp.color_ramp.elements[1].color = (1, 1, 1, 1)
    mapr = nt.nodes.new("ShaderNodeMapRange")
    mapr.inputs["From Min"].default_value = -1.0
    mapr.inputs["From Max"].default_value = 1.0
    nt.links.new(coord.outputs["Generated"], sep.inputs[0])
    nt.links.new(sep.outputs["Z"], mapr.inputs["Value"])
    nt.links.new(mapr.outputs["Result"], ramp.inputs["Fac"])
    nt.links.new(ramp.outputs["Color"], bg.inputs["Color"])
    bg.inputs[1].default_value = 1.0
    scene.world = world
    scene.render.film_transparent = False

    sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
    sun.data.energy = 3.5
    sun.data.angle = math.radians(8)
    scene.collection.objects.link(sun)
    cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam"))
    cam.data.type = "ORTHO"
    scene.collection.objects.link(cam)
    scene.camera = cam

    spacing = 4.2
    extra = []
    names = list(sets)
    for i, name in enumerate(names):
        dx = (i - (len(names) - 1) / 2) * spacing
        for obj in sets[name]:
            obj.location.x += dx
        extra += mannequin(dx)

    for name, target_pt, direction, scale, res in shots:
        d = Vector(direction).normalized()
        cam.location = Vector(target_pt) + d * 20.0
        cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
        sun.rotation_euler = (Vector((d.x * 0.6 - d.y * 0.5, d.y * 0.6 + d.x * 0.5, 0.9))).to_track_quat("Z", "Y").to_euler()
        cam.data.ortho_scale = scale
        scene.render.resolution_x, scene.render.resolution_y = res
        scene.render.filepath = os.path.join(out_dir, "renders", name)
        bpy.ops.render.render(write_still=True)

    for i, name in enumerate(names):
        dx = (i - (len(names) - 1) / 2) * spacing
        for obj in sets[name]:
            obj.location.x -= dx
    for obj in extra:
        bpy.data.objects.remove(obj)
    bpy.data.objects.remove(sun)
    bpy.data.objects.remove(cam)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    flags = [a for a in argv if a.startswith("--")]
    paths = [a for a in argv if not a.startswith("--")]
    out_dir = os.path.abspath(paths[0]) if paths else os.path.abspath("assets/armor")
    os.makedirs(os.path.join(out_dir, "renders"), exist_ok=True)

    only = [a.split("=", 1)[1].split(",") for a in flags if a.startswith("--only=")]
    names = only[0] if only else list(SETS)
    manifest_path = os.path.join(out_dir, "manifest.json")

    bpy.ops.wm.read_factory_settings(use_empty=True)
    mats = make_materials()
    sets, manifest = {}, {"units": "studs", "limbs": list(LIMBS), "sets": {}}
    if only and os.path.exists(manifest_path):
        with open(manifest_path, encoding="utf-8") as fh:
            manifest["sets"] = json.load(fh)["sets"]
    for set_name in names:
        objs, entries = build_set(set_name, mats)
        sets[set_name] = objs
        manifest["sets"][set_name] = entries
        total = sum(e["tris"] for e in entries)
        for e in entries:
            print(f"PART {e['name']}: {e['tris']} tris, size {e['size']}")
        print(f"SET {set_name}: {len(entries)} meshes, {total} tris")
        bpy.ops.object.select_all(action="DESELECT")
        for obj in objs:
            obj.select_set(True)
        bpy.context.view_layer.objects.active = objs[0]
        bpy.ops.export_scene.gltf(filepath=os.path.join(out_dir, set_name.lower() + ".glb"),
                                  export_format="GLB", use_selection=True, export_apply=True)
    manifest["sets"] = {k: manifest["sets"][k] for k in SETS if k in manifest["sets"]}
    with open(manifest_path, "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=1)

    if "--no-render" not in flags:
        if "--preview" in flags:
            shots = [
                ("preview_front.png", (0, 0, -0.3), (0.45, 1, 0.3), 9.6, (1500, 1000)),
                ("preview_back.png", (0, 0, -0.3), (-0.5, -1, 0.3), 9.6, (1500, 1000)),
            ]
        else:
            shots = [
                ("front.png", (0, 0, -0.3), (0.45, 1, 0.3), 9.6, (1800, 1200)),
                ("back.png", (0, 0, -0.3), (-0.5, -1, 0.3), 9.6, (1800, 1200)),
                ("side.png", (0, 0, -0.3), (1, 0.12, 0.15), 9.6, (1800, 1200)),
                ("upper.png", (0, 0, 0.9), (0.3, 1, 0.25), 7.4, (1800, 900)),
            ]
        if only:  # close portraits of just these sets
            tag = "_".join(n.lower() for n in names) + "_"
            wide = 4.2 * (len(names) - 1)
            small = "--preview" in flags
            res = (int((560 if small else 1100) * (1 + wide / 5.0)), 700 if small else 1400)
            shots = [(tag + n, (0, 0, -0.35), d, 6.1 * max(1.0, res[0] / res[1]), res) for n, d in (
                ("front.png", (0.45, 1, 0.3)), ("back.png", (-0.5, -1, 0.3)), ("side.png", (1, 0.12, 0.15)))]
            if small:
                shots = shots[:2]
        render_views(out_dir, sets, shots)
    blend = "armor.blend" if not only else "_".join(n.lower() for n in names) + ".blend"
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(out_dir, blend))
    print("DONE")


if __name__ == "__main__":
    main()
