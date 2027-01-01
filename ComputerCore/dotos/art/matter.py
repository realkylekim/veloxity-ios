"""What everything in Dot OS is made of. One light, straight above. Every body has a dark rim where it turns away, a bright line
below its upper edge, and a shadow where it touches what it lies on. Somewhere in each picture sits one ember bead: the dot."""
import math
SIDE = 512; TILE = 448; EDGE = (SIDE - TILE) / 2; POWER = 4.8
EMBER, INK, GRAPHITE, IVORY, STEEL = '#E5673A', '#1C1C1D', '#2B2B2E', '#F6F2EA', '#C9CDD3'

def _lin(v): v /= 255; return v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4
def _srgb(v): v = max(0, min(1, v)); v = v * 12.92 if v <= .0031308 else 1.055 * v ** (1 / 2.4) - .055; return round(max(0, min(1, v)) * 255)
def lab(h):
    r, g, b = (_lin(int(h[i:i + 2], 16)) for i in (1, 3, 5))
    l, m, s = (.4122214708 * r + .5363325363 * g + .0514459929 * b) ** (1 / 3), (.2119034982 * r + .6806995451 * g + .1073969566 * b) ** (1 / 3), (.0883024619 * r + .2817188376 * g + .6299787005 * b) ** (1 / 3)
    return .2104542553 * l + .793617785 * m - .0040720468 * s, 1.9779984951 * l - 2.428592205 * m + .4505937099 * s, .0259040371 * l + .7827717662 * m - .808675766 * s
def unlab(L, a, b):
    l, m, s = (L + .3963377774 * a + .2158037573 * b) ** 3, (L - .1055613458 * a - .0638541728 * b) ** 3, (L - .0894841775 * a - 1.291485548 * b) ** 3
    return '#%02X%02X%02X' % (_srgb(4.0767416621 * l - 3.3077115913 * m + .2309699292 * s), _srgb(-1.2684380046 * l + 2.6097574011 * m - .3413193965 * s), _srgb(-.0041960863 * l - .7034186147 * m + 1.707614701 * s))
def tone(h, light=0, rich=1.0):
    """The same colour nearer to the light or further from it."""
    L, a, b = lab(h); return unlab(max(0, min(1, L + light)), a * rich, b * rich)

# Outlines
def rr(x, y, w, h, r):
    r = min(r, w / 2, h / 2); k = r * .45; e = min(r * 1.18, w / 2, h / 2)
    return f'M{x+e:.2f} {y:.2f}H{x+w-e:.2f}C{x+w-k:.2f} {y:.2f} {x+w:.2f} {y+k:.2f} {x+w:.2f} {y+e:.2f}V{y+h-e:.2f}C{x+w:.2f} {y+h-k:.2f} {x+w-k:.2f} {y+h:.2f} {x+w-e:.2f} {y+h:.2f}H{x+e:.2f}C{x+k:.2f} {y+h:.2f} {x:.2f} {y+h-k:.2f} {x:.2f} {y+h-e:.2f}V{y+e:.2f}C{x:.2f} {y+k:.2f} {x+k:.2f} {y:.2f} {x+e:.2f} {y:.2f}Z'
def circ(x, y, r): return f'M{x-r:.2f} {y:.2f}A{r} {r} 0 1 1 {x+r:.2f} {y:.2f}A{r} {r} 0 1 1 {x-r:.2f} {y:.2f}Z'
def poly(*p, shut=True): return 'M' + 'L'.join(f'{x:.2f} {y:.2f}' for x, y in p) + ('Z' if shut else '')
def super_(x=EDGE, y=EDGE, s=TILE, n=POWER, steps=192):
    h = s / 2; p = []
    for i in range(steps):
        t = 2 * math.pi * i / steps; c, d = math.cos(t), math.sin(t); p.append((x + h + h * math.copysign(abs(c) ** (2 / n), c), y + h + h * math.copysign(abs(d) ** (2 / n), d)))
    return poly(*p)

class Sheet:
    def __init__(self): self.defs, self.body, self.n = [], [], 0
    def id(self): self.n += 1; return f'i{self.n}'
    def put(self, t): self.body.append(t); return self
    def lin(self, stops, y1=0, y2=1, x1=0, x2=0, unit='objectBoundingBox'):
        i = self.id(); self.defs.append(f'<linearGradient id="{i}" gradientUnits="{unit}" x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}">' + ''.join(f'<stop offset="{o}" stop-color="{c}" stop-opacity="{a}"/>' for o, c, a in stops) + '</linearGradient>'); return f'url(#{i})'
    def rad(self, stops, cx=.5, cy=.5, r=.5, unit='objectBoundingBox'):
        i = self.id(); self.defs.append(f'<radialGradient id="{i}" gradientUnits="{unit}" cx="{cx}" cy="{cy}" r="{r}">' + ''.join(f'<stop offset="{o}" stop-color="{c}" stop-opacity="{a}"/>' for o, c, a in stops) + '</radialGradient>'); return f'url(#{i})'
    def blur(self, v):
        i = self.id(); self.defs.append(f'<filter id="{i}" filterUnits="userSpaceOnUse" x="-100" y="-100" width="712" height="712"><feGaussianBlur stdDeviation="{v}"/></filter>'); return f'url(#{i})'
    def clip(self, d, rule='nonzero'): i = self.id(); self.defs.append(f'<clipPath id="{i}"><path d="{d}" clip-rule="{rule}"/></clipPath>'); return f'url(#{i})'
    def shade(self, d, dark=.34, soft=7, down=7, tint='#000000'): return self.put(f'<path d="{d}" fill="{tint}" fill-opacity="{dark}" transform="translate(0 {down})" filter="{self.blur(soft)}"/>')
    def flat(self, d, c, a=1): return self.put(f'<path d="{d}" fill="{c}" fill-opacity="{a}"/>')
    def solid(self, d, c, top=.07, low=-.06, shadow=.34, soft=7, down=7, rim=3.0, gloss=.6, a=1, rule='nonzero', edge=-.17):
        """A body: shadow, colour, rim, the bright line under its upper edge, a little light coming back from below."""
        if shadow: self.shade(d, shadow, soft, down)
        fill = self.lin([(0, tone(c, top), a), (1, tone(c, low), a)]); k = self.clip(d, rule)
        shine = self.lin([(0, '#FFFFFF', gloss), (.34, '#FFFFFF', gloss * .12), (.8, '#FFFFFF', 0), (1, '#FFFFFF', gloss * .3)])
        self.put(f'<path d="{d}" fill="{fill}" fill-rule="{rule}"/><g clip-path="{k}"><path d="{d}" fill="none" stroke="{shine}" stroke-width="{rim * 4}"/><path d="{d}" fill="none" stroke="{tone(c, edge)}" stroke-opacity="{max(.55, a * .9)}" stroke-width="{rim * 2}"/></g>'); return self
    def rod(self, d, w, c, shadow=.3, gloss=.5, soft=5, down=5, join='round'):
        """A line with a round body."""
        s = f'fill="none" stroke-linecap="round" stroke-linejoin="{join}"'
        if shadow: self.put(f'<path d="{d}" {s} stroke="#000000" stroke-opacity="{shadow}" stroke-width="{w}" transform="translate(0 {down})" filter="{self.blur(soft)}"/>')
        self.put(f'<path d="{d}" {s} stroke="{tone(c, -.16)}" stroke-width="{w}"/><path d="{d}" {s} stroke="{tone(c, .01)}" stroke-width="{max(1, w - 5)}"/><path d="{d}" {s} stroke="#FFFFFF" stroke-opacity="{gloss}" stroke-width="{max(1.2, w * .16)}" transform="translate(0 {-w * .24:.2f})"/>'); return self
    def ink(self, d, w, c, a=1): return self.put(f'<path d="{d}" fill="none" stroke="{c}" stroke-opacity="{a}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/>')
    def groove(self, d, c='#000000', dark=.3):
        """Pressed into the surface: dark above, light along the lower edge."""
        k = self.clip(d); self.put(f'<path d="{d}" fill="{c}" fill-opacity="{dark}"/><g clip-path="{k}"><path d="{d}" fill="none" stroke="#000000" stroke-opacity=".5" stroke-width="10" transform="translate(0 -3)" filter="{self.blur(4)}"/></g><path d="{d}" fill="none" stroke="{self.lin([(0, "#FFFFFF", 0), (.7, "#FFFFFF", .05), (1, "#FFFFFF", .5)])}" stroke-width="2.4"/>'); return self
    def dot(self, x, y, r, c=EMBER, glow=0):
        if glow: self.put(f'<circle cx="{x}" cy="{y}" r="{r * 1.5}" fill="{c}" fill-opacity="{glow}" filter="{self.blur(r * .55)}"/>')
        self.shade(circ(x, y, r), .42, r * .24, r * .22)
        body = self.rad([(0, tone(c, .15), 1), (.45, tone(c, .03), 1), (1, tone(c, -.13), 1)], .5, .3, .72)
        spot = self.lin([(0, '#FFFFFF', .85), (1, '#FFFFFF', .05)])
        self.put(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{body}"/><circle cx="{x}" cy="{y}" r="{r - r * .035}" fill="none" stroke="{tone(c, -.22)}" stroke-opacity=".8" stroke-width="{r * .07}"/><ellipse cx="{x}" cy="{y - r * .5}" rx="{r * .56}" ry="{r * .3}" fill="{spot}"/>'); return self
    def group(self, how, f): self.put(f'<g {how}>'); f(self); return self.put('</g>')
    def svg(self, size=SIDE): return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size} {size}" width="{size}" height="{size}"><defs>{"".join(self.defs)}</defs>{"".join(self.body)}</svg>'

# The ground of a program. The app lays any colour between these two, so programs nobody drew a picture for stand on the same one.
def tile_shadow(s=None):
    s = s or Sheet(); d = super_(); s.shade(d, .3, 9, 9); return s.shade(d, .22, 2.4, 2.5)
def tile_shine(s=None):
    s = s or Sheet(); d = super_(); k = s.clip(d); u = 'userSpaceOnUse'; lo, hi = EDGE, SIDE - EDGE
    s.put(f'<g clip-path="{k}">')
    s.put(f'<path d="{d}" fill="{s.rad([(0, "#FFFFFF", .16), (1, "#FFFFFF", 0)], 256, hi + 20, 300, u)}"/><path d="{d}" fill="{s.lin([(0, "#FFFFFF", .14), (.42, "#FFFFFF", 0)], lo, hi, unit=u)}"/>')
    s.put(f'<path d="{d}" fill="none" stroke="#000000" stroke-opacity=".1" stroke-width="22" filter="{s.blur(9)}"/>')
    s.put(f'<path d="{d}" fill="none" stroke="{s.lin([(0, "#FFFFFF", .72), (.25, "#FFFFFF", .16), (.7, "#FFFFFF", 0), (1, "#FFFFFF", .26)], lo, hi, unit=u)}" stroke-width="15"/>')
    s.put(f'<path d="{d}" fill="none" stroke="#000000" stroke-opacity=".2" stroke-width="5"/></g>'); return s
def ground(s, top, low): return s.put(f'<path d="{super_()}" fill="{s.lin([(0, top, 1), (1, low, 1)], EDGE, SIDE - EDGE, unit="userSpaceOnUse")}"/>')
