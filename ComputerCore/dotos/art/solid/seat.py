"""Every thing gets the same width of air and the same line it stands on."""
import sys, glob, os
from PIL import Image, ImageFilter
src, out = sys.argv[1:3]; SIDE, BASE = 512, 480
# What is tall may be as high as a tile is wide; what is wide may not be wider.
for f in sorted(glob.glob(src + '/*.png')):
    im = Image.open(f).convert('RGBA'); a = im.getchannel('A').point(lambda v: 255 if v > 20 else 0); x0, y0, x1, y1 = a.getbbox(); im = im.crop((x0, y0, x1, y1)); k = min(456 / im.width, 456 / im.height); im = im.resize((round(im.width * k), round(im.height * k)), Image.LANCZOS)
    im = im.filter(ImageFilter.UnsharpMask(1.2, 60, 2)); all_ = Image.new('RGBA', (SIDE, SIDE)); all_.paste(im, ((SIDE - im.width) // 2, BASE - im.height)); all_.save(f'{out}/{os.path.basename(f)}', optimize=True)
