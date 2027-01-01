"""Convert the local CC5 export to the Yuna Metal ABI. Original FBX stays outside the app."""
import json, hashlib, argparse
import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components
from PIL import Image
from yuna_fbx import FBX, source, root, meters, skeleton, skin, triangles

# Struct offsets shared with YunaRest and YunaDelta in NativeCharacter.metal.txt.
vertex=np.dtype([('p','<f4',3),('n','<f4',3),('uv','<f4',2),('bones','u1',6),
                 ('total','<u2'),('weight','<f2',6),('offset','<u4'),('guide','<u2',4),
                 ('amount','<f2',4),('at','<f2',4),('shade','<f2'),('live','<u2')])
delta=np.dtype([('change','<f2',3),('shape','<u2')])
assert vertex.itemsize==84 and delta.itemsize==8
data=root/'SourceAssets/Yuna/ArchivedRuntime'
modes={'Std_Eyelash':4,'Std_Tongue':5,'MainScalp_Transparency':6}
def kind(name):
    if name in modes:return modes[name]
    for prefix,k in [('Std_Skin',1),('Std_Nails',1),('Std_Cornea',3),('Std_Eye_Occlusion',8),
                     ('Std_Eye_',7),('Std_Tear',9),('Lash',4),('AC_Brows',4),('Std_',5)]:
        if name.startswith(prefix):return k
    return 2

def hair_guides(v,cp,ix,mat,mesh,names,guides):
    # Follow actual connected islands. Across each card, average the centerline
    # in root-to-tip UV rows. CC5's static scalp is never detached from skinning.
    e=cp[ix[:,[0,1,2,0]]]
    r=e[:,:-1].ravel()
    graph=csr_matrix((np.ones(len(r)),(r,e[:,1:].ravel())),shape=(len(v),len(v)))
    _,labels=connected_components(graph,directed=False)
    slot=np.zeros(len(v),dtype=int)
    slot[cp[ix.ravel()]]=np.repeat(mat,3)
    lookup={}
    for i,name in [(0,'MainHair_Transparency'),(3,'Bangs_Transparency')]:
        file=mesh[name]['Weight Map Path']
        lookup[i]=np.asarray(Image.open(source.parent/file).convert('L'),dtype=float)/255
    for c in range(labels.max()+1):
        idx=np.flatnonzero(labels==c)
        mi=slot[idx[0]]
        if mi not in lookup or len(idx)<6:continue
        uv=v['uv'][idx]
        pos=v['p'][idx]
        u=uv[:,1]
        if np.ptp(u)<.001:continue
        s=(u-u.min())/np.ptp(u)
        if np.corrcoef(pos[:,1],s)[0,1]>.3:s=1-s
        mask=lookup[mi]
        x,y=(np.clip(uv,0,1)*(np.array(mask.shape[::-1])-1)).astype(int).T
        mobile=mask[y,x]
        bins=np.linspace(0,1,6)
        kernel=np.exp(-((bins[:,None]-s)/.092)**2)
        kernel/=kernel.sum(1,keepdims=True)
        points=kernel@pos
        length=np.linalg.norm(np.diff(points,axis=0),axis=1).sum()
        if length<.015:continue
        weights=np.minimum(1.,kernel@mobile*2.55)*np.sqrt(bins)
        weights*=min(1.,length/.26)
        v['guide'][idx,2]=len(guides)
        v['amount'][idx,2]=1.
        v['at'][idx,2]=s
        guides.append(dict(kind=1,bone=names.index('CC_Base_Head'),points=points.tolist(),mobility=weights.tolist()))

def live(label):
    return label.startswith(('V_','Eye_','Brow_','Mouth_Corner','Mouth_Dimple','Mouth_Stretch','Nose_Wrinkle','Mouth_Lips_Press','Mouth_UpperLip_Raise','Mouth_LowerLip_Depress','Jaw_'))

def shape_table(f,g,channels,v,base):
    # Compressed sparse rows in control point order. Put conversational channels
    # first so the skin kernel need not scan dormant calibration/corrective shapes.
    shapes=f.links(f.links(g,'Deformer','BlendShape')[0],'Deformer','BlendShapeChannel')
    ids=[];changes=[];frequent=np.zeros(len(v),np.uint32)
    for x in sorted(shapes,key=lambda x:not live(x.label)):
        shape=f.links(x,'Geometry')[0]
        idx=shape.data('Indexes')
        if idx is None or len(idx)==0:continue
        dp=shape.data('Vertices').reshape(-1,3)
        if len(idx)!=len(dp) or np.any(idx<0) or np.any(idx>=len(v)):raise ValueError(shape.label)
        val=np.empty(len(idx),dtype=delta)
        val['change']=dp[:,[0,2,1]]*[1,1,-1]
        val['shape']=channels[x.label]
        if live(x.label):frequent[idx]+=1
        ids.append(idx);changes.append(val)
    if not ids:return np.zeros(0,dtype=delta)
    ids=np.concatenate(ids);changes=np.concatenate(changes)
    count=np.bincount(ids,minlength=len(v))
    v['offset']=base+np.cumsum(count)-count
    v['total']=count;v['live']=frequent
    return changes[np.argsort(ids,kind='stable')]

def convert(out):
    f=FBX(source)
    cc=json.load(open(source.with_suffix('.json'),encoding='utf-8-sig'))[source.stem]['Object'][source.stem]
    names,parents,bind=skeleton(f)
    shapes=sorted({x.label for x in f.bytype('Deformer','BlendShapeChannel')},key=lambda k:(not live(k),k))
    channels={n:i for i,n in enumerate(shapes)}
    guides=[]
    vertices=[];indices=[];morphs=[];parts=[]
    def add(name,tri):
        parts.append(dict(name=name,kind=kind(name),offset=sum(x.size for x in indices),count=tri.size))
        indices.append(tri.reshape(-1).astype('<u4'))
    for g in f.bytype('Geometry','Mesh'):
        cp,ix,face=triangles(g)
        mat=g.get('LayerElementMaterial').data('Materials')
        mat=mat[face] if len(mat)>1 else np.full(len(face),mat[0])
        uv=g.get('LayerElementUV')
        uid=uv.data('UVIndex')
        coords=uv.data('UV').reshape(-1,2)[uid].copy()
        coords[:,1]=1-coords[:,1]
        labels=[m.label for m in f.links(f.links(g,'Model',parent=True)[0],'Material')]
        if not set(labels)<=set(cc['Meshes'][g.label]['Materials']):raise ValueError('Material mismatch')
        pos=meters(g.data('Vertices'))
        v=np.zeros(len(pos),dtype=vertex)
        v['p']=pos
        v['n'][cp]=meters(g.get('LayerElementNormal').data('Normals'))*100
        v['uv'][cp]=coords
        v['bones'],w=skin(f,g,names)
        v['weight']=w
        v['shade']=1
        c=g.get('LayerElementColor')
        if c:v['shade'][cp]=c.data('Colors').reshape(-1,4)[c.data('ColorIndex'),0]
        if g.label=='CC_Base_Body':
            # The current head-and-shoulders export ends below the clavicles.
            # Clip at packaging time, never at the neck in the fragment shader.
            keep = pos[cp[ix], 1].min(axis=1) >= 1.268
            ix, mat = ix[keep], mat[keep]
        if g.label=='Hair':
            hair_guides(v,cp,ix,mat,cc['Physics']['Soft Physics']['Meshes']['Hair']['Materials'],names,guides)
        corners=ix.reshape(-1)
        key=(cp[corners].astype('i8')<<32)|uid[corners]
        _,first,remap=np.unique(key,return_index=True,return_inverse=True)
        unique=corners[first]
        # Compact the morph stream to control points referenced by these
        # triangles. UV splits still share a single range of morph deltas.
        changes=shape_table(f,g,channels,v,0)
        if len(changes):
            used=np.zeros(len(v),dtype=bool)
            used[cp[unique]]=True
            changes=changes[np.repeat(used,v['total'])]
            count=np.where(used,v['total'],0).astype(np.uint32)
            v['offset']=sum(map(len,morphs))+np.cumsum(count)-count
        morphs.append(changes)
        mesh=v[cp[unique]].copy()
        mesh['uv']=coords[unique]
        tris=remap.reshape(-1,3)+sum(len(x) for x in vertices)
        vertices.append(mesh)
        for slot,name in enumerate(labels):
            triangles_for_material=tris[mat==slot]
            if triangles_for_material.size:add(name,triangles_for_material)
    vs,ds,idx=map(np.concatenate,[vertices,morphs,indices])
    assert len(shapes)<1024 and idx.max()<len(vs) and vs['guide'].max()<len(guides)
    assert all(np.isfinite(vs[k]).all() for k in vertex.names)
    assert (abs(vs['weight'].astype('f').sum(1)-1)<.002).all()
    assert (vs['offset']+vs['total']<=len(ds)).all()
    assert np.max(vs['bones'])<len(names) and np.isfinite(ds['change']).all()
    assert (np.linalg.norm(vs['n'],axis=1)>.85).all()
    manifest=dict(version=4,framing='shoulders',crown=float(vs['p'][idx,1].max()),sourceSHA256=hashlib.sha256(source.read_bytes()).hexdigest(),names=names,parents=parents,
        rest=bind[:,:3,3].tolist(),bind=bind.transpose(0,2,1).reshape(-1,16).tolist(),morphs=shapes,
        liveCount=sum(map(live,shapes)),guides=guides,parts=parts,vertices=len(vs),indices=len(idx),deltas=len(ds))
    out.mkdir(exist_ok=True,parents=True)
    for label,array in [('Vertex',vs),('Delta',ds),('Index',idx)]:
        array.tofile(out/('Yuna'+label+'.bin'))
    (out/'Yuna.json').write_text(json.dumps(manifest,separators=(',',':'),allow_nan=False))
    print('Yuna',len(names),'bones,',len(vs),'vertices,',len(idx)//3,'triangles,',len(ds),'offsets,',len(shapes),'channels,',len(parts),'materials')
    print('Guide counts',np.bincount([g['kind'] for g in guides]),'active',np.bincount([g['kind'] for g in guides if max(g['mobility'])>0]))
    print('Area-weighted hair mobility',np.mean([g['mobility'] for g in guides if g['kind']==1],axis=0))

if __name__=='__main__':
    args=argparse.ArgumentParser()
    args.add_argument('--out',type=type(data),default=data)
    convert(args.parse_args().out)
