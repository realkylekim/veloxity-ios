#!/usr/bin/env python3
"""Writes what is in the Dot OS image, with the licence and the exact source of each part, into the app's licence text.
   licences.py <core image .tar.gz> <Computer-LICENSES.txt>"""
import pathlib,re,sys,tarfile
image,text=sys.argv[1:]; here=pathlib.Path(__file__).parent
with tarfile.open(image) as t:
    name=next(n for n in t.getnames() if n.endswith('lib/apk/db/installed')); db=t.extractfile(name).read().decode(errors='replace')
packs=[]
for part in db.split('\n\n'):
    d={}
    for line in part.split('\n'):
        if line[1:2]==':' and line[0] in 'PVLUoc': d.setdefault(line[0],line[2:])
    if 'P' in d: packs.append(d)
assert len(packs)>40
crates={}
for lock in ('agent','shell'):
    for n,v in re.findall(r'name = "([^"]+)"\nversion = "([^"]+)"\nsource',(here/lock/'Cargo.lock').read_text()): crates[n+' '+v]=1
out=['==== Dot OS, the Linux image inside this app','',
 'The image is made of the unchanged packages of Alpine Linux below and of files of this app. ComputerCore/dotos in the source of this app builds the same image again, byte for byte.',
 'The source of each package is the recipe of that name at the commit shown, https://gitlab.alpinelinux.org/alpine/aports, which names the original source and holds every change; https://distfiles.alpinelinux.org keeps the original sources. For three years you may also get the complete source of every part under a GNU licence from the maker of this app, for no more than the cost of sending it.',
 'The desktop and other programs are downloaded from alpinelinux.org when you ask for them. Each has its own licence, shown there.','']
for d in sorted(packs,key=lambda d:d['P']): out.append(f"{d['P']} {d['V']}: {d.get('L','see its source')}. {d.get('U','')} aports {d.get('o',d['P'])} {d.get('c','')[:12]}")
out+=['','Rust crates used by the service and the desktop of Dot OS, each under MIT or Apache-2.0 unless its page on crates.io says otherwise:','',', '.join(sorted(crates)),'','==== GNU General Public License, version 2','',(here/'GPL-2.0.txt').read_text().strip(),'']
new='\n'.join(out)
p=pathlib.Path(text); s=p.read_text()
s=re.sub(r'Alpine Linux and its packages are downloaded from alpinelinux\.org when you set up a Linux\.[^\n]*\n','The Linux image inside this app, Dot OS, is listed further below.\n',s)
if '==== Dot OS' in s: s=s[:s.index('==== Dot OS')]+s[s.index('==== GNU General Public License, version 3'):]
s=s.replace('==== GNU General Public License, version 3',new+'\n==== GNU General Public License, version 3',1); p.write_text(s)
print(len(packs),'packages,',len(crates),'crates')
