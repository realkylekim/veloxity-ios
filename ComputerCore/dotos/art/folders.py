"""Folders and files. A folder is a back with a tab, the papers in it, and a front one can see through; what is in it is pressed
into the front. Small ones carry the sign larger and in the middle, or nobody could read it."""
from matter import *

HUES = {'ember': '#E5673A', 'wine': '#A93A5E', 'violet': '#7E63C9', 'indigo': '#5468C4', 'blue': '#3F8AD8', 'cyan': '#2FA9C4', 'green': '#3E9C6C', 'lime': '#8DB33A', 'amber': '#E2A32E', 'graphite': '#5B606B'}
# Each sign is drawn around 0,0 inside of a square of 100.
def _fill(*d): return lambda s, c, a: [s.flat(p, c, a) for p in d]
def _line(w, *d): return lambda s, c, a: [s.ink(p, w, c, a) for p in d]
def _all(*f): return lambda s, c, a: [g(s, c, a) for g in f]
def _odd(d): return lambda s, c, a: s.put(f'<path d="{d}" fill="{c}" fill-opacity="{a}" fill-rule="evenodd"/>')
SIGNS = {
 'documents': _fill(rr(-36, -38, 72, 13, 6.5), rr(-36, -12, 72, 13, 6.5), rr(-36, 14, 44, 13, 6.5)),
 'download': _all(_line(14, 'M0 -44V12M-26 -10L0 16L26 -10'), _line(14, 'M-40 42H40')),
 'desktop': _all(_odd(rr(-48, -40, 96, 66, 14) + rr(-36, -28, 72, 42, 5)), _fill(rr(-24, 33, 48, 12, 6))),
 'pictures': _all(_fill(circ(24, -26, 13)), _fill('M-48 36L-18 -14Q-11 -24 -4 -14L14 14L20 6Q26 -1 32 6L48 36Q48 40 44 40H-44Q-48 40 -48 36Z')),
 'music': _all(_fill(circ(-24, 30, 16), circ(30, 20, 16)), _line(12, 'M-13 28V-28L41 -40V18')),
 'videos': _fill('M-26 -40Q-26 -50 -16 -45L38 -8Q46 0 38 8L-16 45Q-26 50 -26 40Z'),
 'projects': _line(15, 'M-20 -34L-46 0L-20 34', 'M20 -34L46 0L20 34'),
 'workspace': _fill(rr(-44, -44, 40, 40, 11), rr(4, -44, 40, 40, 11), rr(-44, 4, 40, 40, 11), circ(24, 24, 20)),
 'shared': _all(_line(10, 'M-26 0L26 -30M-26 0L26 30'), _fill(circ(-28, 0, 17), circ(28, -30, 17), circ(28, 30, 17))),
 'artifacts': _fill('M0 -48L44 -24L0 0L-44 -24Z', 'M-44 -10L-5 11V50L-44 28Z', 'M44 -10L5 11V50L44 28Z'),
 'home': _odd('M0 -46L46 -4Q46 0 40 0H34V38Q34 44 28 44H-28Q-34 44 -34 38V0H-40Q-46 0 -46 -4ZM-10 44V18Q-10 10 0 10Q10 10 10 18V44Z'),
 'templates': _odd(rr(-40, -46, 80, 92, 14) + 'M-6 -24H6V-6H24V6H6V24H-6V6H-24V-6H-6Z'),
 'cloud': _fill('M-24 32A24 24 0 0 1 -28 -14A32 32 0 0 1 32 -18A25 25 0 0 1 28 32Z'),
 'bookmark': _fill('M-28 -46H28V44L0 20L-28 44Z'), 'star': _fill('M0 -48L14 -16L48 -13L22 9L30 43L0 25L-30 43L-22 9L-48 -13L-14 -16Z'),
 'heart': _fill('M0 42C-70 0 -46 -46 -20 -42C-8 -40 -2 -32 0 -26C2 -32 8 -40 20 -42C46 -46 70 0 0 42Z'),
 'pulse': _line(13, 'M-48 6H-26L-12 -34L10 36L24 6H48'), 'lock': _all(_line(11, 'M-20 -6V-20A20 20 0 0 1 20 -20V-6'), _fill(rr(-34, -8, 68, 52, 14))),
 'letters': _line(13, 'M-46 32L-24 -34L-2 32M-38 12H-10', 'M42 -2V32M42 15A16 16 0 1 1 41.9 14Z'), 'game': _all(_line(17, 'M-26 -18V18M-44 0H-8'), _fill(circ(26, -14, 11), circ(38, 14, 11))),
}
def _path(top, x=36, w=440, low=430, tab=172):
    """The back: its left part stands higher and falls to the rest in one soft bend."""
    r = 40; h = 46; t = x + tab
    return f'M{x} {top + r}C{x} {top + 12} {x + 12} {top} {x + r} {top}H{t - 30}C{t + 4} {top} {t + 2} {top + h} {t + 46} {top + h}H{x + w - r}C{x + w - 12} {top + h} {x + w} {top + h + 12} {x + w} {top + h + r}V{low - r}C{x + w} {low - 12} {x + w - 12} {low} {x + w - r} {low}H{x + r}C{x + 12} {low} {x} {low - 12} {x} {low - r}Z'
def folder(hue, sign=None, small=False, open_=False, papers=True):
    c = HUES.get(hue, hue); s = Sheet(); u = 'userSpaceOnUse'; back = _path(74)
    s.shade(back, .3, 12, 12); s.shade(back, .22, 3, 3); s.solid(back, tone(c, -.11), shadow=0, rim=4, gloss=.55, top=.05, low=-.08)
    if papers:
        s.group('transform="rotate(-2.2 256 260)"', lambda s: s.solid(rr(76, 112, 356, 260, 26), '#EDE6D8', shadow=.22, soft=5, down=0, rim=2, gloss=.3)); s.solid(rr(66, 132, 380, 250, 26), '#FFFFFF', shadow=.2, soft=5, down=0, rim=2, gloss=.2)
    top = 206 if open_ else 172
    front = f'M{28} {top + 44}C{26} {top + 12} {42} {top} {70} {top}H442C470 {top} 486 {top + 12} 484 {top + 44}L470 392C467 420 452 432 426 432H86C60 432 45 420 42 392Z' if open_ else rr(36, top, 440, 258, 44)
    s.shade(front, .3, 9, -6); k = s.clip(front)
    # The papers are seen through the front, but softly.
    if papers: s.put(f'<g clip-path="{k}"><rect x="30" y="160" width="452" height="280" fill="{tone(c, -.02)}"/><path d="{rr(72, 120, 368, 200, 30)}" fill="#FFFFFF" fill-opacity=".5" filter="{s.blur(20)}"/></g>')
    s.put(f'<path d="{front}" fill="{s.lin([(0, tone(c, .015), .8), (.5, tone(c, .05), .84), (1, tone(c, .14, .92), .93)], top, 432, unit=u)}"/>')
    s.put(f'<g clip-path="{k}"><ellipse cx="256" cy="{top}" rx="250" ry="66" fill="{s.rad([(0, "#FFFFFF", .34), (1, "#FFFFFF", 0)])}"/><path d="{front}" fill="none" stroke="{s.lin([(0, "#FFFFFF", .95), (.12, "#FFFFFF", .42), (.6, "#FFFFFF", .16), (1, "#FFFFFF", .42)], top, 432, unit=u)}" stroke-width="13"/><path d="{front}" fill="none" stroke="{tone(c, -.17)}" stroke-opacity=".55" stroke-width="5"/></g>')
    if sign:
        x, y, z = (256, 304, 1.72) if small else (376, 270, 1.06)
        def mark(s):
            s.group(f'transform="translate(0 3)" filter="{s.blur(3)}"', lambda s: SIGNS[sign](s, tone(c, -.24), .55)); SIGNS[sign](s, '#FFFFFF', .95)
        s.group(f'transform="translate({x} {y + (20 if open_ else 0)}) scale({z})"', mark)
    return s
PLACES = {'folder': ('blue', None), 'documents': ('indigo', 'documents'), 'download': ('cyan', 'download'), 'desktop': ('graphite', 'desktop'), 'pictures': ('green', 'pictures'), 'music': ('wine', 'music'), 'videos': ('violet', 'videos'),
          'projects': ('lime', 'projects'), 'workspace': ('ember', 'workspace'), 'publicshare': ('amber', 'shared'), 'artifacts': ('#C95A8A', 'artifacts'), 'templates': ('#8A7A68', 'templates'), 'home': ('blue', 'home'), 'remote': ('cyan', 'cloud'), 'locked': ('graphite', 'lock')}

# Files: a sheet with a turned corner. What it holds lies on it as a thing, in the colour of the program that opens it.
def page(s, c='#FFFFFF'):
    d = 'M112 44H316L416 144V436C416 460 404 472 380 472H132C108 472 96 460 96 436V60C96 50 102 44 112 44Z'.replace('M112 44', 'M132 40').replace('C96 50 102 44 112 44', 'C96 52 108 40 132 40').replace('V60', 'V76').replace('H316', 'H306').replace('L416 144', 'L416 150')
    s.shade(d, .28, 11, 11); s.shade(d, .2, 2.5, 3); s.solid(d, c, shadow=0, rim=3, top=0, low=-.045, gloss=.5, edge=-.24)
    f = 'M306 40V116C306 140 316 150 340 150H416Z'; s.shade(f, .22, 7, 6); s.solid(f, tone(c, -.02), shadow=0, rim=2.4, top=.02, low=-.09, gloss=.9, edge=-.24)
def _pdf(s):
    lines(s, 140, 190, 232, 3, 34); s.solid(rr(66, 300, 268, 118, 26), '#D9473A', shadow=.36, rim=4)
    s.ink('M112 390V330H134A19 19 0 0 1 134 368H114', 17, '#FFFFFF'); s.ink('M186 330H200A30 30 0 0 1 200 390H186Z', 17, '#FFFFFF'); s.ink('M258 390V330H294M258 360H286', 17, '#FFFFFF')
def lines(s, x, y, w, n, gap, c='#8D877C', a=.5, t=13):
    for i in range(n): s.flat(rr(x, y + i * gap, w * (.6 if i == n - 1 else 1), t, t / 2), c, a)
def _text(s): lines(s, 140, 196, 232, 6, 40)
def _doc(s): s.solid(rr(140, 196, 232, 26, 13), '#4A78C8', shadow=.2, soft=3, down=3); lines(s, 140, 250, 232, 5, 36)
def _code(s): s.rod('M206 214C168 214 192 292 146 292C192 292 168 370 206 370', 23, '#4A78C8'); s.rod('M306 214C344 214 320 292 366 292C320 292 344 370 306 370', 23, '#4A78C8'); s.dot(256, 292, 25)
def _script(s): s.solid(rr(134, 196, 244, 208, 32), '#1B2220', shadow=.36, rim=4); s.ink('M180 252L230 300L180 348', 23, '#8CF5BC'); s.flat(rr(252, 332, 78, 24, 7), '#FF9468')
def _image(s):
    d = rr(134, 188, 244, 214, 28); k = s.clip(d); s.shade(d, .3); s.put(f'<g clip-path="{k}"><path d="{d}" fill="{s.lin([(0, "#8FC7EE", 1), (1, "#E6F1F2", 1)])}"/>'); s.dot(318, 246, 25); s.flat('M120 392L208 276Q222 258 236 276L340 410H120Z', '#4F8F77'); s.flat('M230 410L300 316Q312 302 324 316L400 410Z', '#2F6B63'); s.put('</g>')
def _video(s): s.solid(rr(130, 200, 252, 196, 34), '#33343B', shadow=.36, rim=4); s.solid('M222 252Q222 236 236 244L302 286Q316 298 302 310L236 352Q222 360 222 344Z', EMBER, shadow=.4)
def _audio(s): 
    for i, h in enumerate((60, 128, 190, 106, 156, 72)): s.rod(f'M{146 + i * 44} {296 - h / 2}V{296 + h / 2}', 23, EMBER if i == 2 else '#C5536F', shadow=.2)
def _zip(s):
    for i in range(9): s.solid(rr(226 if i % 2 else 258, 56 + i * 26, 28, 17, 6), '#9AA0A9', shadow=.24, soft=2, down=2, rim=1.5)
    s.solid(rr(212, 292, 88, 120, 28), '#D9A052', shadow=.4, rim=4); s.groove(rr(238, 344, 36, 44, 15), '#4B2F0B', .75)
def _sheet(s):
    d = rr(130, 196, 252, 208, 26); s.solid(d, '#E4F2E9', shadow=.28, rim=4); s.put(f'<g clip-path="{s.clip(d)}">'); s.flat('M130 196H382V246H130Z', '#5BAA7C')
    for x in (212, 296): s.flat(f'M{x} 196H{x + 7}V404H{x}Z', '#3E9C6C', .5)
    for y in (246, 298, 350): s.flat(f'M130 {y}H382V{y + 7}H130Z', '#3E9C6C', .5)
    s.put('</g>')
def _slides(s):
    for x, h, c in [(150, 84, '#7FA9D8'), (226, 140, '#5C86C4'), (302, 194, EMBER)]: s.solid(rr(x, 400 - h, 60, h, 16), c, shadow=.28)
def _font(s): s.rod('M136 396L212 206L288 396M164 330H260', 29, '#4A4660'); s.rod('M372 306V396M372 350A36 40 0 1 1 371.9 348', 25, EMBER)
def _web(s):
    c = circ(256, 300, 108); s.solid(c, '#4E9BE0', shadow=.36, rim=4); s.put(f'<g clip-path="{s.clip(c)}">')
    for d in ['M256 190V410', 'M146 300H366', 'M256 190C196 236 196 364 256 410', 'M256 190C316 236 316 364 256 410']: s.ink(d, 8, '#FFFFFF', .75)
    s.put('</g>')
def _package(s): s.solid(rr(136, 222, 240, 180, 26), '#C99257', shadow=.36, rim=4); s.solid(rr(124, 196, 264, 66, 22), '#DDA86B', shadow=.28, rim=4); s.solid('M234 196H278V402H234Z', '#F3E4C8', shadow=0, rim=2); s.dot(256, 316, 28)
def _program(s): s.solid(rr(148, 192, 216, 216, 62), '#3A3C43', shadow=.36, rim=4); s.dot(256, 300, 56)
def _disk(s): s.solid(circ(256, 300, 110), '#C3CAD3', shadow=.36, rim=4); s.solid(circ(256, 300, 40), '#F6F2EA', shadow=.2, soft=3, down=2); s.dot(256, 300, 16)
def _empty(s): pass
FILES = {'pdf': _pdf, 'text': _text, 'document': _doc, 'code': _code, 'script': _script, 'image': _image, 'video': _video, 'audio': _audio, 'archive': _zip, 'sheet': _sheet, 'slides': _slides, 'font': _font, 'web': _web, 'package': _package, 'program': _program, 'disk': _disk, 'unknown': _empty}
def file(kind): s = Sheet(); page(s); FILES[kind](s); return s
def samples(what):
    if what == 'files': return [file(k).svg() for k in FILES]
    return [folder(h, g).svg() for h, g in PLACES.values()] + [folder('blue', None, open_=True).svg(), folder('ember', 'star', small=True).svg()] + [folder('indigo', g, small=True).svg() for g in SIGNS]
