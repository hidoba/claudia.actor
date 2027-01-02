"""Extend the live collar and knit with the fitted GNM Body 4 standing mesh.

Inputs are local calibration exports. Only the compact runtime packet ships.
Coordinates are in the same eye-centred millimetres as core/claudia.bin.
"""
import argparse
import gzip
import json
import struct
from pathlib import Path

import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
from scipy.spatial import cKDTree
from scipy.ndimage import gaussian_filter1d
from scipy.spatial.transform import Rotation

HERE = Path(__file__).resolve().parent
BASE = 71588
ORIGIN = [1, 1623, 100]


def portrait():
    with (HERE.parent / 'core/claudia.bin').open('rb') as f:
        parts = []
        for _ in range(struct.unpack('<4s4I', f.read(20))[1]):
            kind, n, size, shapes = struct.unpack('<4I', f.read(16))
            verts = np.fromfile(f, '<f4', n * 11).reshape(-1, 11)
            f.seek(2 * size, 1)
            for _ in range(shapes):
                f.seek(8 * struct.unpack('<32sI', f.read(36))[1], 1)
            parts.append(verts)
    assert [len(p) for p in parts] == [24414,1604,4613,560,276,1636,23636,14846]
    return parts


def normals(p, t):
    a,b,c = p[t].transpose(1,0,2)
    result = np.zeros_like(p)
    area = np.cross(b-a,c-a)
    for col in t.T:
        np.add.at(result,col,area)
    return result / np.maximum(1e-8,np.linalg.norm(result,axis=1,keepdims=True))


def boundary(t):
    edges = np.sort(np.vstack((t[:,[0,1]], t[:,[1,2]], t[:,[2,0]])),axis=1)
    pairs, counts = np.unique(edges,axis=0,return_counts=True)
    return pairs[counts == 1]


def groups(edges, size):
    g = coo_matrix((np.ones(len(edges)),edges.T),shape=(size,size))
    return connected_components(g,directed=False)[1]


def complete_top(work, name, upper, offset, fitted):
    # Recover the exact open loops kept by studio/pack.py, including the
    # armholes. The published upper vertices remain the source of the seam.
    rot, trans = json.loads((work/'assembled170/track.json').read_bytes())['p000']['torso']
    src = np.load(work/f'cycles171/p000/{name}.npz')
    rest = (src['pos']*[100,-100,100]-trans-[0,-.27,140.4]) @ Rotation.from_quat(rot).as_matrix()
    p = ((rest+[0,0,142])*10)[:,[0,2,1]]-ORIGIN
    t = src['tri'].astype(int)
    if name == 'Binding':
        labels = groups(np.vstack((t[:,:2],t[:,1:],t[:,[2,0]])),len(p))
        t = t[np.bincount(labels)[labels[t[:,0]]] > 10000]
    keep = p[t,1].max(1)>-326
    bottom = t[~keep]
    join = np.intersect1d(t[keep],bottom)
    dist, old = cKDTree(upper[:,:3]).query(p[join])
    assert dist.max()<.002
    # Keep the outline free of grid decimation, just like the neckline.
    ids = np.unique(bottom)
    border = boundary(bottom)
    _, remap = np.unique(np.rint(p[ids]/1.8),axis=0,return_inverse=True)
    remap = remap.ravel()
    fixed = np.searchsorted(ids,np.unique(border))
    remap[fixed] = remap.max()+1+np.arange(len(fixed))
    _, remap = np.unique(remap,return_inverse=True)
    remap = remap.ravel()
    out = np.stack([np.bincount(remap,values)/np.bincount(remap) for values in p[ids].T],axis=1)
    link = np.full(len(p),-1)
    link[ids] = remap
    faces = link[bottom]
    faces = faces[(np.diff(np.sort(faces),axis=1)>0).all(1)]
    faces = faces[np.unique(np.sort(faces),axis=0,return_index=True)[1]]
    if name == 'Knit':
        # The studio tank ends above the waist. Continue its open ring on
        # the fitted shirt surface, following its profile around the ribs.
        edges = boundary(t)
        labels = groups(edges,len(p))
        rim = labels[p[:,1].argmin()]
        ring = edges[labels[edges[:,0]]==rim]
        assert len(ring)>1000 and link[ring].min()>=0
        ring = link[ring]
        ids = np.unique(ring)
        prev = np.searchsorted(ids,ring)
        edge = out[ids]
        # Sample the fitted cross section at each height and azimuth.
        def polar(v):
            x,z = v[:,0]+1,v[:,2]+80
            return np.column_stack((x,z))/np.hypot(x,z)[:,None]
        axis = polar(edge)
        tree = cKDTree(np.column_stack((polar(fitted)*110,fitted[:,1])))
        # Smooth around each horizontal ring before sampling at the irregular
        # edge vertices. The same surface forms the knitted band at the hem.
        angle = np.arctan2(axis[:,1],axis[:,0])
        order = np.argsort(angle)
        def smooth(values):
            return np.interp(angle,angle[order],gaussian_filter1d(values[order],6,mode='wrap'),period=2*np.pi)
        strips = [faces]
        last = ids
        for i in range(1,19):
            u = i/18
            h = edge[:,1]*(1-u) + (-480-5*axis[:,1])*u
            d,j = tree.query(np.column_stack((axis*110,h)),k=10)
            weights = 1/(1+d*d)
            r = np.linalg.norm(fitted[j][:,:,[0,2]]+[1,80],axis=2)
            radius = smooth(np.sum(weights*r,axis=1)/weights.sum(1))
            radius += 1.1 + (0.65 if i in (16,17) else 0)
            target = np.column_stack((axis[:,0]*radius-1,h,axis[:,1]*radius-80))
            # Fade out the difference from the narrower portrait fit.
            if i==1:
                error = edge-target
                error[:,1] = 0
            target += error*max(0,1-u*3)
            cur = np.arange(len(ids))+len(out)
            out = np.vstack((out,target))
            a,b = prev.T
            strips.extend([np.stack((last[a],last[b],cur[b]),1),np.stack((last[a],cur[b],cur[a]),1)])
            last = cur
        faces = np.vstack(strips)
        tri = out[faces]
        ref = tri.mean(1)+[1,0,80]
        ref[:,1]=0
        reverse = (np.cross(tri[:,1]-tri[:,0],tri[:,2]-tri[:,0])*ref).sum(1)>0
        faces[reverse] = faces[reverse,::-1]
    normal = normals(out,faces)
    hem = np.zeros(len(out))
    if name == 'Knit':
        # The published fabric has inward normals. Keep them continuous
        # across the join; the shader lights both sides of the cloth.
        hem[-3*len(ids):] = 1
        for k in range(18):
            row = normal[len(normal)-(18-k)*len(ids):len(normal)-(17-k)*len(ids)]
            row[:] = np.column_stack([smooth(col) for col in row.T])
            row[:] /= np.maximum(1e-8,np.linalg.norm(row,axis=1,keepdims=True))
    # Resolve shared indices directly into the original dynamic vertex buffer.
    use = np.ones(len(out),bool)
    use[link[join]]=False
    dest = np.cumsum(use)-1
    dest[link[join]] = old+offset-BASE
    return out[use],normal[use],dest[faces],hem[use]


def pack(work, assets):
    rig = json.loads((assets/'skeleton.json').read_bytes())
    controls = np.fromfile(assets/'controls.bin','<f4').reshape(-1,16)[rig['neckCount']:]
    features = np.fromfile(assets/'features.bin','<f4').reshape(-1,4)
    t = np.fromfile(assets/'triangles.bin','<u4').reshape(-1,3).astype(int)
    p = controls[:,[0,2,1]]*10-ORIGIN
    n = controls[:,[4,6,5]]
    parts = portrait()
    records, triangles, ranges = [], [], []
    total = 0

    def append(material,points,norm,attrs,faces,arm=0,detail=0):
        nonlocal total
        size = len(points)
        v = np.zeros((size,16),np.uint8)
        xyz = np.rint(points*16)
        assert np.max(abs(xyz))<32768
        v[:,:6].view('<i2')[:] = xyz
        v[:,6:9].view('i1')[:] = np.rint(np.clip(norm,-1,1)*127)
        v[:,9] = np.rint(np.clip(arm,0,1)*255)
        encoded = np.rint(attrs*(16384 if material==0 else 16))
        assert np.max(abs(encoded))<32768, (material,attrs.min(),attrs.max())
        v[:,10:14].view('<i2')[:] = encoded
        v[:,14] = material
        v[:,15] = detail
        records.append(v)
        ix = np.where(faces<0,BASE,BASE+total)+faces
        assert ix.min()>=0 and ix.max()<BASE+total+size
        triangles.append(ix)
        ranges.append(ix.size)
        total += size

    # The 1,636 live body vertices are a subset of the full LOD0 topology.
    body = json.loads((work/'body198/Body.json').read_bytes())
    rest = np.array(body['vertices_world_m'])[:,[0,2,1]]*1000-ORIGIN
    faces = np.array(body['triangles'])
    assert np.array_equal(faces,t[:len(faces)])
    keep = rest[faces,1].min(1)>-321
    seam = np.unique(faces[keep])
    assert np.max(abs(rest[seam]-parts[5][:,:3]))<.001
    use = np.ones(len(rest),bool)
    use[seam] = False
    dest = np.cumsum(use)-1
    dest[seam] = np.arange(len(seam))+24414-BASE
    ids = np.flatnonzero(use)
    bones = np.array(rig['control'])[controls[ids,8:12].astype(int)]
    # Keep the GNM arm chain, including twist influences. Each point blends
    # adjacent links. The hand carries its finger rest pose as a single joint.
    weights = controls[ids,12:16]
    chain = np.where(bones>=33,bones-24,bones)
    weight = weights*((bones>=9)&(bones<=55)&(bones!=32))
    arm = weight.sum(1)
    bend = (weight*np.where(chain==10,128,np.where(chain>=11,255,0))).sum(1)
    bend = np.rint(bend/np.maximum(arm,1e-8)).clip(0,255)
    append(0,p[ids],n[ids],features[ids,:2],dest[faces[~keep]],arm,bend)
    for i,name in enumerate(('Knit','Binding')):
        xyz,normal,ix,hem=complete_top(work,name,parts[6+i],32267+23636*i,p[32334:105571])
        append(1+i,xyz,normal,xyz[:,:2],ix,detail=hem)
    # The shorts, socks and trainers keep the studio materials.
    start=0
    for i,(_,a,size,ic) in enumerate(rig['parts']):
        q = t[start:start+ic//3]
        start += ic//3
        if i<3: continue
        ids,inv = np.unique(q,return_inverse=True)
        append(i,p[ids],n[ids],features[ids,:2],inv.reshape(-1,3))

    # Delta-coded indices and grouped byte planes keep the packet compact.
    v = np.vstack(records)
    ix = np.vstack(triangles).ravel()
    header=struct.pack('<4s3I9I',b'BDY2',BASE,total,len(ix),*ranges)
    packet = header+v.T.tobytes()+np.diff(ix,prepend=0).astype('<i4').view('u1').reshape(-1,4).T.tobytes()
    data = gzip.compress(packet,compresslevel=7,mtime=0)
    (HERE/'body.bin').write_bytes(data)
    print(total,'additional vertices,',len(ix)//3,'triangles,',len(data),'bytes')


if __name__ == '__main__':
    args = argparse.ArgumentParser()
    args.add_argument('work',type=Path)
    args.add_argument('assets',type=Path)
    options = args.parse_args()
    pack(options.work,options.assets)
