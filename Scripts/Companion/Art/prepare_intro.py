"""Prepare the app's exact character mesh, expression and KTX paint for Cycles.

    python3 Scripts/Companion/Art/prepare_intro.py --look lumine --work /tmp/Intro
    blender --background --factory-startup --python-exit-code 1 \
        --python Scripts/Companion/Art/render_intro.py -- /tmp/Intro/lumine

Use a work directory outside CompanionAssets. Only the final validated JPEG
is published. The preparation step runs in the same environment as bake_npr.
"""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import sys

import numpy as np
from PIL import Image
from scipy.spatial.transform import Rotation

AVATAR = Path(__file__).resolve().parents[3] / 'Features/Companion/Avatar'
sys.path.insert(0, str(AVATAR))
from package_pmx import SOURCES, data
from package_yuna import vertex, delta


def unpack_texture(converter, file, target):
    """Keep original KTX row order, sRGB bytes, aspect ratio and coverage."""
    unpacked = target.with_suffix('.ktx')
    subprocess.run([converter, '--mode=decompress', '--decompressor=ARM',
                    '--output='+str(unpacked), file], check=True, stdout=subprocess.DEVNULL)
    with unpacked.open('rb') as stream:
        header = struct.unpack('<13I', stream.read(64)[12:])
        w,h = header[6:8]
        stream.seek(header[-1], 1)
        size, = struct.unpack('<I',stream.read(4))
        if header[4] not in (0x8058,0x8C43) or size != w*h*4:
            raise ValueError(f"Unexpected ASTC decode format {file}")
        img = Image.frombytes('RGBA',(w,h),stream.read(size))
        img.save(target, compress_level=2)
    unpacked.unlink()


def pose(rig, vertices, changes, look):
    """Skin a warm greeting with the same local joints and sparse morphs."""
    pt = vertices['p'].astype(float)
    weights = np.zeros(len(rig['morphs']))
    for key, value in [('V_Open',.055), ('Mouth_Corner_Pull_L',.47), ('Mouth_Corner_Pull_R',.43),
                       ('Eye_Cheek_Raise_L',.14), ('Eye_Cheek_Raise_R',.14)]:
        weights[rig['morphs'].index(key)] = value
    counts = vertices['total'].astype(int)
    ids = np.repeat(np.arange(len(vertices)),counts)
    offsets = vertices['offset'][ids] + np.arange(len(ids)) - np.repeat(np.cumsum(counts)-counts,counts)
    morphs = changes[offsets]
    np.add.at(pt, ids, morphs['change']*weights[morphs['shape'],None])

    rest = np.array(rig['rest'])
    tilt = {'lumine':-3., 'ribbon':-2.}[look]
    angles = {'Head':(-1.2, -tilt, tilt), 'NeckTwist01':(2.,-tilt*.22,0.),
              'Spine02':(-2.,tilt*.75,0.)}
    for side, sign in [('L',1),('R',-1)]:
        angles[side+'_Upperarm'] = (0., -3.*sign, -27.*sign)
        angles[side+'_Forearm'] = (-11., 0., -2.*sign)
    orientation = np.zeros((len(rest),3,3))
    anchors = np.zeros_like(rest)
    for j,parent in enumerate(rig['parents']):
        local = Rotation.from_euler('xyz',angles.get(rig['names'][j].removeprefix('CC_Base_'),(0.,)*3),
                                    degrees=True).as_matrix()
        if parent < 0:
            orientation[j], anchors[j] = local, rest[j]
        else:
            orientation[j] = orientation[parent] @ local
            anchors[j] = anchors[parent] + orientation[parent] @ (rest[j]-rest[parent])
    points, normals = np.zeros_like(pt), np.zeros_like(pt)
    w = vertices['weight'].astype(float)
    w /= w.sum(1,keepdims=True)
    for column in range(w.shape[1]):
        ids = vertices['bones'][:,column]
        influence = w[:,column,None]
        def transform(v):
            return np.einsum('nij,nj->ni', orientation[ids], v)
        points += influence * (transform(pt-rest[ids]) + anchors[ids])
        normals += influence * transform(vertices['n'])
    normals /= np.maximum(1.e-9,np.linalg.norm(normals,axis=1,keepdims=True))
    eyes = np.mean([anchors[rig['names'].index('CC_Base_'+s+'_Eye')] for s in ('L','R')],axis=0)
    # Blender uses Z up. Keep the determinant positive and invert V once.
    def to_scene(p):
        return (p[..., [0,2,1]]*[1,-1,1]).astype('<f4')
    return to_scene(points), to_scene(normals), to_scene(eyes)


def prepare(pack, work):
    work.mkdir(exist_ok=True,parents=True)
    if work.resolve().is_relative_to(data.resolve()):
        raise ValueError('Use a temporary work directory outside CompanionAssets')
    rig = json.loads((pack/'Rig.json').read_bytes())
    maps = json.loads((pack/'Maps/maps.json').read_bytes())
    vertices = np.fromfile(pack/'Vertex.bin',dtype=vertex)
    indices = np.fromfile(pack/'Index.bin',dtype='<u4')
    changes = np.fromfile(pack/'Delta.bin',dtype=delta)
    if (rig['version'] != 3 or len(indices) != rig['indices'] or len(vertices) != rig['vertices']
            or len(changes) != rig['deltas'] or indices.max() >= len(vertices)):
        raise ValueError('Invalid character pack')
    points, normals, eyes = pose(rig, vertices, changes, pack.name)
    if not all(np.isfinite(a).all() for a in [points,normals,eyes]):
        raise ValueError('Invalid joint transform')
    uv = vertices['uv'].astype('<f4')
    uv[:,1] = 1.-uv[:,1]
    converter = subprocess.check_output(['xcrun','--find','textureconverter'], text=True).strip()
    material_ids = np.full(len(indices)//3,-1,dtype='<i4')
    textures, materials = {}, []
    for slot, part in enumerate(rig['parts']):
        file = maps[part['name']]['color']
        if file not in textures:
            target = work/Path(file).with_suffix('.png').name
            unpack_texture(converter,pack/'Maps'/file,target)
            textures[file] = target.name
        i,n = part['offset']//3, part['count']//3
        material_ids[i:i+n] = slot
        toon = part['toon']
        materials.append(dict(name=part['name'],texture=textures[file],brdf=toon['brdf'],
                              surface=toon['surface'],opacity=part.get('opacity',1.)))
    if (material_ids<0).any():
        raise ValueError('Unassigned faces')
    np.savez(work/'mesh.npz',points=points,normals=normals,faces=indices.reshape(-1,3),
             uv=uv,materials=material_ids)
    (work/'scene.json').write_text(json.dumps(dict(look=pack.name,eyes=eyes.tolist(),
         materials=materials,source=rig['sourceSHA256']),ensure_ascii=False))
    print(f"{pack.name}: {len(points)} vertices, {len(material_ids)} triangles, "
          f"{len(materials)} materials, {len(textures)} source atlases", flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--look', choices=[*SOURCES, 'all'], default='lumine')
    parser.add_argument('--work', type=Path, required=True)
    args = parser.parse_args()
    for name in SOURCES if args.look=='all' else [args.look]:
        prepare(data/'Characters'/name,args.work/name)
