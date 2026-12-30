"""Pack Claudia's studio cut and clip in the same rest space as her face."""

import argparse
import struct
from pathlib import Path

import numpy as np

from pack import head, read, smooth, unit


# Each point takes three u32s on the GPU. Coordinates are signed in 1/128 mm,
# widths in 1/512 mm. The low two bits of the material byte select the group.
def encode(p, axis, diameter, kind, seed, bend):
    xyz = np.rint(p * 128)
    assert np.isfinite(xyz).all() and abs(xyz).max() < 32768
    assert np.all(np.linalg.norm(axis, axis=-1) > 0.99)
    data = np.empty((*p.shape[:-1], 12), dtype=np.uint8)
    data[..., :6] = xyz.astype("<i2", order="C").view("u1")
    data[..., 6] = np.clip(np.round(diameter * 512), 0, 255)
    data[..., 7] = kind + seed * 4
    data[..., 8:11] = np.rint(axis * 127).astype(np.int8, order="C").view("u1")
    data[..., 11] = np.rint(127 * bend)
    return data


def clip(work):
    out = []
    for kind, name in [(2, "Star"), (3, "Pin")]:
        mesh = read(work / f"gs175/meshes/neutral/{name}.json")
        pos = head(np.array(mesh["vertices_world_m"]) * 1000)
        tri = pos[np.array(mesh["triangles"])]
        a, b, c = tri.transpose(1, 0, 2)
        n = unit(np.cross(b - a, c - a))
        out.append(encode(tri.reshape(-1, 3), n.repeat(3, axis=0), 0, kind, 0, 0))
    return np.concatenate(out)


def stage(points, opening):
    """Use StudioPerformance's p000 placement, independent of the lens."""
    t = min(1.0, abs(opening["basis"][2][0]) / 0.85)
    scale = 1.032 - 0.019 * t
    pitch, yaw = np.radians([opening["sway"], opening["swing"]])
    sp, cp, sy, cy = np.sin(pitch), np.cos(pitch), np.sin(yaw), np.cos(yaw)
    x, y, z = (points * 10).T
    u = x * cp - z * scale * sp
    return head(np.column_stack([
        u * cy - y * sy + 1680 * scale * sp,
        u * sy + y * cy,
        x * sp + (z - 1680) * scale * cp + 1685.6 - 3 * t,
    ]))


def halo(lengths, split, points, widths):
    # Grow a loose layer from the outer shafts of the black bob. Work in
    # centimetres before placement. No camera-facing displacement or sprite.
    from scipy.interpolate import CubicSpline

    rng = np.random.default_rng(193)
    rows = np.flatnonzero((lengths == 39) & (np.arange(len(lengths)) < split))
    starts = (lengths.cumsum()-lengths)[rows]
    u = np.r_[0., np.linspace(1.,38.,149)]
    new, diam, taken = [], [], set()
    for k in (8, 13, 18, 23, 27, 30, 33, 35, 37):
        pos = points[starts+k]
        for j in range(24):
            theta = (j+rng.uniform(-.45,.45))*np.pi/12
            out = np.array([np.sin(theta),-np.cos(theta),0.])
            tangent = np.array([-out[1],out[0],0.])
            direction = out + np.array([0.,0.,max(0.,(21-k)/9.)])
            direction /= np.linalg.norm(direction)
            # Avoid filling the cut across the eyes or adding a second
            # fringe. Short escaping hairs at the part are still welcome.
            if out[1] > .63 and k > 18:
                continue
            score = pos @ direction
            if k >= 23:
                score[pos[:,2] > 170.-(k-23)*.55] = -100.
            pool = np.argpartition(score,-250)[-250:]
            for idx in rng.choice(pool, 3 if out[1] < -.25 else 2, replace=False):
                start = starts[idx]
                if start in taken or score[idx] <= -99.:
                    continue
                taken.add(start)
                strand = CubicSpline(np.arange(39),points[start:start+39],axis=0)(u)
                a = (u-k-rng.uniform(-1.,1.))/rng.uniform(2.6,5.8)
                phase = rng.uniform(-np.pi,np.pi)
                weight = smooth(1.,5.,u)*np.exp(-a*a)
                curl = np.sin(a*rng.uniform(3.,6.)+phase)
                height = rng.uniform(.72,2.1)*(.68 if k<14 else 1.)
                swing = rng.uniform(-.83,.83)*a + .34*curl
                lift = height*(1.+.19*np.sin(a*4.-phase))
                strand += weight[:,None]*(lift[:,None]*direction+swing[:,None]*tangent)
                assert np.allclose(strand[:2],points[start:start+2],atol=1e-6)
                new.append(strand)
                diam.append(rng.uniform(.004,.0072)*(1.-.91*smooth(30.,38.,u)))
    assert np.isfinite(new).all() and len(new) > 320
    return (np.r_[lengths,np.full(len(new),150,dtype=lengths.dtype)],
            np.vstack([points,np.asarray(new,'f').reshape(-1,3)]),
            np.r_[widths,np.asarray(diam,'f').ravel()])


def pack(work, target):
    # This is Crown183's pre-Alembic stream. Preserve every sample of both
    # the 39-point cut and the much longer, individually shaped flyaways.
    opening = read(work.parent / "code/portrait-F.json")["opening"]
    with (work / "ClaudiaCrown183.curves").open("rb") as f:
        n, split = np.fromfile(f, "<i4", 2)
        lengths = np.fromfile(f, "<i4", n)
        points = np.fromfile(f, "<f4", lengths.sum() * 3).reshape(-1, 3)
        widths = np.fromfile(f, "<f4")
    assert len(widths) == lengths.sum() and 0 < split < n
    lengths, points, widths = halo(lengths, split, points, widths)
    steps, counts = np.unique(lengths, return_counts=True)
    assert list(steps) == [39, 150]
    starts = np.cumsum(lengths) - lengths
    accessory = clip(work)
    rng = np.random.default_rng(183)
    with target.open("wb") as stream:
        stream.write(struct.pack("<4s3I", b"BOB2", *counts, len(accessory)))
        accessory.tofile(stream)
        for size in steps:
            # A prefix of each group gives Light mode the same distribution.
            rows = rng.permutation(np.flatnonzero(lengths == size))
            t = np.linspace(0, 1, size)
            for start in range(0, len(rows), 4096):
                ids = rows[start:start + 4096, None]
                index = starts[ids] + np.arange(size)
                pos = stage(points[index.ravel()], opening).reshape(len(ids), size, 3)
                # The reference bob falls past the jaw, with the low side
                # brushing near the shoulder. Uncurl the tips and add length
                # to the lower locks in bind space before computing tangents.
                x, y = pos[..., 0].copy(), pos[..., 1].copy()
                fall = smooth(32, -98, y) * smooth(.22, .83, t)
                side = smooth(25, 82, abs(x))
                pos[..., 0] += x * fall * (.056 + .108 * side)
                pos[..., 1] -= fall * (11.8 + 4.2 * side)
                axis = unit(np.gradient(pos, axis=1))
                bend = smooth(0.25, 1, t) ** 2 * (0.10 + 0.9 * smooth(10, -95, pos[..., 1]))
                seed = rng.integers(0, 64, ids.shape)
                encode(pos, axis, widths[index] * 10, (ids >= split) & (ids < n), seed, bend).tofile(stream)
    print(f"Crown183: {len(lengths)} strands, {len(points)} points, {len(accessory)//3} clip triangles")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, required=True)
    args = parser.parse_args()
    pack(args.work, Path(__file__).with_name("groom.bin"))
