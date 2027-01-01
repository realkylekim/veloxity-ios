"""Map PMX controls to the six-sample solver and the four-slot Metal vertex ABI."""
from collections import defaultdict

import numpy as np


# Solver family, tip mobility and root falloff. The dynamic solver supplies
# inertia and damping. These masks describe how the mesh is attached at rest.
PROFILES = {
    'bust':    (0, .55, 1.1),
    'fringe':  (1, .73, 1.35),
    'lock':    (1, .83, 1.22),
    'hair':    (1, .67, 1.45),
    'tail':    (1, .97, 1.12),
    'earring': (2, .84, 1.05),
    'ribbon':  (2, .91, 1.22),
    'ear':     (2, .62, 1.55),
    'skirt':   (2, .64, 1.55),
}


def role_for(name):
    label = name.lower()
    if label.startswith(('スカート_', '裙子_', 'skirts_', '裙前', '裙後')):
        return 'skirt'
    if 'tail' in label or label.startswith(('左发_', '右发_')):
        return 'tail'
    if label.startswith('fhair'):
        return 'fringe'
    if label.startswith('+hairs') and label.endswith('e01'):
        return 'earring'
    if any(s in label for s in ('hair', '侧发_', '髪')):
        return 'lock'
    if 'リボン' in label and '胸' not in label:
        return None  # The two stiff loops are fitted from the actual mesh.
    if '親' not in label and any(s in label for s in (
            '带_', '袖_', '流苏_', '配饰', 'bow_', 'amiceb', '胸リボン')):
        return 'ribbon'
    return None


def paths(joints):
    """Enumerate complete root-to-leaf paths, retaining a fork's shared stem."""
    roles = [role_for(j[0]) for j in joints]
    children = defaultdict(list)
    roots = []
    for i, (_, _, parent, _) in enumerate(joints):
        if roles[i]:
            if parent >= 0 and roles[parent] == roles[i]:
                children[parent].append(i)
            else:
                roots.append(i)
    stack = [[i] for i in roots]
    while stack:
        chain = stack.pop()
        links = children[chain[-1]]
        if links:
            stack.extend(chain + [i] for i in links)
        else:
            yield roles[chain[0]], chain


def project(points, line):
    """Continuous nearest point along a polyline, in normalized arc length."""
    edges = np.diff(line, axis=0)
    lengths = np.linalg.norm(edges, axis=1)
    distances = np.r_[0., lengths.cumsum()]
    delta = points[:, None, :] - line[:-1]
    u = np.clip((delta * edges).sum(2) / np.maximum(lengths**2, 1e-10), 0, 1)
    nearest = ((delta - u[..., None] * edges)**2).sum(2).argmin(1)
    return (distances[:-1] + u * lengths)[np.arange(len(points)), nearest] / distances[-1]


def centerline(p, t):
    """Average across each section, including both faces of a ribbon."""
    bins = np.linspace(0, 1, 6)
    kernel = np.exp(-((bins[:, None] - t) / .14)**2)
    return (kernel / kernel.sum(1, keepdims=True)) @ p


def smooth(t):
    t = np.clip(t, 0, 1)
    return t*t*(3-2*t)


class Binding:
    def __init__(self, mesh, vertices, pivots, remap, weights):
        self.mesh, self.v, self.pivots = mesh, vertices, pivots
        self.pos = vertices['p'].astype(float)
        self.remap = remap
        self.joint = {j[0]: i for i, j in enumerate(mesh.joints)}
        self.weights = weights
        self.guides = []
        self.ids = np.zeros((len(vertices), 4), 'u2')
        self.amount = np.zeros((len(vertices), 4))
        self.arc = np.zeros((len(vertices), 4))

    def bind(self, role, joint, line, idx, strength, arc=None):
        # Merge repeated PMX slots before insertion. Bake with full precision
        # and convert to half only after all layers have been assigned.
        active = strength > 1e-5
        if not active.any():
            return
        idx = idx[active]
        dist = np.r_[0, np.linalg.norm(np.diff(line, axis=0), axis=1).cumsum()]
        if dist[-1] < .012:
            return
        samples = np.linspace(0, 1, 6)
        points = np.stack([np.interp(samples * dist[-1], dist, axis) for axis in line.T], axis=1)
        kind, mobility, power = PROFILES[role]
        slots = np.argmin(self.amount[idx], axis=1)
        if np.any(self.amount[idx, slots] > 0):
            raise ValueError(f'More than four guides on a {role} vertex')
        self.arc[idx, slots] = project(self.pos[idx], points) if arc is None else arc[active]
        self.amount[idx, slots] = strength[active]
        self.ids[idx, slots] = len(self.guides)
        self.guides.append(dict(role=role, kind=kind, bone=int(self.remap[joint]),
                                points=points.tolist(), mobility=(mobility * samples**power).tolist()))

    def authored(self):
        # Reserve the shared stem for the longest path. Branch chains also
        # simulate it, so a fork never gets a second rigid pin midway down.
        bones = self.mesh.bones
        owner = np.full(len(self.mesh.joints) + 1, -1)
        chains = sorted(paths(self.mesh.joints), key=lambda item: -len(item[1]))
        for i, (_, chain) in enumerate(chains):
            for j in chain:
                if owner[j] == -1:
                    owner[j] = i
        assignments = owner[bones]
        for i, (role, chain) in enumerate(chains):
            values = np.where(assignments == i, self.weights, 0).sum(1)
            idx = np.flatnonzero(values > 0)
            if not len(idx):
                continue
            line = self.pivots[chain]
            # Some PMX controls stop at the final weighted joint. Extend
            # through the free end rather than translating the tip as a block.
            last = chain[-1]
            attached = idx[np.any((bones[idx] == last) & (self.weights[idx] > .05), 1)]
            if len(attached):
                delta = self.pos[attached] - line[-1]
                if len(chain) == 1:
                    far = np.linalg.norm(delta, axis=1)
                    extension = delta[far >= np.quantile(far, .85)].mean(0)
                else:
                    axis = line[-1] - line[-2]
                    axis /= max(1e-6, np.linalg.norm(axis))
                    extension = axis * max(0., np.quantile(delta @ axis, .98))
                if np.linalg.norm(extension) > .012:
                    line = np.vstack([line, line[-1] + extension])
            self.bind(role, chain[0], line, idx, values[idx])

    def loose_hair(self, idx, front):
        # Head-only fringe and nape geometry shares a mesh with the rigid
        # scalp. Fit overlapping strips from temple to temple, in eye space.
        head = self.joint['頭']
        eye = self.pivots[self.joint['左目']]
        scale = eye[0] / .036
        x, y, z = ((self.pos[idx] - [0, eye[1], 0]) / scale).T
        top, bottom = (.103, -.025) if front else (.039, -.115)
        depth = smooth((z-.069)/.034) if front else smooth((.013-z)/.044)
        mask = depth * smooth((.102-abs(x))/.032) * smooth((y-bottom+.04)/.04)
        mask *= smooth((top-y)/.037)
        mask *= 1-self.amount[idx].sum(1)
        mask[(self.amount[idx] > 0).sum(1) > 2] = 0
        # Two adjacent strips form a partition of unity, including across
        # UV seams. Sparse authored side locks retain their own influences.
        centers = np.linspace(-.08, .08, 5)
        for center in centers:
            w = mask * np.clip(1 - np.abs(np.clip(x, -.08, .08) - center)/.04, 0, 1)
            use = w > 1e-5
            if use.sum() < 5:
                continue
            p = self.pos[idx[use]]
            tip = max(bottom, np.quantile(y[use], .025))
            t = np.clip((top-y[use]) / max(.01, top-tip), 0, 1)
            line = centerline(p, t)
            line[:, 1] = eye[1] + scale * np.linspace(top, tip, 6)
            self.bind('fringe' if front else 'hair', head, line, idx[use], w[use], t)

    def accessories(self):
        head = self.joint['頭']
        for label, _, _, _, ix in self.mesh.parts:
            if label in ('发', '头发', '前髪', '后髪'):
                idx = np.unique(ix)
                if label != '后髪':
                    self.loose_hair(idx, True)
                if label != '前髪':
                    self.loose_hair(idx, False)
            elif label == '服':
                # A pair of small ornaments can be embedded in the outfit.
                idx = np.unique(ix)
                idx = idx[np.any((self.mesh.bones[idx] == head) & (self.weights[idx] > .99), 1)]
                for sign in (-1, 1):
                    side = idx[self.pos[idx, 0] * sign > 0]
                    if len(side):
                        p = self.pos[side]
                        t = (p[:, 1].max()-p[:, 1]) / np.ptp(p[:, 1])
                        self.bind('earring', head, centerline(p, t), side, np.ones(len(side)), t)
            elif label == 'ヘッドホン' and 'リボン親' in self.joint:
                # Ribbon reuses this label on the eyes. Select only the bow
                # controls and leave both the knot and the headset fixed.
                controls = [i for name, i in self.joint.items()
                            if 'リボン' in name and '胸' not in name]
                idx = np.unique(ix)
                idx = idx[np.any(np.isin(self.mesh.bones[idx], controls) & (self.weights[idx] > 0), 1)]
                for sign in (-1, 1):
                    side = idx[self.pos[idx, 0] * sign > .008]
                    if len(side):
                        p = self.pos[side]
                        u = sign*p[:, 0] + .65*p[:, 1]
                        t = (u-u.min()) / np.ptp(u)
                        self.bind('ear', head, centerline(p, t), side, smooth(t/.26), t)

    def torso(self):
        # The PMX chest joints already identify the layers of the fitted
        # garment. Use one continuous envelope through those layers, including
        # attached trim, with a smooth left/right blend across the sternum.
        sides = ('右', '左')
        if not all(s+'胸上2' in self.joint for s in sides):
            return
        controls = [self.joint[s+'胸上2'] for s in sides]
        authored = (np.isin(self.mesh.bones, controls) * self.weights).sum(1)
        layers = [ix for label, _, _, _, ix in self.mesh.parts
                  if np.any(authored[ix] > 0) or label in ('Yellow', '裙子')]
        if not layers:
            return
        idx = np.unique(np.concatenate(layers))
        x, y, z = self.pos[idx].T
        lines = []
        for s in sides:
            a, b, c, d = (self.pivots[self.joint[s+k]] for k in ('胸上','胸下','胸上2','胸先'))
            lines.append(np.array([(a+b)/2, (c+d)/2]))
        _, cy, cz = np.mean(lines, axis=(0, 1))
        envelope = smooth((.115-abs(x))/.055) * smooth((.107-abs(y-cy))/.063)
        envelope *= smooth((z-cz+.033)/.055)
        free = 1-self.amount[idx].sum(1)
        gain = envelope * (.69 + .26 * smooth(authored[idx]/.5)) * free
        left = smooth((x+.036)/.072)
        for line, weight in zip(lines, (1-left, left)):
            self.bind('bust', self.joint['上半身2'], line, idx, gain * weight)

    def weld(self):
        # PMX duplicates positions at UV and material boundaries. A cut in
        # the atlas must not open a crack when two adjacent panels move.
        _, group = np.unique(self.pos.round(5), return_inverse=True, axis=0)
        order = np.argsort(group, kind='stable')
        a, b = order[:-1], order[1:]
        same = group[a] == group[b]
        a, b = a[same], b[same]
        mismatch = ((self.ids[a] != self.ids[b]).any(1)
                    | (np.abs(self.arc[a]-self.arc[b]) > 1e-5).any(1)
                    | (np.abs(self.amount[a]-self.amount[b]) > 1e-5).any(1))
        affected = np.unique(group[a[mismatch]])
        # Reconcile only conflicting duplicates. Preserve individually
        # weighted layers everywhere else, even where close in space.
        sorted_group = group[order]
        for key in affected:
            start, stop = np.searchsorted(sorted_group, [key, key+1])
            idx = order[start:stop]
            ids, gain, arc = self.ids[idx], self.amount[idx], self.arc[idx]
            self.ids[idx] = self.amount[idx] = self.arc[idx] = 0
            if np.any(gain.sum(1) == 0):
                continue  # A stationary scalp seam stays fixed to the head.
            values = []
            for guide in np.unique(ids[gain > 0]):
                weights = gain * (ids == guide)
                values.append((weights.sum()/len(idx), guide, (arc*weights).sum()/weights.sum()))
            for slot, (amount, guide, at) in enumerate(sorted(values, reverse=True)[:4]):
                self.ids[idx, slot] = guide
                self.amount[idx, slot] = amount
                self.arc[idx, slot] = at

    def bake(self):
        self.authored()
        self.accessories()
        self.torso()
        self.weld()
        if not (np.isfinite(self.amount).all() and np.isfinite(self.arc).all()
                and np.all(self.amount.sum(1) <= 1.00001) and len(self.guides) < 65536):
            raise ValueError('Invalid PMX secondary weights')
        self.v['guide'] = self.ids
        self.v['at'] = np.clip(self.arc, 0, 1)
        self.v['amount'] = self.amount
        return self.guides
