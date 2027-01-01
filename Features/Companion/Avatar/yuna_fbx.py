"""CC5 FBX 7.2 binary archive reader. Keep control points and clusters linked by FBX object ID."""
from pathlib import Path
import struct, zlib, mmap
from collections import defaultdict, Counter
import numpy as np

root=Path(__file__).resolve().parents[1]
source=root/'SourceAssets/Yuna/Yuna-HD-Long-Side-Bangs.fbx'

class Node:
    def __init__(self,name,props,children):
        self.name,self.p,self.children=name,props,children
    def get(self,n):
        return next((c for c in self.children if c.name==n),None)
    def data(self,n,default=None):
        c=self.get(n)
        return c.p[0] if c is not None and c.p else default
    @property
    def label(self):
        return self.p[1].split('\0')[0]
    def props(self):
        return {n.p[0]:n.p[4:] for n in self.get('Properties70').children} if self.get('Properties70') else {}

class FBX:
    def __init__(self,path):
        with open(path,'rb') as fd,mmap.mmap(fd.fileno(),0,access=mmap.ACCESS_READ) as stream:
            if stream.read(23)!=b'Kaydara FBX Binary  \0\x1a\0' or struct.unpack('<I',stream.read(4))[0]!=7200:
                raise ValueError('Expected CC5 FBX 7200 binary')
            def prop():
                code=stream.read(1).decode('ascii')
                if code in 'YCFDLI':
                    fmt='<'+{'Y':'h','C':'?','F':'f','D':'d','L':'q','I':'i'}[code]
                    return struct.unpack(fmt,stream.read(struct.calcsize(fmt)))[0]
                if code in 'SR':
                    size=struct.unpack('<I',stream.read(4))[0]
                    if code=='R':
                        stream.seek(size,1)
                        return None
                    return stream.read(size).decode('utf-8','replace')
                count,compression,length=struct.unpack('<III',stream.read(12))
                buf=stream.read(length)
                dtype={'f':'<f4','d':'<f8','l':'<i8','i':'<i4','b':'u1','c':'i1'}[code]
                return np.frombuffer(zlib.decompress(buf) if compression else buf,dtype,count)
            def parse():
                end,num,size,n=struct.unpack('<IIIB',stream.read(13))
                if end==0:return
                if end>len(stream):raise ValueError('Bad record')
                name=stream.read(n).decode('utf8')
                start=stream.tell()
                props=[prop() for _ in range(num)]
                if stream.tell()!=start+size: raise ValueError(name)
                children=[]
                while stream.tell()<end:
                    item=parse()
                    if item is None:break
                    children.append(item)
                if stream.tell()!=end: raise ValueError(name)
                return Node(name,props,children)
            self.top={}
            while (node:=parse()) is not None:self.top[node.name]=node
        self.objs={n.p[0]:n for n in self.top['Objects'].children}
        self.down=defaultdict(list)
        self.up=defaultdict(list)
        for link in self.top['Connections'].children:
            if link.p[0]=='OO':
                a,b=link.p[1:3]
                if a in self.objs:self.down[b].append(self.objs[a])
                if b in self.objs:self.up[a].append(self.objs[b])
    def bytype(self,name,kind=None):
        return [x for x in self.objs.values() if x.name==name and (kind is None or x.p[2]==kind)]
    def links(self,node,name=None,kind=None,parent=False):
        return [x for x in (self.up if parent else self.down)[node.p[0]] if (name is None or x.name==name) and (kind is None or x.p[2]==kind)]

def meters(a):
    return np.asarray(a).reshape(-1,3)[:,[0,2,1]]*[.01,.01,-.01]

def triangles(g):
    corners=g.data('PolygonVertexIndex')
    last=np.flatnonzero(corners<0)
    start=np.r_[0,last[:-1]+1]
    width=last-start+1
    if width.min()<3 or width.max()>5: raise ValueError('Unsupported face topology')
    face=np.repeat(np.arange(len(width)),width-2)
    offset=np.arange(len(face))-np.repeat(np.cumsum(width-2)-(width-2),width-2)
    ix=np.column_stack([start[face],start[face]+offset+1,start[face]+offset+2])
    cp=np.where(corners<0,~corners,corners)
    return cp,ix,face

def skeleton(f):
    axes=f.top['GlobalSettings'].props()
    if [axes[k][0] for k in ('UpAxis','UpAxisSign','FrontAxis','FrontAxisSign','CoordAxis','CoordAxisSign','UnitScaleFactor')]!=[2,1,1,-1,0,1,1]:
        raise ValueError('Expected right-handed Z-up FBX in centimetres')
    pose={n.data('Node'):n.data('Matrix').reshape(4,4).T for n in f.bytype('Pose','BindPose')[0].children if n.name=='PoseNode'}
    joints=f.bytype('Model','LimbNode')
    parent={}
    for b in joints:
        p=f.links(b,'Model','LimbNode',parent=True)
        parent[b.label]=p[0].label if p else None
    names=[]
    def add(name):
        if name in names:return
        if parent[name]:add(parent[name])
        names.append(name)
    for b in joints:add(b.label)
    if len(names)!=len(joints):raise ValueError('Duplicate joints')
    conv=np.array([[.01,0,0,0],[0,0,.01,0],[0,-.01,0,0],[0,0,0,1]])
    matrices={b.label:conv@pose[b.p[0]]@np.linalg.inv(conv) for b in joints}
    for cluster in f.bytype('Deformer','Cluster'):
        bone=f.links(cluster,'Model')[0]
        if not np.allclose(cluster.data('TransformLink').reshape(4,4).T,pose[bone.p[0]],atol=3e-4):raise ValueError('Bind link mismatch '+bone.label)
        m=cluster.data('Transform').reshape(4,4).T
        if not np.allclose(cluster.data('TransformLink').reshape(4,4).T@m,np.eye(4),atol=0.001):raise ValueError('Unexpected nonidentity mesh transform '+bone.label)
    return names,[names.index(parent[n]) if parent[n] else -1 for n in names],np.array([matrices[n] for n in names])

def skin(f,g,names):
    clusters=f.links(f.links(g,'Deformer','Skin')[0],'Deformer','Cluster')
    count=len(g.data('Vertices'))//3
    ids=np.zeros((count,6),np.uint8)
    weights=np.zeros_like(ids,dtype=np.float32)
    cursor=np.zeros(count,np.int32)
    for c in clusters:
        j=names.index(f.links(c,'Model')[0].label)
        idx=c.data('Indexes')
        if idx is None:continue
        mask=c.data('Weights')>0
        ix=idx[mask]
        ids[ix,cursor[ix]]=j
        weights[ix,cursor[ix]]=c.data('Weights')[mask]
        cursor[ix]+=1
    if not np.allclose(weights.sum(1),1,atol=.0001):raise ValueError('Corrupt weights')
    return ids,weights/weights.sum(1)[:,None]
