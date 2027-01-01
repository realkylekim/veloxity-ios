"""The pointers of Dot OS in the form X reads. Drawn here from outlines, so that no picture file has to be kept."""
import struct
INK, EDGE = (0x1D, 0x1C, 0x1A), (0xFF, 0xFF, 0xFF)
ARROW = [(4, 2), (4, 19), (8.3, 15.2), (11.2, 21.6), (14.3, 20.2), (11.5, 14), (17.2, 13.6)]
def bar(x, y, w, h): return [(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
def turned(shape): return [(y, x) for x, y in shape]
WIDE = [(2, 12), (7, 7), (7, 10.6), (17, 10.6), (17, 7), (22, 12), (17, 17), (17, 13.4), (7, 13.4), (7, 17)]
SLANT = [(5, 5), (12, 5), (9.6, 7.4), (16.6, 14.4), (19, 12), (19, 19), (12, 19), (14.4, 16.6), (7.4, 9.6), (5, 12)]
HAND = [(9, 3.6), (10.4, 2.4), (11.8, 3.6), (11.8, 9.6), (17, 10.8), (19, 12.6), (18.4, 18), (16.6, 21.6), (9.6, 21.6), (4.4, 14.6), (5.6, 13), (9, 15)]
SHAPES = {
    'left_ptr default arrow top_left_arrow': (ARROW, (4, 2)), 'xterm text ibeam': (bar(11, 3, 2, 18) , (12, 12)), 'hand2 hand1 pointer pointing_hand': (HAND, (10, 3)),
    'bottom_right_corner se-resize nwse-resize size_fdiag': (SLANT, (12, 12)), 'sb_h_double_arrow ew-resize col-resize h_double_arrow': (WIDE, (12, 12)),
    'sb_v_double_arrow ns-resize row-resize v_double_arrow': (turned(WIDE), (12, 12)), 'watch wait progress left_ptr_watch': ([(7, 4), (17, 4), (17, 6), (13, 12), (17, 18), (17, 20), (7, 20), (7, 18), (11, 12), (7, 6)], (12, 12)),
}
def inside(shape, x, y):
    hit = False
    for (ax, ay), (bx, by) in zip(shape, shape[1:] + shape[:1]):
        if (ay > y) != (by > y) and x < (bx - ax) * (y - ay) / (by - ay) + ax: hit = not hit
    return hit
def far(shape, x, y):
    best = 99
    for (ax, ay), (bx, by) in zip(shape, shape[1:] + shape[:1]):
        dx, dy = bx - ax, by - ay; t = max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy or 1))); best = min(best, ((x - ax - dx * t) ** 2 + (y - ay - dy * t) ** 2) ** .5)
    return best
def image(shape, hot, size):
    k = 24 / size; out = bytearray()
    for y in range(size):
        for x in range(size):
            px, py = (x + .5) * k, (y + .5) * k; d = far(shape, px, py) * (-1 if inside(shape, px, py) else 1)
            soft = lambda v: max(0, min(1, .5 - v / k)); whole, ink = soft(d - 1.15), soft(d)
            r, g, b = (int((e * (1 - ink) + i * ink) * whole) for e, i in zip(EDGE, INK)); out += bytes((b, g, r, int(255 * whole)))
    return struct.pack('<9I', 36, 0xfffd0002, size, 1, size, size, int(hot[0] / k), int(hot[1] / k), 0) + bytes(out)
def make():
    done = {}
    for names, (shape, hot) in SHAPES.items():
        sizes = (24, 36, 48); images = [image(shape, hot, s) for s in sizes]; at = 16 + 12 * len(sizes); toc = b''
        for s, i in zip(sizes, images): toc += struct.pack('<3I', 0xfffd0002, s, at); at += len(i)
        data = b'Xcur' + struct.pack('<3I', 16, 0x10000, len(sizes)) + toc + b''.join(images)
        for n in names.split(): done[n] = data
    return done
