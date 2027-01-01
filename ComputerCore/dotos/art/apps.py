"""The programs. Each drawing is the thing itself without its ground: (light ground, dark ground, drawing)."""
import math
from matter import *

PAPER, NIGHT = '#F7F3EB', '#17181B'
def lines(s, x, y, w, n, gap, c='#8D877C', a=.55, t=9, last=.62):
    for i in range(n): s.flat(rr(x, y + i * gap, w * (last if i == n - 1 else 1), t, t / 2), c, a)

def launcher(s):
    for x, y, c in [(116, 116, '#F4EFE6'), (268, 116, '#7FA9D8'), (116, 268, '#86B493')]: s.solid(rr(x, y, 128, 128, 38), c, rim=3.4)
    s.dot(332, 332, 64)
def files(s):
    s.solid(rr(112, 168, 288, 208, 40), '#1F4F86', shadow=.4, soft=12, down=12)
    s.solid(rr(142, 112, 204, 190, 22), '#F3EEE4', shadow=.22); s.solid(rr(166, 138, 204, 190, 22), '#FFFFFF', shadow=.26); lines(s, 194, 168, 148, 2, 26)
    s.solid(rr(104, 218, 304, 182, 44), '#6FA8E6', shadow=.4, soft=8, down=-2, top=.08, low=-.05, gloss=.9)
    s.groove(rr(206, 284, 100, 40, 20), '#173F70', .55); s.dot(256, 304, 13)
def terminal(s):
    s.groove(super_(84, 84, 344, 4.6), '#07100C', .96)
    u = 'userSpaceOnUse'; d = super_(88, 88, 336, 4.6)
    s.put(f'<path d="{d}" fill="{s.rad([(0, "#2F7A55", .62), (.6, "#154531", .34), (1, "#0A1B13", 0)], 236, 250, 210, u)}"/>')
    s.put(f'<g clip-path="{s.clip(d)}"><path d="M88 88H424V150C330 178 190 178 88 214Z" fill="{s.lin([(0, "#FFFFFF", .2), (1, "#FFFFFF", .03)], 88, 214, unit=u)}"/></g>')
    c = poly((158, 190), (232, 256), (158, 322), shut=False)
    s.put(f'<path d="{c}" fill="none" stroke="#7CF5B2" stroke-opacity=".6" stroke-width="34" stroke-linecap="round" stroke-linejoin="round" filter="{s.blur(14)}"/>'); s.ink(c, 32, '#B9FFD8')
    s.put(f'<path d="{rr(264, 296, 88, 34, 9)}" fill="{EMBER}" fill-opacity=".75" filter="{s.blur(12)}"/>'); s.flat(rr(264, 296, 88, 34, 9), '#FF9468')
def editor(s):
    s.solid(rr(118, 104, 250, 312, 34), '#E9E2D4', shadow=.3, soft=12, down=12); s.solid(rr(118, 96, 250, 306, 34), '#FFFDF8', shadow=.16, soft=4, down=4)
    s.group(f'clip-path="{s.clip(rr(118, 96, 250, 306, 34))}"', lambda s: s.solid('M118 96H368V150H118Z', '#C9803A', shadow=0, gloss=.5))
    for x in (160, 208, 256, 304): s.groove(circ(x + 11, 123, 9), '#2A1604', .75)
    lines(s, 152, 190, 180, 4, 42, a=.42)
    def pen(s):
        s.solid('M-26 -148H26V96H-26Z', EMBER, shadow=.38, soft=9, down=9); s.flat('M-9 -148H9V96H-9Z', '#FFFFFF', .2); s.flat('M9 -148H26V96H9Z', '#000000', .12)
        s.solid(rr(-26, -186, 52, 44, 15), '#F0A9A0', shadow=0); s.solid('M-26 -152H26V-126H-26Z', STEEL, shadow=0, rim=2)
        s.solid('M-26 95H26L4 150Q0 157 -4 150Z', '#EBC99B', shadow=0, rim=2); s.flat('M-9.6 134H9.6L4 150Q0 157 -4 150Z', '#3A2A20')
    s.group('transform="translate(332 268) rotate(38)"', pen)
def monitor(s):
    s.solid(circ(256, 260, 158), '#DDE1E4', shadow=.42, soft=12, down=12, rim=4); s.solid(circ(256, 260, 134), '#FBFAF7', shadow=0, top=-.03, low=.02, gloss=.2)
    def arc(a, b, r): p = [(256 + r * math.cos(math.radians(t)), 268 + r * math.sin(math.radians(t))) for t in (a, b)]; return f'M{p[0][0]:.1f} {p[0][1]:.1f}A{r} {r} 0 {int(b - a > 180)} 1 {p[1][0]:.1f} {p[1][1]:.1f}'
    s.ink(arc(150, 390, 98), 24, '#D9D5CC'); s.ink(arc(150, 312, 98), 24, '#3FA37C'); s.ink(arc(338, 390, 98), 24, '#E9B24A')
    for t in range(150, 391, 40): c, d = math.cos(math.radians(t)), math.sin(math.radians(t)); s.ink(f'M{256 + 70 * c:.1f} {268 + 70 * d:.1f}L{256 + 60 * c:.1f} {268 + 60 * d:.1f}', 5, '#6B675F', .8)
    s.rod('M238 292L318 192', 17, EMBER, shadow=.35); s.dot(256, 268, 25, '#34353A')
def keyboard(s):
    s.solid(rr(80, 148, 352, 220, 46), '#3C4048', shadow=.44, soft=12, down=12, rim=4)
    def key(x, y, w, c='#F4F1EA'): s.solid(rr(x, y, w, 50, 14), tone(c, -.13), shadow=.42, soft=3, down=3, rim=2, gloss=0); s.solid(rr(x + 4, y, w - 8, 41, 11), c, shadow=0, rim=2, gloss=.9)
    for i in range(5): key(104 + i * 62, 168, 56)
    for i in range(5): key(104 + i * 62, 230, 56, EMBER if i == 4 else '#F4F1EA')
    key(104, 292, 56); key(166, 292, 180); key(352, 292, 56)
def windows(s):
    for x, y, w, h, c in [(176, 104, 230, 166, '#A9B9E8'), (138, 154, 236, 176, '#DCE2F6')]: s.solid(rr(x, y, w, h, 28), c, shadow=.34, soft=10, down=9)
    s.solid(rr(100, 206, 248, 190, 32), '#FFFFFF', shadow=.4, soft=12, down=11); s.group(f'clip-path="{s.clip(rr(100, 206, 248, 190, 32))}"', lambda s: s.flat('M100 206H348V256H100Z', '#E4E7F0'))
    s.dot(132, 232, 11); s.flat(circ(162, 232, 9), '#B4BACB'); s.flat(circ(188, 232, 9), '#B4BACB'); lines(s, 130, 286, 188, 3, 32, '#8890A8', .5)
def browser(s):
    s.solid(circ(256, 256, 144), '#4E9BE0', shadow=.42, soft=13, down=13, rim=4, top=.13, low=-.13); k = s.clip(circ(256, 256, 141)); s.put(f'<g clip-path="{k}">')
    for d in ['M256 108V404', 'M108 256H404', 'M256 108C176 170 176 342 256 404', 'M256 108C336 170 336 342 256 404', 'M130 184C200 214 312 214 382 184', 'M130 328C200 298 312 298 382 328']: s.ink(d, 7, '#FFFFFF', .62)
    s.put(f'<ellipse cx="256" cy="172" rx="112" ry="62" fill="{s.lin([(0, "#FFFFFF", .62), (1, "#FFFFFF", 0)])}"/></g>')
    s.rod('M106 318C40 392 214 372 326 262C426 164 446 90 366 124', 15, '#F7F3EB', shadow=.3); s.dot(374, 128, 26)
def mail(s):
    s.solid(rr(92, 146, 328, 228, 38), '#FBF7EF', shadow=.4, soft=12, down=12); s.ink('M112 356L220 262M400 356L292 262', 8, '#C9C0B0', .8)
    s.solid('M108 158Q120 146 142 146H370Q392 146 404 158L280 274Q256 294 232 274Z', '#FFFFFF', shadow=.3, soft=6, down=6); s.dot(256, 268, 36)
def picture(s):
    s.group('transform="rotate(-7 256 256)"', lambda s: s.solid(rr(104, 116, 288, 288, 28), '#E3DCCF', shadow=.3, soft=10, down=10)); s.solid(rr(106, 104, 300, 300, 28), '#FFFFFF', shadow=.34, soft=11, down=11)
    d = rr(130, 128, 252, 218, 14); k = s.clip(d); s.put(f'<g clip-path="{k}"><path d="{d}" fill="{s.lin([(0, "#8FC7EE", 1), (1, "#E6F1F2", 1)])}"/>')
    s.dot(318, 186, 27); s.solid('M112 330L206 216Q220 200 234 216L330 346V360H112Z', '#4F8F77', shadow=.2); s.solid('M224 360L302 256Q314 242 326 256L400 344V362H224Z', '#2F6B63', shadow=.25); s.put('</g>')
def video(s):
    s.solid(rr(92, 178, 328, 218, 34), '#33343B', shadow=.44, soft=12, down=12, rim=4); s.groove(rr(114, 200, 284, 172, 20), '#0A0B0E', .8)
    def bar(s):
        s.solid(rr(0, 0, 328, 58, 16), '#F4F1EA', shadow=.34); s.put(f'<g clip-path="{s.clip(rr(0, 0, 328, 58, 16))}">')
        for x in range(-20, 340, 82): s.flat(f'M{x + 26} 0H{x + 66}L{x + 40} 58H{x}Z', '#26272D')
        s.put('</g>')
    s.group('transform="translate(90 134) rotate(-9)"', bar); s.solid('M226 240Q226 226 239 233L306 274Q318 284 306 293L239 334Q226 341 226 327Z', EMBER, shadow=.4)
def music(s):
    s.solid(circ(256, 256, 154), '#24252A', shadow=.46, soft=13, down=13, rim=4)
    for r in (136, 120, 104, 88): s.put(f'<circle cx="256" cy="256" r="{r}" fill="none" stroke="#FFFFFF" stroke-opacity=".1" stroke-width="3"/>')
    k = s.clip(circ(256, 256, 146)); s.put(f'<g clip-path="{k}" filter="{s.blur(5)}"><path d="M256 256L150 90L236 70Z" fill="#FFFFFF" fill-opacity=".26"/><path d="M256 256L362 422L276 442Z" fill="#FFFFFF" fill-opacity=".18"/></g>')
    s.solid(circ(256, 256, 58), EMBER, shadow=.3, soft=4, down=3); s.groove(circ(256, 256, 12), '#000000', .8)
def calculator(s):
    s.solid(rr(124, 88, 264, 336, 46), '#3A3C43', shadow=.44, soft=12, down=12, rim=4); s.groove(rr(150, 114, 212, 72, 18), '#0E1712', .85); s.ink('M322 134V166M322 134H304M322 150H306', 0.1, '#FFF', 0)
    s.flat(rr(294, 142, 46, 14, 5), '#A8F0C8'); s.flat(rr(248, 142, 34, 14, 5), '#A8F0C8', .55)
    for r in range(3):
        for c in range(3): s.solid(rr(150 + c * 74, 206 + r * 66, 64, 56, 19), EMBER if (r, c) == (2, 2) else '#A9ADB6' if c == 2 else '#F4F1EA', shadow=.4, soft=3, down=4, rim=2.2)
def calendar(s):
    s.solid(rr(104, 118, 304, 296, 48), '#E4DDD0', shadow=.38, soft=12, down=12); s.solid(rr(104, 110, 304, 290, 48), '#FFFFFF', shadow=.12, soft=3, down=3)
    s.group(f'clip-path="{s.clip(rr(104, 110, 304, 290, 48))}"', lambda s: s.solid('M104 110H408V190H104Z', '#D9574A', shadow=0))
    for x in (176, 336): s.groove(circ(x, 150, 15), '#3A0D08', .7); s.rod(f'M{x} 90V146', 17, '#DADDE2')
    for r in range(3):
        for c in range(4):
            if (r, c) != (1, 2): s.flat(circ(152 + c * 69, 234 + r * 56, 13), '#C6C0B4')
    s.dot(290, 290, 30)
def settings(s):
    s.solid(rr(96, 96, 320, 320, 66), '#E3E5E8', shadow=.42, soft=12, down=12, rim=4)
    for i, (x, c) in enumerate([(312, '#5C6068'), (196, EMBER), (284, '#5C6068')]): y = 172 + i * 84; s.groove(rr(132, y - 11, 248, 22, 11), '#3C4048', .5); s.flat(rr(135, y - 7, x - 135, 14, 7), c, .8); s.dot(x, y, 33, c if c == EMBER else '#F6F5F2')
def archive(s):
    s.solid(rr(100, 150, 312, 258, 38), '#C99257', shadow=.44, soft=12, down=12, rim=4); s.solid(rr(86, 112, 340, 92, 30), '#DDA86B', shadow=.34, soft=6, down=7, rim=4)
    s.solid('M226 112H286V408H226Z', '#F3E4C8', shadow=.18, soft=4, down=0, rim=2)
    for i in range(6): s.solid(rr(232 if i % 2 else 256, 122 + i * 22, 24, 14, 5), '#8D9098', shadow=.2, soft=2, down=2, rim=1.4)
    s.solid(rr(234, 254, 44, 76, 17), EMBER, shadow=.4); s.groove(rr(246, 288, 20, 26, 9), '#4A1605', .7)
def reader(s):
    s.solid(rr(124, 88, 268, 336, 34), '#8E2F2A', shadow=.44, soft=12, down=12, rim=4); s.solid(rr(142, 372, 246, 40, 12), '#F4ECDC', shadow=0, rim=2)
    for y in (382, 392, 401): s.flat(rr(148, y, 238, 2.4, 1), '#A89C86', .6)
    s.solid(rr(124, 88, 268, 296, 34), '#C2473C', shadow=.24, soft=4, down=4, rim=4); s.flat('M152 88H162V384H152Z', '#000000', .16); s.flat('M162 88H166V384H162Z', '#FFFFFF', .18)
    s.groove(rr(196, 142, 156, 78, 18), '#FFFFFF', .2); s.flat(rr(218, 162, 112, 12, 6), '#FFFFFF', .9); s.flat(rr(218, 186, 74, 12, 6), '#FFFFFF', .7); s.solid('M300 88H344V312L322 292L300 312Z', '#F3D9A4', shadow=.3, rim=2)
def code(s):
    s.solid(rr(84, 116, 344, 280, 48), '#20232B', shadow=.44, soft=12, down=12, rim=4)
    s.rod('M206 176C160 176 194 256 138 256C194 256 160 336 206 336', 25, '#7FA9D8'); s.rod('M306 176C352 176 318 256 374 256C318 256 352 336 306 336', 25, '#7FA9D8'); s.dot(256, 256, 27)
def paint(s):
    s.solid('M256 100C160 100 92 170 92 256C92 344 164 408 250 408C292 408 296 372 280 346C264 318 286 298 318 298H360C396 298 420 272 420 236C420 154 346 100 256 100ZM196 312A27 27 0 1 0 196 366A27 27 0 1 0 196 312Z', '#E7C79C', shadow=.42, soft=12, down=12, rim=4, rule='evenodd')
    for x, y, c in [(162, 238, '#4E8FD6'), (214, 170, '#5BAA7C'), (298, 164, '#E9B94C'), (360, 222, EMBER)]: s.dot(x, y, 31, c)
def store(s):
    s.solid('M126 178H386L402 366Q404 410 360 410H152Q108 410 110 366Z', '#F6F2EA', shadow=.42, soft=12, down=12, rim=4); s.rod('M190 214V164A66 66 0 0 1 322 164V214', 18, '#8C6A4C', shadow=.28)
    s.solid('M238 236H274V304H308Q318 304 311 313L264 364Q256 372 248 364L201 313Q194 304 204 304H238Z', EMBER, shadow=.34)
def chat(s):
    s.solid(rr(180, 112, 232, 172, 66), '#CFE8D6', shadow=.34, soft=10, down=10); s.solid('M166 178H290C340 178 370 212 370 262C370 312 340 346 290 346H232L172 392Q158 402 158 384V345C118 338 96 308 96 262C96 212 118 178 166 178Z', '#FFFFFF', shadow=.38, soft=11, down=11, rim=4)
    for i, x in enumerate((172, 234, 296)): s.dot(x, 262, 19, EMBER if i == 2 else '#6FB489')
def sheet(s):
    s.solid(rr(92, 110, 328, 292, 40), '#FFFFFF', shadow=.4, soft=12, down=12, rim=4); s.put(f'<g clip-path="{s.clip(rr(95, 113, 322, 286, 38))}">'); s.flat('M92 110H420V170H92Z', '#BFE0CB'); s.flat('M92 110H168V402H92Z', '#8FC7A4', .5)
    for x in (168, 252, 336): s.flat(f'M{x} 110H{x + 5}V402H{x}Z', '#5F9F78', .4)
    for y in (170, 228, 286, 344): s.flat(f'M92 {y}H420V{y + 5}H92Z', '#5F9F78', .4)
    s.put('</g>'); s.solid(rr(248, 229, 96, 64, 14), EMBER, shadow=.34)
def slides(s):
    s.rod('M256 330L176 416M256 330L336 416', 17, '#8C6A4C'); s.solid(rr(92, 104, 328, 236, 32), '#FFFFFF', shadow=.42, soft=12, down=12, rim=4)
    for x, h, c in [(142, 70, '#7FA9D8'), (212, 112, '#5C86C4'), (282, 156, EMBER)]: s.solid(rr(x, 308 - h, 52, h, 13), c, shadow=.26, soft=4, down=4)
def database(s):
    for i, c in enumerate(['#6B79A8', '#8794C2', '#A9B4DB']):
        y = 316 - i * 80; s.solid(f'M116 {y}C116 {y - 52} 396 {y - 52} 396 {y}V{y + 46}C396 {y + 98} 116 {y + 98} 116 {y + 46}Z', c, shadow=.36, soft=8, down=8, rim=4); s.dot(352, y + 47, 11, EMBER if i == 2 else '#DDE2F3')
    s.put(f'<ellipse cx="256" cy="158" rx="126" ry="30" fill="{s.lin([(0, "#7E8BBB", 1), (1, "#C6CEEB", 1)])}"/>')
def game(s):
    s.solid('M168 158H344C404 158 438 240 438 318C438 378 388 396 354 350L332 320H180L158 350C124 396 74 378 74 318C74 240 108 158 168 158Z', '#ECE9F4', shadow=.44, soft=12, down=12, rim=4)
    s.solid('M152 196H180V222H206V250H180V276H152V250H126V222H152Z', '#4A4660', shadow=.26, soft=3, down=3, rim=2)
    for x, y, c in [(336, 200, '#E9B94C'), (372, 236, EMBER), (300, 236, '#5BAA7C'), (336, 272, '#4E8FD6')]: s.dot(x, y, 18, c)
def remote(s):
    s.solid(rr(84, 116, 262, 188, 32), '#33353C', shadow=.42, soft=11, down=11, rim=4); s.groove(rr(104, 136, 222, 146, 17), '#2E77B8', .9); s.solid(rr(198, 214, 232, 172, 32), '#33353C', shadow=.46, soft=11, down=11, rim=4); s.groove(rr(218, 234, 192, 130, 17), '#8FCBF2', .95)
    s.rod('M166 210C220 170 250 330 314 300', 15, '#F7F3EB'); s.dot(166, 210, 21, '#F7F3EB'); s.dot(314, 300, 24)
def trash(s):
    s.solid('M132 168H380L360 372Q356 412 316 412H196Q156 412 152 372Z', '#B9BFC7', shadow=.42, soft=12, down=12, rim=4, a=.94)
    for x, k in [(204, 8), (256, 0), (308, -8)]: s.groove(f'M{x - 8} 222H{x + 8}L{x + 6 + k} 366H{x - 6 + k}Z', '#3A3F47', .4)
    s.rod('M222 128V108H290V128', 15, '#8D949E', shadow=.2); s.solid(rr(106, 126, 300, 54, 25), '#D9DDE2', shadow=.34, rim=4)
def lock(s):
    s.rod('M182 250V186A74 74 0 0 1 330 186V250', 32, '#D3D7DC', gloss=.8); s.solid(rr(122, 228, 268, 184, 48), '#E9B94C', shadow=.44, soft=12, down=12, rim=4); s.groove('M256 280A25 25 0 0 1 270 326L278 362H234L242 326A25 25 0 0 1 256 280Z', '#3B2703', .82)

APPS = {'launcher': (('#FCFAF5', '#E3DCCD'), ('#3C3C41', '#202023'), launcher), 'files': (('#CFE4FA', '#8DBBEA'), ('#27415F', '#152436'), files), 'terminal': (('#4B4D55', '#26272C'), ('#3A3C43', '#17181B'), terminal),
 'editor': (('#FFE3A3', '#F0B95A'), ('#5D4520', '#332510'), editor), 'monitor': (('#8FD2B8', '#3F9A7D'), ('#1F5746', '#0F2F26'), monitor), 'keyboard': (('#E8E6F2', '#B9B6CF'), ('#46445A', '#262533'), keyboard),
 'windows': (('#7F93DC', '#4B5DAE'), ('#333F73', '#1B2142'), windows), 'browser': (('#F3F8FD', '#C9DEF1'), ('#20405C', '#112333'), browser), 'mail': (('#7DB7EE', '#3C7CC8'), ('#234E80', '#122A47'), mail),
 'picture': (('#F7D9C2', '#E3A47F'), ('#5C3A29', '#321F16'), picture), 'video': (('#D7CFE9', '#9C8CC6'), ('#40365E', '#231D36'), video), 'music': (('#F7C6BB', '#DE7F6B'), ('#6A2D22', '#3A1812'), music),
 'calculator': (('#DADDE2', '#A5ABB5'), ('#4A4D55', '#282A2F'), calculator), 'calendar': (('#FAF6EE', '#DDD3C1'), ('#47433D', '#262421'), calendar), 'settings': (('#A3A9B3', '#646B77'), ('#4B505A', '#292C32'), settings),
 'archive': (('#EAD9BE', '#C6A675'), ('#54432B', '#2E2417'), archive), 'reader': (('#F6EBDB', '#DBC2A2'), ('#4D3E30', '#2A221A'), reader), 'code': (('#A9C4E8', '#5E84BE'), ('#2C426A', '#17233A'), code),
 'paint': (('#F4F0F8', '#CFC3DE'), ('#4A3F58', '#282230'), paint), 'store': (('#F3A07D', '#D8602F'), ('#7A3519', '#421C0D'), store), 'chat': (('#7CC795', '#3C8E5C'), ('#22573A', '#112F1F'), chat),
 'sheet': (('#7BC097', '#3A8559'), ('#215338', '#112D1E'), sheet), 'slides': (('#F8D48F', '#E2A03F'), ('#69481A', '#39270D'), slides), 'database': (('#E4E7F4', '#B2BADA'), ('#3B4263', '#202439'), database),
 'game': (('#8E7FC8', '#54468F'), ('#3D3370', '#201A3E'), game), 'remote': (('#BFE1F2', '#74AFCF'), ('#234C61', '#122935'), remote), 'trash': (('#F1F1EF', '#CFCFCB'), ('#45474B', '#25272A'), trash), 'lock': (('#6E8FB8', '#3B587F'), ('#2B405E', '#162233'), lock)}
def art(name): s = Sheet(); APPS[name][2](s); return s
def whole(name, dark=False):
    """All of it in one picture, for the programs inside."""
    s = Sheet(); tile_shadow(s); ground(s, *APPS[name][1 if dark else 0])
    if name == 'terminal': APPS[name][2](s); return tile_shine(s)
    # The ground gets its light before the thing is laid on it, so that nothing shines through.
    tile_shine(s); APPS[name][2](s); return s
