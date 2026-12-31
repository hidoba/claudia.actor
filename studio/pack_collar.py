"""Bake the fitted upper body onto the two existing portrait skin draws.

The cropped web body and full character share LOD0 vertex IDs. Relax the
shoulder in its resting pose once, keeping the arm and expression animation
independent. Only the small collar fit is needed by the website.
"""
import argparse
import json
from pathlib import Path
import struct
import numpy as np

CORE = Path(__file__).resolve().parents[1] / "core"


def smooth(t):
    t = t.clip(0, 1)
    return t * t * (3 - 2 * t)


def rest_surface(assets, controls, neck_count):
    # The upper bit distinguishes the trunk from vertices of the face draw.
    patch = np.fromfile(assets / "patch.bin", "<u4")
    n = int(patch[0])
    ids, spans, strength, flags = patch[1:1+4*n].reshape(-1, 4).T
    lookup = np.full(24414, -1)
    lookup[controls[:neck_count, 3].astype(int)] = np.arange(neck_count)
    trunk = ids >= 0x80000000
    idx = np.empty(n, int)
    idx[trunk] = neck_count + (ids[trunk] & 0x7fffffff)
    idx[~trunk] = lookup[ids[~trunk]]
    assert idx.min() >= 0
    count = (spans & 255).astype(int)
    row = np.repeat(np.arange(n), count)
    start = (spans >> 8).astype(int)
    edge = patch[1+4*n:][np.arange(len(row)) + (start - count.cumsum() + count)[row]]
    b, c = edge & 65535, edge >> 16
    assert b.max() < n and c.max() < n

    def accumulate(v):
        return np.stack([np.bincount(row, weights=k, minlength=n) for k in v.T], axis=1)

    p = controls[:, [0, 2, 1]].astype(float) * 10 - [1, 1623, 100]
    u = p[idx].copy()
    # Rest contribution only. The portrait uses its own recorded arm poses.
    rate = strength.copy().view("<f4") * ((flags >> 9) / 255) * (count > 0)
    for _ in range(12):
        u += rate[:, None] * (accumulate(u[b]) / np.maximum(count[:, None], 1) - u)
    p[idx] = u
    normal = controls[:, [4, 6, 5]].astype(float)
    area = accumulate(np.cross(u[b] - u[row], u[c] - u[row]))
    length = np.linalg.norm(area, axis=1)
    good = length > 1e-6
    normal[idx[good]] = area[good] / length[good, None]
    return p, normal


def bake(assets, source):
    rig = json.loads((assets / "skeleton.json").read_bytes())
    n = rig["neckCount"]
    controls = np.fromfile(assets / "controls.bin", "<f4").reshape(-1, 16)
    p, normals = rest_surface(assets, controls, n)
    blocks = []
    for name in ("Face", "Body"):
        mesh = json.loads((source / (name + ".json")).read_bytes())
        pos = np.array(mesh["vertices_world_m"])[:, [0, 2, 1]] * 1000 - [1, 1623, 100]
        tri = np.asarray(mesh["triangles"])
        if name == "Face":
            keep = np.unique(tri[np.asarray(mesh["material_indices"]) == 0])
            assert len(keep) == 24414
            out = controls[:n, 3].astype(int)
            original = pos[keep[out]]
            fitted = np.arange(n)
        else:
            keep = np.unique(tri[pos[tri, 1].min(1) > -321])
            assert len(keep) == 1636
            out = np.arange(len(keep))
            original = pos[keep]
            fitted = n + keep
        # The shirt has its own neckline. Preserve the skin it was fitted
        # against and feather both edits into the collar beneath the straps.
        x, y, z = original.T
        shoulder = smooth((abs(x) - 138) / 52)
        neck = smooth((y + 213) / 52) * smooth((-y - 91) / 34)
        neck *= 1 - smooth((abs(x) - 60) / 36)
        jaw = smooth((-z - 28) / 31) + smooth((-y - 115) / 20)
        blend = np.maximum(shoulder, neck * np.minimum(1, jaw))
        use = blend > 0
        delta = (p[fitted] - original) * blend[:, None]
        assert np.max(np.abs(delta)) < 18
        rows = np.column_stack((out, np.rint(delta * 512),
                                np.rint(normals[fitted] * 32767), np.rint(blend * 32767)))
        blocks.append(rows[use].astype("<i2").tobytes())

    # Preserve the split between the two recorded neck joints. The full
    # character supplies the overall cervical and skull influence.
    xyz = p[:n]
    upper = smooth((xyz[:, 1] + 230) / 60) * smooth((-xyz[:, 1] - 93) / 33)
    influence = upper * smooth((93 - abs(xyz[:, 0])) / 39)
    influence *= np.minimum(1, smooth((-xyz[:, 2] - 28) / 31) + smooth((-xyz[:, 1] - 115) / 20))
    joints = controls[:n, 8:12]
    weights = controls[:n, 12:16]
    cervical = (weights * (joints == 4)).sum(1)
    head = (weights * (joints == 5)).sum(1)
    bindings = np.column_stack((controls[:n, 3], np.rint(cervical * 65535),
                                np.rint(head * 65535), np.rint(influence * 65535)))
    bindings = bindings[influence > 0]
    blocks.append(bindings[np.argsort(bindings[:, 0])].astype("<u2").tobytes())
    sizes = [len(b) // stride for b, stride in zip(blocks, (16, 16, 8))]
    blob = struct.pack("<4s3I", b"FIT1", *sizes) + b"".join(blocks)
    print("Face, shoulders, neck bindings", sizes, "bytes", len(blob))
    (CORE / "collar.bin").write_bytes(blob)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("assets", type=Path, help="Fitted body asset directory")
    parser.add_argument("source", type=Path, help="Matching neutral LOD0 Face and Body exports")
    args = parser.parse_args()
    bake(args.assets, args.source)
