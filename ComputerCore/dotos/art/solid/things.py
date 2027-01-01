"""The things themselves. Each function builds one and leaves it standing in front of the camera."""
from kit import *

def files():
    # A cabinet for index cards: enamelled steel, two drawers, brass for what a hand touches.
    blue = mat('#2F6FB5', rough=.32, coat=.7); front = mat('#3E86D2', rough=.28, coat=.9); g = group(turn=(0, 0, -14))
    box((1.72, 1.0, 1.86), blue, (0, .1, .97), r=.07, up=g); box((1.6, .9, .06), DARK(), (0, .1, .03), up=g)
    for z in (1.42, .54):
        out = -.1 if z < 1 else -.34
        box((1.54, .5, .76), front, (0, -.36 + out, z), r=.05, up=g)
        if z > 1:
            for k in range(9): box((1.36, .012, .62), PAPER(['#FBF7EC', '#F2E6CB', '#FFFFFF'][k % 3]), (0, -.3 + out + .03 * k + .1, z + .13 + .012 * (k % 4)), r=.004, up=g)
        frame(.72, .25, .035, .04, BRASS(), r=.05, edge=.012, at=(0, -.62 + out, z + .16), up=g); plate(.66, .2, .02, PAPER(), r=.02, edge=.004, at=(0, -.615 + out, z + .16), up=g); box((.4, .01, .025), mat('#8A8578'), (0, -.627 + out, z + .16), r=.002, up=g)
        tube([(-.24, -.61 + out, z - .1), (-.24, -.74 + out, z - .13), (-.16, -.76 + out, z - .17), (.16, -.76 + out, z - .17), (.24, -.74 + out, z - .13), (.24, -.61 + out, z - .1)], .035, BRASS(), up=g)
    drum(.05, .03, EMBER(), (.62, -.63 - .1, .8), (90, 0, 0), up=g)

def launcher():
    # Nine enamel drops set into a turned metal disc.
    c = group((0, 0, 1.0), (-4, 0, 0)); drum(1.0, .2, CHROME(), turn=(90, 0, 0), b=.08, up=c); drum(.9, .06, STEEL(), (0, -.09, 0), (90, 0, 0), b=.02, up=c)
    for i, h in enumerate(('#E8562A', '#F2A93B', '#F4D35E', '#D9486E', '#F5F3EE', '#5BB98B', '#7D5BD0', '#3E86D2', '#3FB6C9')):
        x, z = (i % 3 - 1) * .43, (1 - i // 3) * .43; drum(.185, .03, CHROME(), (x, -.125, z), (90, 0, 0), b=.012, up=c); ball(.158, mat(h, rough=.16, coat=1), (x, -.14, z), up=c, squash=(1, .45, 1))

def terminal():
    # A deep picture tube in a steel frame.
    g = group((0, 0, 1.0)); plate(2.0, 1.86, .3, STEEL(), r=.2, edge=.05, up=g); frame(1.84, 1.7, .05, .08, mat('#5C6068', metal=1, rough=.4), r=.14, at=(0, -.14, 0), up=g)
    screen(1.74, 1.6, '#23272E', '#07080A', (0, -.15, 0), up=g, glow=.25, r=.12); lit = mat('#F2561D', glow=1.15)
    tube([(-.58, -.18, .42), (-.2, -.18, .12), (-.58, -.18, -.18)], .062, lit, up=g, soft=False); box((.55, .03, .1), mat('#F6F2EA', glow=1.4), (.22, -.18, -.2), r=.02, up=g)
    for k in range(3): box((.9 - .24 * k, .01, .04), mat('#6E7683', glow=.7), (-.24 - .12 * k * .9, -.17, .72 - .1 * k), r=.005, up=g)

def editor():
    # A writing pad with torn leaves, and a pencil lying across.
    g = group((0, 0, .98), (-10, 0, 5)); 
    for k in range(5): plate(1.56, 1.84, .03, PAPER('#FFF3BF' if k else '#FFF7D2'), r=.03, edge=.004, at=(.006 * k, .03 * k, -.006 * k), up=g)
    plate(1.6, .3, .2, mat('#7A3B1E', rough=.4, coat=.4, bump=('leather', 60, .3)), r=.04, at=(0, .03, .84), up=g)
    for k in range(9): box((1.44, .006, .012), mat('#8FB7DA'), (0, -.02, .5 - .15 * k), r=.001, up=g)
    box((.012, .006, 1.5), mat('#E2705A'), (-.56, -.021, -.14), r=.001, up=g)
    for k, w in enumerate((.86, 1.0, .7, .92)): box((w, .006, .04), mat('#4A4F5C'), (-.46 + w / 2, -.022, .435 - .15 * k), r=.002, up=g)
    p = group((.28, -.22, -.3), (0, 38, 0), g); wax = mat('#F0A52B', rough=.25, coat=1)
    lathe([(.1, -.62), (.1, .66)], wax, up=p, n=6); lathe([(.1, -.62), (.028, -.86)], wood('#E9C48F', '#D7A566', 6), up=p, n=24); lathe([(.028, -.86), (0, -.95)], mat('#2B2B2E', rough=.3), up=p); drum(.104, .16, CHROME(), (0, 0, .74), up=p); drum(.1, .16, mat('#E2705A', rough=.6), (0, 0, .88), b=.05, up=p)

def monitor():
    g = group((0, 0, .98)); plate(2.0, 1.8, .3, STEEL(), r=.16, edge=.05, up=g); frame(1.72, 1.5, .05, .08, CHROME(), r=.1, at=(0, -.14, .02), up=g); screen(1.62, 1.4, '#0E3A2D', '#041410', (0, -.15, .02), up=g, glow=.6, r=.07)
    for k in range(-4, 5): box((.006, .006, 1.4), mat('#2E8E6C', glow=.35), (k * .18, -.163, .02), r=.001, up=g)
    for k in range(-3, 4): box((1.62, .006, .006), mat('#2E8E6C', glow=.35), (0, -.163, .02 + k * .2), r=.001, up=g)
    beat = [(-.78, 0), (-.46, 0), (-.36, .12), (-.26, 0), (-.16, -.12), (-.02, .56), (.14, -.42), (.24, 0), (.4, .17), (.52, 0), (.78, 0)]
    tube([(x, -.18, z) for x, z in beat], .026, mat('#8CFFC4', glow=3.2), up=g, soft=False); ball(.05, mat('#FFFFFF', glow=4), (.78, -.18, 0), up=g)

def keyboard():
    g = group((0, 0, .52), (28, 0, 0)); plate(2.0, 1.06, .16, STEEL(), r=.1, edge=.04, up=g); key = mat('#FBFAF7', rough=.35, coat=.4)
    for z, n in ((.33, 9), (.1, 9), (-.13, 8)):
        for k in range(n): plate(.17, .18, .1, key if (z, k) != (.33, 0) else EMBER(), r=.035, edge=.018, at=((k - (n - 1) / 2) * .208, -.12, z), up=g)
    for x, w in ((-.72, .26), (0, 1.02), (.72, .26)): plate(w, .16, .1, key, r=.035, edge=.018, at=(x, -.12, -.36), up=g)

def windows():
    # Panes of coloured glass, one behind the other.
    for k, (h, x) in enumerate((('#3E86D2', -.3), ('#5BB98B', 0), ('#F2A93B', .3))):
        g = group((x, .34 - .34 * k, 1.16 - .2 * k), (0, 0, -9)); plate(1.36, 1.3, .07, mat(h, rough=.12, coat=1), r=.1, edge=.025, up=g); plate(1.24, .98, .02, mat('#FBFAF7' if k == 2 else '#E9EEF4', rough=.3, coat=.6), r=.04, edge=.004, at=(0, -.035, -.09), up=g)
        for i in range(3): ball(.045, mat(('#E8562A', '#FFFFFF', '#FFFFFF')[i], rough=.2, coat=1), (-.54 + .13 * i, -.04, .52), up=g, squash=(1, .5, 1))
        if k == 2:
            for i, w in enumerate((.9, 1.0, .62)): box((w, .01, .05), mat('#A9B4C2'), (-.52 + w / 2, -.05, .22 - .17 * i), r=.004, up=g)

def browser():
    # A globe on a brass stand.
    def land(n, l, p):
        co = n.new('ShaderNodeTexCoord'); t = n.new('ShaderNodeTexNoise'); t.inputs['Scale'].default_value = 1.75; t.inputs['Detail'].default_value = 7; t.inputs['Roughness'].default_value = .52; r = n.new('ShaderNodeValToRGB'); r.color_ramp.interpolation = 'LINEAR'; e = r.color_ramp.elements
        e[0].position = .515; e[0].color = rgb('#1F6FC4'); e[1].position = .53; e[1].color = rgb('#E9D9A6'); a = e.new(.56); a.color = rgb('#8DB66A'); b = e.new(.66); b.color = rgb('#C79A5C'); q = e.new(.3); q.color = rgb('#0F4A92')
        mp = n.new('ShaderNodeMapping'); mp.inputs['Location'].default_value = (2.3, .4, 1.1); l.new(co.outputs['Object'], mp.inputs[0]); l.new(mp.outputs[0], t.inputs['Vector']); l.new(t.outputs[0], r.inputs[0]); l.new(r.outputs[0], p.inputs['Base Color'])
    g = group((0, 0, 1.18), (0, 20, 0)); ball(.74, mat('#1F6FC4', rough=.22, coat=1, tex=land), up=g)
    for t in range(0, 180, 30): tube([(.742 * math.cos(R(a)) * math.cos(R(t)), .742 * math.cos(R(a)) * math.sin(R(t)), .742 * math.sin(R(a))) for a in range(0, 360, 12)], .0035, mat('#FFFFFF', alpha=.5), shut=True, up=g)
    tube([(.86 * math.cos(R(a)), 0, .86 * math.sin(R(a))) for a in range(-96, 97, 6)], .04, BRASS(), up=g)
    for z in (-.82, .82): drum(.055, .16, BRASS(), (0, 0, z), up=g)
    lathe([(0, 0), (.6, 0), (.6, .05), (.52, .1), (.2, .14), (.1, .2), (.08, .34), (0, .36)], BRASS()); lathe([(.5, .1), (.3, .135)], wood('#7A4524', '#54301A'))

def mail():
    g = group((0, 0, .8), (-8, 0, -4)); paper = PAPER('#FBF6EA'); plate(2.0, 1.36, .07, paper, r=.05, edge=.015, up=g)
    slab([[(-.98, .66), (.98, .66), (.07, -.08), (-.07, -.08)]], .05, PAPER('#F4ECD9'), at=(0, -.06, 0), r=.018, up=g)
    for s in (1, -1): slab([[(s * .98, -.66), (s * .98, .5), (s * .2, -.06)][::s]], .02, PAPER('#EFE6D2'), at=(0, -.036, 0), r=.006, up=g)
    wax = mat('#C8371C', rough=.3, coat=.9); pts = [((.27 + .02 * math.sin(a * 5) + .014 * math.sin(a * 3 + 1)) * math.cos(a), (.27 + .02 * math.sin(a * 5) + .014 * math.cos(a * 2)) * math.sin(a)) for a in [2 * math.pi * k / 72 for k in range(72)]]
    slab([pts], .1, wax, at=(0, -.12, -.06), r=.045, up=g); slab([ring(0, 0, .19), ring(0, 0, .165)[::-1]], .03, wax, at=(0, -.17, -.06), r=.008, up=g); ball(.075, wax, (0, -.17, -.06), up=g, squash=(1, .5, 1))
    for k in range(18): box((.095, .012, .05), mat('#D9486E' if k % 2 else '#3E86D2'), (-.93 + k * .1095, -.04, -.63), (0, 22, 0), r=.002, up=g)

def picture():
    def scene(g):
        plate(1.6, 1.34, .05, PAPER('#FFFFFF'), r=.02, edge=.006, up=g); screen(1.42, 1.02, '#3D9BE9', '#F9E3B4', (0, -.03, .09), up=g, glow=.75, r=.01)
        def hill(z, h, a, s, y): pts = [(-.71, -.42)] + [(-.71 + 1.42 * k / 40, z + a * noise.noise(Vector((k / 40 * s, y * 9, .5)))) for k in range(41)] + [(.71, -.42)]; slab([pts[::-1]], .008, mat(h, rough=.6), at=(0, y, 0), r=.002, up=g)
        hill(.1, '#6E7FB0', .5, 3.1, -.045); hill(-.08, '#3F7F69', .34, 2.4, -.053); hill(-.26, '#2C5B3C', .2, 2, -.061); drum(.1, .01, mat('#FFF6D8', glow=2.4), (.36, -.043, .4), (90, 0, 0), b=.002, up=g)
    scene(group((.1, .16, .96), (-7, 9, 0))); scene(group((-.08, 0, .82), (-7, -7, 0)))
    l = group((.52, -.42, .46), (-16, -38, 0)); slab([ring(0, 0, .37), ring(0, 0, .29)[::-1]], .13, CHROME(), r=.035, up=l); ball(.3, CLEAR('#F2FAFF'), up=l, squash=(1, .16, 1)); drum(.075, .5, DARK(), (0, 0, -.64), b=.04, up=l); drum(.05, .12, CHROME(), (0, 0, -.4), up=l)

def video():
    g = group((0, 0, .7), (-5, 0, -7)); board = mat('#1D1F24', rough=.35, coat=.7); plate(1.96, 1.16, .16, board, r=.07, edge=.03, at=(0, 0, .0), up=g)
    for z in (.2, -.1): box((1.8, .01, .014), mat('#E8E6E0'), (0, -.085, z), r=.002, up=g)
    for x in (-.3, .34): box((.014, .01, .3), mat('#E8E6E0'), (x, -.085, .05), r=.002, up=g)
    for x, z, w in ((-.62, .05, .3), (.02, .05, .26), (.62, .05, .28), (-.4, -.32, .8), (.55, -.32, .4)): box((w, .01, .06), mat('#B9BCC4' if z > 0 else '#E8562A' if x > 0 else '#B9BCC4'), (x, -.085, z), r=.004, up=g)
    def bar(up, z):
        plate(1.96, .27, .18, mat('#F5F3EE', rough=.3, coat=.8), r=.04, edge=.02, at=(0, 0, z), up=up)
        for k in range(5): x = -.76 + k * .4; slab([[(x - .13, -.125), (x + .07, -.125), (x + .17, .125), (x - .03, .125)]], .02, board, at=(0, -.088, z), r=.004, up=up)
    bar(g, .42); h = group((-.94, 0, .6), (0, -17, 0), g); a = group((.94, 0, 0), up=h); bar(a, .14); drum(.09, .24, CHROME(), (-.86, 0, .55), (90, 0, 0), up=g)

def music():
    # A record half out of its sleeve.
    g = group((-.22, 0, .98), (-6, 0, 0)); d = group((.62, .07, 0), up=g); vinyl = mat('#0C0D10', rough=.17, coat=1); drum(.86, .03, vinyl, turn=(90, 0, 0), b=.008, up=d)
    for r_ in [.36 + .02 * k for k in range(24)]: slab([ring(0, 0, r_ + .004, 96), ring(0, 0, r_, 96)[::-1]], .012, mat('#2A2C33', rough=.3, metal=.6), at=(0, -.014, 0), r=.001, up=d, seg=0)
    drum(.3, .034, EMBER(), (0, -.002, 0), (90, 0, 0), b=.004, up=d); drum(.035, .05, CHROME(), turn=(90, 0, 0), up=d)
    s = group((-.08, -.04, 0), up=g); plate(1.62, 1.84, .1, mat('#2C6DB8', rough=.25, coat=.8), r=.03, edge=.02, up=s); ink = mat('#FFF3DC', rough=.3, coat=.6)
    for x, z in ((-.26, -.36), (.32, -.2)): ball(.19, ink, (x, -.09, z), up=s, squash=(1.15, .35, .85))
    for x, a, b in ((-.07, -.34, .5), (.51, -.18, .66)): box((.055, .05, b - a), ink, (x, -.08, (a + b) / 2), r=.01, up=s)
    slab([[(-.1, .34), (.54, .5), (.54, .7), (-.1, .54)]], .06, ink, at=(0, -.08, 0), r=.015, up=s)

def calculator():
    g = group((0, 0, 1.0), (-8, 0, 0)); plate(1.5, 1.98, .24, STEEL(), r=.18, edge=.06, up=g); plate(1.36, 1.84, .06, DARK(), r=.13, at=(0, -.11, 0), up=g); screen(1.16, .4, '#C9D8C0', '#A9BCA2', (0, -.15, .62), up=g, glow=.35, r=.05); text('128', .32, mat('#1D2A20', rough=.4), (.3, -.165, .61), up=g, deep=.004, bold=True)
    for r_ in range(4):
        for c in range(4):
            col = '#E8562A' if (r_, c) == (3, 3) else '#8E939D' if c == 3 or r_ == 0 else '#F5F3EE'; plate(.24, .22, .1, mat(col, rough=.25, coat=.8), r=.07, edge=.035, at=((c - 1.5) * .295, -.16, .2 - r_ * .29), up=g)

def calendar():
    # A block of leaves in a red head. The day is written by the app.
    g = group((0, 0, .96), (-7, 0, 0))
    for k in range(6): plate(1.7, 1.72, .05, PAPER('#FFFFFF' if k == 0 else '#EFEBE2'), r=.05, edge=.006, at=(0, .045 * k, -.02 - .008 * k), up=g)
    slab([outline(1.74, .5, .07)], .14, mat('#D63A1E', rough=.25, coat=1), at=(0, -.02, .68), r=.03, up=g)
    for x in (-.5, .5): drum(.07, .05, mat('#5C1509', rough=.5), (x, -.1, .72), (90, 0, 0), up=g); tube([(x, -.12, .7), (x, -.2, .82), (x, -.14, 1.0), (x, .08, 1.02), (x, .16, .9)], .042, CHROME(), up=g)
    slab([[(.85, -.86), (.85, -.5), (.49, -.86)]], .012, PAPER('#DCD6CA'), at=(0, -.032, -.015), r=.003, up=g)

def gear(teeth, r_, hole, tooth=.13):
    pts = []
    for k in range(teeth):
        a = 2 * math.pi * k / teeth; w = math.pi / teeth
        for d, q in ((-.62, r_ - tooth), (-.34, r_), (.34, r_), (.62, r_ - tooth)): pts.append((q * math.cos(a + d * w), q * math.sin(a + d * w)))
    return [pts, ring(0, 0, hole)[::-1]]
def settings():
    g = group((0, 0, 1.0)); plate(2.0, 1.94, .2, STEEL(), r=.2, edge=.05, at=(0, .1, 0), up=g); plate(1.78, 1.72, .04, mat('#3B3E45', metal=1, rough=.45), r=.12, at=(0, -.01, 0), up=g); m = mat('#D8DBE0', metal=1, rough=.2, bump=('brushed', 50, .15))
    big = group((-.12, -.1, .1), (0, 8, 0), g); slab(gear(14, .74, .26), .16, m, r=.025, up=big); slab([ring(0, 0, .5), ring(0, 0, .4)[::-1]], .06, mat('#9FA4AD', metal=1, rough=.3), at=(0, -.07, 0), r=.015, up=big); drum(.2, .22, CHROME(), turn=(90, 0, 0), b=.05, up=big); ball(.09, EMBER(), (0, -.11, 0), up=big, squash=(1, .5, 1))
    small = group((.54, -.2, -.5), (0, 4, 0), g); slab(gear(10, .4, .12, .1), .14, BRASS(), r=.02, up=small); drum(.09, .2, CHROME(), turn=(90, 0, 0), up=small)

def archive():
    c = mat('#C79458', rough=.7, bump=('noise', 40, .15)); d = mat('#B07F46', rough=.75); g = group((0, .1, 0), (0, 0, -16)); box((1.6, 1.1, 1.1), c, (0, 0, .56), r=.015, up=g); box((1.5, 1.0, .02), mat('#5A3B1E', rough=.9), (0, 0, 1.112), r=.002, up=g)
    for s in (1, -1): box((1.6, .56, .025), d, (0, s * .8, 1.24), (s * 28, 0, 0), r=.005, up=g); 
    for s in (1, -1): box((.5, 1.1, .025), d, (s * 1.0, 0, 1.2), (0, s * 28 - 0, 0), r=.005, up=g)
    for k, h in enumerate(('#FBFAF7', '#3E86D2', '#F2A93B')): box((.9, .05, .8), PAPER(h), (-.18 + .16 * k, -.1 + .2 * k, 1.28 + .06 * k), (6, 5 - 7 * k, 0), r=.01, up=g)
    box((.26, .01, 1.1), mat('#E8562A', rough=.3, coat=.8, alpha=.92), (0, -.556, .56), r=.002, up=g); box((.46, .012, .3), PAPER(), (.46, -.556, .32), r=.004, up=g)
    for k in range(3): box((.32 - .08 * k, .01, .025), mat('#7B7468'), (.44 - .04 * k, -.565, .39 - .07 * k), r=.002, up=g)

def reader():
    g = group((0, 0, 1.0), (-5, 0, -20)); hide = mat('#8A2F1B', rough=.42, coat=.35, bump=('leather', 70, .45)); box((1.44, .34, 1.9), PAPER('#F1E7CF'), (.04, 0, 0), r=.01, up=g)
    for y in (-.2, .2): plate(1.56, 2.0, .07, hide, r=.05, edge=.025, at=(.04, y, 0), up=g)
    tube([(-.72, -.2, -.97), (-.72, -.2, .97)], .035, hide, up=g, soft=False); box((.12, .4, 2.0), hide, (-.74, 0, 0), r=.055, up=g); gold = BRASS(); frame(1.28, 1.72, .025, .02, gold, r=.04, edge=.005, at=(.1, -.236, 0), up=g); slab([ring(0, 0, .34), ring(0, 0, .3)[::-1]], .02, gold, at=(.1, -.236, .18), r=.005, up=g)
    slab([[(-.2, -.02), (0, .26), (.2, -.02), (0, -.26)]], .02, gold, at=(.1, -.236, .18), r=.005, up=g); box((.6, .02, .05), gold, (.1, -.236, -.46), r=.005, up=g); box((.4, .02, .04), gold, (.1, -.236, -.58), r=.005, up=g); slab([[(-.07, .4), (.07, .4), (.07, -.4), (0, -.32), (-.07, -.4)]], .015, EMBER(), at=(.5, -.05, -1.0 + .32), r=.003, up=g)

def code():
    g = group((0, .1, .98), (-7, 0, 4)); plate(1.8, 1.8, .06, mat('#1F5FA8', rough=.5, coat=.3), r=.03, edge=.01, up=g); w = mat('#DCEBFA', rough=.5)
    for k in range(-5, 6): box((.005, .004, 1.8), mat('#5C94D0'), (k * .16, -.032, 0), r=.001, up=g); box((1.8, .004, .005), mat('#5C94D0'), (0, -.032, k * .16), r=.001, up=g)
    for s in (-1, 1): tube([(s * .3, -.04, .5), (s * .5, -.04, .48), (s * .5, -.04, .2), (s * .66, -.04, .08), (s * .5, -.04, -.04), (s * .5, -.04, -.32), (s * .3, -.04, -.34)], .035, w, up=g)
    h = group((.06, -.3, .9), (0, 42, 0)); lathe([(0, -.95), (.09, -.93), (.1, -.8), (.075, -.3), (.07, .45), (0, .46)], wood('#B5713A', '#7E4520', 4), up=h); drum(.085, .12, BRASS(), (0, 0, .36), up=h); st = CHROME(); box((.86, .24, .24), st, (.06, 0, .56), r=.05, up=h); drum(.16, .12, st, (.52, 0, .56), (0, 90, 0), b=.03, up=h); slab([[(-.72, .5), (-.36, .44), (-.36, .68), (-.7, .6)]], .16, st, r=.03, up=h)

def paint():
    g = group((0, 0, .92), (-12, 0, 0)); pts = [(1.0 * math.cos(t) * (1 - .06 * math.cos(2 * t)), .8 * math.sin(t) + .06 * math.cos(2 * t)) for t in [2 * math.pi * k / 96 for k in range(96)]]
    slab([pts, ring(.42, -.4, .16, 40)[::-1]], .12, wood('#D9A05C', '#B87838', 2.2), r=.04, up=g)
    for k, h in enumerate(('#E8562A', '#F2B632', '#5BB98B', '#2F7FD6', '#7D4BC8', '#F5F3EE')): a = R(20 + 36 * k); ball(.17, mat(h, rough=.12, coat=1), (.68 * math.cos(a), -.08, .5 * math.sin(a) + .06), up=g, squash=(1.1, .42, .9))
    b = group((-.1, -.32, .74), (0, -52, 0)); lathe([(0, -1.0), (.035, -.98), (.06, -.4), (.05, .3), (0, .3)], mat('#B4231A', rough=.2, coat=1), up=b); lathe([(.05, .28), (.075, .34), (.07, .6)], CHROME(), up=b); lathe([(.07, .58), (.1, .72), (.07, .92), (0, 1.08)], mat('#5A3A22', rough=.7), up=b); lathe([(.095, .76), (.074, .92), (0, 1.085)], mat('#2F7FD6', rough=.15, coat=1), up=b)

def store():
    g = group((0, 0, 0), (0, 0, -18)); bag = mat('#E8562A', rough=.45, coat=.35); v = [(-.74, -.34, 0), (.74, -.34, 0), (.74, .34, 0), (-.74, .34, 0), (-.82, -.38, 1.44), (.82, -.38, 1.44), (.82, .38, 1.44), (-.82, .38, 1.44)]
    o = smooth(link(mesh(v, [(0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7), (3, 2, 1, 0)]), bag, up=g), .015); s = o.modifiers.new('s', 'SOLIDIFY'); s.thickness = .02
    box((1.5, .6, .02), mat('#7A2A10', rough=.9), (0, 0, 1.2), r=.002, up=g)
    for k, h in enumerate(('#FFFFFF', '#FFE2C9')): box((1.1, .02, .5), PAPER(h), (.05 - .1 * k, -.1 + .2 * k, 1.42), (0, 7 - 12 * k, 0), r=.004, up=g)
    for y in (-.4, .36): tube([(-.36, y, 1.24), (-.36, y, 1.6), (-.24, y, 1.92), (.24, y, 1.92), (.36, y, 1.6), (.36, y, 1.24)], .03, mat('#F7EBD8', rough=.6), up=g)
    d = group((0, -.375, .7), (-1.6, 0, 0), g); w = mat('#FFF7EC', rough=.35, coat=.6); q = [((.36 if k % 2 == 0 else .13) * math.cos(R(90 + 45 * k)), (.36 if k % 2 == 0 else .13) * math.sin(R(90 + 45 * k))) for k in range(8)]; slab([q], .05, w, r=.018, up=d); ball(.06, w, (.34, -.01, .3), up=d, squash=(1, .5, 1))

def bubble(w, h, tail): 
    pts = outline(w, h, h * .46, 20); return pts
def chat():
    for (x, y, z, w, h, c, s) in ((.26, .22, 1.34, 1.46, 1.06, '#F4F6F8', 1), (-.22, -.16, .78, 1.56, 1.12, '#3BB273', -1)):
        g = group((x, y, z), (0, 0, 0)); m = mat(c, rough=.12, coat=1); slab([outline(w, h, h * .46, 22)], .4, m, r=.16, up=g, seg=8); slab([[(s * .28, -.36), (s * .62, -.3), (s * .74, -.76)][::s]], .22, m, r=.05, up=g)
        for k in range(3): ball(.085, mat('#FFFFFF' if s < 0 else '#A9B4C2', rough=.2, coat=1), ((k - 1) * .3, -.2, .02), up=g, squash=(1, .5, 1))

def sheet():
    g = group((0, .25, .98), (-7, 0, 0)); plate(1.8, 1.9, .07, PAPER('#FFFFFF'), r=.06, edge=.015, up=g); plate(1.8, .3, .075, mat('#2C8B57', rough=.3, coat=.7), r=.06, edge=.015, at=(0, -.004, .8), up=g)
    for k in range(1, 5): box((.012, .004, 1.58), mat('#BBD6C6'), (-.9 + .36 * k, -.037, -.15), r=.001, up=g)
    for k in range(6): box((1.76, .004, .012), mat('#BBD6C6'), (0, -.037, .44 - .24 * k), r=.001, up=g)
    for x, h, c in ((-.56, .62, '#3E86D2'), (-.08, 1.0, '#F2A93B'), (.4, 1.42, '#2FA866')): box((.36, .36, h), mat(c, rough=.15, coat=1), (x, -.2, h / 2), r=.04)

def slides():
    st = CHROME(); 
    for x in (-.62, .62): tube([(x * .5, .06, .9), (x, -.12, .02)], .035, st, soft=False)
    tube([(0, .2, 1.0), (0, .6, .02)], .035, st, soft=False); g = group((0, 0, 1.24), (-4, 0, 0)); plate(1.96, 1.34, .1, wood('#8A5228', '#5E3418', 2), r=.05, edge=.025, up=g); plate(1.8, 1.18, .03, PAPER('#FFFDF6'), r=.015, edge=.004, at=(0, -.045, 0), up=g)
    def slice_(a, b, r_, c, out=0): m = R((a + b) / 2); slab([[(0, 0)] + [(r_ * math.cos(R(a + (b - a) * k / 30)), r_ * math.sin(R(a + (b - a) * k / 30))) for k in range(31)]], .1, mat(c, rough=.15, coat=1), at=(-.36 + out * math.cos(m), -.11, out * math.sin(m)), r=.02, up=g)
    slice_(90, 340, .42, '#F2A93B'); slice_(-20, 90, .42, '#E8562A', .07)
    for k, w in enumerate((.6, .5, .56, .36)): box((w, .01, .06), mat('#5A6474' if k == 0 else '#B7BEC9'), (.2 + w / 2, -.066, .3 - .18 * k), r=.004, up=g)

def database():
    for k in range(3):
        z = .32 + .64 * k; drum(.84, .56, mat('#5E78B8' if k != 1 else '#6F8ACB', metal=.25, rough=.25, coat=.8), (0, 0, z), b=.07); lathe([(.845, z - .14), (.862, z - .13), (.862, z - .05), (.845, z - .04)], CHROME()); ball(.05, mat('#8CFFC4' if k else '#FF8A4C', glow=2.4), (.34, -.79, z + .1))
        for i in range(4): box((.09, .02, .05), DARK(), (-.42 + .14 * i, -.765 + abs(i - 5) * .0, z + .1), r=.008)
    drum(.7, .02, STEEL(), (0, 0, 1.89), b=.006)

def game():
    g = group((0, 0, .82), (-22, 0, 0)); m = mat('#F1F0EE', rough=.25, coat=.8); half = [(0, .5), (.42, .52), (.72, .5), (.92, .3), (1.02, -.2), (.98, -.6), (.8, -.7), (.6, -.56), (.42, -.26), (0, -.22)]
    pts = half + [(-x, z) for x, z in half[::-1] if x > 0]
    def soft(p, n=3):
        for _ in range(n): p = [q for i in range(len(p)) for q in ((.75 * p[i][0] + .25 * p[(i + 1) % len(p)][0], .75 * p[i][1] + .25 * p[(i + 1) % len(p)][1]), (.25 * p[i][0] + .75 * p[(i + 1) % len(p)][0], .25 * p[i][1] + .75 * p[(i + 1) % len(p)][1]))]
        return p
    slab([soft(pts)[::-1]], .42, m, r=.17, up=g, seg=8); d = DARK()
    for w, h in ((.36, .12), (.12, .36)): plate(w, h, .12, d, r=.03, edge=.02, at=(-.55, -.24, .16), up=g)
    for x, z, c in ((0, .15, '#2FA866'), (.15, 0, '#E8562A'), (-.15, 0, '#3E86D2'), (0, -.15, '#F2A93B')): ball(.078, mat(c, rough=.12, coat=1), (.55 + x, -.21, .16 + z), up=g, squash=(1, .7, 1))
    for x in (-.24, .24): drum(.15, .06, d, (x, -.22, -.08), (90, 0, 0), b=.02, up=g); drum(.115, .12, mat('#3A3D45', rough=.5), (x, -.27, -.08), (90, 0, 0), b=.04, up=g)
    ball(.05, mat('#FF8A4C', glow=2), (0, -.21, .24), up=g, squash=(1, .5, 1))

def remote():
    st = STEEL(); lathe([(0, 0), (.5, 0), (.5, .03), (.42, .06), (.1, .08), (.09, .5), (0, .5)], st); g = group((0, 0, 1.2), (-3, 0, 0)); plate(2.0, 1.4, .14, DARK(), r=.09, edge=.03, up=g); screen(1.84, 1.24, '#2E8FE0', '#A5DBF5', (0, -.075, 0), up=g, glow=.8, r=.04)
    slab([[(-.3, .36), (-.3, -.34), (-.12, -.17), (.02, -.44), (.14, -.38), (.01, -.12), (.24, -.1)][::-1]], .08, mat('#FFFFFF', rough=.2, coat=1), at=(.08, -.15, 0), r=.02, up=g)
    for r_ in (.0, .16): slab([[(q * math.cos(R(a)), q * math.sin(R(a))) for q, rng in ((.34 + r_ + .05, range(100, 171, 5)), (.34 + r_, range(170, 99, -5))) for a in rng]], .03, mat('#FFFFFF', rough=.2, coat=1), at=(-.14, -.11, .24), r=.006, up=g)

def trash():
    # A basket of wire.
    w = mat('#C3C7CE', metal=1, rough=.16); lo, hi, H = .62, .86, 1.84
    def rad(z): return lo + (hi - lo) * z / H
    for s in (1, -1):
        for k in range(34):
            a = 2 * math.pi * k / 34; tube([(rad(H * t) * math.cos(a + s * t * .95), rad(H * t) * math.sin(a + s * t * .95), .03 + H * t) for t in [i / 12 for i in range(13)]], .0085, w, soft=False)
    for z, q in ((H + .02, .045), (.05, .04), (H * .5, .012)): tube([(rad(z) * math.cos(R(a)), rad(z) * math.sin(R(a)), z) for a in range(0, 360, 10)], q, CHROME(), shut=True)
    drum(lo - .01, .03, mat('#7E838C', metal=1, rough=.4), (0, 0, .04)); random.seed(4)

def crumple(r_, at, seed):
    o = lathe([(r_ * math.sin(R(t)), -r_ * math.cos(R(t))) for t in range(0, 181, 5)], PAPER('#FBFAF6'), at, n=48)
    for v in o.data.vertices: n = Vector(v.co).normalized(); q = noise.cell(n * 3.1 + Vector((seed, 0, 0))) * .12 + noise.noise(n * 4 + Vector((seed, 1, 0))) * .3; v.co = v.co * (1 + q)
    for p in o.data.polygons: p.use_smooth = False
def trashfull():
    trash()
    for k, (x, y, z, r_) in enumerate(((-.3, -.1, 1.72, .36), (.32, -.05, 1.76, .38), (0, .3, 1.86, .34), (.02, -.36, 1.62, .33), (-.2, 0, 1.1, .4), (.25, .05, .7, .36), (-.15, -.1, .42, .34))): crumple(r_, (x, y, z), k * 2.7)

def lock():
    g = group((0, 0, 0), (0, 0, -12)); box((1.44, .5, 1.12), BRASS(), (0, 0, .57), r=.12, up=g); tube([(-.46, 0, 1.0), (-.46, 0, 1.5), (-.4, 0, 1.86), (0, 0, 2.02), (.4, 0, 1.86), (.46, 0, 1.5), (.46, 0, 1.0)], .11, CHROME(), up=g); plate(1.16, .84, .02, mat('#F0C873', metal=1, rough=.3, bump=('brushed', 50, .2)), r=.08, edge=.006, at=(0, -.253, .57), up=g)
    drum(.17, .04, CHROME(), (0, -.27, .64), (90, 0, 0), up=g); drum(.075, .05, DARK(), (0, -.28, .67), (90, 0, 0), up=g); slab([[(-.04, .02), (.04, .02), (.065, -.2), (-.065, -.2)]], .05, DARK(), at=(0, -.28, .66), r=.006, up=g)

ALL = [files, launcher, terminal, editor, monitor, keyboard, windows, browser, mail, picture, video, music, calculator, calendar, settings, archive, reader, code, paint, store, chat, sheet, slides, database, game, remote, trash, trashfull, lock]
