"""Pack Claudia's studio cut and clip in the same rest space as her face."""

import argparse
import struct
from pathlib import Path

import numpy as np
from scipy.interpolate import CubicSpline
from scipy.ndimage import gaussian_filter, gaussian_filter1d

from pack import head, read, smooth, unit


# Each point takes three u32s on the GPU. Coordinates are signed in 1/128 mm,
# widths in 1/512 mm. The low two bits of the material byte select the group.
def encode(p, axis, diameter, kind, seed, bend):
    xyz = np.rint(p * 128)
    assert np.isfinite(xyz).all() and abs(xyz).max() < 32768
    assert np.all(np.linalg.norm(axis, axis=-1) > 0.99)
    data = np.empty((*p.shape[:-1], 12), dtype=np.uint8)
    data[..., :6] = xyz.astype("<i2").view("u1")
    data[..., 6] = np.clip(np.round(diameter * 512), 0, 255)
    data[..., 7] = kind + seed * 4
    data[..., 8:11] = np.rint(axis * 127).astype(np.int8).view("u1")
    data[..., 11] = np.rint(127 * bend)
    return data


def clip(work):
    out = []
    for kind, name in [(2, "Star"), (3, "Pin")]:
        mesh = read(work / f"gs175/meshes/neutral/{name}.json")
        pos = head(np.array(mesh["vertices_world_m"]) * 1000)
        # Clear the wider bundles of the real-time cut.
        pos += [1.5, 0, 1.5]
        tri = pos[np.array(mesh["triangles"])]
        a, b, c = tri.transpose(1, 0, 2)
        n = unit(np.cross(b - a, c - a))
        out.append(encode(tri.reshape(-1, 3), n.repeat(3, axis=0), 0, kind, 0, 0))
    return np.concatenate(out)


def underlayer(paths, widths):
    """Make an opaque interior from the density of the actual black fibres.

    A quad straddles each grid edge that crosses the threshold. Shared
    corners sit at the average of their crossings, so the shell has no seams.
    """
    stride = 6.0
    origin = np.array([-168, -168, -258])
    shape = (58, 58, 58)
    cells = np.rint((paths.reshape(-1, 3) - origin) / stride).astype(int)
    index = np.ravel_multi_index(cells.T, shape)

    # Keep a generous inset along the fringe and the outline. The coarser
    # layer should only show through tiny gaps where many strands overlap.
    samples = np.bincount(index, widths.ravel(), minlength=np.prod(shape))
    density = gaussian_filter(samples.reshape(shape), 0.84) - 2.8
    # Only the back and sides need the extra body. Leave the parted bangs
    # completely open, including the space between the ear and the cheek.
    _, iy, iz = np.ogrid[:shape[0], :shape[1], :shape[2]]
    front = -155 + 127 * smooth(-24, 53, iy * stride + origin[1])
    density = np.where(iz * stride + origin[2] > front, -2.8, density)
    assert all((np.take(density, [0, -1], axis=k) < 0).all() for k in range(3))
    quads, crossings = [], []
    for k in range(3):
        edge = np.argwhere(np.diff(density > 0, axis=k))
        e, u, v = np.roll(np.eye(3, dtype=int), -k, axis=0)
        a = density[tuple(edge.T)]
        b = density[tuple((edge + e).T)]
        crossings.append(edge + (a / (a - b))[:, None] * e)
        quads.append(edge[:, None] - np.array([u * 0, u, u + v, v]))
    cells, inv = np.unique(np.concatenate(quads).reshape(-1, 3), axis=0, return_inverse=True)
    inv = inv.reshape(-1, 4)
    average = np.zeros_like(cells, dtype=float)
    centers = np.concatenate(crossings)
    for corners in inv.T:
        np.add.at(average, corners, centers)
    pos = origin + stride * average / np.bincount(inv.ravel())[:, None]
    center = np.array([0, 0, -98])
    pos = center + (pos - center) * [.865, .904, .902]
    tri = inv[:, [0, 1, 2, 0, 2, 3]].ravel()
    bend = smooth(10, -95, pos[:, 1]) ** 2
    # The core is dark between fibres. No displacement at the part.
    return encode(pos[tri], np.broadcast_to([0, -1, 0], pos[tri].shape), 0, 0, 0, bend[tri])


def curves(work, count, steps):
    split = 96933  # Two original groom groups. Fine copper flyaways matter at the part.
    with (work / "Claudia.bin").open("rb") as f:
        n, m = np.fromfile(f, "<i4", 2)
        assert (n, m) == (98760, 39), "Expected the studio cut"
        points = np.fromfile(f, "<f4", n * m * 3).reshape(n, m, 3)
        widths = np.fromfile(f, "<f4").reshape(n, m)

    # Keep extra fringe hairs so the split and the wisps across the brow survive
    # reduction. Shuffle once so any prefix is a representative lighter cut.
    rng = np.random.default_rng(167)
    x, y, z = points[:split, -1].T
    fringe = (y > 8) & (abs(x) < 6.7) & (z > 161)
    copper = min(count // 16, n - split)
    bias = np.where(fringe, 2.6, 1.0)
    framing = (abs(x) < 7.8) & (y > -1) & (z < 156)
    bias[framing] = 2.0
    pick = rng.choice(split, count - copper, replace=False, p=bias / bias.sum())
    ids = np.r_[pick, rng.choice(n - split, copper, replace=False) + split]
    rng.shuffle(ids)
    # Keep the finest flyaways in the antialiased outer pass.
    fine = (ids < split) & (widths[ids].max(1) < .0045)
    order = np.argsort(fine, kind="stable")
    ids = ids[order]
    orange = (ids >= split)[:, None]
    p = points * 10
    p[..., 2] = 1685.6 + (p[..., 2] - 1680) * 1.032
    p = head(p.reshape(-1, 3)).reshape(n, m, 3)
    shell = underlayer(p[:split], widths[:split] * 10)
    p = p[ids]
    loose = fine[order]
    p[loose, 1:-1] = gaussian_filter1d(p[loose], .72, axis=1)[:, 1:-1]
    # Derive smooth tangents before quantisation, including both ends.
    t = np.linspace(0, 1, steps)
    sample = np.linspace(0, 1, m)
    spline = CubicSpline(sample, p, axis=1)
    pos = spline(t)
    axis = unit(spline(t, 1))
    w = CubicSpline(sample, widths[ids], axis=1)(t).clip(min=0) * 10
    # Wider internal bundles at the nape, finer locks where the face shows.
    _, y, z = pos.transpose(2, 0, 1)
    rear = smooth(-54, -141, z)
    roots = smooth(0.7, 0.3, t)
    bulk = 2.6 + 1.65 * rear + 0.95 * roots + 1.30 * smooth(-62, -119, y)
    gain = np.where(orange, 1.55, bulk)
    width = w * gain
    bend = smooth(0.25, 1, t) ** 2 * (0.10 + 0.9 * smooth(10, -95, pos[..., 1]))
    seed = rng.integers(0, 64, (count, 1))
    return encode(pos, axis, width, orange, seed, bend), shell


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--count", type=int, default=24576)
    parser.add_argument("--steps", type=int, default=32)
    args = parser.parse_args()
    if not (16 <= args.count <= 98760 and 2 <= args.steps <= 64):
        parser.error("Choose 16–98760 curves and 2–64 points per curve")
    bob, shell = curves(args.work, args.count, args.steps)
    accessory = np.concatenate([clip(args.work), shell])
    target = Path(__file__).with_name("groom.bin")
    with target.open("wb") as stream:
        stream.write(struct.pack("<4s3I", b"BOB1", *bob.shape[:2], len(accessory)))
        accessory.tofile(stream)
        bob.tofile(stream)
    print(f"{len(bob)} curves, {bob.shape[1]} points each, {len(accessory)//3} core and clip triangles, {target.stat().st_size} bytes")
