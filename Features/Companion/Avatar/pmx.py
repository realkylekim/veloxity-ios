"""Read the rig, materials and vertex poses used by the local PMX 2.0 portraits."""
import struct
from pathlib import Path
import numpy as np


class PMX:
    def __init__(self, path):
        self.path = path
        data = memoryview(path.read_bytes())
        pos = 0

        def take(n):
            nonlocal pos
            if n < 0 or pos+n > len(data):
                raise ValueError(f'{path.name}: invalid PMX block at {pos}')
            pos += n
            return data[pos-n:pos]

        def read(fmt):
            return struct.unpack('<'+fmt, take(struct.calcsize('<'+fmt)))

        def count():
            n, = read('i')
            if not 0 <= n <= len(data):
                raise ValueError('Invalid PMX count')
            return n

        if take(4) != b'PMX ' or read('fB') != (2., 8):
            raise ValueError('Expected PMX 2.0')
        encoding, extras, vertex, texture, material, bone, morph, rigid = read('8B')
        sizes = {1:'b', 2:'h', 4:'i'}
        b = sizes[bone]
        tex = sizes[texture]

        def string():
            return bytes(take(count())).decode('utf8' if encoding else 'utf-16-le').strip()

        self.name, _, self.comment, _ = [string() for _ in range(4)]
        n = count()
        if n > 1000000:
            raise ValueError('Too many vertices')
        self.points = np.empty((n,8), np.float32)
        self.edge = np.zeros(n, np.float32)
        self.bones = np.zeros((n,4), np.int32)
        self.weights = np.zeros((n,4), np.float32)
        for i in range(n):
            self.points[i] = read('8f')
            take(16 * extras)
            mode = take(1)[0]
            if mode == 0:
                self.bones[i,0] = read(b)[0]
                self.weights[i,0] = 1
            elif mode in (1,3):
                self.bones[i,:2] = read(b*2)
                t, = read('f')
                self.weights[i,:2] = [t, 1-t]
                if mode == 3:
                    take(36)  # SDEF anchors, baked to linear skinning
            elif mode in (2,4):
                self.bones[i] = read(b*4)
                self.weights[i] = read('4f')
            else:
                raise ValueError('Unknown vertex skinning mode')
            self.edge[i], = read("f")
        self.indices = np.frombuffer(take(count()*vertex), dtype=f'<u{vertex}').astype('u4')
        self.textures = [string().replace('\\','/') for _ in range(count())]
        self.parts = []
        self.materials = []
        offset = 0
        for i in range(count()):
            name, _ = string(), string()
            rgba = read('4f')
            surface = read("7f")
            flags = take(1)[0]
            edge = read("5f")
            tid, sphere, mode = read(tex*2+'B')
            shared = take(1)[0]
            toon, = read('B' if shared else tex)
            self.materials.append(dict(spec=surface[:3],power=surface[3],ambient=surface[4:],
                edge=edge[:4],width=edge[4],sphere=sphere,mode=mode,shared=shared,toon=toon,flags=flags))
            string()
            length = count()
            self.parts.append((name, rgba, tid, flags, self.indices[offset:offset+length]))
            offset += length
        if offset != len(self.indices) or self.indices.max() >= n:
            raise ValueError('Invalid PMX index ranges')
        self.joints = []
        for i in range(count()):
            name, _ = string(), string()
            pivot = read('3f')
            parent, _, flag = read(b+'iH')
            take(bone if flag & 1 else 12)
            inherited = -1
            if flag & 0x300:
                inherited, amount = read(b+'f')
            if flag & 0x400:
                take(12)
            if flag & 0x800:
                take(24)
            if flag & 0x2000:
                take(4)
            if flag & 32:
                take(bone+8)
                for _ in range(count()):
                    take(bone)
                    if take(1)[0]:
                        take(24)
            self.joints.append((name, pivot, parent, inherited))
        self.shapes = {}
        for _ in range(count()):
            name, _ = string(), string()
            panel, kind = read('2B')
            items = count()
            if kind == 1:
                dt = np.dtype([('id',f'<u{vertex}'),('xyz','<f4',3)])
                self.shapes[name] = np.frombuffer(take(items*dt.itemsize),dtype=dt)
            else:
                size = {0:morph+4, 2:bone+28, 8:material+113}.get(kind, vertex+16)
                take(size*items)
