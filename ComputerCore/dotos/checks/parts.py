#!/usr/bin/env python3
"""Exercise the installed package in an isolated clone of build.py desktop --package."""
import json, queue, secrets, subprocess, sys, tempfile, threading, time
from pathlib import Path

work = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[3] / 'build/dotos'
desktop = '''
echo PASSWORD | dot-desktop 8 5908 1100 740 >&2 &
until grep -q DBUS_SESSION_BUS_ADDRESS /run/dot/desk 2>/dev/null; do sleep .2; done
exec dot-agent as dot -- /bin/sh -c '
set -a; . /run/dot/desk; set +a; cd
mkdir Parts && echo first > Parts/first.txt && echo second > Parts/second.txt
mousepad >&2 & pcmanfm /home/dot/Parts >&2 & xterm >&2 &
exec dot-shell parts'
'''.replace('PASSWORD', secrets.token_hex(4))

def check(p):
    events = queue.Queue()
    def listen():
        for line in p.stdout:
            events.put((time.monotonic(), json.loads(line)))
        events.put((0, None))
    threading.Thread(target=listen, daemon=True).start()
    pending = []
    def receive(kind, **match):
        end = time.monotonic() + 35
        while True:
            for i, (stamp, msg) in enumerate(pending):
                if msg['t'] == kind and all(msg.get(k) == v for k, v in match.items()):
                    pending.pop(i)
                    return stamp, msg
            at, msg = events.get(timeout=max(.01, end - time.monotonic()))
            assert msg, 'The hub disconnected'
            pending.append((at, msg))
    def send(op, **args):
        send.number += 1
        args.setdefault('n', send.number)
        start = time.monotonic()
        p.stdin.write(json.dumps({'do':op, **args}).encode() + b'\n')
        p.stdin.flush()
        _, reply = receive('done', n=args['n'])
        assert 'error' not in reply, reply
        return start
    send.number = 100
    def tree(win):
        start = send('open', win=win)
        at, msg = receive('put', win=win, full=True)
        nodes = msg['nodes']
        ids = {x['id'] for x in nodes}
        assert len(ids) == len(nodes) and all(x.get('in', x['id']) in ids for x in nodes)
        print(win, len(nodes), 'nodes in', round((at-start)*1000), 'ms')
        return nodes
    def part(nodes, kind, name=None):
        return next(x for x in nodes if x['kind']==kind and (not name or x.get('name')==name))
    assert receive('hello')[1]['version']==1
    apps = [receive('app')[1] for _ in range(3)]
    print([(a['program'],a['kit']) for a in apps])
    assert any(a['program']=='xterm' and a['kit']=='none' for a in apps)
    pad = next(a['win'] for a in apps if 'mousepad' in a['program'] and a['kit']=='gtk3')
    files = next(a['win'] for a in apps if a['program']=='pcmanfm' and a['kit']=='gtk3')
    nodes = tree(pad)
    area = part(nodes, 'text')['id']
    assert part(nodes,'item','Save')['keys']=='Ctrl+S'
    rev = receive('text', id=area)[1]['rev']
    start = send('text', id=area, rev=rev, put='A🐦\nB', to=0, **{'from':0})
    at, msg = receive('text', id=area)
    assert msg['size']==4 and msg['put']=='A🐦\nB', msg
    print('Text change in', round(1000*(at-start)), 'ms')
    send('press', id=part(nodes,'item','Undo')['id'])
    assert receive('text', id=area)[1]['size']==0
    send('bare', win=pad, on=True, kinds=['menubar','toolbar','statusbar'])
    assert part(tree(pad),'menubar')['hidden']
    send('leave',win=pad)
    again = tree(pad)
    assert not part(again,'menubar').get('hidden') and part(again,'text')['id']==area
    view = part(tree(files),'icons')['id']
    send('rows',id=view,count=10,**{'from':0})
    rows = receive('rows',id=view)[1]['rows']
    assert {r['c'][0] for r in rows}=={'first.txt','second.txt'}, rows
    send('row',id=view,key=rows[0]['k'],act='select')
    assert receive('rows',id=view)[1]['rows'][0]['on']
    send('row',id=view,key=rows[0]['k'],act='menu')
    menu = receive('menu',win=files)[1]
    part(menu['nodes'],'item','Rename...')
    send('close',id=menu['id'])
    receive('menu',id=menu['id'],gone=True)
    send('leave',win=files)
    send('leave',win=pad)
    print('Undo, bare, restore, file rows, selection and context menu passed')

with tempfile.TemporaryDirectory(dir=work, prefix='parts-') as scratch:
    disk = Path(scratch)/'disk'
    if (work/'desktop/meta.db').exists():
        for suffix in ('','.hub'):
            subprocess.run(['cp','-cR',work/('desktop'+suffix),str(disk)+suffix],check=True)
    else:
        # The desktop directory can be between builds. Never attach that
        # directory or try to repair it in place.
        image = max(work.glob('dotos-desktop-*.tar.gz'), key=lambda f: f.stat().st_mtime)
        subprocess.run([work/'host','import',image,disk],check=True)
    run = [work/'host','run',disk]
    with (work/'dot-desktop.apk').open('rb') as apk:
        subprocess.run(run+['cat >/tmp/parts.apk; id dot >/dev/null 2>&1 || adduser -D -u 1000 -s /bin/bash -g Dot dot; '
                            'apk add --no-network --no-interactive --allow-untrusted /tmp/parts.apk && dot-shell version'],
                       stdin=apk, check=True, timeout=100)
    p = subprocess.Popen(run+[desktop], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        check(p)
    finally:
        p.stdin.close()
        try: p.wait(timeout=2)
        except subprocess.TimeoutExpired:
            p.terminate()
            p.wait()
