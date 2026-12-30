"""Bake v10 upper-body motion and fit both arms to the fixed-camera Unreal meshes."""

import argparse
import json
import struct
import zipfile
from pathlib import Path

import numpy as np
from scipy.ndimage import gaussian_filter1d
from scipy.spatial.transform import Rotation

CORE = Path(__file__).resolve().parents[1] / "core"
SWAP = np.eye(3)[[0, 2, 1]]
ORIGIN = np.array([1., 100., 1623.])
FRAMES = 240


def retarget(take, original, poses, fixed, rest, target, edges):
    '''Match the v10 shoulder contour through the locked lens, offline.

    Use the original torso and camera tracks to project the neutral shoulder
    edges. This works even when a strap or the bob covers one side. Fit one
    rigid chest translation and roll, retaining the standing take's depth.
    '''
    solve = json.loads((take / 'standing.json').read_bytes())
    basis = np.array(solve['basis'])
    cam = np.array(solve['camera']) * 10
    focal = solve['focal_length_pixels']
    assert focal == 3120
    anchors = (abs(rest[:, 0]) > 75) & (abs(rest[:, 0]) < 140) & (rest[:, 2] > 1340) & (rest[:, 2] < 1420)
    # Work in image-right, image-down, depth coordinates, in millimetres.
    pivot = np.array([0., -2.7, 1404.])
    columns = np.array([24, 40, 64, 656, 680, 696])
    def contour(p, fx):
        image = p[:, :2] * (fx / p[:, 2:]) + [360., 500.]
        a, b = image[edges].transpose(1, 0, 2)
        out = []
        for x in columns:
            cut = (a[:, 0] < x) != (b[:, 0] < x)
            u, v = a[cut], b[cut]
            out.append((u[:, 1]+(v[:, 1]-u[:, 1])*(x-u[:, 0])/(v[:, 0]-u[:, 0])).min())
        return np.array(out)

    # Select shoulder edges only. The fixed solve already anchors the face.
    corrections, centres, errors = [], [], []
    for i, pose in enumerate(poses):
        f = original[f'p{i:03d}']
        assert f['source_frame'] == pose['frame']
        q, d = f['torso']
        world = Rotation.from_quat(q).apply(rest + [0, -2.7, -16] - pivot) + pivot + np.array(d)*10
        source = (world - [0, 0, 1586.5]) @ np.array(f['basis']).T + np.array(f['translation'])*10
        goal = contour(source, f['fx'])
        current = (target[i] - cam) @ basis.T
        centre = np.mean([pose['body'][a] for a in ('upperarm_l','upperarm_r')], axis=0)*10
        centres.append(centre)
        centre = (centre - cam) @ basis.T
        # The shoulder surfaces locate the centre even through partial occlusion.
        dx = np.median(source[anchors, 0] * f['fx'] / source[anchors, 2] -
                       current[anchors, 0] * focal / current[anchors, 2]) * centre[2] / focal
        # At each step solve the two side heights for a common elevation and
        # a roll about the shoulder girdle. Reproject to include perspective.
        X = np.column_stack((np.ones(len(columns)), (columns - 360.)*centre[2]/focal - centre[0]))
        dy = roll = 0.
        for _ in range(5):
            moved = (current - centre) @ Rotation.from_rotvec([0., 0., roll]).as_matrix().T + centre + [dx, dy, 0.]
            residual = goal - contour(moved, focal)
            y, r = np.linalg.lstsq(X, residual * centre[2]/focal, rcond=None)[0]
            dy += y
            roll += r
        errors.append(residual)
        corrections.append([dx,dy,roll])

    dx,dy,roll = gaussian_filter1d(corrections, .85, axis=0, mode='nearest').T
    print('Shoulder height correction (mm)', -dy.min(), -dy.max(), 'contour RMS (px)', np.mean(np.square(errors))**.5)
    assert np.abs(roll).max() < .15 and np.abs(dy).max() < 35 and np.abs(dx).max() < 25
    out = fixed.copy()
    # Distribute motion across the two neck segments. The head, eyes, hair
    # and expression tracks remain identical, including the closing lean.
    p = (np.array(centres) - ORIGIN) @ SWAP
    shift = np.column_stack([dx,dy,np.zeros_like(dy)]) @ basis @ SWAP
    axes = basis @ SWAP
    for j, weight in enumerate((1., .64, .29)):
        rot = axes.T @ Rotation.from_rotvec(np.outer(roll * weight, [0.,0.,1.])).as_matrix() @ axes
        q = fixed[:, 7*j:7*j+4]
        xyz = fixed[:, 7*j+4:7*j+7]
        value = Rotation.from_matrix(rot @ Rotation.from_quat(q).as_matrix()).as_quat()
        value[(value*q).sum(axis=1)<0] *= -1
        out[:, 7*j:7*j+4] = value
        out[:, 7*j+4:7*j+7] = p + (rot @ (xyz-p)[...,None])[...,0] + weight*shift
    return out


def curves(samples, joints, loop=False):
    # Store coefficients in ascending order for cheap subframe evaluation.
    # Joint tangents are centred. Limit facial curves at local extrema to
    # preserve eyelid closure, lip seals and gaze.
    a = samples.astype('<f4')
    frames = np.arange(len(a))
    prev = a[np.maximum(frames-1, 0)]
    following = np.minimum(frames+1, len(a)-1)
    nxt = a[following]
    m = (nxt-prev)*.5
    u, v = (a-prev)[:,joints:], (nxt-a)[:,joints:]
    m[:,joints:] = np.divide(2*u*v, u+v, out=np.zeros_like(u), where=u*v>0)
    if loop:
        m[[0,-1]] = 0.  # The listening loop eases to rest at the seam.
    d = nxt-a
    end = m[following]
    return np.stack((a, m, 3*d - 2*m - end, m + end - 2*d), axis=1).astype('<f4')


def idle_motion(recorded, arms):
    # Reuse the quiet part of the track over ten seconds. Bake the complete
    # rigid offset and both local arm turns, easing to rest at the wrap.
    frames = np.arange(181)
    edge = np.clip(np.minimum(frames, 180-frames) / 36., 0., 1.)
    strength = (.14 * edge**2 * (3.-2.*edge))[:, None]
    chest = Rotation.from_quat(recorded[frames,:4]).as_matrix()
    def unit(v):
        return v / np.linalg.norm(v, axis=-1, keepdims=True)
    z = unit(chest[0,:,2]+strength*(chest[:,:,2]-chest[0,:,2]))
    x = unit(np.cross(chest[0,:,1]+strength*(chest[:,:,1]-chest[0,:,1]),z))
    rotation = np.stack((x, np.cross(z,x), z),axis=2) @ chest[0].T
    q = Rotation.from_matrix(rotation).as_quat()
    q[q[:,3]<0] *= -1
    centre = recorded[0,4:7]
    xyz = centre + strength*(recorded[frames,4:7]-centre) - rotation @ centre
    turns = unit(arms[0] + strength[:,:,None]*(arms[frames]-arms[0]))
    loop = np.column_stack((q, xyz, turns.reshape(len(frames),8)))
    assert np.allclose(loop[0],loop[-1])
    return curves(loop, loop.shape[1], loop=True)


def pack(take, archive):
    base = json.loads((take / "base/base.json").read_bytes())["Body"]
    poses = [json.loads(row) for row in (take / "master/positions.jsonl").read_bytes().splitlines()]
    assert [row["frame"] for row in poses] == list(range(FRAMES))

    def region(part):
        # Match the skin draw order and the shoulder crop in pack.py. The
        # inner part of each shoulder belongs to MetaHuman's Face mesh.
        mesh = json.loads((take / "base" / (part + ".json")).read_bytes())
        v = np.array(mesh["vertices_world_m"]) * 1000.
        tri = np.array(mesh["triangles"])
        if part == "Face":
            ids = np.unique(tri[np.array(mesh["material_indices"]) == 0])
            use = np.flatnonzero(v[ids, 2] < 1500.)
        else:
            ids = np.unique(tri[v[tri, 2].min(axis=1) > ORIGIN[2] - 321.])
            use = np.arange(len(ids))
        selected = ids[use]
        frames = np.stack([
            np.fromfile(take / f"master/mesh/p{i:03d}{part}.xyz", "<f4").reshape(len(v), 3)[selected]
            for i in range(FRAMES)
        ])
        lookup = np.full(len(v), -1)
        lookup[selected] = np.arange(len(selected))
        tris = lookup[tri]
        tris = tris[(tris >= 0).all(axis=1)]
        edges = np.unique(np.sort(tris[:,[[0,1],[1,2],[2,0]]].reshape(-1,2),axis=1),axis=0)
        return len(ids), use, v[selected], frames.astype(float) * 1000., edges

    face_count, collar, fp, face, fe = region("Face")
    body_count, body_ids, bp, body, be = region("Body")
    indices = np.r_[collar, face_count + body_ids]
    rest = np.vstack((fp, bp))
    target = np.concatenate((face, body), axis=1)
    n = len(collar)

    def motion(name):
        neutral = np.asarray(base[name])
        rotation = Rotation.from_quat([p["body_rot"][name] for p in poses]).as_matrix() @ neutral[:3, :3]
        position = np.array([p["body"][name] for p in poses]) * 10.
        return rotation, position, neutral[3, :3] * 10.

    # Subtract the existing neck and chest skinning before estimating the
    # arm contribution. Preserve the neck weights in the original face bank.
    data = (CORE / "performance.bin").read_bytes()
    magic, count, fps, rank = struct.unpack_from("<4s3I", data)
    assert (magic, count, fps) == (b"GNM1", FRAMES, 24)
    start = 16 + 4 * 3 * 4 + count * (38 + rank) * 4
    neck = np.frombuffer(data, [("id", "<u4"), ("weights", "<f4", 3)],
                         struct.unpack_from("<I", data, start)[0], start + 4)
    weights = np.zeros((face_count, 3))
    weights[neck["id"]] = neck["weights"]
    w = weights[collar]
    chest, centre, pivot = motion("spine_04")
    predicted = (rest - pivot) @ chest.transpose(0, 2, 1) + centre[:, None]
    rigid = predicted[:, :n].copy()
    for name, influence in zip(("neck_01", "neck_02", "head"), (w[:, 1], w[:, 2], 1 - w.sum(1))):
        r, t, p = motion(name)
        moved = (fp - p) @ r.transpose(0, 2, 1) + t[:, None]
        predicted[:, :n] += (moved - rigid) * influence[None, :, None]
    delta = (target - predicted) @ chest @ SWAP
    capacity = np.r_[w[:, 0], np.ones(body_count)]
    keys = np.empty((FRAMES, 2, 4))
    pivots = np.empty((2, 3))
    skin = np.zeros(len(indices))
    shapes = np.zeros((len(indices), 4, 3))
    error = delta.copy()
    for side, arm in enumerate(("upperarm_l", "upperarm_r")):
        rotation, position, origin = motion(arm)
        # Both shoulders retain their anatomical pivots in ribcage space.
        assert np.max(abs(centre + chest @ (origin - pivot) - position)) < .001
        relative = SWAP @ (chest.transpose(0, 2, 1) @ rotation) @ SWAP
        q = Rotation.from_matrix(relative).as_quat()
        q[q[:, 3] < 0] *= -1
        keys[:, side] = q
        pivots[side] = (origin - ORIGIN) @ SWAP
        use = (rest[:, 0] >= ORIGIN[0]) == (side == 0)
        lever = (rest[use] - origin) @ SWAP
        shift = lever @ relative.transpose(0, 2, 1) - lever
        goal = delta[:, use]
        # Bounded least squares assigns the part of the chest weight that
        # belongs to each upper arm. Never borrow weight from the neck.
        num = (goal * shift).sum((0, 2))
        den = (shift * shift).sum((0, 2))
        weight = np.clip(num / np.maximum(den, 1e-8), 0., capacity[use])
        residual = goal - shift * weight[None, :, None]
        # Four pose-space correctives reproduce the softer deltoid twist.
        # Fade out into the neck so facial movements cannot drive the arms.
        basis = np.column_stack((q[:, :3], q[:, 0] ** 2))
        coeff = np.linalg.lstsq(basis, residual.reshape(FRAMES, -1), rcond=None)[0]
        blend = np.clip(2 * capacity[use] - 1, 0., 1.)
        fade = blend * blend * (3 - 2 * blend)
        skin[use] = weight * fade
        shapes[use] = coeff.reshape(4, -1, 3).transpose(1, 0, 2) * fade[:, None, None]
        error[:, use] -= (goal - residual + (basis @ coeff).reshape(residual.shape)) * fade[None, :, None]

    before, after = [np.linalg.norm(x[:, n:], axis=2) for x in (delta, error)]
    for label, e in (("chest only", before), ("fitted shoulders", after)):
        print(f"{label} error in mm, RMS {np.sqrt((e**2).mean()):.5f}, max {e.max():.5f}")
    assert np.isfinite(shapes).all() and after.max() < .05
    selected = (skin > 0) | np.any(shapes != 0, axis=(1, 2))
    table = np.empty(selected.sum(), dtype=[("id", "<u4"), ("weight", "<f4"), ("shape", "<f4", (4, 3))])
    table["id"] = indices[selected]
    table["weight"] = skin[selected]
    table["shape"] = shapes[selected]
    edges = np.vstack((fe, be + n))
    edges = edges[abs(rest[edges[:,0],0]) > 60]
    fixed = np.frombuffer(data, '<f4', count * (38+rank), 64).reshape(count, -1)
    with zipfile.ZipFile(archive) as z:
        original = json.loads(z.read('track.json'))
    recorded = retarget(take, original, poses, fixed, rest, target, edges)
    assert np.isfinite(recorded).all() and np.array_equal(recorded[:,21:], fixed[:,21:])
    with (CORE / "arms.bin").open("wb") as stream:
        stream.write(struct.pack("<4s4I", b"ARM3", count, face_count, body_count, len(table)))
        pivots.astype("<f4").tofile(stream)
        curves(recorded, 28).tofile(stream)
        curves(keys.reshape(count, 8), 8).tofile(stream)
        idle_motion(recorded, keys).tofile(stream)
        table.tofile(stream)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("take", type=Path, help="Local fixed-camera capture with base and master/mesh exports")
    parser.add_argument("--v10", type=Path, help="Original Claudia-Studio-v10-Motion.zip")
    args = parser.parse_args()
    pack(args.take, args.v10 or args.take.parents[1] / "Claudia-Studio-v10-Motion.zip")
