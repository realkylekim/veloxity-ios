#!/usr/bin/env python3
"""Builds the images of Dot OS: `build.py core` and `build.py desktop`. With `--package` only the package of the desktop is made.

The packages are named with their exact versions and checksums in lock/<edition>.json (`--lock` writes it anew from the
package index of Alpine, whose signature is checked). They are installed by Alpine's own package manager in the same
emulator the app uses, so everything in the image has run before it is shipped. The archive has fixed order, owners and
times: the same lock gives the same image, byte for byte."""
import base64, concurrent.futures as pool, gzip, hashlib, io, json, os, re, shutil, struct, subprocess, sys, tarfile, tempfile, time, zlib
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(os.path.dirname(HERE)); WORK = os.path.join(ROOT, 'build/dotos')
RELEASE, ARCH, VERSION, SHELL_VERSION, EPOCH = 'v3.25', 'x86', '1.0.0', '1.3.6', 1767225600
MIRROR = f'https://dl-cdn.alpinelinux.org/alpine/{RELEASE}'
BASE = (f'{MIRROR}/releases/{ARCH}/alpine-minirootfs-3.25.1-{ARCH}.tar.gz', '791a9ba30055c227a16aa05a0a21fc8c5c25c148861b0ce238c6082ca892d17e')
CORE = 'alpine-base bash doas python3 py3-pip uv git sqlite curl wget openssh tmux vim jq ripgrep zip unzip tzdata ca-certificates less dcron'.split()
EXTRA = 'nodejs npm tigervnc xterm pcmanfm mousepad dbus dbus-x11 at-spi2-core adwaita-icon-theme font-inter font-droid-nonlatin font-jetbrains-mono setxkbmap xmodmap xrdb'.split()
DESKTOP = CORE + EXTRA
# A picture drawn by the processor has no use for the 3D library, which would bring LLVM along: 400 MB, unpacked. The VNC
# server is linked to its names all the same. It gets them from a library in which every function answers 0.
WITHOUT = {'mesa-gl': ('usr/lib/libGL.so.1.2.0', 'so:libGL.so.1')}
def say(*t): print(f'[{time.time() - T0:5.1f}]', *t, flush=True)
T0 = time.time()

def get(url): return subprocess.run(['curl', '-fsS', '--retry', '3', '--max-time', '120', url], check=True, capture_output=True).stdout
def fetch(url, sha=None):
    name = os.path.join(WORK, 'cache', hashlib.sha256(url.encode()).hexdigest()[:12] + '-' + url.rsplit('/', 1)[1])
    if not os.path.exists(name):
        os.makedirs(os.path.dirname(name), exist_ok=True)
        open(name + '.part', 'wb').write(get(url)); os.rename(name + '.part', name)
    if sha and hashlib.sha256(open(name, 'rb').read()).hexdigest() != sha: os.remove(name); sys.exit(f'{url}: the checksum is wrong')
    return name

def index(repository, keys):
    """The list of packages. Its signature is made by Alpine; without a good one nothing goes on."""
    url = f'{MIRROR}/{repository}/{ARCH}/APKINDEX.tar.gz'
    data = get(url)
    d = zlib.decompressobj(31); head = d.decompress(data); rest = d.unused_data
    member = tarfile.open(fileobj=io.BytesIO(head + b'\0' * 1024)).getmembers()[0]
    signature = tarfile.open(fileobj=io.BytesIO(head + b'\0' * 1024)).extractfile(member).read()
    kind, key = re.match(r'\.SIGN\.(RSA256|RSA)\.(.+)', member.name).groups()
    with tempfile.TemporaryDirectory() as t:
        for n, b in (('k', keys[key]), ('s', signature), ('d', rest)): open(f'{t}/{n}', 'wb').write(b)
        if subprocess.run(['openssl', 'dgst', '-sha256' if kind == 'RSA256' else '-sha1', '-verify', f'{t}/k', '-signature', f'{t}/s', f'{t}/d'], capture_output=True).returncode: sys.exit(f'{url}: the signature is wrong')
    text = tarfile.open(fileobj=io.BytesIO(rest), mode='r:gz').extractfile('APKINDEX').read().decode()
    found = []
    for block in text.strip().split('\n\n'):
        p = {l[0]: l[2:] for l in block.split('\n') if l[1:2] == ':'}; p['from'] = repository; found.append(p)
    return found

def resolve(names, packages):
    known, offers = {}, {}
    for p in packages:
        if p['P'] in known: continue
        known[p['P']] = p; offers.setdefault(p['P'], []).append(p['P'])
        for o in p.get('p', '').split(): offers.setdefault(re.split('[=<>~]', o)[0], []).append(p['P'])
    got, left = {}, list(names); skip = {o for _, o in WITHOUT.values()} | set(WITHOUT)
    while True:
        while left:
            want = re.split('[=<>~]', left.pop(0))[0]
            if want.startswith('!') or want in skip: continue
            who = offers.get(want) or sys.exit(f'nothing gives {want}')
            if any(w in got for w in who): continue
            pick = want if want in known else max(who, key=lambda w: (int(known[w].get('k', 0)), w))
            if pick in skip: continue
            got[pick] = known[pick]; left += known[pick].get('D', '').split()
        # Some come by themselves once all they belong to is there.
        for p in known.values():
            if p['P'] not in got and p['P'] not in skip and p.get('i') and all(any(w in got for w in offers.get(re.split('[=<>~]', c)[0], [])) for c in p['i'].split()): got[p['P']] = p; left += p.get('D', '').split()
        if not left: return got

def lock(edition):
    packages = index('main', keys()) + index('community', keys())
    got = resolve(CORE if edition == 'core' else DESKTOP, packages)
    rows = []
    with pool.ThreadPoolExecutor(12) as w: list(w.map(lambda p: fetch(f"{MIRROR}/{p['from']}/{ARCH}/{p['P']}-{p['V']}.apk"), got.values()))
    for n in sorted(got):
        p = got[n]; file = fetch(f"{MIRROR}/{p['from']}/{ARCH}/{n}-{p['V']}.apk"); data = open(file, 'rb').read()
        # The signed index names the checksum of the part that describes the package, and that part names the one of its files.
        d = zlib.decompressobj(31); d.decompress(data); control = d.unused_data; d = zlib.decompressobj(31); d.decompress(control); own = control[:len(control) - len(d.unused_data)]
        want = base64.b64decode(p['C'][2:]); have = (hashlib.sha1 if p['C'][:2] == 'Q1' else hashlib.sha256)(own).digest()
        if have != want: sys.exit(f'{n}: the checksum is not the one of the signed index')
        rows.append({'name': n, 'version': p['V'], 'from': p['from'], 'sha256': hashlib.sha256(data).hexdigest(), 'size': len(data), 'license': p.get('L', ''), 'origin': p.get('o', n), 'commit': p.get('c', '')})
    os.makedirs(f'{HERE}/lock', exist_ok=True); json.dump({'release': RELEASE, 'arch': ARCH, 'packages': rows, **({'names of libGL': gl_names(packages)} if edition == 'desktop' else {})}, open(f'{HERE}/lock/{edition}.json', 'w'), indent=1)
    say(f'{len(rows)} packages, {sum(r["size"] for r in rows) / 1e6:.1f} MB')

def tool():
    """The emulator for this Mac, and our own programs for the guest."""
    ish = f'{ROOT}/build/computer/obj/ish-mac'; core = f'{ROOT}/ComputerCore'; host = f'{WORK}/host'
    if not os.environ.get('DOT_HOST'): subprocess.run(['clang', f'-I{ROOT}/build/computer/src/ish', f'-I{core}/include', f'-I{ish}', '-DENGINE_ASBESTOS=1', '-w', '-O2', '-std=gnu11', f'{HERE}/host.c', f'{core}/linux/VXLinux.c', f'{core}/linux/VXImport.c', f'{ish}/libish.a', f'{ish}/libish_emu.a', f'{ish}/libfakefs.a', '-lsqlite3', '-lz', '-lresolv', '-o', host], check=True)
    chain = os.path.expanduser('~/.rustup/toolchains/stable-aarch64-apple-darwin')
    env = dict(os.environ, PATH=f'{chain}/bin:{chain}/lib/rustlib/aarch64-apple-darwin/bin:' + os.environ['PATH'], CARGO_TARGET_DIR=f'{WORK}/cargo', RUSTFLAGS='')
    env.pop('RUSTFLAGS')
    subprocess.run(['cargo', 'build', '-q', '--locked', '--release', '--manifest-path', f'{HERE}/art/press/Cargo.toml'], check=True, env=env)
    done = {}
    for name in ('agent', 'shell'):
        if not os.path.exists(f'{HERE}/{name}/Cargo.toml'): continue
        env['SOURCE_DATE_EPOCH'] = str(EPOCH)
        env['CARGO_ENCODED_RUSTFLAGS'] = '\x1f'.join(['-Clink-self-contained=yes', '-Ctarget-feature=+crt-static', '-Crelocation-model=static', f'--remap-path-prefix={ROOT}=/dot', f'--remap-path-prefix={os.path.expanduser("~")}=/home'])
        subprocess.run(['cargo', 'build', '-q', '--locked', '--release', '--target', 'i686-unknown-linux-musl', '--manifest-path', f'{HERE}/{name}/Cargo.toml'], check=True, env=env, cwd=f'{HERE}/{name}')
        done[f'dot-{name}'] = f'{WORK}/cargo/i686-unknown-linux-musl/release/dot-{name}'
    return host, done

def gl_names(packages):
    path = WITHOUT['mesa-gl'][0]; p = next(q for q in packages if q['P'] == 'mesa-gl')
    d = tarfile.open(fetch(f"{MIRROR}/{p['from']}/{ARCH}/mesa-gl-{p['V']}.apk")).extractfile(path).read()
    at, = struct.unpack_from('<I', d, 32); each, n = struct.unpack_from('<HH', d, 46); parts = [struct.unpack_from('<10I', d, at + i * each) for i in range(n)]
    table = next(q for q in parts if q[1] == 11); text = parts[table[6]][4]; names = set()
    for i in range(table[4] + 16, table[4] + table[5], 16):
        name, _, _, _, _, there = struct.unpack_from('<IIIBBH', d, i); label = d[text + name:d.index(b'\0', text + name)].decode()
        if there and label.startswith('gl'): names.add(label)
    return sorted(names)

def stand_in():
    """libGL.so.1 with the names of the real one and nothing behind them."""
    names = json.load(open(f'{HERE}/lock/desktop.json'))['names of libGL']
    lld = os.path.expanduser('~/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/bin/rust-lld')
    with tempfile.TemporaryDirectory() as t:
        open(f'{t}/a.s', 'w').write('.text\n' + ''.join(f'.globl {q}\n.type {q},@function\n{q}:\n' for q in names) + 'xorl %eax,%eax\nret\n.section .note.GNU-stack,"",@progbits\n')
        subprocess.run(['clang', '-target', 'i686-linux-gnu', '-c', f'{t}/a.s', '-o', f'{t}/a.o'], check=True)
        subprocess.run([lld, '-flavor', 'gnu', '-shared', '-m', 'elf_i386', '-soname', 'libGL.so.1', '-s', f'{t}/a.o', '-o', f'{t}/a.so'], check=True)
        return open(f'{t}/a.so', 'rb').read()

def module():
    """The GTK module, for the guest. What it calls is there once a program has started."""
    lld = os.path.expanduser('~/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/bin/rust-lld')
    with tempfile.TemporaryDirectory() as t:
        for name in ('dot', 'parts'):
            subprocess.run(['clang', '-target', 'i686-linux-gnu', '-march=pentium4', '-Os', '-fPIC', '-ffreestanding', '-fno-stack-protector', '-fvisibility=hidden', '-Wno-incompatible-library-redeclaration', '-c', f'{HERE}/module/{name}.c', '-o', f'{t}/{name}.o'], check=True)
        subprocess.run([lld, '-flavor', 'gnu', '-shared', '-m', 'elf_i386', '-soname', 'libdot.so', '-s', f'{t}/dot.o', f'{t}/parts.o', '-o', f'{t}/a.so'], check=True)
        return open(f'{t}/a.so', 'rb').read()

def keys():
    base = tarfile.open(fetch(*BASE)); return {os.path.basename(m.name): base.extractfile(m).read() for m in base.getmembers() if '/apk/keys/' in m.name and m.isfile()}

def fixed(info):
    info.mtime = EPOCH; info.uname = info.gname = ''; info.pax_headers = {}; return info

def sheets():
    """One style sheet and two sets of colours make the look of the programs, light and dark."""
    text = open(f'{HERE}/art/gtk.css').read(); rows = [l.split() for l in open(f'{HERE}/art/colours.txt') if l.strip() and l[0] != '#']; made = {}
    for n, look in enumerate(('dark', 'light')):
        colours = {r[0]: r[1 + n] for r in rows}; made[f'gtk-{look}.css'] = re.sub(r'@@(\w+)', lambda m: colours[m[1]], text).encode()
    return made

def layer(part, programs):
    """Our own files, as an archive that is unpacked over the packages."""
    out = io.BytesIO(); t = tarfile.open(fileobj=out, mode='w', format=tarfile.GNU_FORMAT)
    def put(path, data, mode):
        i = tarfile.TarInfo(path); i.size = len(data); i.mode = mode; t.addfile(fixed(i), io.BytesIO(data))
    for folder, dirs, files in sorted(os.walk(f'{HERE}/files/{part}')):
        for f in sorted(files):
            if f == '.DS_Store': continue
            full = os.path.join(folder, f); put(os.path.relpath(full, f'{HERE}/files/{part}'), open(full, 'rb').read(), 0o755 if os.access(full, os.X_OK) else 0o644)
    if part == 'desktop':
        import cursors
        for name, data in cursors.make().items(): put(f'usr/share/icons/Dot/cursors/{name}', data, 0o644)
        put('usr/lib/gtk-3.0/modules/libdot.so', module(), 0o755)
        for name, data in sorted(sheets().items()): put(f'usr/share/dot/{name}', data, 0o644)
        sys.path.insert(0, f'{HERE}/art'); import pack
        pictures, links = pack.theme()
        for name, data in sorted(pictures.items()): put(f'usr/share/{name}', data, 0o644)
        for name, to in sorted(links.items()): i = tarfile.TarInfo(f'usr/share/{name}'); i.type, i.linkname, i.mode = tarfile.SYMTYPE, to, 0o777; t.addfile(fixed(i))
    for name, file in programs.items():
        if (name == 'dot-shell') != (part == 'desktop'): continue
        put(f'usr/bin/{name}', open(file, 'rb').read(), 0o755)
    if part == 'core': put('etc/dot/version', f'{VERSION}\n'.encode(), 0o644)
    t.close(); return out.getvalue()

def make(edition):
    rows = json.load(open(f'{HERE}/lock/{edition}.json'))['packages']
    with pool.ThreadPoolExecutor(12) as p: files = list(p.map(lambda r: fetch(f"{MIRROR}/{r['from']}/{ARCH}/{r['name']}-{r['version']}.apk", r['sha256']), rows))
    say(f'{len(files)} packages are here and right')
    host, programs = tool(); say('tools are built')
    disk = f'{WORK}/{edition}'
    for d in (disk, disk + '.hub'): shutil.rmtree(d, ignore_errors=True)
    # The packages alone take most of the time and change only with the lock, so that state is kept and cloned.
    mark = hashlib.sha256(json.dumps([rows, WITHOUT, BASE, CORE, DESKTOP]).encode()).hexdigest()[:16]; kept = f'{WORK}/packed-{edition}-{mark}'
    def clone(a, b):
        for e in ('', '.hub'):
            if os.path.exists(a + e): subprocess.run(['cp', '-cR', a + e, b + e], check=True)
    have = os.path.exists(kept) and '--whole' not in sys.argv
    if have: clone(kept, disk)
    else: subprocess.run([host, 'import', fetch(*BASE), disk], check=True)
    def run(command, data=b'', out=None):
        r = subprocess.run([host, 'run', disk, command], input=data, stdout=out or subprocess.PIPE, stderr=subprocess.PIPE)
        if r.returncode: sys.exit(f'{command[:200]}\n{(r.stdout or b"").decode(errors="replace")[-1500:]}\n{r.stderr.decode(errors="replace")[-2500:]}')
        return r.stdout
    if not have:
        store = io.BytesIO(); t = tarfile.open(fileobj=store, mode='w')
        for r, f in zip(rows, files): t.add(f, f"{r['name']}-{r['version']}.apk", filter=fixed)
        t.close(); run('mkdir -p /tmp/p && tar -xf - -C /tmp/p', store.getvalue())
        # What is left out on purpose is declared as present, so that later changes do not bring it back.
        fake = edition == 'desktop'
        if fake:
            run('mkdir -p /tmp/f/usr/lib && cat > /tmp/f/usr/lib/libGL.so.1 && chmod 755 /tmp/f/usr/lib/libGL.so.1', stand_in())
            run('cd /tmp && apk mkpkg --files /tmp/f --info name:dot-no-3d --info version:1-r0 --info arch:noarch --info license:MIT --info "description:Stands for the 3D library that a drawn screen does not use" --info "provides:so:libGL.so.1=1.2.0" --output /tmp/p/dot-no-3d-1-r0.apk && rm -rf /tmp/f')
            open(f'{WORK}/dot-no-3d.apk', 'wb').write(run('cat /tmp/p/dot-no-3d-1-r0.apk'))
        names = CORE if edition == 'core' else DESKTOP
        # With one file for each package nothing is looked up, and so nothing can differ.
        say(run(f"cd /tmp/p && apk add --no-network --no-interactive {'--allow-untrusted' if fake else ''} ./*.apk 2>&1 | tail -2").decode().strip())
        run(f"printf '%s\\n' {' '.join(names + (['dot-no-3d'] if fake else []))} | sort > /etc/apk/world; rm -rf /tmp/p")
        for old in os.listdir(WORK):
            if old.startswith(f'packed-{edition}-'): shutil.rmtree(f'{WORK}/{old}')
        clone(disk, kept)
    run('tar -xf - -C / -o', layer('core', programs)); say('our own files are in')
    if edition == 'desktop':
        # The desktop is a package like any other, so it can be added to the core, updated and taken away again.
        run('mkdir -p /tmp/f && tar -xf - -C /tmp/f -o', layer('desktop', programs))
        # The list of fonts holds the times of their folders. With these it is the same each time, and right in the image.
        run(f"find /usr/share/fonts -type d -exec touch -d @{EPOCH} {{}} +; cat > /tmp/after && cp /tmp/after /tmp/later", open(f'{HERE}/desktop.sh', 'rb').read())
        needs = ' '.join(EXTRA + ['dot-no-3d'])
        run(f"cd /tmp && apk mkpkg --files /tmp/f --script post-install:/tmp/after --script post-upgrade:/tmp/later --info name:dot-desktop --info version:{SHELL_VERSION}-r0 --info arch:noarch --info license:MIT --info 'description:The desktop of Dot OS' --info 'depends:{needs}' --info replaces:bubblewrap --info replaces-priority:1 --output /tmp/dot-desktop.apk && rm -rf /tmp/f")
        open(f'{WORK}/dot-desktop.apk', 'wb').write(run('cat /tmp/dot-desktop.apk'))
        # The app only carries this package. The whole image is for whoever wants to run it elsewhere, and packing it takes long.
        if '--package' in sys.argv: return say(f'{WORK}/dot-desktop.apk')
        say(run('apk add --no-network --no-interactive --allow-untrusted /tmp/dot-desktop.apk 2>&1 | tail -3').decode().strip())
        run("sort -u -o /etc/apk/world /etc/apk/world")
    run(open(f'{HERE}/finish.sh').read().replace('@EDITION@', edition)); say('set up')
    raw = f'{WORK}/{edition}.raw.tar'
    with open(raw, 'wb') as f: run('tar -cf - --exclude=./proc/* --exclude=./sys/* --exclude=./dev/* --exclude=./tmp/* --exclude=./run/* -C / .', out=f)
    say('taken out'); target = f'{WORK}/dotos-{edition}-{VERSION}-{ARCH}.tar.gz'
    src = tarfile.open(raw); members = sorted(src.getmembers(), key=lambda m: m.name); plain = io.BytesIO(); t = tarfile.open(fileobj=plain, mode='w', format=tarfile.GNU_FORMAT)
    # Of a file with several names the first in the order carries it.
    group = {}
    for m in members: group.setdefault(m.linkname if m.islnk() else m.name, []).append(m)
    for m in members:
        origin = m.linkname if m.islnk() else m.name; head = group[origin][0]
        if (m.isreg() or m.islnk()) and m is not head: i = tarfile.TarInfo(m.name); i.type, i.linkname, i.mode, i.uid, i.gid = tarfile.LNKTYPE, head.name, m.mode, m.uid, m.gid; t.addfile(fixed(i)); continue
        if m.islnk(): i = tarfile.TarInfo(m.name); s = src.getmember(origin); i.size, i.mode, i.uid, i.gid = s.size, s.mode, s.uid, s.gid; t.addfile(fixed(i), src.extractfile(s)); continue
        t.addfile(fixed(m), src.extractfile(m) if m.isreg() else None)
    t.close(); data = plain.getvalue()
    with open(target, 'wb') as f:
        with gzip.GzipFile('', 'wb', 9, f, EPOCH) as z: z.write(data)
    os.remove(raw); size = os.path.getsize(target); sha = hashlib.sha256(open(target, 'rb').read()).hexdigest()
    json.dump({'name': 'Dot OS', 'edition': edition, 'desktop': EXTRA, 'version': VERSION, 'sha256': sha, 'size': size, 'unpacked': len(data), 'files': len(members)}, open(f'{WORK}/dotos-{edition}.json', 'w'), indent=1)
    say(f'{target}\n  {size / 1e6:.1f} MB, {len(data) / 1e6:.1f} MB unpacked, {len(members)} entries, {sha}')

if __name__ == '__main__':
    edition = next((a for a in sys.argv[1:] if a in ('core', 'desktop')), None) or sys.exit(__doc__)
    if '--lock' in sys.argv or not os.path.exists(f'{HERE}/lock/{edition}.json'): lock(edition)
    make(edition)
