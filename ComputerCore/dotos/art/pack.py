#!/usr/bin/env python3
"""Makes the icons of Dot OS out of the drawings: `pack.py` for the app, and `theme()` for the programs in the system.

Names that others use for the same thing are links to one picture, so nothing is there twice."""
import json, os, re, shutil, subprocess, sys, tempfile
import apps, folders, matter
from look import press, PRESS
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.abspath(f'{HERE}/../../..')
SIZES = [16, 24, 32, 48, 64, 96, 128, 256]
APP_NAMES = {'terminal': 'dot-terminal utilities-terminal terminal xterm', 'files': 'system-file-manager folder-system pcmanfm', 'editor': 'accessories-text-editor org.xfce.mousepad mousepad text-editor', 'monitor': 'dot-monitor utilities-system-monitor',
 'launcher': 'dot-launcher applications-other system-software-install', 'keyboard': 'input-keyboard preferences-desktop-keyboard', 'windows': 'preferences-system-windows', 'browser': 'web-browser internet-web-browser applications-internet', 'mail': 'internet-mail mail-client', 'picture': 'image-viewer multimedia-photo-viewer applications-photography',
 'video': 'multimedia-video-player applications-multimedia', 'music': 'multimedia-audio-player', 'calculator': 'accessories-calculator', 'calendar': 'office-calendar x-office-calendar', 'settings': 'preferences-system preferences-desktop applications-system', 'archive': 'file-archiver', 'reader': 'accessories-dictionary document-viewer',
 'code': 'applications-development', 'paint': 'applications-graphics', 'store': 'dot-store software-store', 'chat': 'internet-chat', 'sheet': 'office-spreadsheet', 'slides': 'office-presentation', 'database': 'office-database', 'game': 'applications-games input-gaming', 'remote': 'preferences-desktop-remote-desktop', 'lock': 'dialog-password system-lock-screen'}
PLACE_NAMES = {'folder': 'folder inode-directory folder-visiting', 'documents': 'folder-documents', 'download': 'folder-download folder-downloads', 'desktop': 'user-desktop folder-desktop', 'pictures': 'folder-pictures', 'music': 'folder-music', 'videos': 'folder-videos', 'projects': 'folder-projects', 'workspace': 'folder-workspace', 'publicshare': 'folder-publicshare', 'artifacts': 'folder-artifacts', 'templates': 'folder-templates', 'home': 'user-home folder-home', 'remote': 'folder-remote network-server network-workgroup', 'locked': 'folder-locked'}
OFFICE = 'application-vnd.openxmlformats-officedocument.'
FILE_NAMES = {'pdf': 'application-pdf', 'text': 'text-x-generic text-plain text-x-preview text-x-log', 'document': f'x-office-document x-office-document-template application-rtf application-msword {OFFICE}wordprocessingml.document application-vnd.oasis.opendocument.text text-markdown application-epub+zip',
 'code': 'text-x-csrc text-x-c++src text-x-chdr text-x-c++hdr text-x-java text-x-javascript application-javascript application-json text-css text-x-python text-x-python3 text-rust text-x-go text-x-ruby text-x-php application-x-php application-xml text-xml application-toml application-yaml application-x-yaml text-x-swift text-x-typescript text-x-lua text-x-makefile text-x-patch application-sql', 'script': 'text-x-script application-x-shellscript',
 'image': 'image-x-generic image-png image-jpeg image-svg+xml x-office-drawing', 'video': 'video-x-generic', 'audio': 'audio-x-generic', 'archive': 'package-x-generic application-zip application-x-tar application-x-compressed-tar application-gzip application-x-7z-compressed application-vnd.rar application-x-bzip-compressed-tar application-x-xz-compressed-tar application-zstd application-x-zstd-compressed-tar',
 'sheet': f'x-office-spreadsheet x-office-spreadsheet-template text-csv application-vnd.ms-excel {OFFICE}spreadsheetml.sheet application-vnd.oasis.opendocument.spreadsheet', 'slides': f'x-office-presentation x-office-presentation-template application-vnd.ms-powerpoint {OFFICE}presentationml.presentation application-vnd.oasis.opendocument.presentation', 'font': 'font-x-generic font-ttf font-otf', 'web': 'text-html application-xhtml+xml',
 'package': 'application-x-deb application-x-rpm application-vnd.android.package-archive x-package-repository application-x-java-archive', 'program': 'application-x-executable application-x-sharedlib application-x-addon application-x-firmware application-x-pie-executable', 'disk': 'media-optical application-x-cd-image application-x-raw-disk-image application-vnd.sqlite3', 'unknown': 'application-x-generic unknown application-octet-stream inode-symlink application-x-zerosize'}
# The small signs in tool bars and menus are the app's own.
SIGNS = {'arrow.left': 'go-previous edit-undo-rtl', 'arrow.right': 'go-next', 'arrow.up': 'go-up', 'arrow.down': 'go-down go-bottom', 'house': 'go-home user-home', 'arrow.forward.circle': 'go-jump', 'arrow.clockwise': 'view-refresh edit-redo', 'arrow.uturn.backward': 'media-eject edit-undo document-revert', 'plus': 'list-add tab-new', 'minus': 'list-remove zoom-out', 'plus.square.on.square': 'window-new', 'doc.badge.plus': 'document-new', 'folder': 'document-open folder folder-open', 'folder.badge.plus': 'folder-new',
 'square.and.arrow.down': 'document-save', 'doc.on.doc': 'edit-copy', 'doc.on.clipboard': 'edit-paste', 'scissors': 'edit-cut', 'trash': 'edit-delete user-trash', 'magnifyingglass': 'edit-find system-search', 'arrow.triangle.swap': 'edit-find-replace', 'xmark': 'window-close process-stop', 'xmark.circle': 'edit-clear', 'checklist': 'edit-select-all', 'gearshape': 'preferences-system emblem-system', 'info.circle': 'dialog-information help-about document-properties', 'exclamationmark.triangle': 'dialog-warning', 'exclamationmark.circle': 'dialog-error', 'questionmark.circle': 'dialog-question help-browser',
 'chevron.right': 'pan-end', 'chevron.left': 'pan-start', 'chevron.down': 'pan-down', 'chevron.up': 'pan-up', 'pencil': 'document-edit accessories-text-editor', 'network': 'network-workgroup', 'internaldrive': 'drive-harddisk', 'display': 'user-desktop computer', 'terminal': 'utilities-terminal', 'eye': 'view-reveal', 'eye.slash': 'view-conceal', 'square.grid.2x2': 'view-grid view-app-grid', 'list.bullet': 'view-list', 'checkmark': 'object-select emblem-ok', 'arrow.up.left.and.arrow.down.right': 'view-fullscreen', 'square.and.arrow.up': 'document-send', 'line.3.horizontal.decrease': 'view-filter', 'bookmark': 'user-bookmarks', 'line.3.horizontal': 'open-menu', 'ellipsis': 'view-more'}

def glyph(name, side=108):
    f = f'{ROOT}/Resources/Assets/Icons.xcassets/vx.{name}.symbolset/symbol.svg'
    if not os.path.exists(f): return None
    t = open(f).read(); left, right = (float(re.search(rf'id="{m}-margin-Regular-M"[^>]*? x1="([\d.]+)"', t)[1]) for m in ('left', 'right'))
    move, body = re.search(r'<g id="Regular-M" transform="matrix\(1 0 0 1 ([\d. ]+)\)">(.*?)</g>', t, re.S).groups(); x, y = map(float, move.split())
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{(left + right) / 2 - x - side / 2} {-35.2 - side / 2} {side} {side}" width="{side}" height="{side}">{re.sub("style=.[^>]*?.(?=[ />])", "", body)}</svg>'

def theme():
    """{path below usr/share: bytes, or the name of the file it is the same as}"""
    out, jobs, links = {}, [], {}
    with tempfile.TemporaryDirectory() as d:
        def put(kind, names, draw):
            first, *rest = names.split()
            for size in SIZES if kind in ('apps', 'places') else SIZES[:-1]:
                here = f'icons/Dot/{size}x{size}/{kind}'; jobs.append((draw(size <= 32), f'{d}/{here}/{first}.png', size))
                for n in rest: links[f'{here}/{n}.png'] = f'{first}.png'
        for n, names in APP_NAMES.items(): s = apps.whole(n).svg(); put('apps', names, lambda small, s=s: s)
        for n, names in PLACE_NAMES.items():
            hue, sign = folders.PLACES[n]; both = [folders.folder(hue, sign, small=k).svg() for k in (False, True)]; put('places', names, lambda small, b=both: b[small])
        s = folders.folder('blue', open_=True).svg(); put('status', 'folder-open folder-drag-accept', lambda small: s)
        for state in ('user-trash', 'user-trash-full'): t = apps.whole('trash').svg(); put('status', state, lambda small, t=t: t)
        for n, names in FILE_NAMES.items(): t = folders.file(n).svg(); put('mimetypes', names, lambda small, t=t: t)
        put('devices', 'drive-harddisk drive-removable-media media-removable computer', lambda small, t=device().svg(): t)
        missing = []
        for n, names in SIGNS.items():
            g = glyph(n)
            if not g: missing.append(n); continue
            first, *rest = names.split()
            for size in (16, 24, 32, 48):
                here = f'icons/Dot/symbolic/{size}'; jobs.append((g, f'{d}/{here}/{first}-symbolic.symbolic.png', size))
                for r in rest: links[f'{here}/{r}-symbolic.symbolic.png'] = f'{first}-symbolic.symbolic.png'
        if missing: print('no sign for', missing, file=sys.stderr)
        press(jobs)
        for _, f, _ in jobs: out[os.path.relpath(f, d)] = open(f, 'rb').read()
    kinds = {f'{s}x{s}/{k}': (s, k) for s in SIZES for k in ('apps', 'places', 'mimetypes', 'status', 'devices') if s < 256 or k in ('apps', 'places')} | {f'symbolic/{s}': (s, 'actions') for s in (16, 24, 32, 48)}
    context = {'apps': 'Applications', 'places': 'Places', 'mimetypes': 'MimeTypes', 'status': 'Status', 'devices': 'Devices', 'actions': 'Actions'}
    ini = '[Icon Theme]\nName=Dot\nInherits=Adwaita,hicolor\nExample=folder\nDirectories=' + ','.join(kinds) + '\n' + ''.join(f'\n[{p}]\nSize={s}\nContext={context[k]}\nType=Threshold\nThreshold=2\n' for p, (s, k) in kinds.items())
    out['icons/Dot/index.theme'] = ini.encode()
    # What `dot-shell folder` makes the person's own folders from.
    for h in folders.HUES:
        for small in (False, True): out[f'dot/folders/{h}-{"small" if small else "large"}.svg'] = folders.folder(h).svg().encode()
    marks = {}
    for n, f in folders.SIGNS.items(): s = matter.Sheet(); f(s, '@C', '@A'); marks[n] = ''.join(s.body)
    out['dot/folders/signs.json'] = json.dumps(marks, separators=(',', ':')).encode()
    return out, {k: v for k, v in links.items() if k not in out}

def device():
    from matter import Sheet, rr
    s = Sheet(); s.solid(rr(56, 146, 400, 232, 52), '#D5D9DE', shadow=.36, soft=12, down=12, rim=4); s.solid(rr(56, 282, 400, 96, 44), '#AEB4BD', shadow=0, rim=4); s.dot(392, 330, 19); s.flat(rr(104, 324, 132, 13, 6), '#4B505A', .55); return s

def app():
    """The layers the app puts together in five looks."""
    to = f'{ROOT}/Resources/Assets/Assets.xcassets/DotOS'; os.makedirs(to, exist_ok=True); jobs = []
    # The programs' icons are rendered in three dimensions elsewhere and only kept here. Everything else is drawn anew.
    for old in os.listdir(to):
        if not old.startswith('os.app.'): p = f'{to}/{old}'; shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
    json.dump({'info': {'author': 'xcode', 'version': 1}}, open(f'{to}/Contents.json', 'w'))
    def put(name, svg, size):
        d = f'{to}/{name}.imageset'; os.makedirs(d); jobs.append((svg, f'{d}/{name}.png', size)); json.dump({'images': [{'filename': f'{name}.png', 'idiom': 'universal'}], 'info': {'author': 'xcode', 'version': 1}}, open(f'{d}/Contents.json', 'w'), indent=1)
    put('os.tile.shadow', matter.tile_shadow().svg(), 512); put('os.tile.shine', matter.tile_shine().svg(), 512)
    for n, (hue, sign) in folders.PLACES.items(): put(f'os.place.{n}', folders.folder(hue, sign, small=True).svg(), 192)
    for n in folders.FILES: put(f'os.file.{n}', folders.file(n).svg(), 192)
    # What a person chooses a look for a folder from: the colours, and the signs that are laid on them.
    for h in folders.HUES: put(f'os.hue.{h}', folders.folder(h).svg(), 192)
    for n, f in folders.SIGNS.items():
        s = matter.Sheet(); s.group('transform="translate(256 256) scale(5)"', lambda s: f(s, '#FFFFFF', '#FFFFFF')); put(f'os.sign.{n}', s.svg(), 96)
    press(jobs)
    for _, f, _ in jobs: shrink(f)
    table = '\n'.join(f'        "{n}":.init({", ".join("0x" + c[1:] for c in (*light, *dark))}),' for n, (light, dark, _) in apps.APPS.items()).rstrip(',')
    open(f'{ROOT}/Intelligence/Computer/Seam/IconGrounds.swift', 'w').write(f'/// Made by ComputerCore/dotos/art/pack.py together with the pictures. The colours each drawing of Dot OS stands on.\nenum IconGrounds {{\n    struct Ground:Sendable {{ let top:UInt32, low:UInt32, darkTop:UInt32, darkLow:UInt32; init(_ a:UInt32,_ b:UInt32,_ c:UInt32,_ d:UInt32) {{ top = a; low = b; darkTop = c; darkLow = d }} }}\n    static let all:[String:Ground] = [\n{table}\n    ]\n}}\n')
def shrink(f):
    from PIL import Image
    Image.open(f).save(f, optimize=True)
if __name__ == '__main__': app(); print('the pictures of the app are made')
