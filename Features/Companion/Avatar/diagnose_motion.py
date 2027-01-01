"""Analyze a Companion -companion-joints capture without loading the rig or models.

python3 diagnose_motion.py /path/to/Actions-lumine --joint L_Hand --csv hand.csv
Only numpy is needed. Derivatives respect each observed interval. Positions and
rotations are in the parent bind frame except for the separate world rows.
"""
import argparse
import csv
import json
from pathlib import Path

import numpy as np


def product(a, b):
    x, w = a[..., :3], a[..., 3:]
    y, v = b[..., :3], b[..., 3:]
    return np.concatenate((x*v + y*w + np.cross(x, y), w*v-(x*y).sum(-1, keepdims=True)), -1)


def rotate(q, point):
    v = q[..., :3]
    return point + 2*np.cross(v, np.cross(v, point) + q[..., 3:]*point)


def norm(v):
    return np.linalg.norm(v, axis=-1)


def delta(a, b):
    """Shortest rotation vector in the parent coordinate system, b to a."""
    d = product(a, b * np.array([-1., -1., -1., 1.]))
    d[d[..., 3] < 0] *= -1
    s = norm(d[..., :3])
    return d[..., :3] * (2*np.arctan2(s, d[..., 3])/np.maximum(s, 1.e-12))[..., None]


def samples(directory):
    info = json.loads((directory/'joints.json').read_text())
    n, k, h = (len(info[key]) for key in ('names', 'layers', 'header'))
    data = np.memmap(directory/'joints.f32', mode='r', dtype='<f4').reshape(-1, h+7*k*n)
    header = dict(zip(info['header'], data[:, :h].T.astype(float)))
    if (info['format'] != 1 or np.any(np.diff(header['frame']) != 1)
            or np.any(header['dt'][1:] <= 0)
            or not np.allclose(header['time'], np.cumsum(header['dt']), rtol=1.e-6, atol=1.e-6)):
        raise ValueError("Unsupported trace, skipped frames or invalid time step")
    if not np.isfinite(data).all():
        raise ValueError("Non-finite trace data")
    return info, header, data[:, h:].reshape(-1, k, n, 7)


def stage(raw, info, i):
    q, t = raw[:, i, :, :4].astype(float), raw[:, i, :, 4:].astype(float)
    lengths = norm(q)
    if np.abs(lengths-1).max() > 0.002:
        raise ValueError('Invalid rotation')
    q /= lengths[..., None]
    if i == -1:
        for j, p in enumerate(info['parents']):
            if p < 0:
                continue
            t[:, j] = rotate(q[:, p], t[:, j]) + t[:, p]
            q[:, j] = product(q[:, p], q[:, j])
    return q, rotate(q, np.asarray(info['rest'])) + t


def derivatives(q, pos, dt):
    # Sampled displacement velocities live halfway between display samples.
    # The first k rows of the kth derivative are not defined.
    interval = dt[1:, None, None]
    w = delta(q[1:], q[:-1]) / interval
    v = np.diff(pos, axis=0) / interval
    interval = (interval[1:] + interval[:-1])*0.5
    a = np.diff(w, axis=0) / interval
    linear = np.diff(v, axis=0) / interval
    interval = (interval[1:] + interval[:-1])*0.5
    j = np.diff(a, axis=0) / interval
    lj = np.diff(linear, axis=0) / interval
    return [np.pad(d, ((len(pos)-len(d),0),(0,0),(0,0)), constant_values=np.nan)
            for d in (v, w, linear, a, lj, j)]


def analyze(directory, out=None, joint=None):
    info, h, raw = samples(directory)
    if len(raw) < 4:
        raise ValueError("At least four frames are required")
    names = [s.removeprefix("CC_Base_") for s in info['names']]
    columns = ['frame', 'time', 'layer', 'joint', 'changes', 'error_m', 'error_rad',
               'px','py','pz','qx','qy','qz','qw'] + [tag+axis for tag in
               ['v_', 'omega_', 'a_', 'alpha_', 'jerk_', 'angular_jerk_'] for axis in 'xyz']
    if out:
        out.writerow(columns)
    ids = [names.index(joint)] if joint else range(len(names))
    changes = np.zeros((len(raw), len(names)), dtype=np.uint32)
    old_q = old_p = None
    metrics = {}
    for k, name in enumerate(info['layers']+['world']):
        world = name == 'world'
        q, p = stage(raw, info, -1 if world else k)
        if old_q is None or world:
            err = angle = np.zeros_like(changes, dtype=float)
        else:
            err, angle = norm(p-old_p), norm(delta(q,old_q))
            changes[(err > 1.e-6) | (angle > 1.e-5)] |= 1 << k
        old_q, old_p = q, p
        v,w,a,b,j,u = derivatives(q,p,h['dt'])
        speeds = norm(w)[1:]
        idx = np.unravel_index(speeds.argmax(), speeds.shape)
        # A large jerk during a deliberate action is not proof of a twitch.
        # Also count adjacent opposite velocities above numerical noise.
        opposing = (w[2:]*w[1:-1]).sum(-1) < -0.5*speeds[1:]*speeds[:-1]
        flips = opposing & (np.minimum(speeds[1:],speeds[:-1]) > 0.5)
        alternating = np.argwhere(flips[1:] & flips[:-1])
        metrics[name] = dict(consecutive_reversals=int(len(alternating)),
            first_events=[dict(frame=int(t)+3, joint=names[i]) for t,i in alternating[:20]],
            max_rad_s=float(speeds[idx]), peak_frame=int(idx[0])+1,
            peak_joint=names[idx[1]], reversals=int(flips.sum()),
            angular_jerk_p99=float(np.nanpercentile(norm(u),99)),
            max_displacement_mm=float(norm(np.diff(p, axis=0)).max()*1000),
            max_jerk_m_s3=float(np.nanmax(norm(j))))
        if out:
            for t in range(len(raw)):
                for i in ids:
                    writers = ['base']+[s for n,s in enumerate(info['layers']) if changes[t,i] & (1<<n)]
                    out.writerow([t,h['time'][t],name,names[i],'+'.join(writers),err[t,i],angle[t,i],
                                  *p[t,i], *q[t,i],*v[t,i],*w[t,i],*a[t,i],*b[t,i],*j[t,i],*u[t,i]])
    return dict(isolation=info['isolation'], frames=len(raw), stages=metrics,
                network={name:float(max(values)) for name,values in list(h.items())[3:]})


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--joint')
    parser.add_argument('--csv',type=Path)
    options = parser.parse_args()
    if options.csv:
        with options.csv.open('w', newline='') as f:
            result = analyze(options.directory, csv.writer(f), options.joint)
    else:
        result = analyze(options.directory)
    print(json.dumps(result, indent=2, allow_nan=False))
