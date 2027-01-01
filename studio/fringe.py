"""Break up the packed brows and lashes, in head-space millimetres.

The source curves are evenly spaced and mirrored between the two sides.
Each side gets its own repeatable variation here. To redo it without
repacking the face:

python3 studio/fringe.py --work "$CLAUDIA/work" core/claudia.bin
"""
import numpy as np


def ramp(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def unit(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)


T = np.linspace(0, 1, 6)


def length(v):
    return np.linalg.norm(np.diff(v, axis=1), axis=2).sum(1)


def resample(v, r):
    j = np.rint(np.linspace(0, v.shape[1] - 1, 6)).astype(int)
    return v[:, j].copy(), r[:, j].copy()


def turn(v, axis, angle):
    """Rotate every curve about its own root, more towards the tip."""
    root = v[:, :1]
    d = v - root
    a = (angle[:, None] * (0.55 + 0.45 * T))[..., None]
    k = np.broadcast_to(axis[:, None], d.shape)
    return root + d * np.cos(a) + np.cross(k, d) * np.sin(a) + k * (k * d).sum(2, keepdims=True) * (1 - np.cos(a))


def slide(v, move, skin, normal, tree):
    """Move points over the skin. Each keeps its height above it."""

    def surface(q):
        d, near = tree.query(q, k=6)
        w = 1 / (d + 0.3) ** 2
        w /= w.sum(-1, keepdims=True)
        n = unit((normal[near] * w[..., None]).sum(-2))
        return n, ((q - (skin[near] * w[..., None]).sum(-2)) * n).sum(-1)

    height = surface(v)[1]
    q = v + move
    for _ in range(3):
        n, now = surface(q)
        # Only the depth changes, so the front view keeps the asked position.
        q[..., 2] += (height - now) / np.maximum(n[..., 2], 0.4)
    return q


# The visible brow in the front photo of claudia-reference-sheet.png. Distance
# outwards from the pupil, lower edge, upper edge (both above the pupil) and the
# share of skin that the hair covers. The orange strand hides 9 to 18.
PHOTO = np.array([
    (-21.2, 9.1, 14.2, 0.20),
    (-18.6, 9.2, 15.3, 0.36),
    (-14.9, 10.3, 17.0, 0.50),
    (-11.3, 11.3, 18.1, 0.62),
    (-7.6, 11.8, 18.6, 0.69),
    (-3.9, 12.4, 19.2, 0.76),
    (-0.2, 13.1, 19.4, 0.79),
    (3.5, 13.7, 19.6, 0.81),
    (7.9, 14.1, 19.8, 0.82),
    (19.3, 15.4, 19.5, 0.88),
    (21.9, 15.5, 19.4, 0.89),
    (25.5, 15.7, 19.0, 0.90),
    (28.5, 15.7, 18.4, 0.74),
    (31.0, 16.5, 17.8, 0.12),
])
# Photo units to head millimetres, and the tilt of the head in the photo.
SCALE, PUPIL, TILT = 0.9225, (31.36, 0.36), np.radians(8)
WEIGHT = 1.75


def photo(column, x):
    at = PUPIL[0] + SCALE * PHOTO[:, 0]
    return np.interp(x, at, PHOTO[:, column])


def match(v, r, skin, normal, tree, rng):
    """Fit one brow to the edges and the density of the one in the photo."""
    root = v[:, :1]
    size = 1 - 0.48 * ramp(41, 54, abs(root[..., 0])) * ramp(3, 7, length(v))[:, None]
    v = root + (v - root) * size[..., None]
    r = r * 0.80
    share = np.linspace(0, 1, 16)
    k = np.minimum((share * 5).astype(int), 4)
    f = share * 5 - k
    bins = np.arange(8, 64, 2.0)
    at = bins[:-1] + 1

    # Copy or drop hairs until every step along the brow is as full as there.
    cover = np.where((at > 11) & (at < 62), photo(3, at), 0)
    want = -np.log(1 - cover) * (photo(2, at) - photo(1, at)) * SCALE * 2 * WEIGHT
    for _ in range(5):
        px = abs(v[:, k, 0] * (1 - f) + v[:, k + 1, 0] * f)
        ink = (r[:, k] * (1 - f) + r[:, k + 1] * f) * 2 * length(v)[:, None] / 16
        have = np.histogram(px, bins, weights=ink)[0]
        rate = np.clip(want / np.maximum(have, 0.3), 0.3, 3)
        times = np.interp(px, at, rate).mean(1) ** 0.9
        times = np.floor(times + rng.random(len(v))).astype(int)
        pick = np.repeat(np.arange(len(v)), times)
        copy = np.r_[False, pick[1:] == pick[:-1]]
        q, r = v[pick], r[pick]
        move = rng.normal(0, 1, (len(q), 1, 3)) * (1.2, 1.1, 0) * copy[:, None, None]
        q = q[:, :1] + (q - q[:, :1]) * np.where(copy, rng.uniform(0.72, 1.06, len(q)), 1)[:, None, None]
        v = slide(q, move, skin, normal, tree)
        # Nothing runs past the end of the brow like a whisker.
        inside = abs(v[:, -1, 0]) < 60.5 - rng.exponential(1.0, len(v))
        v, r = v[inside], r[inside]

    # Now move both edges onto the traced ones.
    # Each hair near the underside ends at its own height, a few well below.
    count = len(v)
    drop = np.abs(rng.normal(0, 0.045, count)) + np.where(rng.random(count) < 0.06, rng.uniform(0.03, 0.10, count), 0)
    drop -= rng.uniform(0, 0.06, count)
    for turn_ in range(3):
        x = abs(v[..., 0])
        y = v[..., 1] * np.cos(TILT) - v[..., 2] * np.sin(TILT)
        edges = []
        for c in at:
            here = y[abs(x - c) < 1.8]
            edges.append(np.quantile(here, (0.06, 0.94)) if len(here) > 12 else (np.nan, np.nan))
        edges = np.array(edges)
        ok = np.isfinite(edges[:, 0])
        low, high = (np.interp(x, at[ok], np.convolve(np.pad(e, 1, mode="edge"), (0.25, 0.5, 0.25), "valid")) for e in edges[ok].T)
        t = (y - low) / np.maximum(high - low, 0.8)
        # Soft limits: an uneven underside and a few loose hairs on top.
        t = np.where(t < 0, -0.05 * (1 - np.exp(t / 0.05 * 0.5)), np.where(t > 1, 1 + 0.18 * (1 - np.exp((1 - t) / 0.18 * 0.7)), t))
        t = t - drop[:, None] * (1 - ramp(0.05, 0.50, t))
        goal = PUPIL[1] + SCALE * (photo(1, x) + t * (photo(2, x) - photo(1, x)))
        move = np.zeros_like(v)
        # Shift and lean each hair as a whole. Moving single points would kink it.
        lift = (goal - y) / np.cos(TILT)
        tilt = T - T.mean()
        lean = (lift * tilt).sum(1) / (tilt**2).sum()
        move[..., 1] = lift.mean(1)[:, None] + (lean * ramp(16, 28, x[:, 0]))[:, None] * tilt
        v = slide(v, move, skin, normal, tree)
    return v, r * (1 - 0.35 * ramp(54, 62, abs(v[..., 0])))


def brow(v, r, skin, normal, tree, rng):
    """One brow. It stays full, but the ends no longer share a clean edge."""

    def shifted(pick, move, size):
        # Slide copies of existing hairs over the skin to seed stray ones.
        q = v[pick] + move[:, None]
        near = tree.query(q[:, 0])[1]
        q -= (normal[near] * ((q[:, 0] - skin[near]) * normal[near]).sum(1, keepdims=True))[:, None]
        return q[:, :1] + (q - q[:, :1]) * size[:, None, None]

    # The source brow stops short of the one in the photo.
    move = np.zeros_like(v)
    move[..., 0] = np.sign(v[..., 0]) * 7.5 * ramp(37, 55, abs(v[..., 0]))
    v = slide(v, move, skin, normal, tree)
    x = abs(v[:, 0, 0])
    side = np.sign(v[:, 0, 0].mean())
    u = rng.uniform
    groups = []
    for pool, count, along, down, size in [
        (x < 19, 18, (-2.3, 0.8), (-1.4, 2.2), (0.34, 0.66)),
        (x > 45, 110, (-4.0, 6.0), (-1.3, 1.1), (0.30, 0.62)),
    ]:
        pick = rng.choice(np.flatnonzero(pool), count)
        move = np.stack([side * u(*along, count), u(*down, count), np.zeros(count)], 1)
        groups.append((shifted(pick, move, u(*size, count)), r[pick] * 0.56))

    front, tail = ramp(23, 12, x), ramp(37, 50, x)
    middle = np.polyval(np.polyfit(x, v[:, 0, 1], 3), x)
    low = ramp(0.3, 2.6, middle - v[:, 0, 1])
    keep = rng.random(len(v)) > 0.01 + 0.07 * front + 0.03 * tail + 0.05 * low
    v, r, x, front, tail, low = (a[keep] for a in (v, r, x, front, tail, low))
    count = len(v)
    size = np.exp(rng.normal(0, 0.07 + 0.17 * tail + 0.06 * front, count))
    size *= 1 - 0.07 * front + 0.05 * tail - 0.08 * low
    root = v[:, :1]
    v = root + (v - root) * np.clip(size, 0.34, 1.28)[:, None, None]
    # No single hair should run past the end of the brow like a whisker.
    far = length(v)
    v = root + (v - root) * np.minimum(1, (14.5 - 0.9 * tail - 2.5 * front) / far)[:, None, None]
    near = tree.query(v[:, 0])[1]
    phase = rng.uniform(0, 6.28, 2)
    tuft = 0.11 * np.sin(x * 1.9 + v[:, 0, 1] * 0.8 + phase[0]) + 0.07 * np.sin(x * 4.3 - v[:, 0, 1] * 1.7 + phase[1])
    angle = tuft * (0.45 + 0.35 * tail) + rng.normal(0, 0.04 + 0.04 * front + 0.045 * tail, count)
    stray = rng.random(count) < 0.02 + 0.03 * tail
    angle[stray] += (rng.normal(0, 0.40, count) * (1 - 0.35 * tail))[stray]
    v = turn(v, normal[near], angle)
    r = r * (rng.uniform(0.86, 1.08, count) * (1 - 0.08 * front - 0.08 * tail - 0.08 * low))[:, None]
    for q, thin in groups:
        near = tree.query(q[:, 0])[1]
        v = np.concatenate([v, turn(q, normal[near], rng.normal(0, 0.15, len(q)))])
        r = np.concatenate([r, thin * rng.uniform(0.75, 1.1, (len(q), 1))])
    return match(v, r, skin, normal, tree, rng)


def lashes(v, r, upper, rng):
    """One lid. Neighbouring hairs gather into uneven points, mostly at the outer end."""
    x = v[:, 0, 0]
    o = np.argsort(x)
    v, r, x = v[o], r[o], x[o]
    fit = [np.polyfit(x, v[:, 0, k], 5) for k in (1, 2)]
    along = unit(np.stack([np.ones(len(x))] + [np.polyval(np.polyder(f), x) for f in fit], 1))
    grid = np.linspace(x[0], x[-1], 400)
    line = np.stack([grid] + [np.polyval(f, grid) for f in fit], 1)
    arc = np.r_[0, np.cumsum(np.linalg.norm(np.diff(line, axis=0), axis=1))]
    s = np.interp(x, grid, arc)

    # The outer fan was the most regular part. Vary it the most.
    outer = ramp(31, 43, abs(x))

    gap = (0.85, 2.25) if upper else (0.95, 2.7)
    center = np.cumsum(rng.uniform(*gap, 80)) - 1
    center = center[center < s[-1] + 1]
    group = abs(s[:, None] + rng.normal(0, 0.13, (len(s), 1)) - center).argmin(1)
    n = len(center)
    reach = np.clip(np.exp(rng.normal(0.11 if upper else 0.04, 0.20 if upper else 0.26, n)), 0.66, 1.30)[group]
    reach = 1 + (reach - 1) * (0.45 + 0.65 * outer)
    lean = rng.normal(0, 0.15 if upper else 0.20, n)[group] * (0.5 + 0.7 * outer)
    tight = rng.uniform(0.35, 0.80, n)[group] * (0.7 + 0.55 * outer)
    lift = rng.normal(0, 0.09, n)[group]
    # Keep the lash line full. Some of the points are a little thinner.
    count = len(v)
    full = rng.uniform(0.88, 1.0, n)[group] if upper else np.ones(count)

    fill = upper & (rng.random(count) < 0.08)
    keep = (rng.random(count) < full) | fill
    size = reach * rng.uniform(0.90, 1.08, count) * (1.04 + 0.10 * outer if upper else 1)
    size = np.where(fill, rng.uniform(0.30, 0.58, count), size)
    stray = rng.random(count) < 0.03 + 0.05 * outer
    tight = np.where(stray, 0, tight)
    lean = lean + rng.normal(0, 0.05, count) + np.where(stray, rng.normal(0, 0.30, count), 0)
    root = v[:, :1]
    d = (v - root) * size[:, None, None]
    span = np.linalg.norm(d[:, -1], axis=1)
    pull = (center[group] - s) * tight * 0.92
    d += along[:, None] * (pull[:, None] * T**1.15 + (lean * span)[:, None] * T**1.2)[..., None]
    up = unit(np.cross(along, unit(d[:, -1])))
    d += up[:, None] * ((lift + rng.normal(0, 0.035, count)) * span)[:, None, None] * (T**2)[None, :, None]
    thin = rng.uniform(0.86, 1.04, count)
    taper = 1 - (0.30 if upper else 0.18) * T**1.5
    if upper:
        # A hair that stands much taller than its neighbours also sticks up
        # from the closed lid. Keep the points within reach of each other.
        rise = d[:, -1, 1]
        typical = np.array([np.median(rise[(abs(s - q) < 3.2) & ~fill]) for q in s])
        tall = np.minimum(1, (1.22 + 0.16 * outer) * typical / np.maximum(rise, 0.1))
        d *= tall[:, None, None]
    return (root + d)[keep], (r * thin[:, None] * taper)[keep]


def loosen(kind, v, r, skin, normal, tree):
    v, r = resample(v, r)
    out = []
    for side in (-1, 1):
        rng = np.random.default_rng([kind, side + 1, 64])
        here = v[:, 0, 0] * side > 0
        if kind == 1:
            out.append(brow(v[here], r[here], skin, normal, tree, rng))
            continue
        above = v[:, 5, 1] > v[:, 0, 1]
        for upper in (True, False):
            pick = here & (above == upper)
            out.append(lashes(v[pick], r[pick], upper, rng))
    return tuple(np.concatenate(a) for a in zip(*out))


def main():
    import argparse
    import struct
    from pathlib import Path

    import pack
    import vellus

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("data", type=Path)
    parser.add_argument("output", type=Path, nargs="?")
    args = parser.parse_args()
    data = args.data.read_bytes()
    strands = struct.unpack_from("<I", data, 16)[0]
    count, indices = struct.unpack_from("<2I", data, 24)
    vertex = np.frombuffer(data, "<f4", count * 11, 36).reshape(-1, 11).astype(float)
    faces = np.frombuffer(data, "<u2", indices, 36 + count * 44).reshape(-1, 3).astype(int)
    end = len(data) - strands * vellus.CURVE.itemsize
    old = np.frombuffer(data, vellus.CURVE, strands, end)
    new = np.frombuffer(b"".join(pack.fringe_rows(args.work, vertex[:, :3], vertex[:, 3:6])), vellus.CURVE)
    head = bytearray(data[:end])
    fine = old[old["kind"] == 0]
    struct.pack_into("<I", head, 16, len(fine) + len(new))
    (args.output or args.data).write_bytes(bytes(head) + fine.tobytes() + new.tobytes())
    print("Brows and lashes", np.bincount(new["kind"])[1:], "replacing", np.bincount(old["kind"])[1:])


if __name__ == "__main__":
    main()
