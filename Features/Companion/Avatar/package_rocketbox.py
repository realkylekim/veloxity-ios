"""Pack a pinned, MIT-licensed Rocketbox derivative for the native Metal renderer.

Asset input is a GLB from github.com/memoriesrohit/avatar-studio. Use the original
casual outfit; do not import duplicated outfit layers or web code.
"""
from pathlib import Path
import io,json,struct,sys
import numpy as np
from PIL import Image

source,asset_dir=map(Path,sys.argv[1:])
data=source.read_bytes()
size=struct.unpack_from('<I',data,12)[0]
assert data[:4]==b'glTF'
j=json.loads(data[20:20+size]);binary=memoryview(data)[28+size:]
nodes=j['nodes'];parent={k:i for i,n in enumerate(nodes) for k in n.get('children',[])}
components={5126:'<f4',5125:'<u4',5123:'<u2',5122:'<i2',5121:'u1',5120:'i1'}
arity={'SCALAR':1,'VEC2':2,'VEC3':3,'VEC4':4,'MAT4':16}
def read(i):
 a=j['accessors'][i];t=np.dtype(components[a['componentType']]);k=arity[a['type']]
 def off(x):return j['bufferViews'][x['bufferView']].get('byteOffset',0)+x.get('byteOffset',0)
 if 'bufferView' in a:
  stride=j['bufferViews'][a['bufferView']].get('byteStride',k*t.itemsize)
  r=np.ndarray((a['count'],k),t,binary,off(a),(stride,t.itemsize)).copy()
 else:r=np.zeros((a['count'],k),t)
 if 'sparse' in a:
  sp=a['sparse'];ix=sp['indices'];vv=sp['values']
  idx=np.frombuffer(binary,components[ix['componentType']],sp['count'],off(ix))
  r[idx]=np.frombuffer(binary,t,sp['count']*k,off(vv)).reshape(-1,k)
 return r

def local(pos,q,scale):
 x,y,z,w=q
 m=np.array([[1-2*y*y-2*z*z,2*x*y-2*z*w,2*x*z+2*y*w,0],
 [2*x*y+2*z*w,1-2*x*x-2*z*z,2*y*z-2*x*w,0],
 [2*x*z-2*y*w,2*y*z+2*x*w,1-2*x*x-2*y*y,0],[0,0,0,1]],np.float32)
 m[:3,:3]*=np.array(scale);m[:3,3]=pos;return m

def transforms(clip=None,at=0.0):
 current={}
 if clip:
  a=next(a for a in j['animations'] if a['name']==clip)
  for channel in a['channels']:
   node=channel['target']['node']; path=channel['target']['path']
   if path not in ('translation','rotation','scale'):continue
   sam=a['samplers'][channel['sampler']]
   t=read(sam['input']).reshape(-1); v=read(sam['output'])
   k=max(0,min(np.searchsorted(t,at)-1,len(t)-1));n=min(k+1,len(t)-1)
   w=float(np.clip((at-t[k])/max(.00001,float(t[n]-t[k])),0,1)); v0,v1=v[k],v[n]
   if path=='rotation' and np.dot(v0,v1)<0:v1=-v1
   ans=v0*(1-w)+v1*w
   if path=='rotation':ans/=max(.00001,np.linalg.norm(ans))
   current.setdefault(node,{})[path]=ans
 from functools import lru_cache
 @lru_cache(None)
 def world(i):
  n=nodes[i]; p=parent.get(i);a=current.get(i,{})
  m=np.array(n['matrix'],np.float32).reshape(4,4).T if 'matrix' in n and not a else local(
      a.get('translation',n.get('translation',[0,0,0])),a.get('rotation',n.get('rotation',[0,0,0,1])),a.get('scale',n.get('scale',[1,1,1])))
  return world(p)@m if p is not None else m
 return np.stack([world(i) for i in range(len(nodes))])

poses=[('Idle',.24),('Talk',.69),('Think',.82),('Laugh',.92),('Confident',.86)]
world=[transforms(p,t) for p,t in poses]
bind=transforms()
for v in world:
 root=next(i for i,n in enumerate(nodes) if n['name'].lower().endswith('hips'))
 diff=v[root,:3,3]-world[0][root,:3,3]
 v[:,:3,3]-=diff
texture_keys=set()
def texture(idx,out):
 t=j['textures'][idx];image=t.get('extensions',{}).get('EXT_texture_webp',{}).get('source',t.get('source'))
 v=j['bufferViews'][j['images'][image]['bufferView']]
 a=v.get('byteOffset',0);png=Image.open(io.BytesIO(binary[a:a+v['byteLength']]))
 png.thumbnail((1536,1536),Image.Resampling.LANCZOS)
 png.save(asset_dir/out,optimize=False);texture_keys.add(out)
payload=bytearray();parts=[];done=set()
def put(a):
 while len(payload)%16:payload.append(0)
 i=len(payload);payload.extend(np.ascontiguousarray(a).tobytes());return [i,len(payload)-i]
for ni,n in enumerate(nodes):
 if n.get('name') not in {'Body','Hair','Outfit_formal','Skin_formal','Shoes'}:continue
 mesh=j['meshes'][n['mesh']]
 for q in mesh['primitives']:
  a=q['attributes'];p=read(a['POSITION']).astype(np.float32);normal=read(a['NORMAL']).astype(np.float32)
  uv=read(a['TEXCOORD_0']).astype(np.float32)
  idx=read(q['indices']).astype('<u4').reshape(-1)
  material_index=q['material'];m=j['materials'][material_index]
  old=m.get('name','');kind='hair' if m.get('alphaMode')=='BLEND' else 'skin' if n['name'] in {'Body','Skin_formal'} else 'cloth'
  mat=f'Rocket_{material_index}_{kind}'
  if mat not in done:
   desc=m.get('pbrMetallicRoughness',{})
   for short,meta in [('color',desc.get('baseColorTexture')),('normal',m.get('normalTexture')),('rough',desc.get('metallicRoughnessTexture'))]:
    if meta:texture(meta['index'],f'{mat}_{short}.png')
   done.add(mat)
  sk=j['skins'][n['skin']]
  jnt=read(a['JOINTS_0']).astype(np.int32);wgt=read(a['WEIGHTS_0']).astype(np.float32)
  wgt/=wgt.sum(1,keepdims=True).clip(.00001)
  ib=read(sk['inverseBindMatrices']).astype(np.float32).reshape(-1,4,4).transpose(0,2,1)
  ho=np.column_stack((p,np.ones(len(p),np.float32)))
  results=[]
  for stage in world:
   transforms_for_joint=stage[sk['joints']] @ ib
   x=(transforms_for_joint[jnt]*wgt[:,:,None,None]).sum(1)
   results.append((np.einsum('nij,nj->ni',x,ho)[:,:3],np.einsum('nij,nj->ni',x[:,:3,:3],normal),x))
  base,nbase,basis=results[0];nbase/=np.linalg.norm(nbase,axis=1,keepdims=True).clip(.00001)
  names=[];morph=[]
  for anim,res in zip(('GestureWarm','GestureConcern','GestureAmused','GestureCurious'),results[1:]):
   pd,nd,_=res
   u=np.linalg.norm(pd-base,axis=1,keepdims=True); pd=base+(pd-base)*np.minimum(1,.43/u.clip(.00001))
   morph.append(np.column_stack((pd-base,nd-nbase)).astype('<f2'));names.append(anim)
  for name,tar in zip((mesh.get('extras') or {}).get('targetNames',[]),q.get('targets',[])):
   if 'POSITION' not in tar:continue
   dp=np.einsum('nij,nj->ni',basis[:,:3,:3],read(tar['POSITION']))
   dn=np.einsum('nij,nj->ni',basis[:,:3,:3],read(tar['NORMAL'])) if 'NORMAL' in tar else np.zeros_like(dp)
   morph.append(np.column_stack((dp,dn)).astype('<f2'));names.append(name)
  group='head' if n['name'] in {'Body','Hair'} else 'body'
  parts.append(dict(material=mat,group=group,name=n['name'],pivot=base.mean(0).tolist(),vertexCount=len(base),indexCount=len(idx),
  vertex=put(np.column_stack((base,nbase,uv)).astype('<f4')),index=put(idx),targets=names,delta=put(np.stack(morph))))
  print(n['name'],mat,len(base),len(names),'bounds',base.min(0).tolist(),base.max(0).tolist())
assert len(parts)>=4 and any('mouthClose' in p['targets'] and 'eyeBlinkLeft' in p['targets'] for p in parts)
meta=json.dumps(parts,separators=(',',':')).encode()
with (asset_dir/'NativeAvatar.bin').open('wb') as f:f.write(b'CNR1'+struct.pack('<I',len(meta))+meta+payload)
print('packed',len(parts),'submeshes,',len(payload),'geometry bytes',len(texture_keys),'textures')
