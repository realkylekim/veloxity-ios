"""Bake Companion's stylized material textures from *installed* PMX packs.

package_pmx.py runs this automatically on full and rig-only exports. Run it
separately to update the maps without the original models. Requires Python 3,
NumPy, SciPy, Pillow and Xcode's textureconverter.

    python3 Features/Companion/Avatar/bake_npr.py
    python3 Features/Companion/Avatar/bake_npr.py --look ribbon --art ~/Art

Optional overrides are top-left, straight RGBA PNGs in <art>/<look>/,
named <PMX material number>-nprMask.png (or -nprFlow.png, -nprFace.png).
RGB values are data, not display colours. Alpha paints over the computed map.
These channels are sampled through linear ASTC4x4 UNORM with full mip chains.

nprMask: highlight, rim, ink. Hair blue reserves .88...1 for tapered grooves.
The packed mask's alpha stores remaining light after painted linework.
Supply <material>-nprLine.png on any layer to override this independently:
white paints an ink stroke, black erases one, transparent retains the bake.
nprFlow: normalized tangent-space X/Y remapped to 0...1, root-to-tip position.
nprFace: +head X/-head X key azimuth cutoffs divided by π, AO, fringe visibility.
Optional <material>-key-{R,L}-<degrees:03d>.png masks exported by Blender
use white for lit, black for shadowed, transparent for the authored contour.
Use --export-keys /tmp/Intro to create paintable masks without writing the
app bundle. Re-bake with --faces-only --art /tmp/Intro after painting.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt, gaussian_filter, map_coordinates, minimum_filter
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components, dijkstra

from package_yuna import vertex


def unit(a):
    return a / np.maximum(1.e-10, np.linalg.norm(a, axis=-1, keepdims=True))


def dot(a, b):
    return (a * b).sum(-1, keepdims=True)


def smooth(x, low, high):
    t = np.clip((x - low) / (high - low), 0, 1)
    return t * t * (3 - 2*t)


def raster(uv, tri, values, size):
    """Barycentric interpolation with repeat addressing and seam padding.

    Values are [triangle, corner, channel]. Where the artist reused UVs on
    multiple locks, average the fields before normalizing the flow direction.
    Fill the atlas gutters by nearest texel to avoid bleeding at smaller LODs.
    """
    field = np.zeros((size, size, values.shape[-1]))
    count = np.zeros((size, size))
    for points, corners in zip(uv[tri] * size - .5, values):
        (x0, y0), (x1, y1) = np.ceil(points.min(0)).astype(int), np.floor(points.max(0)).astype(int)
        a, b = points[1:] - points[0]
        det = a[0] * b[1] - a[1] * b[0]
        if x0 > x1 or y0 > y1 or abs(det) < 1.e-6:
            continue
        y, x = np.ogrid[y0:y1+1, x0:x1+1]
        dx, dy = x - points[0, 0], y - points[0, 1]
        t = (dx*b[1] - dy*b[0]) / det
        u = (dy*a[0] - dx*a[1]) / det
        j, i = np.where((t >= 0) & (u >= 0) & (t+u <= 1))
        x, y = (i+x0) % size, (j+y0) % size
        field[y, x] += (corners[0] + t[j,i,None] * (corners[1]-corners[0])
                        + u[j,i,None] * (corners[2]-corners[0]))
        count[y, x] += 1
    if not count.any():
        raise ValueError("No UV coverage")
    field /= np.maximum(count[..., None], 1.)
    holes = count == 0
    nearest = distance_transform_edt(holes, return_distances=False, return_indices=True)
    field[holes] = field[nearest[0][holes], nearest[1][holes]]
    return field, ~holes


def strand_field(v, tri, rig, size):
    """Weld UV splits and trace surface distance on each lock from its root.
    Where secondary-motion guides exist, blend in their measured arc and
    tangent. Fixed roots and unrigged scalp meshes still get a direction.
    """
    p = v['p'].astype(float)
    points, ids = np.unique(p.round(5), axis=0, return_inverse=True)
    welded = ids[tri]
    edges = np.stack((welded, np.roll(welded, 1, axis=1)), -1).reshape(-1,2)
    a, b = np.unique(np.sort(edges, axis=1), axis=0).T
    graph = csr_matrix((np.linalg.norm(points[a]-points[b],axis=1), (a,b)),
                       shape=(len(points),len(points)))
    num, islands = connected_components(graph, directed=False)
    head = rig['rest'][rig['names'].index('CC_Base_Head')]
    x, y, z = (points-head).T
    # Bias the highest roots toward the centre part, not the external tips
    # of an upward tuft. The ponytails are separate mesh components.
    cost = .44*np.hypot(x, z) - y
    roots = []
    for k in range(num):
        group = np.flatnonzero(islands == k)
        roots.extend(group[cost[group] <= cost[group].min()+.006])
    path = dijkstra(graph, indices=roots, directed=False, min_only=True)
    length = np.zeros(num)
    np.maximum.at(length, islands, path)
    along = path[ids] / np.maximum(length[islands[ids]], .01)

    # Guide weights in YunaRest are sparse; ignore non-hair attachments.
    guides = rig['guides']
    hair = np.array([g['role'] in ('tail','lock','fringe','hair') for g in guides])
    gi = v['guide']
    w = v['amount'].astype(float) * hair[gi]
    at = np.clip(v['at'].astype(float), 0, 1)
    fraction = np.minimum(1., w.sum(axis=1))
    w /= np.maximum(1.e-8, w.sum(axis=1,keepdims=True))
    segments = np.diff([g['points'] for g in guides], axis=1)
    guide_dir = unit((w[:,:,None] * unit(segments[gi,np.minimum(4,(5*at).astype(int))])).sum(axis=1))

    # Distance gradient on the tangent plane of each triangle. Smooth across
    # shared vertices in 3D first so UV seams do not split a highlight band.
    a,b,c = tri.T
    e1, e2 = p[b]-p[a], p[c]-p[a]
    normal = np.cross(e1,e2)
    gradient = unit(np.cross(normal, (along[c]-along[a])[:,None]*e1 - (along[b]-along[a])[:,None]*e2))
    flow = np.zeros_like(points)
    for corner in welded.T:
        np.add.at(flow, corner, gradient)
    world = unit(flow[ids])
    influence = (.78*fraction)[:,None]
    world = unit(world*(1-influence) + guide_dir*influence)
    along = along*(1-.68*fraction) + (at*w).sum(axis=1)*.68*fraction

    # Match tangentBasis() exactly, including mirrored islands.
    uv = v['uv'].astype(float)
    du,dv = uv[b]-uv[a], uv[c]-uv[a]
    sign = np.sign(du[:,0]*dv[:,1]-du[:,1]*dv[:,0])[:,None]
    pu = ((e1*dv[:,1,None]-e2*du[:,1,None])*sign)[:,None]
    pv = ((e2*du[:,0,None]-e1*dv[:,0,None])*sign)[:,None]
    n = unit(v['n'][tri].astype(float))
    t = unit(pu - n*dot(n,pu))
    bitangent = np.cross(n,t)
    bitangent *= np.where(dot(bitangent,pv) < 0, -1., 1.)
    tangent_flow = unit(np.concatenate((dot(world[tri], t), dot(world[tri], bitangent)), axis=-1))
    values = np.concatenate((tangent_flow, along[tri,None]), axis=-1)
    field, covered = raster(uv, tri, values, size)
    field = gaussian_filter(field, (1.6,1.6,0))
    field[dot(field[...,:2], field[...,:2])[...,0] < .01,:2] = [0.,1.]
    field[...,:2] = unit(field[...,:2])*.5+.5
    if np.ptp(field[...,2][covered]) < .55:
        raise ValueError("Insufficient strand length range")
    return field


# Drawn terminator contours in eye-centred head space. Each row gives the
# lateral boundary from chin to forehead at one key azimuth. The tight
# spacing around -0.28 keeps the nose shadow attached to the shaded cheek.
# Artists can replace any contour by painting a mask in Blender's UV editor.
_SWEEP_Y = [-1.05, -.72, -.48, -.35, -.28, -.22, -.10, .08, .32, .78, 1.55]
_SWEEP = {
    15:  [-.73,-.84,-.94,-.98,-.98,-.98,-.98,-.97,-.96,-.93,-.81],
    35:  [-.47,-.62,-.76,-.80,-.81,-.82,-.83,-.78,-.81,-.78,-.68],
    55:  [-.24,-.41,-.57,-.59,-.61,-.62,-.63,-.55,-.60,-.57,-.45],
    75:  [-.01,-.19,-.31,-.31,-.26,-.32,-.35,-.25,-.33,-.28,-.21],
    90:  [ .13,-.01,-.12,-.13,-.03,-.14,-.16,-.10,-.15,-.12,-.04],
    108: [ .27, .18, .12, .10, .06, .10, .13, .17, .11, .14, .17],
    130: [ .51, .45, .40, .38, .35, .39, .41, .47, .40, .42, .46],
    150: [ .78, .71, .69, .68, .66, .68, .70, .74, .69, .70, .74],
    170: [1.03, .99, .96, .94, .92, .95, .97, .97, .95, .96, .99],
}


def angular_cutoff(masks):
    """Solve for the zero crossing of successive signed distance fields.

    Masks must shrink as the key moves behind the face. End frames are
    implicitly all-white/all-black. Positive distance means illuminated.
    """
    initial = next(iter(masks.values()))
    result = np.zeros(initial.shape, dtype=float)
    prev = np.ones(initial.shape, dtype=bool)
    start = 0
    distance = None
    for angle, lit in [*sorted(masks.items()), (180, np.zeros_like(prev))]:
        if angle <= start or angle > 180 or lit.shape != initial.shape:
            raise ValueError("Invalid azimuth or mask dimensions")
        if (lit & ~prev).any():
            raise ValueError(f"Non-monotone face mask at {angle} degrees")
        current = None
        if lit.any() and not lit.all():
            current = distance_transform_edt(lit) - distance_transform_edt(~lit)
        changed = prev & ~lit
        if distance is None or current is None:
            # One endpoint has no contour within the atlas. Extrapolate
            # the missing distance using the local travel of the boundary.
            extent = .11 * len(prev)
            a = distance[changed] if distance is not None else extent
            b = -current[changed] if current is not None else extent
        else:
            a, b = distance[changed], -current[changed]
        result[changed] = (start + (angle-start)*a/(a+b))/180.
        start, prev, distance = angle, lit, current
    return gaussian_filter(result, 1.65)


def fringe_visibility(face, hair):
    """Visibility of the face from three points on a soft overhead key.

    Orthographic projection converts ray/triangle visibility into a 2D
    barycentric test. Cull using the projected triangle bounds, then reject
    hair behind each receiver. Store the result independently of cheek AO.
    """
    from scipy.spatial import cKDTree
    samples = face.reshape(-1, 3)
    visible = np.zeros(len(samples))
    for axis in ([-.32, .72, 1.], [0., .60, 1.], [.32, .72, 1.]):
        z = unit(np.array(axis))
        x = unit(np.cross([0., 1., 0.], z))
        basis = np.stack([x, np.cross(z, x), z], axis=1)
        rays = samples @ basis
        tris = hair @ basis
        tris = tris[tris[:,:,2].max(1) >= rays[:,2].min()]
        if len(tris) == 0:
            visible += 1
            continue
        tree = cKDTree(rays[:,:2])
        center = tris[:,:,:2].mean(1)
        radius = np.linalg.norm(tris[:,:,:2]-center[:,None,:], axis=2).max(1)
        blocked = np.zeros(len(samples), dtype=bool)
        # Bound transient memory for unusually large, low-poly hair cards.
        for offset in range(0, len(tris), 128):
            ns = slice(offset, offset+128)
            hits = tree.query_ball_point(center[ns],radius[ns])
            counts = np.array([len(i) for i in hits])
            if not counts.sum():
                continue
            index = np.concatenate([i for i in hits if len(i)])
            ids = np.repeat(np.arange(len(hits))+offset, counts)
            a,b,c = tris[ids].transpose(1,0,2)
            u,v = b-a,c-a
            d = rays[index]-a
            det = u[:,0]*v[:,1]-u[:,1]*v[:,0]
            det[abs(det)<1.e-12] = np.nan
            s = (d[:,0]*v[:,1]-d[:,1]*v[:,0])/det
            t = (u[:,0]*d[:,1]-u[:,1]*d[:,0])/det
            hit = (s>=0)&(t>=0)&(s+t<=1)&(s*u[:,2]+t*v[:,2]>d[:,2]+.0008)
            blocked[index[hit]] = True
        visible += ~blocked
    return gaussian_filter((visible/3).reshape(face.shape[:2]),2.1)


def face_field(v, tri, rig, size, *, hair=None, art=None, ident=None, look=None, export=None):
    eye = np.array([rig['rest'][rig['names'].index('CC_Base_'+s+'_Eye')] for s in ('L','R')])
    p = v['p'].astype(float) - eye.mean(0)
    width = np.quantile(abs(p[:,0]), .99)
    pos, covered = raster(v['uv'].astype(float),tri,p[tri]/width,size)
    x,y,z = np.moveaxis(gaussian_filter(pos,(1.4,1.4,0)), -1, 0)
    orbit = np.exp(-((abs(x)-abs(eye[0,0]-eye[1,0])/(2*width))/.27)**2 - ((y-.08)/.17)**2)
    chin = smooth(-y,.48,1.04)
    tip_y = np.clip(p[p[:,2].argmax(),1] / width, -.38, -.19)
    occlusion = (1-.12*orbit)*(1-.18*chin)
    # Calibrate each silhouette to the measured nose height and temple.
    y_local = y - (tip_y+.28)*np.exp(-((y-tip_y)/.29)**2)
    inset = {'lumine':-.012, 'ribbon':-.010}.get(look, 0.)

    def sweep(side, label):
        lateral = x*side - inset - .085*np.clip(.60-z,0.,1.)
        masks = {}
        for angle, curve in _SWEEP.items():
            lit = lateral >= np.interp(y_local,_SWEEP_Y,curve)
            file = art/f'{ident}-key-{label}-{angle:03d}.png' if art else None
            if file and file.is_file():
                with Image.open(file) as image:
                    brush = np.array(image.convert('RGBA').resize((size,size)))
                lit = np.where(brush[...,3]>=128,brush[...,0]>=128,lit)
            if export:
                # Leave existing artist edits intact across subsequent exports.
                export.mkdir(parents=True,exist_ok=True)
                output = export/f'{ident}-key-{label}-{angle:03d}.png'
                if not output.exists():
                    Image.fromarray(lit.astype('u1')*255).save(output)
            masks[angle] = lit
        return angular_cutoff(masks)

    plus, minus = sweep(1,'R'), sweep(-1,'L')
    if np.mean(abs(plus-minus)[covered]) < .12:
        raise ValueError("Face UVs do not separate both key directions")
    visibility = np.ones_like(plus) if hair is None else fringe_visibility(pos*width+eye.mean(0),hair)
    return np.stack((plus,minus,occlusion,visibility),-1)


def decode(converter, path, tmp, size):
    """Read the actual shipping ASTC texture. TextureConverter emits an
    uncompressed RGBA8 KTX. Read a matching mip where available.
    """
    out = tmp/'decoded.ktx'
    subprocess.run([converter, '--mode=decompress','--decompressor=ARM',
                    '--output='+str(out), path], check=True, stdout=subprocess.DEVNULL)
    with out.open('rb') as f:
        header = struct.unpack('<13I', f.read(64)[12:])
        if header[4] not in (0x8058,0x8C43):
            raise ValueError(f'Expected RGBA8 from {path}')
        f.seek(header[-1], 1)
        w,h = header[6:8]
        for i in range(header[-2]):
            length, = struct.unpack('<I',f.read(4))
            if max(w,h) <= size or i == header[-2]-1:
                image = Image.frombytes('RGBA',(w,h),f.read(length))
                return np.asarray(image.resize((size,size),Image.Resampling.BILINEAR))/255.
            f.seek(length, 1)
            w,h = max(1,w//2), max(1,h//2)
    raise ValueError(f"No mipmaps in {path}")


def lock_brush(flow):
    """Bake coherent strokes by integrating two scales along each actual lock.

    Integrate both directions, so a mirrored UV or a reversed root direction
    produces the same brushwork. A change in lock age or a sharp turn cuts
    the path short instead of smearing a stroke into a neighbouring chart.
    The texture is fixed in UV space; no phase or screen-space noise at runtime.
    """
    direction = unit(flow[..., :2]*2.-1.)[..., ::-1].astype('f4')
    age = flow[..., 2].astype('f4')
    seed = np.random.default_rng(731).standard_normal(age.shape, dtype='f4')
    body = gaussian_filter(seed, 2.6, mode='wrap')
    fine = gaussian_filter(seed, .95, mode='wrap') - body
    broad = body - gaussian_filter(body, 5., mode='wrap')
    yx = np.indices(age.shape, dtype='f4')
    narrow, wide = fine.copy(), broad.copy()
    for side in (-1, 1):
        position = yx.copy()
        tangent = np.moveaxis(direction, -1, 0)
        previous = age
        trust = np.ones_like(age)
        # Preserve the length of fine, tapered hair strokes at portrait resolution.
        steps = 32 if len(flow) > 512 else 20
        for step in range(1, steps+1):
            position += tangent * (side*1.35)
            def sample(channel):
                return map_coordinates(channel, position, order=1, mode='grid-wrap')
            here = sample(age)
            next_tangent = np.stack([sample(channel) for channel in np.moveaxis(direction,-1,0)])
            trust *= smooth((next_tangent*tangent).sum(0), .52, .93)
            trust *= 1.-smooth(abs(here-previous), .045, .16)
            weight = trust * (1.-(step/float(steps+1))**2)**2
            narrow += weight*sample(fine)
            wide += weight*sample(broad)
            tangent, previous = next_tangent, here

    # Thin accents split wider painted facets. Thresholding the filtered
    # extrema makes the strokes narrow to a point as the response subsides.
    narrow /= max(1.e-6, narrow.std())
    wide /= max(1.e-6, wide.std())
    pressure = smooth(wide, -.80, 1.26)
    streak = smooth(narrow + .61*wide, -.37, 1.41)
    taper = smooth(age, .012, .18)*(1.-smooth(age, .78, .995))
    groove = smooth(-narrow-.46*wide, .91, 2.00)*taper
    gain = .30 + .70*(.46*pressure+.54*streak)
    return gain, groove


def material_mask(paint, layer, aux):
    """Respect the artist's light streaks and dark linework. Build three
    independent response masks rather than flattening the original colour.
    """
    luma = paint[...,:3] @ np.array([.2126,.7152,.0722])
    alpha = paint[...,3]
    texels = luma[alpha>.4]
    if not len(texels):
        raise ValueError('Empty paint coverage')
    lo, hi = np.percentile(texels, [5,95])
    albedo = smooth(luma, lo-.09, hi+.03)
    contrast = luma-gaussian_filter(luma, 2.3)
    ink = smooth(-contrast,.022,.14)
    streak = smooth(contrast,.012,.08)
    coverage = smooth(alpha,.12,.76)
    highlight = (.66+.26*albedo+.19*streak)*(1-.77*ink)
    rim = (.87+.13*albedo)*(1-.62*ink)
    outline = .79+.21*ink
    if layer == 6:
        length = aux[...,2]
        highlight *= (.62+.53*smooth(length,.01,.24))*(1-.37*smooth(length,.74,1.))
        rim *= .81+.19*smooth(length,.02,.26)
        gain, groove = lock_brush(aux)
        highlight = np.minimum(1.,highlight)*np.maximum(gain, .89*streak)
        quiet = .72+.16*(1.-albedo)
        outline = quiet + (1.-quiet)*np.maximum(groove, ink)
    elif layer == 2:
        highlight *= .73*aux[...,2]
        rim *= .52+.42*np.abs(aux[...,0]-aux[...,1])
        outline = .47+.4*ink
    elif layer in (10,11):
        highlight *= .15
        rim *= .13
    return np.clip(np.stack((highlight,rim,outline),-1)*coverage[...,None],0,1)


def line_size(source, layer):
    if layer not in (1, 4, 7, 8, 9):
        return None
    with source.open('rb') as stream:
        width, height = struct.unpack_from('<II', stream.read(64), 36)
    # A quarter-resolution stroke atlas keeps the full 512 px for the
    # shared costume sheets without inflating the many small trim maps.
    return 512 if max(width, height) >= 2048 else 256 if max(width, height) >= 1024 else 128


def painted_lines(paint):
    """Prefer the darker lip of a painted seam, never both sides of a step.

    Contrast against the immediate surround locates the lip. Require it
    to survive a second, wider footprint to reject compression speckles.
    Exclude a gutter around cutouts before mip filtering.
    """
    value = paint[..., :3] @ np.array([.2126, .7152, .0722])
    alpha = paint[..., 3]
    source = gaussian_filter(value, .42, mode='wrap')
    lip = gaussian_filter(source, 1.05, mode='wrap') - source
    relief = gaussian_filter(source, 2.35, mode='wrap') - source
    pressure = smooth(relief, .032, .20)
    line = smooth(lip, .016, .115) * (.27 + .73*pressure)
    interior = smooth(minimum_filter(alpha, size=7, mode='wrap'), .65, .98)
    return .95 * line * interior


def pack_lines(mask, line, override=None):
    """Keep the previous gloss, rim and ink fields at their original bandwidth."""
    if line is None and not (override and override.is_file()):
        return mask
    if line is None:
        line = np.zeros(mask.shape[:2])
    if mask.shape[:2] != line.shape:
        mask = np.stack([np.asarray(Image.fromarray(channel.astype('f4')).resize(
                         line.shape[::-1], Image.Resampling.BILINEAR))
                         for channel in np.moveaxis(mask,-1,0)], axis=-1)
    if override and override.is_file():
        with Image.open(override) as im:
            brush = np.asarray(im.convert('RGBA').resize(line.shape[::-1])) / 255.
        line = line*(1.-brush[...,3]) + brush[...,0]*brush[...,3]
    return np.dstack((mask, 1.-line))


def encode(converter, output, tmp, rgb, overlay, *, quality="Normal"):
    if overlay and overlay.is_file():
        with Image.open(overlay) as im:
            painted = np.asarray(im.convert('RGBA').resize(rgb.shape[:2]))/255.
        rgb = rgb.copy()
        rgb[...,:3] = rgb[...,:3]*(1-painted[...,3:]) + painted[...,:3]*painted[...,3:]
    if not np.isfinite(rgb).all():
        raise ValueError('Non-finite data in baked map')
    pixels = np.clip(rgb*255+.5,0,255).astype(np.uint8)
    name = 'npr-'+hashlib.sha256(pixels.tobytes()).hexdigest()[:24]+'.ktx'
    ktx = tmp/name
    if not (output/name).is_file() and not ktx.exists():
        path = tmp/'input.png'
        Image.fromarray(pixels).save(path,compress_level=1)
        subprocess.run([converter,'--disable_annotation','--compression_format=ASTC4x4',
                        '--alpha_mode=Preserve' if pixels.shape[-1] == 4 else '--alpha_mode=Ignore',
                        '--channel_weighting=Linear','--compression_quality='+quality,
                        '--mipmap_filter=Box','--output='+str(ktx),path],
                       check=True, stdout=subprocess.DEVNULL)
        # Decode before publishing. Catch gamma conversion, channel swaps and
        # incorrect orientation even when the KTX header itself is valid.
        sampled = decode(converter,ktx,tmp,len(pixels))
        if np.mean(abs(sampled[...,:pixels.shape[-1]] - pixels/255.)) > .025:
            raise ValueError(f"Excessive ASTC error for {name}")
        if pixels.shape[-1] == 4:
            painted = pixels[...,3] < 230
            if painted.any() and np.mean(abs(sampled[...,3][painted]-pixels[...,3][painted]/255.)) > .09:
                raise ValueError(f"Lost painted line data for {name}")
    check(ktx if ktx.exists() else output/name, len(pixels))
    return name


def check(file, side=None):
    with file.open('rb') as f:
        magic,endian,_,_,_,fmt,_,w,h,d,layers,faces,mips,metadata = struct.unpack('<12s13I',f.read(64))
        if (magic != b'\xabKTX 11\xbb\r\n\x1a\n' or endian != 0x04030201 or fmt != 0x93B0
                or not 4 <= w == h <= 1024 or (side and w != side)
                or d or layers or faces != 1 or mips != w.bit_length()):
            raise ValueError(f'Invalid linear ASTC4x4 KTX or mip count: {file}')
        f.seek(metadata, 1)
        for mip in range(mips):
            length, = struct.unpack('<I',f.read(4))
            if length != ((w+3)//4)**2*16 or len(f.read(length)) != length:
                raise ValueError(f'Invalid mip {mip}: {file}')
            w = max(w//2,1)


def bake(folder, art, converter, validate, *, faces_only=False, export=None):
    rig = json.loads((folder/'Rig.json').read_bytes())
    directory = folder/'Maps'
    manifest = directory/'maps.json'
    maps = json.loads(manifest.read_bytes())
    vertices = np.fromfile(folder/'Vertex.bin', dtype=vertex)
    indices = np.fromfile(folder/'Index.bin', dtype='<u4')
    if export:
        faces_only = True
    if (rig['version'] != 3 or len(vertices) != rig['vertices'] or len(indices) != rig['indices']
            or indices.max() >= len(vertices)):
        raise ValueError(f"Invalid PMX pack: {folder}")
    done = set()
    with TemporaryDirectory(dir=directory) as working:
        tmp = Path(working)
        cache = {}
        lines = {}
        for part in rig['parts']:
            name = part['name']
            ident = name.split('-')[0]
            layer = part['toon']['layer']
            if folder.name == 'ribbon' and ident == '11':
                layer = 5
            if faces_only and layer != 2:
                continue
            info = maps[name]
            source = directory/info['color']
            line_side = line_size(source, layer)
            size = 1024 if layer == 6 else 256 if layer == 2 else 128
            aux = {6:'nprFlow', 2:'nprFace'}.get(layer)
            keys = ([aux] if aux else []) + ['nprMask']
            if faces_only:
                keys = [aux]
            if not validate:
                appearance = None
                if aux:
                    ix = indices[part['offset']:part['offset']+part['count']]
                    used, remap = np.unique(ix,return_inverse=True)
                    args = (vertices[used], remap.reshape(-1,3), rig, size)
                    if layer == 6:
                        appearance = strand_field(*args)
                    else:
                        hair = [indices[t['offset']:t['offset']+t['count']] for t in rig['parts']
                                if t['toon']['layer']==6]
                        cards = vertices['p'][np.concatenate(hair).reshape(-1,3)] if hair else None
                        appearance = face_field(*args, hair=cards, look=folder.name, ident=ident,
                                                art=art/folder.name if art else None,
                                                export=export/folder.name if export else None)
                        if export:
                            continue
                tag = (source,size)
                if tag not in cache:
                    cache[tag] = decode(converter,source,tmp,size)
                mask = material_mask(cache[tag],layer,appearance)
                if line_side and source not in lines:
                    lines[source] = painted_lines(decode(converter,source,tmp,line_side))
                line_override = art/folder.name/f"{ident}-nprLine.png" if art else None
                mask = pack_lines(mask, lines.get(source) if line_side else None, line_override)
                for key in keys:
                    overlay = art/folder.name/f"{ident}-{key}.png" if art else None
                    rgb = mask if key == 'nprMask' else appearance
                    quality = 'Production' if layer in (2, 6) else 'Normal'
                    info[key] = encode(converter,directory,tmp,rgb,overlay,quality=quality)
                if layer == 2:
                    info['nprFaceAngular'] = info['nprFace']
            for key in keys:
                file = info[key]
                if validate:
                    check(directory/file,line_side or size)
                done.add(file)
        if export:
            print(f'{folder.name}: templates in {export/folder.name}',flush=True)
            return
        if not validate:
            # Install the manifest last so an interrupted bake leaves a
            # complete previous generation, including any custom overrides.
            for file in done:
                if (tmp/file).exists():
                    (tmp/file).replace(directory/file)
            result = tmp/'maps.json'
            result.write_text(json.dumps(maps,ensure_ascii=False))
            result.replace(manifest)
    size_kib = sum((directory/file).stat().st_size for file in done)/1024
    print(f"{folder.name}: {len(maps)} materials, {len(done)} unique maps, {size_kib:.1f} KiB",flush=True)


if __name__ == '__main__':
    from package_pmx import SOURCES, data

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,default=data/'Characters')
    parser.add_argument('--art',type=Path)
    parser.add_argument('--look',choices=list(SOURCES))
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--check',action='store_true',help='Validate existing KTX files without writing')
    modes.add_argument('--export-keys',type=Path,help='Export editable angular templates, no bundle changes')
    parser.add_argument('--faces-only', action='store_true')
    options = parser.parse_args()
    converter = None if options.check or options.export_keys else subprocess.check_output(
        ['xcrun','--find','textureconverter'],text=True).strip()
    for look in ([options.look] if options.look else SOURCES):
        bake(options.out/look, options.art, converter, options.check, faces_only=options.faces_only,
             export=options.export_keys)

