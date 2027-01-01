"""Grow Claudia's facial vellus hairs on her neutral skin.

Roots, lengths and direction come from the anatomical rules below. Run
this file to replace the vellus in core/claudia.bin without repacking the
face: python3 studio/vellus.py core/claudia.bin
"""
import struct
import sys

import numpy as np

CURVE = np.dtype([("root", "<u4"), ("next", "<u4"), ("kind", "<u4"), ("points", "<f4", (6, 3)), ("radii", "<f4", 6)])


def ramp(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def unit(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)


def zones(p, uv):
    """Overlapping face regions in head-space millimetres."""
    x, y, z = p.T
    side = abs(x)
    u = abs(uv[:, 0] - 0.5)
    zone = {
        "lip_top": ramp(25, 16, side) * ramp(-50, -54, y) * ramp(-68, -62, y),
        "lip_low": ramp(26, 16, side) * ramp(-76, -79, y) * ramp(-88, -82, y),
        "chin": ramp(34, 20, side) * ramp(-82, -92, y),
        "jaw": ramp(22, 38, side) * ramp(-58, -72, y),
        "temple": ramp(44, 56, side) * ramp(-66, -48, y),
        "forehead": ramp(14, 24, y),
        "nose": ramp(19, 14, side) * ramp(-52, -48, y) * ramp(4, -6, y) * ramp(-4, 3, z),
    }
    # Keep clear of the vermilion, the lid margins and the nostrils. The lid
    # ellipse is the one the skin shader uses.
    lips = ramp(1.08, 0.94, np.hypot(x / 27.5, (y + 69) / 11.5))
    lids = ramp(0.082, 0.056, np.hypot(u - 0.121, (uv[:, 1] - 0.379) * 2.8))
    nostrils = ramp(7.5, 5.0, np.hypot(np.hypot(side - 8, y + 48.5), (z - 11) * 0.7))
    zone["open"] = (1 - lips) * (1 - lids) * (1 - nostrils)
    return zone


def density(p, uv):
    """Hairs per square millimetre."""
    q = zones(p, uv)
    x, y, z = p.T
    d = 0.40 + 0.10 * q["temple"] + 0.45 * q["jaw"] + 0.60 * q["chin"] + 1.60 * q["lip_top"] + 0.70 * q["lip_low"] - 0.14 * q["forehead"]
    d *= 1 - 0.50 * q["nose"]
    # The face ends at the bangs, behind the ears and on the upper neck.
    d *= ramp(68, 58, y) * ramp(-128, -112, y) * ramp(-78, -58, z)
    return d * q["open"]


def flow(p, uv):
    """Growth direction before it is laid along the skin."""
    q = zones(p, uv)
    x, y, z = p.T
    s = np.tanh(x / 5)
    # Down and back over the cheek, fanning away from the midline.
    v = np.stack([0.50 * s, -np.ones(len(p)), np.full(len(p), -0.30)], 1)

    def blend(weight, *to):
        nonlocal v
        v = v * (1 - weight[:, None]) + np.stack(np.broadcast_arrays(*to), 1) * weight[:, None]

    blend(q["lip_top"], 0.85 * s, -1.0, -0.1)
    blend(q["nose"], 0.45 * s, -1.0, 0.0)
    blend(q["chin"], 0.30 * s, -1.0, -0.35)
    blend(q["jaw"], 0.34 * s, -0.9, -0.75)
    blend(q["forehead"], 0.95 * s, 0.25 - 0.9 * ramp(12, 42, abs(x)), -0.35)
    # Slow bends, so neighbouring hairs agree and distant ones do not.
    turn = 0.24 * np.sin(x * 0.21 + y * 0.13 + 0.7) + 0.20 * np.sin(y * 0.29 - x * 0.11 + z * 0.17 + 2.1)
    return v, turn


def grow(skin, normal, uv, faces, seed=271):
    """Return the curves in the layout core/hair.zig reads, in millimetres."""
    rng = np.random.default_rng(seed)
    a, b, c = skin[faces].transpose(1, 0, 2)
    area = np.linalg.norm(np.cross(b - a, c - a), axis=1) * 0.5
    per_face = density((a + b + c) / 3, uv[faces].mean(1)) * area
    count = round(per_face.sum())
    tri = faces[rng.choice(len(faces), count, p=per_face / per_face.sum())]
    bary = rng.dirichlet([1, 1, 1], count)
    mix = lambda v: np.einsum("ni,nij->nj", bary, v[tri])
    root, up, at = mix(skin), unit(mix(normal)), mix(uv)
    clear = zones(root, at)["open"] > rng.random(count) * 0.9 + 0.1
    tri, root, up, at = tri[clear], root[clear], up[clear], at[clear]
    count = len(root)

    q = zones(root, at)
    way, turn = flow(root, at)
    way = unit(way - up * (up * way).sum(1, keepdims=True))
    across = np.cross(up, way)
    angle = (turn + rng.normal(0, 0.21, count) * (1 - 0.3 * q["chin"]))[:, None]
    way, across = way * np.cos(angle) + across * np.sin(angle), across * np.cos(angle) - way * np.sin(angle)

    size = 0.95 + 0.38 * q["temple"] + 0.60 * q["jaw"] + 0.50 * q["chin"] - 0.05 * q["lip_top"] - 0.15 * q["lip_low"] - 0.15 * q["forehead"]
    size = size * (1 - 0.5 * q["nose"]) * np.exp(rng.normal(0, 0.28, count))
    size = np.clip(size, 0.3, 2.9)
    # Leave the follicle at an angle, then settle towards the skin.
    lift = rng.uniform(0.40, 0.85, count) * (1 + 0.45 * np.maximum(q["lip_top"], q["lip_low"]))
    bend = rng.normal(0, 0.30, count) * (1 - 0.5 * np.maximum(q["chin"], q["jaw"]))
    t = np.linspace(0, 1, 6)[None, :, None]
    size, lift, bend = (v[:, None, None] for v in (size, lift, bend))
    points = root[:, None] + size * (
        way[:, None] * (t * (0.84 + 0.14 * t))
        + up[:, None] * (lift * t * (1 - 0.56 * t))
        + across[:, None] * (bend * t * t)
    ) - up[:, None] * 0.02
    thick = rng.uniform(0.0094, 0.0124, (count, 1)) * (1 - 0.82 * t[0, :, 0] ** 1.9)

    out = np.zeros(count, CURVE)
    out["root"], out["next"] = tri[:, 0], tri[:, 1]
    out["points"], out["radii"] = points, thick
    # The floor of the nostril turns toward the camera, where a hair reads as
    # a bright scratch. Drop those last, so every other hair stays the same.
    u, v = abs(at[:, 0] - 0.5) * 2048, at[:, 1] * 2048
    return out[np.hypot((u - 80) / 46, (v - 1030) / 40) > 1]


def replace(path, target=None):
    data = open(path, "rb").read()
    assert data[:4] == b"CLD1"
    strands = struct.unpack_from("<I", data, 16)[0]
    material, count, indices, _ = struct.unpack_from("<4I", data, 20)
    assert material == 0
    vertex = np.frombuffer(data, "<f4", count * 11, 36).reshape(-1, 11).astype(float)
    faces = np.frombuffer(data, "<u2", indices, 36 + count * 44).reshape(-1, 3).astype(int)
    end = len(data) - strands * CURVE.itemsize
    old = np.frombuffer(data, CURVE, strands, end)
    assert set(np.unique(old["kind"])) == {0, 1, 2}
    new = grow(vertex[:, :3], vertex[:, 3:6], vertex[:, 6:8], faces)
    kept = old[old["kind"] != 0]
    head = bytearray(data[:end])
    struct.pack_into("<I", head, 16, len(new) + len(kept))
    open(target or path, "wb").write(bytes(head) + new.tobytes() + kept.tobytes())
    length = np.linalg.norm(np.diff(new["points"], axis=1), axis=2).sum(1)
    print("Vellus curves", len(new), "replacing", (old["kind"] == 0).sum(), "length mm", np.percentile(length, [5, 50, 95]).round(2))


if __name__ == "__main__":
    replace(*sys.argv[1:3])
