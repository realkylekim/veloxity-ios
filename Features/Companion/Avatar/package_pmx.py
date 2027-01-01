"""Bake local PMX variants for Companion's Metal skinning and guide kernels."""
from pathlib import Path
from tempfile import TemporaryDirectory
import argparse
import hashlib
import json
import subprocess

import numpy as np
from PIL import Image
from package_yuna import vertex, delta, root
from expand_facial_targets import bake as facial_targets

from pmx import PMX
from secondary_pmx import Binding

data = root / "App" / "CompanionAssets"

# One authored release per look.
SOURCES = {
    'lumine': '女主角.pmx',
    'ribbon': '镜音萤 女主角带发饰.pmx'
}
AXES = np.array([1., 1., -1.], dtype='f4')


# Author optical depth in bind space. The mirrored UV islands in the
# two garments have different warp directions and areas (m² per UV²).
SHEER_FABRICS = {}


# Roughness, metallic fraction, grazing sheen, highlight strength.
FINISH = {
    "fabric": (.79, 0., .16, .08), "face": (.76, 0., .0, .018),
    "skin": (.67, 0., .015, .055), "metal": (.25, .91, .0, .66),
    "iris": (.16, 0., .0, .24), "hair": (.42, 0., .08, .29),
    "silk": (.41, .0, .31, .26), "leather": (.48, .03, .045, .31),
    "ornament": (.33, .32, .06, .42), "sclera": (.38, .0, .0, .06),
    "line": (.88, .0, .0, .0),
}
# Ramp softness, skin wrap, hair highlight gain, chroma retention.
DIRECTION = {
    'lumine': [.16,.5,.58,1.05], 'ribbon': [.16,.5,.58,1.05],
}


def finish(label, face, hair, skin, eye, metal):
    if label in ('眼白','白目'): return 'sclera'
    if label in ('睫','二重','眉','口舌','面1'): return 'line'
    if eye: return 'iris'
    if hair: return 'hair'
    if skin: return 'skin'
    if face: return 'face'
    if metal or '珠链' in label: return 'metal'
    if any(i in label.lower() for i in ('鞋','手套','腰带','heels','吊袜带')): return 'leather'
    if any(i in label.lower() for i in ('飘带','ribbon','花边','裙','丝','lace','sleve','dress','袖')): return 'silk'
    if any(i in label.lower() for i in ('装饰','颈饰','背饰','发饰','头饰','花','耳','指甲','ヘッドホン')): return 'ornament'
    return 'fabric'


def smooth_normals(v, parts, indices):
    """Weld shading at matching positions within one material only.
    Keep authored creases, thin cards, opposing faces and UV splits intact.
    """
    normals = v['n']
    normals /= np.maximum(1.e-8, np.linalg.norm(normals,axis=1,keepdims=True))
    for part in parts:
        slot = part['toon']['surface']
        if slot in ('metal', 'ornament', 'line', 'iris', 'sclera'):
            continue
        first = part['offset']
        local = indices[first:first+part['count']].reshape(-1,3)
        used, remap = np.unique(local.ravel(), return_inverse=True)
        tri = remap.reshape(-1,3)
        n = normals[used]
        _, groups = np.unique(v['p'][used].round(5), axis=0, return_inverse=True)
        groups = groups.ravel()
        joined = np.zeros_like(n)
        np.add.at(joined,groups,n)
        joined /= np.maximum(1.e-8,np.linalg.norm(joined,axis=1,keepdims=True))
        other = joined[groups]
        n = np.where((n*other).sum(1,keepdims=True)>.92, other, n)
        # Diffuse along the local surface. Reject sharp folds at 46 degrees.
        for _ in range(2 if slot in ('skin','hair','face') else 1):
            a,b = tri.ravel(), np.roll(tri,1,axis=1).ravel()
            w = np.clip(((n[a]*n[b]).sum(1)-.69)/.31,0,1)**2
            sums = n.copy()*3.
            np.add.at(sums,a,n[b]*w[:,None])
            np.add.at(sums,b,n[a]*w[:,None])
            n = sums / np.maximum(1.e-8, np.linalg.norm(sums,axis=1,keepdims=True))
        normals[used] = n


def _hair_edges(points, tri):
    # Split both sides of each long edge, including every UV duplicate.
    edges, mapping = np.unique(np.sort(np.stack((tri, np.roll(tri,-1,1)), -1), -1).reshape(-1,2),
                               axis=0, return_inverse=True)
    lengths = np.linalg.norm(points[edges[:,0]]-points[edges[:,1]], axis=1)
    keep = lengths >= .010
    slots = np.where(keep, np.cumsum(keep)-1, -1)
    return edges[keep], slots[mapping.reshape(-1,3)]


def _hair_weights(vertices, edges, result):
    # Combine duplicate bone and guide influences before choosing the strongest
    # slots. Guide 'at' is an arc coordinate conditional on its own influence.
    for ids, weights in (('bones','weight'),('guide','amount')):
        row = np.arange(len(edges))
        keys = vertices[ids][edges].reshape(len(edges),-1)
        values = vertices[weights][edges].reshape(len(edges),-1).astype(float)*.5
        total = values.sum(1)
        if ids == 'guide':
            at = vertices['at'][edges].reshape(len(edges),-1)
        unique = np.unique(keys)
        sums = np.zeros((len(edges),len(unique)))
        index = (row[:,None],np.searchsorted(unique,keys))
        np.add.at(sums,index,values)
        take = np.argsort(-sums,axis=1,kind='stable')[:,:result[ids].shape[1]]
        selected = sums[row[:,None],take]
        if ids == 'guide':
            offsets = np.zeros_like(sums)
            np.add.at(offsets,index,values*at)
            result['at'][:,:take.shape[1]] = offsets[row[:,None],take]/np.maximum(1.e-8,selected)
        result[ids][:,:take.shape[1]] = np.where(selected>0,unique[take],0)
        result[weights][:,:take.shape[1]] = selected*(total/np.maximum(1.e-8,selected.sum(1)))[:,None]


def _weld_hair_guides(v, first):
    # A new midpoint can land on an existing tip at a T junction. Use the
    # same bind-space tolerance as Binding, prioritising the original vertex.
    _, original, ids = np.unique(v['p'].astype(float).round(5), axis=0,
                                 return_index=True, return_inverse=True)
    source = original[ids.ravel()[first:]]
    for key in ('guide', 'amount', 'at'):
        v[key][first:] = v[key][source]


def _refresh_hair_guides(m, parts, v, packed):
    end = len(v)
    for part in parts:
        if part['toon']['layer'] != 6:
            continue
        raw = m.parts[int(part['name'].split('-')[0])][-1]
        edges, _ = _hair_edges(v['p'].astype(float), raw.reshape(-1,3))
        if len(edges):
            extra = np.zeros(len(edges),dtype=vertex)
            _hair_weights(v,edges,extra)
            for key in ('guide', 'amount', 'at'):
                packed[key][end:end+len(edges)] = extra[key]
            end += len(edges)
    if end != len(packed):
        raise ValueError('Unexpected hair topology, full bake required')
    _weld_hair_guides(packed, len(v))


def _split_hair(tri, slots, first):
    # Rotate a face until all split edges lead. The diagonal of a remaining
    # quad never crosses a UV boundary or a neighbouring lock.
    result = []
    for corners, mids in zip(tri.tolist(),slots.tolist()):
        mask = tuple(x >= 0 for x in mids)
        count = sum(mask)
        if not count:
            result.append(corners)
            continue
        i = mask.index(True) if count == 1 else (mask.index(False)+1)%3 if count == 2 else 0
        a,b,c = corners[i:]+corners[:i]
        x,y,z = [m+first for m in mids[i:]+mids[:i]]
        if count == 1:
            result.extend(((a,x,c),(x,b,c)))
        elif count == 2:
            result.extend(((a,x,y),(x,b,y),(a,y,c)))
        else:
            result.extend(((a,x,z),(x,b,y),(z,y,c),(x,y,z)))
    return np.asarray(result,dtype='<u4')


def _unit(v):
    return v / np.maximum(1.e-12, np.linalg.norm(v,axis=-1,keepdims=True))


def _hair_normals(p, n, tri):
    # Corner angle weighting avoids bias toward long, skinny guide triangles.
    # Respect artist-edited normals on backs of cards and at intentional folds.
    xyz = p[tri].astype(float)
    prev = _unit(np.roll(xyz,1,1)-xyz)
    nxt = _unit(np.roll(xyz,-1,1)-xyz)
    angle = np.arccos(np.clip((prev*nxt).sum(-1),-1,1))
    face = _unit(np.cross(nxt,prev))
    agreement = (face*n[tri]).sum(-1)
    area = angle*np.clip((agreement-.45)/.4,0,1)
    sums = np.zeros_like(n,dtype=float)
    np.add.at(sums,tri,face*area[...,None])
    # Join compatible normals across UVs, never merge position or UV indices.
    _, group = np.unique(p,axis=0,return_inverse=True)
    group = group.ravel()
    joined = np.zeros_like(sums)
    np.add.at(joined,group,sums)
    local = _unit(sums)
    weld = _unit(joined[group])
    normal = np.where(((weld*n).sum(1)>.93)[:,None],weld,local)
    return _unit(n+.65*normal)


def refine_hair(v, indices, parts):
    """One bounded cubic Hermite split of long hair edges in the PMX pack.
    Existing positions and chart coordinates stay fixed. The supported packs
    put all morphs on other surfaces; reject foreign shape data, never drop it.
    """
    blocks, added = [], []
    index_offset, base = 0, len(v)
    for part in parts:
        start = part['offset']
        block = indices[start:start+part['count']]
        if part['toon']['layer'] == 6:
            used, local = np.unique(block,return_inverse=True)
            tri = local.reshape(-1,3)
            original = v[used]
            if np.any(original['total']):
                raise ValueError('Hair contains morph targets; cannot refine without delta remapping')
            p = original['p'].astype(float)
            n = original['n'].astype(float)
            edges, slots = _hair_edges(p,tri)
            if len(edges):
                a,b = edges.T
                mid = np.zeros(len(a),dtype=vertex)
                _hair_weights(original,edges,mid)
                mid['uv'] = (original['uv'][a]+original['uv'][b])*.5
                mid['shade'] = (original['shade'][a]+original['shade'][b])*.5
                mid['n'] = _unit(n[a]+n[b])
                opposed = np.linalg.norm(mid['n'],axis=1)<.5
                mid['n'][opposed] = n[a[opposed]]
                # Suppress rounding at blades, very narrow tips and creases.
                d = p[b]-p[a]
                bend = ((d*n[b]).sum(1)[:,None]*n[b]-(d*n[a]).sum(1)[:,None]*n[a])*.125
                bend *= np.clip(((n[a]*n[b]).sum(1)-.53)/.38,0,1)[:,None]
                x,y,z = p[tri].transpose(1,0,2)
                area = np.linalg.norm(np.cross(y-x,z-x),axis=1)
                shortest = np.full(len(a),np.inf)
                rows,cols = np.where(slots>=0)
                np.minimum.at(shortest,slots[rows,cols],area[rows])
                cap = np.minimum(.0018,.14*shortest/np.linalg.norm(d,axis=1))
                # Weld displacement only when endpoints coincide on both sides.
                _,point = np.unique(p,axis=0,return_inverse=True)
                _,group = np.unique(np.sort(point.ravel()[edges],1),axis=0,return_inverse=True)
                group = group.ravel()
                shared = np.zeros_like(bend)
                np.add.at(shared,group,bend)
                bounds = np.full(len(a),np.inf)
                np.minimum.at(bounds,group,cap)
                bend = shared[group]/np.bincount(group)[group,None]
                mid['p'] = .5*(p[a]+p[b])+_unit(bend)*np.minimum(bounds[group],np.linalg.norm(bend,axis=1))[:,None]
                refined = _split_hair(tri,slots,len(used))
                normals = _hair_normals(np.vstack((original['p'],mid['p'])),np.vstack((n,mid['n'])),refined)
                v['n'][used], mid['n'] = normals[:len(used)], normals[len(used):]
                block = np.r_[used,np.arange(base,base+len(mid))][refined].ravel()
                base += len(mid)
                added.append(mid)
        part.update(offset=index_offset,count=len(block))
        blocks.append(block)
        index_offset += len(block)
    result = np.concatenate([v]+added)
    if added:
        _weld_hair_guides(result, len(v))
    return result, np.concatenate(blocks).astype('<u4')


def palette(m, v, pivots):
    """Collapse helper and twist joints to the nearest animated parent."""
    names, parents, rest = [], [], []
    indices, control = {}, {}
    by_name = {j[0]: i for i, j in enumerate(m.joints)}

    def add(name, parent, source, *aliases):
        index = len(names)
        indices[name] = index
        names.append('CC_Base_' + name)
        parents.append(indices[parent] if parent else -1)
        rest.append(pivots[by_name[source]])
        for key in (source, *aliases):
            control[key] = index

    add('Hip', None, '下半身', '腰', 'センター', 'グルーブ')
    add('Waist', 'Hip', '上半身')
    add('Spine01', 'Waist', '上半身2')
    add('Spine02', 'Spine01', '上半身2')
    add('NeckTwist01', 'Spine02', '首')
    add('NeckTwist02', 'NeckTwist01', '首')
    add('Head', 'NeckTwist02', '頭')
    for jp, side in [('左','L_'), ('右','R_')]:
        add(side+'Eye', 'Head', jp+'目')
        add(side+'Thigh', 'Hip', jp+'足', jp+'足D')
        add(side+'Calf', side+'Thigh', jp+'ひざ', jp+'ひざD')
        add(side+'Foot', side+'Calf', jp+'足首', jp+'足首D')
        add(side+'Clavicle', 'Spine02', jp+'肩', jp+'肩+')
        add(side+'Upperarm', side+'Clavicle', jp+'腕', jp+'腕+')
        add(side+'Forearm', side+'Upperarm', jp+'ひじ', jp+'ひじ+')
        add(side+'Hand', side+'Forearm', jp+'手首', jp+'手首+')
        for finger, key in zip('親人中薬小', ['Thumb','Index','Mid','Ring','Pinky']):
            parent = side+'Hand'
            for j, digit in enumerate('０１２' if key == 'Thumb' else '１２３', 1):
                source = jp+finger+'指'+digit
                if source in by_name:
                    name = side+key+str(j)
                    add(name, parent, source)
                    parent = name

    def resolve(i):
        seen = set()
        while i >= 0 and i not in seen:
            seen.add(i)
            name, _, parent, inherited = m.joints[i]
            if name in control:
                return control[name]
            i = parent
        return indices['Hip']

    remap = np.array([resolve(i) for i in range(len(m.joints))])
    if np.any((m.bones >= len(remap)) | (m.bones < -1)):
        raise ValueError('Invalid joint index')
    weights = np.where(m.bones < 0, 0, np.clip(m.weights, 0, 1))
    weights /= weights.sum(1, keepdims=True)
    v['bones'][:, :4] = remap[m.bones]
    v['weight'][:, :4] = weights

    guides = Binding(m, v, pivots, remap, weights).bake()
    return names, parents, np.array(rest), guides


def expressions(m, v, scale):
    """Retarget sparse PMX face poses to the runtime's left/right channels."""
    # Some vowel shapes include accessory or leg edits. Only facial surfaces
    # may follow a speech event. Include the original eyelash and mouth cards.
    mask = np.zeros(len(m.points), bool)
    for label, _, _, _, ix in m.parts:
        if label in ('面','面1','颜','脸','眉','二重','睫','目','白目','眼睛','眼白','口舌','高光'):
            mask[ix] = True

    names, ids, changes = [], [], []
    def store(name, indices, displacement):
        # Ignore exporter rounding below one micrometre, including opposite
        # eyelids touched by tiny numerical noise in unilateral winks.
        keep = mask[indices] & (np.max(np.abs(displacement), axis=1) > 1.e-6)
        if not np.any(keep):
            return
        d = np.zeros(np.count_nonzero(keep), dtype=delta)
        d['shape'] = len(names)
        d['change'] = displacement[keep] * 100
        names.append(name)
        ids.append(indices[keep])
        changes.append(d)

    def shape(key):
        src = m.shapes[key]
        return src['id'], src['xyz'] * AXES * scale

    eyes = {name: np.array(p)*AXES*scale for name,p,_,_ in m.joints if name in ('左目','右目')}
    span = np.linalg.norm(eyes['左目']-eyes['右目'])
    center = (eyes['左目'][0]+eyes['右目'][0])*.5
    if not .02 < span < .2:
        raise ValueError('Invalid eye separation')

    def smooth(x):
        t = np.clip(x, 0, 1)
        return t*t*(3-2*t)

    def left(ix):
        return smooth(.5 + (v['p'][ix,0]-center)/(.32*span))[:,None]

    def bilateral(name, ix, values):
        w = left(ix)
        store(name+'_L', ix, values*w)
        store(name+'_R', ix, values*(1-w))

    for name, key, gain in [('V_Open','あ',.94), ('V_Wide','い',.88), ('V_Tight','う',.80),
                            ('V_Lip_Open','え',.87), ('V_Tight_O','お',.95),
                            ('V_Affricate','い',.54), ('V_Dental_Lip','い',.32)]:
        ix, d = shape(key)
        store(name, ix, d*gain)

    # Keep the original relaxed bilateral blink. An intentional wink has a
    # slightly higher lid arc, stored as the residual over the same-side blink.
    if 'まばたき' in m.shapes:
        ix, d = shape('まばたき')
        bilateral('Eye_Blink', ix, d)
        for suffix, key, w in [('L','ウィンク',left(ix)), ('R','ウィンク右',1-left(ix))]:
            if key in m.shapes:
                j, wink = shape(key)
                correction = np.zeros((len(m.points),3),dtype='f4')
                correction[ix] = -w*d
                correction[j] += wink
                used = np.flatnonzero(correction.any(axis=1))
                store('Eye_Wink_'+suffix, used, correction[used])
    else:
        store('Eye_Blink_L', *shape('ウィンク'))
        store('Eye_Blink_R', *shape('ウィンク右'))

    for name, key, gain in [('Eye_Widen','びっくり',.7), ('Eye_Squint_Inner','じと目',.83),
                            ('Eye_Cheek_Raise','下眼上' if '下眼上' in m.shapes else 'Eye_Lowereyelid',.75),
                            ('Brow_Down','怒り',.66), ('Mouth_Corner_Pull','にやり',.86)]:
        if key in m.shapes:
            ix, d = shape(key)
            bilateral(name, ix, d*gain)
    ix, d = shape('上')
    outer = smooth((np.abs(v['p'][ix,0]-center)/span-.24)/.66)[:,None]
    bilateral('Brow_Raise_In', ix, d*(1-outer)*.86)
    bilateral('Brow_Raise_Outer', ix, d*outer*.86)
    if '口角下げ' in m.shapes:
        ix, d = shape('口角下げ')
        bilateral('Mouth_Corner_Depress', ix, d*.8)
    else:
        ix, d = shape('にやり')
        bilateral('Mouth_Corner_Depress', ix, d*[.08,-.67,.12])

    # Sculpt the absent cheek and closed-lip channels at bind time. A compact
    # spatial falloff acts equally on coincident vertices across split seams.
    ix, d = shape('にやり')
    lips = np.average(v['p'][ix],axis=0,weights=np.linalg.norm(d,axis=1))
    ix = np.flatnonzero(mask)
    x, y, z = ((v['p'][ix]-lips)/span).T
    skin = smooth((z+.4)/.3)
    pressure = smooth(1-((np.abs(x)-.69)/.56)**2-((y-.16)/.39)**2) * smooth((z+.95)/.5)
    store('Cheek_Puff', ix, span*pressure[:,None]*np.stack(
        [.069*np.sign(x), .012*np.ones_like(x), .048*np.ones_like(x)],axis=1))
    purse = smooth(1-(x/.45)**2-(y/.27)**2)*skin
    store('Mouth_Pucker', ix, span*purse[:,None]*np.stack(
        [-.38*x, -.18*y, .069*np.ones_like(x)],axis=1))

    ids = np.concatenate(ids)
    counts = np.bincount(ids, minlength=len(v))
    v['offset'] = np.cumsum(counts)-counts
    v['total'] = v['live'] = counts
    return names, np.concatenate(changes)[np.argsort(ids, kind='stable')]


def texture(m, tid, rgba, folder, temp, cache):
    if tid < 0:
        source = tuple(int(np.clip(c,0,1)*255) for c in rgba[:3])
    else:
        source = (m.path.parent/m.textures[tid]).resolve()
        if not source.is_relative_to(m.path.parent.resolve()):
            raise ValueError('Texture outside the model folder')
        if not source.exists():
            # Some PMX files reference textures by an alternate subdirectory.
            source, = m.path.parent.rglob(source.name)
    if source not in cache:
        if tid < 0:
            img = Image.new('RGB', (8,8), source)
        else:
            with Image.open(source) as original:
                img = original.convert('RGBA')
            limit = 2048 if len(m.parts) <= 25 or any(x in source.stem for x in ('面','发','qianfa','houfa')) else 1024
            img.thumbnail((limit,limit), Image.Resampling.LANCZOS)
            if min(img.size) < 4:
                img = img.resize(tuple(max(x,4) for x in img.size))
        temp_path = temp/'input.png'
        img.save(temp_path, compress_level=1)
        has_alpha = img.mode == 'RGBA' and img.getextrema()[3][0] != 255
        # Invalidate the cached RGB-only conversion for cutouts and veils.
        variant = b'preserve-alpha-v1' if has_alpha else b''
        file = hashlib.sha256(variant + temp_path.read_bytes()).hexdigest()[:24]+'.ktx'
        if not (folder/file).exists():
            subprocess.run(['xcrun','textureconverter','--disable_annotation','--compression_quality=Normal',
                            '--alpha_mode=Preserve' if has_alpha else '--alpha_mode=Ignore',
                            '--compression_format=ASTC4x4','--srgb_format','--gamma_in=sRGB','--gamma_out=sRGB',
                            '--output='+str(temp/file), str(temp_path)], check=True, stdout=subprocess.DEVNULL)
            (temp/file).replace(folder/file)
        cache[source] = file
    return cache[source]


def bind_performance(rig, profile):
    """Bind studio-authored metadata only to its original mesh revision."""
    if profile is None:
        return
    if (not isinstance(profile, dict) or profile.get('sourceSHA256') != rig['sourceSHA256']
            or type(profile.get('adultCharacter')) is not bool):
        raise ValueError("Performance profile must declare character status and match the PMX hash")
    regions = profile.get('tissue', {})
    available = {g.get('role') for g in rig['guides'] if g['kind'] == 0}
    if (not isinstance(regions, dict) or not set(regions) <= available
            or (regions and not profile['adultCharacter'])):
        raise ValueError("Incompatible tissue region")
    limits = dict(density=(0.65,1.4), elasticity=(0.7,1.6), dampingRatio=(0.5,1.1),
                  coverage=(0,1), support=(0,1), clearance=(0,0.012), friction=(0,0.9))
    for values in regions.values():
        if not isinstance(values, dict):
            raise ValueError("Expected a tissue parameter object")
        for key, value in values.items():
            if (key not in limits or type(value) not in (int,float)
                    or not limits[key][0] <= value <= limits[key][1]):
                raise ValueError(f"Invalid tissue parameter {key}")
    rig['adultCharacter'] = profile['adultCharacter']
    for guide in rig['guides']:
        if guide['kind'] == 0 and guide.get('role') in regions:
            guide['tissue'] = regions[guide['role']]


def convert(path, out, rig_only=False, profile=None):
    m = PMX(path)
    v = np.zeros(len(m.points), dtype=vertex)
    scale = 1.648 / np.ptp(m.points[:,1])
    origin = np.array([0, m.points[:,1].min(), 0])
    pivots = (np.array([x[1] for x in m.joints])-origin)*AXES*scale
    v['p'] = (m.points[:,:3] - origin)*AXES*scale
    v['n'] = m.points[:,3:6]*AXES
    v['uv'] = m.points[:,6:8]
    v['shade'] = np.clip(m.edge,0,2)
    names, parents, rest, guides = palette(m,v,pivots)
    if rig_only:
        # Retain existing texture, material, normal, morph and skinning data.
        manifest = json.loads((out/'Rig.json').read_text())
        packed = np.fromfile(out/'Vertex.bin', dtype=vertex)
        if (manifest['sourceSHA256'] != hashlib.sha256(path.read_bytes()).hexdigest()
                or manifest['names'] != names or manifest['parents'] != parents
                or manifest['vertices'] != len(packed)
                or (len(packed) != len(v) and manifest.get('hairRefinement') != 1)
                or any(not np.array_equal(packed[k][:len(v)], v[k]) for k in ('p','bones','weight'))):
            raise ValueError(f'{out.name}: existing pack differs from source, full bake required')
        for field in ('guide', 'at', 'amount'):
            packed[field][:len(v)] = v[field]
        if manifest.get('hairRefinement') == 1:
            _refresh_hair_guides(m,manifest['parts'],v,packed)
        # A guide-only refresh should retain existing authored values on the same mesh.
        if profile is None and manifest.get('adultCharacter') is True:
            previous = {g['role']: g['tissue'] for g in manifest['guides']
                        if g['kind'] == 0 and 'tissue' in g and 'role' in g}
            profile = dict(sourceSHA256=manifest['sourceSHA256'], adultCharacter=True, tissue=previous)
        manifest['guides'] = guides
        bind_performance(manifest, profile)
        payload = json.dumps(manifest, separators=(',',':'), ensure_ascii=False, allow_nan=False)
        with TemporaryDirectory(dir=out) as temp:
            binary, rig = Path(temp)/'Vertex.bin', Path(temp)/'Rig.json'
            packed.tofile(binary)
            rig.write_text(payload)
            binary.replace(out/binary.name)
            rig.replace(out/rig.name)
        print(out.name, len(guides), 'guides', flush=True)
        return
    morphs, changes = expressions(m,v,scale)
    parts, maps, cache, triangles = [], {}, {}, []
    folder = out/'Maps'
    folder.mkdir(parents=True,exist_ok=True)
    offset = 0
    with TemporaryDirectory() as temp:
        for index,(label,rgba,tid,flags,ix) in enumerate(m.parts):
            if not len(ix) or rgba[3] <= 0 or label in ('照れ','目星','表情'):
                continue
            name = str(index)+'-'+label
            file = texture(m,tid,rgba,folder,Path(temp),cache)
            maps[name] = dict(color=file)
            face = label in ('面','颜','脸','脖子','面1','眉','二重','睫','目','白目','眼睛','眼白','口舌','高光')
            hair = label in ('头发','发','辫','前髪','后髪')
            info = m.materials[index].copy()
            info['diffuse'] = rgba[:3] if tid >= 0 else [1., 1., 1.]
            if not info['shared'] and info['toon'] >= 0:
                maps[name]['ramp'] = texture(m, info['toon'], rgba, folder, Path(temp), cache)
            sphere = info['sphere']
            if sphere >= 0 and info['mode'] in (1, 2):
                source = Path(m.textures[sphere])
                if (m.path.parent/source).is_file() or len(list(m.path.parent.rglob(source.name))) == 1:
                    maps[name]['sphere'] = texture(m, sphere, rgba, folder, Path(temp), cache)
                else:
                    print('No sphere map:', path.name, source, flush=True)
            eye = label in ('眼睛','目','高光','白目','眼白')
            skin = label in ('肌','皮肤','脖子','体2','Skin','Arm','Leg','①臂')
            metal = any(t in label.lower() for t in ('神之眼','金属','金属饰','耳饰','首饰','珠宝','button','扣','metal','accs','吊坠'))
            if sphere >= 0 and 'metal' in m.textures[sphere].lower():
                metal = True
            info['region'] = 4 if eye else 3 if metal else 2 if skin else 1 if face else 0
            surface = finish(label, face, hair, skin, eye, metal)
            info['surface'] = surface
            info['brdf'] = FINISH[surface]
            info['layer'] = list(FINISH).index(surface)+1
            if (out.name, name) in SHEER_FABRICS:
                info['nylon'] = SHEER_FABRICS[out.name, name]
            parts.append(dict(name=name, kind=11 if face else 12 if hair else 10, toon=info,
                              offset=offset, count=len(ix), opacity=rgba[3]))
            triangles.append(ix.reshape(-1,3)[:,::-1])
            offset += len(ix)
    bind = np.tile(np.eye(4),(len(names),1,1))
    bind[:,3,:3] = rest
    indices = np.concatenate(triangles).ravel()
    smooth_normals(v,parts,indices)
    # Framing follows the original rig, independent of submillimetre curvature.
    crown = float(v['p'][indices,1].max())
    v, indices = refine_hair(v, indices, parts)
    assert len(names) <= 128 and len(guides) and len(changes)
    assert np.allclose(v['weight'].sum(1,dtype='f4'),1,atol=.001)
    assert all(np.isfinite(v[k]).all() for k in vertex.names) and np.isfinite(changes['change']).all()
    manifest = dict(version=3, hairRefinement=1, artDirection=DIRECTION[out.name], crown=crown, sourceSHA256=hashlib.sha256(path.read_bytes()).hexdigest(),
                    names=names, parents=parents, rest=rest.tolist(), bind=bind.reshape(-1,16).tolist(),
                    morphs=morphs, liveCount=len(morphs), guides=guides, parts=parts, vertices=len(v),
                    indices=len(indices), deltas=len(changes))
    bind_performance(manifest, profile)
    v.tofile(out/'Vertex.bin')
    changes.tofile(out/'Delta.bin')
    indices.astype('<u4').tofile(out/'Index.bin')
    (folder/'maps.json').write_text(json.dumps(maps,ensure_ascii=False))
    (out/'Rig.json').write_text(json.dumps(manifest,separators=(',',':'),ensure_ascii=False,allow_nan=False))
    # Bake against final topology, after strand refinement and morph packing.
    (out/'FaceTargets.bin').write_bytes(facial_targets(out))
    print(out.name,len(v),'vertices',len(indices)//3,'triangles',len(parts),'parts',len(guides),'guides',flush=True)


def copy_credits(source, out):
    # Preserve the supplied readmes, including the authors' preferred attribution.
    credits = []
    packs = [model for name in SOURCES.values() for model in source.rglob(name)]
    for readme in sorted(source.rglob('*.txt')):
        if any(readme.is_relative_to(model.parent) for model in packs):
            credits.append(readme.relative_to(source).parts[0]+'\n'+readme.read_text(encoding='utf-8-sig'))
    if credits:
        (out/'Credits.txt').write_text('\n\n'.join(credits), encoding='utf-8')


def main(argv=None):
    # Keep convert() available to geometry-only importers. The application
    # pack includes the maps whose flow depends on the latest guide bindings.
    from bake_npr import bake

    parser = argparse.ArgumentParser()
    parser.add_argument('--source',type=Path,default=Path.home()/'Downloads/Models')
    parser.add_argument('--out',type=Path,default=data/'Characters')
    parser.add_argument('--rig-only', action='store_true',
                        help='Refresh secondary weights in matching installed PMX packs')
    parser.add_argument('--art', type=Path, help='Root of optional per-look NPR paint overrides')
    parser.add_argument('--performance', type=Path,
                        help='Directory of optional per-look performance profiles named <look>.json')
    args = parser.parse_args(argv)
    converter = subprocess.check_output(['xcrun','--find','textureconverter'],text=True).strip()
    for key, filename in SOURCES.items():
        path, = args.source.rglob(filename)
        destination = args.out/key
        file = args.performance / (key+'.json') if args.performance else None
        profile = json.loads(file.read_text()) if file and file.is_file() else None
        convert(path,destination,args.rig_only,profile)
        bake(destination,args.art,converter,False)
    if not args.rig_only:
        copy_credits(args.source, args.out)


if __name__ == '__main__':
    main()
