"""What the things on the dock are made of. Real bodies under real light, rendered with Blender. Everything stands on z = 0, is about
two units wide and two high, and is seen from the front and a little from above."""
import bpy, math, random
from mathutils import Vector, noise
R = math.radians

def rgb(h): return tuple(((int(h[i:i + 2], 16) / 255 + .055) / 1.055) ** 2.4 if int(h[i:i + 2], 16) > 10 else int(h[i:i + 2], 16) / 255 / 12.92 for i in (1, 3, 5)) + (1,)

def fresh():
    bpy.ops.wm.read_factory_settings(use_empty=True); sc = bpy.context.scene
    sc.render.engine = 'CYCLES'; pre = bpy.context.preferences.addons['cycles'].preferences; pre.compute_device_type = 'METAL'; pre.get_devices()
    for d in pre.devices: d.use = d.type == 'METAL'
    sc.cycles.device = 'GPU'; sc.cycles.samples = 160; sc.cycles.use_denoising = True; sc.cycles.max_bounces = 10; sc.cycles.transparent_max_bounces = 12; sc.cycles.caustics_reflective = False; sc.cycles.caustics_refractive = False
    sc.render.film_transparent = True; sc.render.resolution_x = sc.render.resolution_y = 768; sc.view_settings.view_transform = 'Khronos PBR Neutral'; sc.view_settings.exposure = .1
    sc.render.image_settings.file_format = 'PNG'; sc.render.image_settings.color_mode = 'RGBA'
    cam = bpy.data.objects.new('cam', bpy.data.cameras.new('cam')); sc.collection.objects.link(cam); sc.camera = cam; cam.data.lens = 85; d = 7.0
    cam.location = (0, -d, 1.0 + d * math.tan(R(9))); cam.rotation_euler = (R(90 - 9), 0, 0); cam.data.lens = 85 * d / 6.4
    # A room of light: bright above, a strip at each side, dark below, so that metal and glass have something to show.
    w = bpy.data.worlds.new('w'); sc.world = w; w.use_nodes = True; n, l = w.node_tree.nodes, w.node_tree.links; n.clear()
    out, bg, tex, ramp, xyz = (n.new('ShaderNode' + t) for t in ('OutputWorld', 'Background', 'TexCoord', 'ValToRGB', 'SeparateXYZ')); maps = n.new('ShaderNodeMapRange'); maps.inputs[1].default_value = -1
    l.new(tex.outputs['Generated'], xyz.inputs[0]); l.new(xyz.outputs[2], maps.inputs[0]); l.new(maps.outputs[0], ramp.inputs[0]); l.new(ramp.outputs[0], bg.inputs[0]); l.new(bg.outputs[0], out.inputs[0])
    e = ramp.color_ramp.elements; e[0].position = .3; e[0].color = (.10, .10, .12, 1); e[1].position = .85; e[1].color = (1, 1, 1, 1); m = e.new(.5); m.color = (.36, .38, .42, 1); bg.inputs[1].default_value = .75
    def lamp(at, size, power, to=(0, 0, 1), colour=(1, 1, 1)):
        a = bpy.data.lights.new('a', 'AREA'); a.shape = 'RECTANGLE'; a.size, a.size_y = size; a.energy = power; a.color = colour; o = bpy.data.objects.new('a', a); o.location = at; o.rotation_euler = (Vector(to) - Vector(at)).to_track_quat('-Z', 'Y').to_euler(); sc.collection.objects.link(o)
    lamp((0, -1.6, 5.2), (4.5, 2.2), 230); lamp((-4.2, -2.6, 2.6), (.9, 4), 90); lamp((4.2, -1.2, 2.2), (.7, 4), 70); lamp((0, 3.4, 3.6), (4, 1), 120); lamp((0, -6, 3.2), (3, 1), 40)

def mat(colour, metal=0, rough=.4, coat=0, glass=0, glow=0, sheen=0, bump=None, ior=1.45, alpha=1, tex=None):
    m = bpy.data.materials.new('m'); m.use_nodes = True; n, l = m.node_tree.nodes, m.node_tree.links; p = n['Principled BSDF']; i = p.inputs
    c = rgb(colour) if isinstance(colour, str) else colour; i['Base Color'].default_value = c; i['Metallic'].default_value = metal; i['Roughness'].default_value = rough; i['Coat Weight'].default_value = coat; i['Coat Roughness'].default_value = .06
    i['Transmission Weight'].default_value = glass; i['IOR'].default_value = ior; i['Sheen Weight'].default_value = sheen; i['Alpha'].default_value = alpha
    if glow: i['Emission Color'].default_value = c; i['Emission Strength'].default_value = glow
    if tex: tex(n, l, p)
    if bump:
        kind, scale, strong = bump; co = n.new('ShaderNodeTexCoord'); mp = n.new('ShaderNodeMapping'); t = n.new('ShaderNodeTexVoronoi' if kind == 'leather' else 'ShaderNodeTexNoise'); b = n.new('ShaderNodeBump')
        mp.inputs['Scale'].default_value = (scale, scale * (.02 if kind == 'brushed' else 1), scale) if kind != 'brushed' else (scale * .02, scale, scale)
        t.inputs['Scale'].default_value = 1; b.inputs['Strength'].default_value = strong; b.inputs['Distance'].default_value = .02
        l.new(co.outputs['Object'], mp.inputs[0]); l.new(mp.outputs[0], t.inputs['Vector']); l.new(t.outputs[0], b.inputs['Height']); l.new(b.outputs[0], i['Normal'])
    return m
def wood(a, b, scale=3):
    def tex(n, l, p):
        co = n.new('ShaderNodeTexCoord'); mp = n.new('ShaderNodeMapping'); mp.inputs['Scale'].default_value = (.5 * scale, scale, 4 * scale); t = n.new('ShaderNodeTexNoise'); t.inputs['Detail'].default_value = 8; t.inputs['Distortion'].default_value = 1.4; r = n.new('ShaderNodeValToRGB')
        r.color_ramp.elements[0].color = rgb(a); r.color_ramp.elements[1].color = rgb(b); r.color_ramp.elements[0].position = .35; r.color_ramp.elements[1].position = .68
        l.new(co.outputs['Object'], mp.inputs[0]); l.new(mp.outputs[0], t.inputs['Vector']); l.new(t.outputs[0], r.inputs[0]); l.new(r.outputs[0], p.inputs['Base Color'])
    return mat(a, rough=.35, coat=.5, tex=tex)

STEEL = lambda: mat('#C9CDD3', metal=1, rough=.24, bump=('brushed', 60, .12))
CHROME = lambda: mat('#E6E8EC', metal=1, rough=.07)
BRASS = lambda: mat('#E0B45C', metal=1, rough=.18)
DARK = lambda: mat('#26282D', rough=.3, coat=.6)
BLACKGLASS = lambda: mat('#050608', rough=.05, coat=1)
PAPER = lambda c='#F7F4EC': mat(c, rough=.75)
EMBER = lambda: mat('#E8562A', rough=.28, coat=.8)
CLEAR = lambda c='#FFFFFF': mat(c, glass=1, rough=.02, ior=1.45)

def link(o, m=None, at=(0, 0, 0), turn=(0, 0, 0), up=None):
    bpy.context.scene.collection.objects.link(o)
    if m: o.data.materials.append(m)
    o.location = at; o.rotation_euler = [R(t) for t in turn]
    if up: o.parent = up
    return o
def smooth(o, bevel=0, seg=5, angle=40):
    if bevel: b = o.modifiers.new('b', 'BEVEL'); b.width = bevel; b.segments = seg; b.limit_method = 'ANGLE'; b.angle_limit = R(30); b.harden_normals = False
    for p in o.data.polygons: p.use_smooth = True
    w = o.modifiers.new('w', 'WEIGHTED_NORMAL'); w.keep_sharp = True; return o
def group(at=(0, 0, 0), turn=(0, 0, 0), up=None): return link(bpy.data.objects.new('g', None), None, at, turn, up)
def mesh(v, f): m = bpy.data.meshes.new('m'); m.from_pydata(v, [], f); m.update(); return bpy.data.objects.new('o', m)
def box(size, m, at=(0, 0, 0), turn=(0, 0, 0), r=.03, up=None):
    x, y, z = (s / 2 for s in size); v = [(a * x, b * y, c * z) for a in (-1, 1) for b in (-1, 1) for c in (-1, 1)]
    return smooth(link(mesh(v, [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]), m, at, turn, up), min(r, x * .98, y * .98, z * .98))
def outline(w, h, r, n=14, p=2.0):
    """A rectangle with round corners, seen from the front, as points in x and z."""
    r = min(r, w / 2, h / 2); out = []
    for cx, cz, a in ((w / 2 - r, h / 2 - r, 0), (-w / 2 + r, h / 2 - r, 90), (-w / 2 + r, -h / 2 + r, 180), (w / 2 - r, -h / 2 + r, 270)):
        for k in range(n + 1): t = R(a + 90 * k / n); c, s = math.cos(t), math.sin(t); out.append((cx + r * math.copysign(abs(c) ** (2 / p), c), cz + r * math.copysign(abs(s) ** (2 / p), s)))
    return out
def slab(shapes, deep, m, at=(0, 0, 0), turn=(0, 0, 0), r=.02, up=None, seg=4):
    """Outlines pushed into the depth. The first is the body, the rest are holes. The front lies at y = -deep / 2."""
    c = bpy.data.curves.new('c', 'CURVE'); c.dimensions = '2D'; c.fill_mode = 'BOTH'; c.extrude = max(0, deep / 2 - r); c.bevel_depth = r; c.bevel_resolution = seg; c.offset = -r
    for pts in shapes:
        s = c.splines.new('POLY'); s.points.add(len(pts) - 1); s.use_cyclic_u = True
        for q, (x, z) in zip(s.points, pts): q.co = (x, z, 0, 1)
    o = bpy.data.objects.new('s', c); bpy.context.scene.collection.objects.link(o); dg = bpy.context.evaluated_depsgraph_get(); me = bpy.data.meshes.new_from_object(o.evaluated_get(dg)); bpy.data.objects.remove(o)
    me.transform(__import__('mathutils').Matrix.Rotation(R(90), 4, 'X')); me.materials.clear(); o = bpy.data.objects.new('s', me); link(o, m, at, turn, up)
    for p in me.polygons: p.use_smooth = True
    e = o.modifiers.new('e', 'EDGE_SPLIT'); e.split_angle = R(35); return o
def plate(w, h, deep, m, r=.1, edge=.02, p=2.0, **k): return slab([outline(w, h, r, p=p)], deep, m, r=edge, **k)
def frame(w, h, wall, deep, m, r=.1, edge=.02, **k): return slab([outline(w, h, r), outline(w - 2 * wall, h - 2 * wall, max(.005, r - wall))[::-1]], deep, m, r=edge, **k)
def ring(cx, cz, a, n=64): return [(cx + a * math.cos(2 * math.pi * k / n), cz + a * math.sin(2 * math.pi * k / n)) for k in range(n)]
def lathe(line, m, at=(0, 0, 0), turn=(0, 0, 0), up=None, n=96, shut=True):
    """A line of (radius, height) turned around the upright axis."""
    v, f = [], []
    for a in range(n):
        t = 2 * math.pi * a / n
        for r_, z in line: v.append((r_ * math.cos(t), r_ * math.sin(t), z))
    k = len(line)
    for a in range(n):
        for j in range(k - 1): b = (a + 1) % n; f.append((a * k + j, b * k + j, b * k + j + 1, a * k + j + 1))
    o = mesh(v, f); link(o, m, at, turn, up); bpy.context.view_layer.objects.active = o
    for p in o.data.polygons: p.use_smooth = True
    e = o.modifiers.new('e', 'EDGE_SPLIT'); e.split_angle = R(38); return o
def drum(r_, h, m, at=(0, 0, 0), turn=(0, 0, 0), b=.02, up=None):
    b = min(b, h / 2.01, r_ / 2); arc = [(r_ - b + b * math.sin(R(t)), -h / 2 + b - b * math.cos(R(t))) for t in range(0, 91, 15)]; arc2 = [(r_ - b + b * math.cos(R(t)), h / 2 - b + b * math.sin(R(t))) for t in range(0, 91, 15)]
    return lathe([(0, -h / 2)] + arc + arc2 + [(0, h / 2)], m, at, turn, up)
def ball(r_, m, at=(0, 0, 0), up=None, squash=(1, 1, 1)):
    o = lathe([(r_ * math.sin(R(t)), -r_ * math.cos(R(t))) for t in range(0, 181, 3)], m, at, up=up); o.scale = squash; return o
def tube(points, r_, m, up=None, shut=False, at=(0, 0, 0), turn=(0, 0, 0), soft=True):
    c = bpy.data.curves.new('t', 'CURVE'); c.dimensions = '3D'; c.bevel_depth = r_; c.bevel_resolution = 6; c.use_fill_caps = True; c.resolution_u = 16
    s = c.splines.new('NURBS' if soft and len(points) > 2 else 'POLY'); s.points.add(len(points) - 1); s.use_cyclic_u = shut
    for q, p in zip(s.points, points): q.co = (*p, 1)
    if soft and len(points) > 2: s.order_u = 3; s.use_endpoint_u = not shut
    return link(bpy.data.objects.new('t', c), m, at, turn, up)
def text(words, size, m, at=(0, 0, 0), turn=(90, 0, 0), deep=.01, up=None, font='/System/Library/Fonts/HelveticaNeue.ttc', bold=False):
    c = bpy.data.curves.new('x', 'FONT'); c.body = words; c.size = size; c.extrude = deep; c.bevel_depth = min(.004, deep / 3); c.align_x = 'CENTER'; c.align_y = 'CENTER'
    try: c.font = bpy.data.fonts.load(font)
    except Exception: pass
    if bold: c.offset = size * .018
    return link(bpy.data.objects.new('x', c), m, at, turn, up)
def screen(w, h, colour_top, colour_low, at=(0, 0, 0), turn=(0, 0, 0), up=None, glow=.9, r=.05):
    """A lit picture tube: colours from above to below, behind glass."""
    def tex(n, l, p):
        co = n.new('ShaderNodeTexCoord'); x = n.new('ShaderNodeSeparateXYZ'); mr = n.new('ShaderNodeMapRange'); mr.inputs[1].default_value = -h / 2; mr.inputs[2].default_value = h / 2; ra = n.new('ShaderNodeValToRGB'); ra.color_ramp.elements[0].color = rgb(colour_low); ra.color_ramp.elements[1].color = rgb(colour_top)
        l.new(co.outputs['Object'], x.inputs[0]); l.new(x.outputs[2], mr.inputs[0]); l.new(mr.outputs[0], ra.inputs[0]); l.new(ra.outputs[0], p.inputs['Emission Color']); l.new(ra.outputs[0], p.inputs['Base Color']); p.inputs['Emission Strength'].default_value = glow
    return slab([outline(w, h, r)], .02, mat('#000000', rough=.12, coat=1, tex=tex), at=at, turn=turn, r=.004, up=up)
def save(path): bpy.context.scene.render.filepath = path; bpy.ops.render.render(write_still=True)
