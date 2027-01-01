"""`python3 look.py apps|places|files out.png`: everything on one sheet, to look at while drawing."""
import subprocess, sys, os, tempfile
from PIL import Image
PRESS = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../../build/dotos/cargo/release/press')
def press(jobs):
    """[(svg text, file, size)]"""
    with tempfile.TemporaryDirectory() as d:
        seen, lines = {}, []
        for svg, to, size in jobs:
            if svg not in seen: seen[svg] = f'{d}/{len(seen)}.svg'; open(seen[svg], 'w').write(svg)
            lines.append(f'{seen[svg]}\t{to}\t{size}')
        subprocess.run([PRESS], input='\n'.join(lines), text=True, check=True)
def sheet(svgs, out, size=210, cols=7, back=('#D9D5CC', '#1C1C1F')):
    with tempfile.TemporaryDirectory() as d:
        press([(s, f'{d}/{i}.png', size) for i, s in enumerate(svgs)]); rows = -(-len(svgs) // cols); im = Image.new('RGB', (cols * (size + 8), rows * (size + 8)), back[0])
        for i in range(len(svgs)): p = Image.open(f'{d}/{i}.png'); im.paste(p, ((i % cols) * (size + 8) + 4, (i // cols) * (size + 8) + 4), p)
        im.save(out)
if __name__ == '__main__':
    what, out = sys.argv[1:3]
    if what == 'apps': import apps; sheet([apps.whole(n).svg() for n in apps.APPS], out)
    if what == 'dark': import apps; sheet([apps.whole(n, True).svg() for n in apps.APPS], out, back=('#1C1C1F',))
    if what in ('places', 'files'): import folders; sheet(folders.samples(what), out, cols=5, size=260)
