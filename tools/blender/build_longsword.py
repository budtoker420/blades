"""Builds the longsword procedurally and exports it.

Run headless:
    blender --background --factory-startup --python tools/blender/build_longsword.py -- <out_dir>

Units are metres. Origin is at the blade/guard junction; blade points +Z,
hilt points -Z, the flat of the blade faces +/-Y, the edges face +/-X.
One object per material so each becomes its own MeshPart in Roblox.
"""

import math
import os
import sys

import bmesh
import bpy
from mathutils import Vector

# ---------------------------------------------------------------- dimensions
BLADE_LEN = 0.92
GRIP_TOP = -0.030          # where the grip starts (below ferrule)
GRIP_BOTTOM = -0.215
POMMEL_END = -0.285
GUARD_HALF_SPAN = 0.115
GUARD_CURVE = 0.050        # how far the quillon tips sweep toward the blade


def lerp(a, b, t):
    return a + (b - a) * t


def sample(table, z):
    """Piecewise-linear lookup in a list of (z, value...) rows."""
    if z <= table[0][0]:
        return table[0][1:]
    for (z0, *v0), (z1, *v1) in zip(table, table[1:]):
        if z <= z1:
            t = (z - z0) / (z1 - z0)
            return [lerp(a, b, t) for a, b in zip(v0, v1)]
    return table[-1][1:]


# ------------------------------------------------------------------ helpers
def loft(name, rings, cap_start=True, cap_end=True, tip=None):
    """Bridge consecutive closed rings of equal vertex count into a mesh."""
    bm = bmesh.new()
    bm_rings = [[bm.verts.new(p) for p in ring] for ring in rings]
    n = len(rings[0])
    for a, b in zip(bm_rings, bm_rings[1:]):
        for i in range(n):
            j = (i + 1) % n
            bm.faces.new((a[i], a[j], b[j], b[i]))
    if cap_start:
        bm.faces.new(list(reversed(bm_rings[0])))
    if tip is not None:
        tv = bm.verts.new(tip)
        last = bm_rings[-1]
        for i in range(n):
            bm.faces.new((last[i], last[(i + 1) % n], tv))
    elif cap_end:
        bm.faces.new(bm_rings[-1])
    bm.normal_update()
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def shade(obj, sharp_angle_deg):
    mesh = obj.data
    for poly in mesh.polygons:
        poly.use_smooth = True
    try:
        mesh.set_sharp_from_angle(angle=math.radians(sharp_angle_deg))
    except AttributeError:
        pass


def material(name, rgb, metallic, roughness):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = (*rgb, 1.0)
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    mat.diffuse_color = (*rgb, 1.0)
    return mat


def lathe_ring(z, rx, ry, sides, phase=0.0):
    return [
        Vector((rx * math.cos(phase + 2 * math.pi * i / sides),
                ry * math.sin(phase + 2 * math.pi * i / sides), z))
        for i in range(sides)
    ]


# -------------------------------------------------------------------- blade
def build_blade():
    # z, half-width, half-thickness, fuller amount (1 = full fuller, 0 = ridge)
    profile = [
        (0.000, 0.0170, 0.0032, 0.0),   # narrow ricasso at the guard
        (0.035, 0.0170, 0.0032, 0.0),
        (0.060, 0.0215, 0.0031, 0.6),   # shoulders flare out
        (0.095, 0.0265, 0.0030, 1.0),   # widest point
        (0.300, 0.0240, 0.0027, 1.0),
        (0.560, 0.0205, 0.0023, 1.0),
        (0.640, 0.0192, 0.0022, 0.0),   # fuller runs out ~2/3 up
        (0.800, 0.0160, 0.0019, 0.0),
        (0.870, 0.0115, 0.0016, 0.0),
        (0.905, 0.0060, 0.0013, 0.0),
    ]
    stations = sorted({row[0] for row in profile} | {0.20, 0.43, 0.72})
    fuller_half = 0.0062
    rings = []
    for z in stations:
        w, t, f = sample(profile, z)
        fw = min(fuller_half, w * 0.45)
        shoulder_y = t * lerp(1.0 - fw / w, 1.0, f)
        centre_y = t * lerp(1.0, 0.42, f)
        rings.append([
            Vector((w, 0, z)),
            Vector((fw, shoulder_y, z)),
            Vector((0, centre_y, z)),
            Vector((-fw, shoulder_y, z)),
            Vector((-w, 0, z)),
            Vector((-fw, -shoulder_y, z)),
            Vector((0, -centre_y, z)),
            Vector((fw, -shoulder_y, z)),
        ])
    obj = loft("Blade", rings, tip=Vector((0, 0, BLADE_LEN)))
    shade(obj, 12)
    return obj


# -------------------------------------------------------------------- guard
def build_guard():
    centre_z = -0.008
    steps = 14
    rings = []
    for k in range(-steps, steps + 1):
        s = k / steps
        a = abs(s)
        x = s * GUARD_HALF_SPAN
        z = centre_z + GUARD_CURVE * a ** 2.2
        # tangent of the sweep curve in the XZ plane
        dz = GUARD_CURVE * 2.2 * a ** 1.2 / GUARD_HALF_SPAN * (1 if s >= 0 else -1)
        tangent = Vector((1, 0, dz)).normalized()
        normal = Vector((-tangent.z, 0, tangent.x))
        # arms taper outward, then flare slightly into a spatulate tip
        taper = lerp(1.0, 0.50, min(a / 0.8, 1.0) ** 0.8)
        flare = 1.0 + 0.55 * max(0.0, (a - 0.8) / 0.2) ** 2
        h = 0.0105 * taper * flare      # half height (along normal)
        d = 0.0085 * lerp(1.0, 0.60, a)  # half depth (Y)
        c = 0.35                         # chamfer fraction
        pts2d = [(h, d * (1 - c)), (h * (1 - c), d), (-h * (1 - c), d), (-h, d * (1 - c)),
                 (-h, -d * (1 - c)), (-h * (1 - c), -d), (h * (1 - c), -d), (h, -d * (1 - c))]
        origin = Vector((x, 0, z))
        rings.append([origin + normal * u + Vector((0, v, 0)) for u, v in pts2d])
    arms = loft("GuardArms", rings)

    # central block (ecusson) that the blade seats into, with a short langet
    block_profile = [
        (-0.020, 0.0150, 0.0100),
        (-0.016, 0.0175, 0.0115),
        (0.002, 0.0195, 0.0115),
        (0.008, 0.0150, 0.0085),
        (0.022, 0.0060, 0.0055),
    ]
    rings = []
    for z, hx, hy in block_profile:
        c = 0.3
        rings.append([Vector(p) for p in (
            (hx, hy * (1 - c), z), (hx * (1 - c), hy, z), (-hx * (1 - c), hy, z), (-hx, hy * (1 - c), z),
            (-hx, -hy * (1 - c), z), (-hx * (1 - c), -hy, z), (hx * (1 - c), -hy, z), (hx, -hy * (1 - c), z))])
    block = loft("GuardBlock", rings)

    # ferrule between guard and grip
    ferrule = loft("Ferrule", [
        lathe_ring(-0.019, 0.0150, 0.0128, 16),
        lathe_ring(-0.022, 0.0158, 0.0135, 16),
        lathe_ring(-0.027, 0.0158, 0.0135, 16),
        lathe_ring(GRIP_TOP, 0.0145, 0.0124, 16),
    ])

    for part in (arms, block, ferrule):
        part.select_set(True)
    bpy.context.view_layer.objects.active = arms
    bpy.ops.object.join()
    arms.name = arms.data.name = "Guard"
    shade(arms, 35)
    return arms


# --------------------------------------------------------------------- grip
def build_grip():
    sides = 14
    wraps = 17
    rings = []
    span = GRIP_TOP - GRIP_BOTTOM
    for i in range(wraps * 2 + 1):
        t = i / (wraps * 2)
        z = GRIP_TOP - span * t
        # slight swell a third of the way down, waisted toward the pommel
        body = lerp(0.0138, 0.0112, t) + 0.0010 * math.sin(math.pi * min(t / 0.6, 1.0))
        rib = 0.0007 if i % 2 == 1 else 0.0
        r = body + rib
        rings.append(lathe_ring(z, r, r * 0.86, sides, phase=t * math.pi * 1.5))
    obj = loft("Grip", rings)
    shade(obj, 60)
    return obj


# ------------------------------------------------------------------- pommel
def build_pommel():
    # teardrop / scent-stopper: narrow neck at the grip, widest near the end
    profile = [
        (GRIP_BOTTOM + 0.002, 0.0125),
        (GRIP_BOTTOM - 0.002, 0.0135),   # collar
        (GRIP_BOTTOM - 0.006, 0.0108),
        (GRIP_BOTTOM - 0.016, 0.0122),
        (GRIP_BOTTOM - 0.030, 0.0165),
        (GRIP_BOTTOM - 0.043, 0.0205),
        (GRIP_BOTTOM - 0.053, 0.0212),   # widest
        (GRIP_BOTTOM - 0.061, 0.0185),
        (GRIP_BOTTOM - 0.066, 0.0130),
        (GRIP_BOTTOM - 0.069, 0.0060),   # peen block
    ]
    sides = 8  # faceted, like the references
    rings = [lathe_ring(z, r, r * 0.92, sides, phase=math.pi / sides) for z, r in profile]
    obj = loft("Pommel", rings, tip=Vector((0, 0, POMMEL_END)))
    shade(obj, 25)
    return obj


# ------------------------------------------------------------------- output
def tri_count(obj):
    mesh = obj.data
    mesh.calc_loop_triangles()
    return len(mesh.loop_triangles)


def render_views(out_dir, parts):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 48
    scene.cycles.device = "CPU"
    scene.view_settings.view_transform = "Standard"
    # gradient studio world so the metal has something to reflect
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
    scene.render.film_transparent = True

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
        cam.location = Vector(target) + d * 3.0
        cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
        cam.rotation_euler.rotate_axis("Z", math.radians(roll_deg))
        cam.data.ortho_scale = scale
        scene.render.resolution_x, scene.render.resolution_y = res
        scene.render.filepath = os.path.join(out_dir, "renders", name)
        bpy.ops.render.render(write_still=True)

    mid = (0, 0, (BLADE_LEN + POMMEL_END) / 2)
    # full sword, diagonal like the reference photos, flat toward camera
    shoot("full_flat.png", mid, (0.15, -1, 0.1), 1.3, (900, 900), roll_deg=-45)
    # full sword edge-on (shows thickness / distal taper)
    shoot("full_edge.png", mid, (1, -0.12, 0.05), 1.3, (500, 1100))
    # hilt close-ups
    shoot("hilt_flat.png", (0, 0, -0.09), (0.25, -1, 0.15), 0.46, (800, 1000))
    shoot("hilt_three_quarter.png", (0, 0, -0.09), (0.8, -1, 0.5), 0.46, (800, 1000))


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    out_dir = os.path.abspath(argv[0]) if argv else os.path.abspath("assets/longsword")
    do_render = "--no-render" not in argv
    os.makedirs(os.path.join(out_dir, "renders"), exist_ok=True)

    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.unit_settings.system = "METRIC"
    scene.unit_settings.scale_length = 1.0

    steel = material("Steel", (0.62, 0.63, 0.65), 1.0, 0.28)
    pewter = material("Pewter", (0.42, 0.40, 0.36), 1.0, 0.45)
    leather = material("Leather", (0.02, 0.018, 0.018), 0.0, 0.6)

    parts = []
    for build, mat in ((build_blade, steel), (build_guard, pewter),
                       (build_grip, leather), (build_pommel, pewter)):
        bpy.ops.object.select_all(action="DESELECT")
        obj = build()
        obj.data.materials.append(mat)
        parts.append(obj)

    total = 0
    for obj in parts:
        n = tri_count(obj)
        total += n
        print(f"PART {obj.name}: {n} tris")
    print(f"TOTAL tris: {total}")
    print(f"LENGTH overall: {BLADE_LEN - POMMEL_END:.3f} m, blade {BLADE_LEN:.3f} m, "
          f"guard span {2 * GUARD_HALF_SPAN:.3f} m")

    bpy.ops.object.select_all(action="DESELECT")
    for obj in parts:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.export_scene.gltf(filepath=os.path.join(out_dir, "longsword.glb"),
                              export_format="GLB", use_selection=True, export_apply=True)
    bpy.ops.export_scene.fbx(filepath=os.path.join(out_dir, "longsword.fbx"),
                             use_selection=True, apply_unit_scale=True,
                             mesh_smooth_type="FACE")
    # render before saving so the PNG metadata carries no local file path
    if do_render:
        render_views(out_dir, parts)
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(out_dir, "longsword.blend"))
    print("DONE")


main()
