"""Offline release packaging, Python 3.11+. No pickle or torch execution.
Run with the pinned upstream backbone-ptq.gguf, pause_tokens_s5000.pt and
pause_tokens_s5000.json in the same directory. Produces a new GGUF.
"""
import hashlib, json, struct, sys, zipfile, shutil
from pathlib import Path

def check(path, digest):
    with path.open('rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != digest:
            raise ValueError('Wrong upstream file: ' + path.name)
    return path

def main(folder):
    base = check(folder/'backbone-ptq.gguf', '66fceb6d73a8c30bde80249e4112bb308380ab7f3384fa11c8e4048115e4ceec')
    extra = check(folder/'pause_tokens_s5000.pt', '35868b0ff855081f3340a1c96644cfe9bf21b42935d9ed991ddd59ea0375e621')
    spec = json.loads(check(folder/'pause_tokens_s5000.json', 'f36d39b35c35f7c367e947e0a4568d11bd14882e9b45515bdab2728c6abb44ac').read_text())
    with zipfile.ZipFile(extra) as z:
        raw = z.read('pause_tokens_s5000.pt/data/0')
    # Release storage is contiguous, [143, 1024] little-endian Float32.
    rows = struct.pack('<146432e', *struct.unpack('<146432f', raw))
    with base.open('rb') as f:
        def value(t):
            if t == 8: return f.read(value(10)).decode('utf-8')
            if t == 9:
                ty = value(4)
                return [value(ty) for _ in range(value(10))]
            fmt = '<'+'BbHhIif?xxQqd'[t]
            return struct.unpack(fmt, f.read(struct.calcsize(fmt)))[0]
        assert f.read(4) == b'GGUF' and value(4) == 3
        nt, nk = value(10), value(10)
        changes = []
        for _ in range(nk):
            k, t = value(8), value(4)
            start = f.tell()
            v = value(t)
            if k == 'general.alignment': assert v == 32
            if k == 'zonos3.text_tokenizer_spec':
                payload = json.loads(v)
                payload.update({x:spec[x] for x in ('phonemes', 'start', 'pauses')})
                buf = json.dumps(payload, ensure_ascii=False).encode()
                changes.append((start, f.tell(), struct.pack('<Q', len(buf)) + buf))
        assert len(changes) == 1
        offsets = []
        for _ in range(nt):
            k, rank = value(8), value(4)
            pos = f.tell()
            dims = [value(10) for _ in range(rank)]
            dtype, offset = value(4), value(10)
            offsets.append((f.tell()-8, offset))
            if k == 'text_embd.weight':
                assert dims == [1024,8197] and dtype == 1
                changes.append((pos+8, pos+16, struct.pack('<Q', 8197+143)))
                insert = offset + 1024*8197*2
        assert any(off == insert for _,off in offsets)
        changes.extend((a,a+8,struct.pack('<Q',n+len(rows))) for a,n in offsets if n >= insert)
        length = f.tell()
        f.seek(0)
        head = bytearray(f.read(length))
        for a,b,v in sorted(changes,reverse=True): head[a:b] = v
        head.extend(bytes(-len(head)%32))
        f.seek(length + -length%32)
        with (folder/'backbone-ptq-pause.gguf').open('wb') as dest:
            dest.write(head)
            for i in range(0,insert,1<<20): dest.write(f.read(min(insert-i,1<<20)))
            dest.write(rows)
            shutil.copyfileobj(f,dest)
if __name__ == '__main__': main(Path(sys.argv[1]))
