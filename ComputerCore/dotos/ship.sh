#!/bin/bash
# Puts what build.py made where the app takes it from. Both editions must have been built.
set -euo pipefail
cd "$(dirname "$0")/../.."; W=build/dotos; T=Vendor/Computer/os; mkdir -p $T
python3 - "$W" "$T" <<'P'
import json,sys,shutil,hashlib
w,t=sys.argv[1:]; core=json.load(open(f'{w}/dotos-core.json')); desk=json.load(open(f'{w}/dotos-desktop.json'))
shutil.copyfile(f"{w}/dotos-core-{core['version']}-x86.tar.gz",f'{t}/dotos-core.img')
assert hashlib.sha256(open(f'{t}/dotos-core.img','rb').read()).hexdigest()==core['sha256'], 'the image and its description do not belong together'
for n in ('dot-desktop','dot-no-3d'): shutil.copyfile(f'{w}/{n}.apk',f'{t}/{n}.apk')
# Computers that exist already get the service from here.
shutil.copyfile(f'{w}/cargo/i686-unknown-linux-musl/release/dot-agent',f'{t}/dot-agent.bin')
json.dump(core|{'desktop':desk['desktop']},open(f'{t}/dotos.json','w'),indent=1)
P
python3 ComputerCore/dotos/licences.py "$T/dotos-core.img" Resources/Licenses/Computer-LICENSES.txt
ls -l $T
