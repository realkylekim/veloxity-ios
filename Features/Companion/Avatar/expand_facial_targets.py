"""Bake the PMX face channels absent from the original pack into FaceTargets.bin.

package_pmx.py invokes bake() on full exports. NumPy and the packed character are
needed. The original vertex, delta, and rig files are read-only. The sidecar
holds a size-prefixed JSON manifest and sparse YunaDelta spans for affected
vertices, with the original channels retained at the start of each span.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct

import numpy as np

VERTEX = np.dtype(dict(names=['p', 'total', 'offset', 'live'],
                       formats=['3f4', 'u2', 'u4', 'u2'], offsets=[0, 38, 52, 82], itemsize=84))
DELTA = np.dtype([('change', '<f2', 3), ('shape', '<u2')])
ROOT = Path(__file__).resolve().parents[1] / 'App' / 'CompanionAssets' / 'Characters'


def smooth(x):
    t = np.clip(x, 0, 1)
    return t*t*(3-2*t)


def tongue_faces(faces, points, opening, center, span):
    """Two connected surfaces below the upper teeth on all four PMX variants."""
    parent = {}

    def root(i):
        while i in parent:
            i = parent[i]
        return i

    for a, b, c in faces:
        for k in (b, c):
            if root(a) != root(k):
                parent[root(a)] = root(k)
    groups = {}
    for j in np.unique(faces):
        groups.setdefault(root(j), []).append(j)
    mask = np.zeros(len(points), dtype=bool)
    for ids in groups.values():
        if len(ids) != 48:
            continue
        centroid = (points[ids] + opening[ids]).mean(axis=0)
        u, v, w = (centroid-center)/span
        if abs(u) < .05 and -.24 < v < .04 and -.45 < w < -.06:
            mask[ids] = True
    if mask.sum() != 96:
        raise ValueError('Unknown tongue topology, inspect the oral cavity before packaging.')
    return mask


def bake(folder):
    rig = json.loads((folder / 'Rig.json').read_bytes())
    names = rig['morphs']
    v = np.fromfile(folder / 'Vertex.bin', VERTEX)
    d = np.fromfile(folder / 'Delta.bin', DELTA)
    indices = np.fromfile(folder / 'Index.bin', '<u4')
    if len(v) != rig['vertices'] or len(d) != rig['deltas'] or rig['version'] != 3:
        raise ValueError('Unsupported PMX pack')
    occupied = v['total'] != 0  # refined hair vertices need no delta range
    if not np.array_equal(v['live'], v['total']) or not np.array_equal(
            v['offset'][occupied], (np.cumsum(v['total']) - v['total'])[occupied]):
        raise ValueError('Expected contiguous live PMX morph ranges.')
    owners = np.repeat(np.arange(len(v)), v['total'])
    points = v['p']

    def shape(name):
        result = np.zeros_like(points)
        active = d['shape'] == names.index(name)
        result[owners[active]] = d['change'][active].astype('f4') * .01
        return result

    eye = [np.array(rig['rest'][rig['names'].index('CC_Base_'+s+'_Eye')]) for s in 'LR']
    span = np.linalg.norm(eye[0] - eye[1])
    if not .04 < span < .10:
        raise ValueError('Unknown face scale')
    lip = shape('Mouth_Corner_Pull_L') + shape('Mouth_Corner_Pull_R')
    center = np.average(points, axis=0, weights=np.linalg.norm(lip, axis=1))
    opening = shape('V_Open')
    skin = np.zeros(len(points), dtype=bool)
    oral = None
    for part in rig['parts']:
        ix = indices[part['offset']:part['offset']+part['count']]
        if part['toon']['surface'] == 'face':
            skin[ix] = True
        if part['name'].endswith(('-口舌', '-眼白')):
            oral = ix.reshape(-1, 3)
    if oral is None or not skin.any():
        raise ValueError('Missing PMX oral cavity or face surface')
    tongue = tongue_faces(oral, points, opening, center, span)
    # Interocular units anchor both proportions and displacement magnitudes.
    # Keep split seams coincident, and derive lower-lip ownership from the
    # actual open-mouth target rather than a cut across the closed lip line.
    ids = np.flatnonzero(skin | (np.linalg.norm(opening, axis=1) > 1.e-6) | tongue)
    x, y, z = ((points[ids] - center)/span).T
    opened = opening[ids] / span
    left = smooth(.5 + x/.25)
    mouth = smooth(1 - (x/.46)**2 - (y/.25)**2) * smooth((z+.42)/.26)
    lower = smooth(.42 - (opened[:, 1] + y*.18)*9)
    upper = 1 - lower
    lip_mask = mouth * smooth((z+.09)/.12) * skin[ids]
    jaw = smooth(1 - (x/.76)**2 - ((y+.22)/.47)**2) * lower * smooth((z+.54)/.31)
    nose = skin[ids] * smooth(1 - ((abs(x)-.1)/.22)**2 - ((y-.34)/.24)**2) * smooth((z+.1)/.15)
    changes = {}
    extra = []

    def add(name, region, displacement):
        vector = span * region[:,None] * np.broadcast_to(displacement, (len(ids),3))
        keep = np.linalg.norm(vector, axis=1) > 2.e-6
        if not keep.any() or np.abs(vector).max() > .025 or not np.isfinite(vector).all():
            raise ValueError('Invalid target '+name)
        for i, value in zip(ids[keep], vector[keep]):
            changes.setdefault(int(i), []).append((value * 100, len(names)+len(extra)))
        extra.append(name)

    add('Jaw_Forward', jaw, [0, -.007, .049])
    add('Mouth_Roll_In_Lower', lip_mask*lower, [0, .013, -.035])
    add('Mouth_Roll_In_Upper', lip_mask*upper, [0, -.009, -.031])
    add('Mouth_Shrug_Lower', lip_mask*lower, [0, .034, .012])
    add('Mouth_Shrug_Upper', lip_mask*upper, [0, .028, .017])
    add('V_Explosive', lip_mask, np.column_stack([-.02*x, .014*(lower-upper), np.full_like(x,.009)]))
    add('V_Tongue_Out', tongue[ids]*smooth((z+.39)/.37), [0, .017, .239])
    for side, sign, weight in [('L',1,left),('R',-1,1-left)]:
        add('Jaw_'+side, jaw, [.061*sign, -.005, -.003])
        add('Mouth_'+side, mouth, [.070*sign, .002, 0])
        add('Mouth_Dimple_'+side, weight*skin[ids]*smooth(1-((x-sign*.34)/.22)**2-(y/.17)**2)*smooth((z+.25)/.2),
            [.024*sign, .013, -.028])
        add('Mouth_Stretch_'+side, mouth*weight*smooth(abs(x)/.16), [.076*sign, -.01, -.014])
        add('Mouth_Press_'+side, lip_mask*weight, np.column_stack([-.029*x, .024*(lower-upper), np.full_like(x,-.009)]))
        add('Mouth_Lower_Down_'+side, lip_mask*weight*lower, [.013*sign, -.065, -.012])
        add('Mouth_Upper_Up_'+side, lip_mask*weight*upper, [.005*sign, .053, .003])
        add('Nose_Sneer_'+side, weight*nose, [.022*sign, .038, .014])

    patches, packed = [], []
    for key, records in sorted(changes.items()):
        a = int(v['offset'][key])
        old = d[a:a+int(v['total'][key])]
        output = np.concatenate([old, np.array(records,dtype=DELTA)])
        patches.append([key,len(output)])
        packed.append(output)
    manifest = dict(version=1, vertices=len(v), base=names,
                    checksum=hashlib.sha256(d.tobytes()).hexdigest(), targets=extra, patches=patches)
    header = json.dumps(manifest, separators=(',', ':')).encode()
    return struct.pack('<I',len(header)) + header + np.concatenate(packed).tobytes()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('characters', nargs='*', default=['lumine','ribbon'])
    parser.add_argument('--check', action='store_true')
    options = parser.parse_args()
    for name in options.characters:
        folder = ROOT / name
        output = folder / 'FaceTargets.bin'
        blob = bake(folder)
        if options.check:
            if output.read_bytes() != blob:
                raise ValueError('Stale targets: '+name)
        else:
            output.write_bytes(blob)
        print(f'{name}: {len(blob)} bytes')
