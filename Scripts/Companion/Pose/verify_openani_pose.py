"""Compare synthetic feature windows against upstream rig.py and live.tether.

Run with the OpenANImates models/openani-1 directory as the sole argument.
Requires PyTorch, NumPy, SciPy and Swift. This exercises pose math independently of
checkpoint inference. The GLB below contains only the bundled bone positions.
"""
from pathlib import Path
import argparse
import json
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory

import numpy as np
from scipy.spatial.transform import Rotation as R


def skeleton(rig, path):
    pairs = dict(hips='Hip', spine='Waist', chest='Spine01', upperChest='Spine02', neck='NeckTwist01', head='Head')
    for side, prefix in [('left','L_'),('right','R_')]:
        for name, joint in [('Shoulder','Clavicle'),('UpperArm','Upperarm'),('LowerArm','Forearm'),
                            ('Hand','Hand'),('UpperLeg','Thigh'),('LowerLeg','Calf'),('Foot','Foot')]:
            pairs[side+name] = prefix + joint
        for finger, label in [('Thumb','Thumb'),('Index','Index'),('Middle','Mid'),('Ring','Ring'),('Little','Pinky')]:
            names = ('Metacarpal','Proximal','Distal') if finger == 'Thumb' else ('Proximal','Intermediate','Distal')
            for i, joint in enumerate(names):
                pairs[side+finger+joint] = prefix + label + str(i+1)
    ids = {k: rig['names'].index('CC_Base_'+v) for k,v in pairs.items()}
    xyz = np.asarray(rig['rest'])
    nodes = [{'children':[]} for _ in rig['parents']]
    for i, p in enumerate(rig['parents']):
        nodes[i]['translation'] = (xyz[i] - (xyz[p] if p >= 0 else 0)).tolist()
        if p >= 0:
            nodes[p]['children'].append(i)
    doc = json.dumps({'asset': {'version':'2.0'},'nodes':nodes,'extras':{'openanimates':{'humanoid':ids}}}).encode()
    doc += b' ' * (-len(doc) % 4)
    path.write_bytes(struct.pack('<4sIII4s',b'glTF',2,len(doc)+20,len(doc),b'JSON') + doc)
    return ids


def fixture(features, tether, count=60):
    rng = np.random.default_rng(2271)
    v = rng.normal(0,.14,size=(count,61,3))
    # Flow output need not be heading-free or exactly orthogonal.
    v[:,0,1] = .075 * np.sin(np.arange(count) * .19)
    v[:,10,2] = np.linspace(0,-1.55,count)
    v[:,32,2] = np.linspace(0,1.55,count)
    v[0] = 0
    q = R.from_rotvec(v.reshape(-1,3))
    columns = q.as_matrix()[:,:,:2].transpose(0,2,1)
    columns[:,1] += .04*columns[:,0]
    columns[:,0] *= .97
    first_two = columns.reshape(count,-1)
    rows = np.column_stack([np.tile([.73,.15,.39,1.],(count,1)),first_two]).astype('<f4')
    # Follow the producer's prepend, root integration and four-frame rewind.
    frames, histories = [], []
    offsets = np.zeros((61,3),np.float32)
    start = rows[:1]
    root, yaw = (0.,0.), 0.
    for first in range(0,count,12):
        x = features.decode(np.concatenate((start[-1:],rows[first:first+12])), offsets, root, yaw)
        shown = tether(x,(0.,0.,0.),1.)[1:]
        start = features.encode(shown[-4:])[0]
        forward = R.from_quat(shown[-1,183:187],scalar_first=True).apply([0,0,1])
        yaw = np.arctan2(forward[0],forward[2])
        root = shown[-1,[0,2]]
        frames.append(shown)
        histories.append(start)
    return rows, np.concatenate(frames), np.stack(histories)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('upstream', type=Path)
    args = parser.parse_args()
    sys.path.insert(0,str(args.upstream.resolve()))
    from rig import Rig
    from openani import features
    from openani.live import tether
    here = Path(__file__).resolve().parent
    app = here.parents[2] / 'Features/Companion/App'
    rows, frames, histories = fixture(features, tether)
    with TemporaryDirectory() as directory:
        work = Path(directory)
        binary = work / 'PoseParity'
        sources = [app / ('OpenANI'+name+'.swift') for name in ('Pose','Face','Retarget')]
        subprocess.run(['swiftc','-module-cache-path',work/'cache',*sources,here/'PoseParity.swift','-o',binary],check=True)
        for look in ('lumine','ribbon'):
            path = app/'CompanionAssets/Characters'/look/'Rig.json'
            info = json.loads(path.read_bytes())
            ids = skeleton(info,work/'avatar.glb')
            expected = Rig(work/'avatar.glb').rotations(frames)
            data = subprocess.check_output([binary,path],input=rows.tobytes())
            frame_size = 3 + 4 * (61 + len(info['names']))
            packets = np.frombuffer(data,dtype='<f4').reshape(-1,12*frame_size + 4*370)
            history_error = np.abs(packets[:,12*frame_size:].reshape(histories.shape)-histories).max()
            raw = packets[:,:12*frame_size].reshape(len(rows),frame_size)
            root_error = np.abs(raw[:,:3] - (frames[:,:3] - [0,1,0])).max()
            source = R.from_quat(raw[:,3:247].reshape(-1,4))
            reference = R.from_quat(frames[:,183:].reshape(-1,4), scalar_first=True)
            source_error = (source.inv() * reference).magnitude().max()
            qs = raw[:,247:].reshape(len(rows),-1,4)
            errors = {}
            # This avatar keeps the root and legs omitted by rig.rotations.
            for joint,bone in [('Hip',0)] + [(side+name,53+4*i+j) for i,side in enumerate(['L_','R_'])
                                     for j,name in enumerate(['Thigh','Calf','Foot'])]:
                slot = info['names'].index('CC_Base_'+joint)
                ref = R.from_quat(frames[:,183+bone*4:187+bone*4],scalar_first=True)
                errors[joint] = (R.from_quat(qs[:,slot]).inv() * ref).magnitude().max()
            for name, reference in expected.items():
                # The mobile rig retains the pelvis and second cervical joint.
                # Compare exactly the same local chain as the upstream host.
                actual = R.from_quat(qs[:,ids[name]])
                if name == 'spine':
                    hip = R.from_quat(qs[:,ids['hips']])
                    forward = hip.apply([0,0,1])
                    yaw = np.arctan2(forward[:,0],forward[:,2])
                    actual = R.from_euler('y',-yaw[:,None]) * hip * actual
                if name == 'head':
                    extra = info['names'].index('CC_Base_NeckTwist02')
                    actual = R.from_quat(qs[:,extra]) * actual
                errors[name] = (actual.inv() * R.from_quat(reference)).magnitude().max()
            angle_error = max(errors.values())
            print(f'{look} {len(rows)} frames, 61 source max {source_error:.3g} rad, '
                  f'{len(errors)} retargeted max {angle_error:.3g} rad, '
                  f'max root component {root_error:.3g} m, max history delta {history_error:.3g}')
            assert history_error < 1e-4 and source_error < 1e-5
            assert root_error < 1e-5 and angle_error < 1e-5, errors


if __name__ == '__main__':
    main()
