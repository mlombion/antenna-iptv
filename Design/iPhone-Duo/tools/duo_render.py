# Photoreal renders of the iPhone Duo mockups. Run:
#   Blender -b -P duo_render.py -- <render dir> <scene> [preview]
# Scenes: hero, tabletop, stadium, remote, movies, watchtwo, face_front, face_back
import bpy, bmesh, math, sys, os
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
ROOT, SCENE = argv[0], argv[1]
PREVIEW = len(argv) > 2 and argv[2] == "preview"
TEX = os.path.join(ROOT, "tex")

# ---- Device measurements (metres), from Apple's published screen sizes
W, H, T = 0.0805, 0.1145, 0.0046        # one half: hinge-to-edge, height, thickness
SW, SH = 0.0788, 0.1109                 # inner screen per half (width), height
OW, OH = 0.0772, 0.1123                 # outer screen
R_OUT, R_SCREEN = 0.0105, 0.0092

# ---- Reset
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene

def rrect(x0, x1, y0, y1, radii, seg=14):
    """Rounded rectangle, counter-clockwise; radii = (bottom-left, bottom-right, top-right, top-left)."""
    pts = []
    corners = [((x0, y0), radii[0], 180), ((x1, y0), radii[1], 270), ((x1, y1), radii[2], 0), ((x0, y1), radii[3], 90)]
    for (cx, cy), r, start in corners:
        sx = 1 if cx == x0 else -1
        sy = 1 if cy == y0 else -1
        ccx, ccy = cx + sx * r, cy + sy * r
        n = seg if r > 0.0002 else 1
        for i in range(n + 1 if n > 1 else 1):
            a = math.radians(start + 90 * (i / seg if n > 1 else 0.5))
            pts.append((ccx + r * math.cos(a), ccy + r * math.sin(a)) if n > 1 else (cx, cy))
    return pts

def slab(name, pts, z0, z1, mats):
    """Extruded outline: material 0 top, 1 bottom, 2 sides."""
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bot = [bm.verts.new((x, y, z0)) for x, y in pts]
    top = [bm.verts.new((x, y, z1)) for x, y in pts]
    ft = bm.faces.new(top); ft.material_index = 0
    fb = bm.faces.new(list(reversed(bot))); fb.material_index = 1
    n = len(pts)
    for i in range(n):
        f = bm.faces.new((bot[i], bot[(i + 1) % n], top[(i + 1) % n], top[i])); f.material_index = 2
    bm.to_mesh(me); bm.free()
    ob = bpy.data.objects.new(name, me)
    for m in mats: me.materials.append(m)
    scene.collection.objects.link(ob)
    bev = ob.modifiers.new("Bevel", "BEVEL")
    bev.width = 0.0007; bev.segments = 4; bev.limit_method = "ANGLE"; bev.angle_limit = math.radians(50)
    for p in me.polygons: p.use_smooth = True
    try:
        ob.modifiers.new("Smooth", "NODES")  # placeholder removed below if unsupported
        ob.modifiers.remove(ob.modifiers["Smooth"])
    except Exception:
        pass
    me.set_sharp_from_angle(angle=math.radians(40)) if hasattr(me, "set_sharp_from_angle") else None
    return ob

def flat(name, pts, z, mat, uv, flip=False):
    """A screen: filled outline at height z with UVs from uv(x, y)."""
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    vs = [bm.verts.new((x, y, z)) for x, y in pts]
    f = bm.faces.new(list(reversed(vs)) if flip else vs)
    layer = bm.loops.layers.uv.new("UV")
    for loop in f.loops:
        loop[layer].uv = uv(loop.vert.co.x, loop.vert.co.y)
    bm.to_mesh(me); bm.free()
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    scene.collection.objects.link(ob)
    return ob

# ---- Materials
def principled(name, color, metallic=0.0, rough=0.4, coat=0.0, aniso=0.0):
    m = bpy.data.materials.new(name); m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Metallic"].default_value = metallic
    b.inputs["Roughness"].default_value = rough
    if coat: b.inputs["Coat Weight"].default_value = coat
    if aniso: b.inputs["Anisotropic"].default_value = aniso
    return m

titanium = principled("Titanium", (0.56, 0.55, 0.52), metallic=1.0, rough=0.24, aniso=0.3)
backglass = principled("BackGlass", (0.60, 0.58, 0.55), rough=0.5, coat=0.6)
bezel = principled("Bezel", (0.004, 0.004, 0.005), rough=0.14, coat=0.5)

def screen_mat(name, img, strength=1.0):
    strength *= 1.35
    m = bpy.data.materials.new(name); m.use_nodes = True
    nt = m.node_tree; b = nt.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.0, 0.0, 0.0, 1)
    b.inputs["Roughness"].default_value = 0.10
    b.inputs["Coat Weight"].default_value = 0.55
    b.inputs["Coat Roughness"].default_value = 0.09
    t = nt.nodes.new("ShaderNodeTexImage")
    t.image = bpy.data.images.load(os.path.join(TEX, img)); t.interpolation = "Cubic"
    nt.links.new(t.outputs["Color"], b.inputs["Emission Color"])
    b.inputs["Emission Strength"].default_value = strength
    return m

# ---- Floor and world
def floor(color=(0.010, 0.0105, 0.012), rough=0.8):
    bpy.ops.mesh.primitive_plane_add(size=30, location=(0, 0, 0))
    f = bpy.context.object; f.name = "Floor"
    m = principled("Floor", color, rough=rough)
    nt = m.node_tree; b = nt.nodes["Principled BSDF"]
    noise = nt.nodes.new("ShaderNodeTexNoise"); noise.inputs["Scale"].default_value = 900; noise.inputs["Detail"].default_value = 2
    bump = nt.nodes.new("ShaderNodeBump"); bump.inputs["Strength"].default_value = 0.3; bump.inputs["Distance"].default_value = 0.00004
    nt.links.new(noise.outputs["Fac"], bump.inputs["Height"]); nt.links.new(bump.outputs["Normal"], b.inputs["Normal"])
    f.data.materials.append(m)

world = bpy.data.worlds.new("World"); scene.world = world; world.use_nodes = True
world.node_tree.nodes["Background"].inputs["Color"].default_value = (0.012, 0.013, 0.016, 1)
world.node_tree.nodes["Background"].inputs["Strength"].default_value = 1.0

LIGHT_SCALE = 0.12

def area(name, loc, target, size, power, color=(1, 1, 1), spread=55):
    l = bpy.data.lights.new(name, "AREA"); l.size = size; l.energy = power * LIGHT_SCALE; l.color = color
    l.shape = "DISK"
    l.spread = math.radians(spread)
    o = bpy.data.objects.new(name, l); scene.collection.objects.link(o)
    o.location = loc
    d = Vector(target) - Vector(loc); o.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()
    return o

def camera(loc, target, lens=70, fstop=None, focus=None):
    c = bpy.data.cameras.new("Cam"); c.lens = lens
    o = bpy.data.objects.new("Cam", c); scene.collection.objects.link(o)
    o.location = loc
    d = Vector(target) - Vector(loc); o.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()
    if fstop:
        c.dof.use_dof = True; c.dof.aperture_fstop = fstop
        c.dof.focus_distance = focus if focus else d.length
    scene.camera = o
    return o

# ---- The phone
def duo(inner_img, outer_img=None, fold_deg=0.0, location=(0, 0, 0), rot_z=0.0, inner_strength=1.0, outer_strength=1.0):
    root = bpy.data.objects.new("Duo", None); scene.collection.objects.link(root)
    inner = screen_mat("Inner", inner_img, inner_strength)
    uv_inner = lambda x, y: ((x + SW) / (2 * SW), (y + SH / 2) / SH)
    # Left half: x in [-W, 0]
    lb = slab("LeftBody", rrect(-W, 0, -H / 2, H / 2, (R_OUT, 0.0004, 0.0004, R_OUT)), 0, T, [bezel, backglass, titanium])
    ls = flat("LeftScreen", rrect(-SW, -0.00005, -SH / 2, SH / 2, (R_SCREEN, 0, 0, R_SCREEN)), T + 0.00004, inner, uv_inner)
    for o in (lb, ls): o.parent = root
    # Right half folds around the inner edge of the hinge
    pivot = bpy.data.objects.new("Pivot", None); scene.collection.objects.link(pivot)
    pivot.parent = root; pivot.location = (0, 0, T)
    rb = slab("RightBody", rrect(0, W, -H / 2, H / 2, (0.0004, R_OUT, R_OUT, 0.0004)), -T, 0, [bezel, backglass, titanium])
    rs = flat("RightScreen", rrect(0.00005, SW, -SH / 2, SH / 2, (0, R_SCREEN, R_SCREEN, 0)), 0.00004, inner, lambda x, y: uv_inner(x, y))
    parts = [rb, rs]
    if outer_img:
        outer = screen_mat("Outer", outer_img, outer_strength)
        x0 = (W - OW) / 2
        os_ = flat("OuterScreen", rrect(x0, x0 + OW, -OH / 2, OH / 2, (R_SCREEN, R_SCREEN, R_SCREEN, R_SCREEN)), -T - 0.00004, outer,
                   lambda x, y: ((y + OH / 2) / OH, (x - x0) / OW), flip=True)
        parts.append(os_)
    for o in parts: o.parent = pivot
    pivot.rotation_euler = (0, -math.radians(fold_deg), 0)
    # Hinge spine
    bpy.ops.mesh.primitive_cylinder_add(radius=T / 2, depth=H - 0.004, vertices=48, location=(T / 2, 0, T / 2), rotation=(math.radians(90), 0, 0))
    sp = bpy.context.object; sp.data.materials.append(titanium); sp.parent = root
    bpy.ops.object.shade_smooth()
    root.location = location; root.rotation_euler = (0, 0, rot_z)
    return root

def closed_duo(outer_img, location=(0, 0, 0), rot_z=0.0, strength=1.0):
    root = bpy.data.objects.new("Closed", None); scene.collection.objects.link(root)
    outline = rrect(-W / 2, W / 2, -H / 2, H / 2, (R_OUT, R_OUT, R_OUT, R_OUT))
    a = slab("ClosedA", outline, 0, T, [bezel, backglass, titanium])
    b = slab("ClosedB", outline, T + 0.00035, 2 * T + 0.00035, [backglass, bezel, titanium])
    outer = screen_mat("ClosedOuter", outer_img, strength)
    s = flat("ClosedScreen", rrect(-OW / 2, OW / 2, -OH / 2, OH / 2, (R_SCREEN,) * 4), 2 * T + 0.00039, outer,
             lambda x, y: ((x + OW / 2) / OW, (y + OH / 2) / OH))
    # The top glass is the bezel colour around the outer screen
    b.data.materials[0] = bezel
    for o in (a, b, s): o.parent = root
    root.location = location; root.rotation_euler = (0, 0, rot_z)
    return root

# ---- Scenes
floor()
key_color, rim_color = (1.0, 0.97, 0.93), (0.85, 0.9, 1.0)

if SCENE == "hero":
    duo("Stadium.png", location=(0.035, 0.0, 0), rot_z=math.radians(-10))
    closed_duo("Main.png", location=(-0.115, -0.012, 0), rot_z=math.radians(8))
    area("Key", (-0.55, -0.45, 0.85), (0, 0, 0), 0.9, 70, key_color)
    area("Rim", (0.6, 0.55, 0.10), (0, 0, 0.01), 0.5, 45, rim_color)
    area("Fill", (0.35, -0.6, 0.30), (0, 0, 0), 0.7, 30)
    camera((-0.018, -0.37, 0.38), (-0.018, 0.0, 0.0), lens=60, fstop=8)
    res = (2560, 1600)
elif SCENE in ("stadium", "remote", "movies", "watchtwo"):
    img = {"stadium": "Stadium.png", "remote": "Remote.png", "movies": "Movies.png", "watchtwo": "WatchTwo.png"}[SCENE]
    duo(img, location=(0, 0, 0), rot_z=math.radians(-14))
    area("Key", (-0.5, -0.5, 0.8), (0, 0, 0), 0.9, 65, key_color)
    area("Rim", (0.55, 0.55, 0.10), (0, 0, 0.01), 0.5, 45, rim_color)
    area("Fill", (0.45, -0.5, 0.30), (0, 0, 0), 0.7, 30)
    camera((0.092, -0.312, 0.232), (0.0, 0.002, 0.0), lens=66, fstop=6.3)
    res = (2560, 1600)
elif SCENE in ("tabletop", "face_front"):
    img = "Tabletop.png" if SCENE == "tabletop" else "FaceYou.png"
    duo(img, outer_img="FaceThem.png", fold_deg=80, location=(0, 0, 0), rot_z=math.radians(0))
    area("Key", (-0.6, -0.35, 0.6), (0, 0, 0.04), 0.9, 60, key_color)
    area("Rim", (0.55, 0.45, 0.10), (0, 0, 0.05), 0.5, 45, rim_color)
    area("Fill", (-0.15, -0.7, 0.25), (0, 0, 0.04), 0.7, 30)
    camera((-0.40, -0.27, 0.25), (0.0, 0.0, 0.03), lens=68, fstop=6)
    res = (2400, 1600)
elif SCENE == "face_back":
    duo("FaceYou.png", outer_img="FaceThem.png", fold_deg=80, location=(0, 0, 0))
    area("Key", (0.6, 0.35, 0.6), (0, 0, 0.04), 0.9, 60, key_color)
    area("Rim", (-0.5, -0.55, 0.45), (0, 0, 0.04), 0.8, 50, rim_color)
    area("Top", (0.1, 0.0, 1.1), (0, 0, 0), 1.6, 30)
    camera((0.36, 0.21, 0.15), (0.0, 0.0, 0.045), lens=75, fstop=6)
    res = (2400, 1600)
else:
    raise SystemExit("unknown scene " + SCENE)

# ---- Render settings
scene.render.engine = "CYCLES"
prefs = bpy.context.preferences.addons["cycles"].preferences
try:
    prefs.compute_device_type = "METAL"; prefs.get_devices()
    for d in prefs.devices: d.use = True
    scene.cycles.device = "GPU"
except Exception as e:
    print("GPU unavailable:", e)
scene.cycles.samples = 48 if PREVIEW else 384
scene.cycles.use_denoising = True
scene.render.resolution_x, scene.render.resolution_y = res
scene.render.resolution_percentage = 40 if PREVIEW else 100
scene.view_settings.view_transform = "AgX"
scene.view_settings.look = "AgX - Medium High Contrast"
scene.render.image_settings.file_format = "PNG"
scene.render.filepath = os.path.join(ROOT, "out", SCENE + ("_preview" if PREVIEW else "") + ".png")
bpy.ops.render.render(write_still=True)
print("WROTE", scene.render.filepath)
