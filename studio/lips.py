"""Author the lip surface at 0.025 mm per texel.

The face atlas gives her lips about 400 x 160 texels of colour and a quarter of
that in the normal map, and no larger source exists. This patch covers just
that part of the atlas. Its furrows are laid out in millimetres on the surface
of the mesh, so they keep one width across the lip where the UVs are stretched.
"""

import struct
from pathlib import Path

import numpy as np
from scipy.interpolate import LinearNDInterpolator
from scipy.ndimage import gaussian_filter, map_coordinates
from scipy.spatial import cKDTree

ROOT = Path(__file__).resolve().parents[1]
# The same rectangle as LIPS in skin.wgsl.
LEFT, TOP, WIDTH, HEIGHT = 0.4, 0.536, 0.2, 0.1
SIZE = (1024, 2048)
SEAM = 0.586  # where the lips meet


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def face():
    """Rest positions and UVs of the full-resolution face."""
    data = (ROOT / "core/claudia.bin").read_bytes()
    parts, at = struct.unpack_from("<I", data, 4)[0], 20
    for _ in range(parts):
        _, nv, ni, shapes = struct.unpack_from("<4I", data, at)
        v = np.frombuffer(data, "<f4", nv * 11, at + 16).reshape(nv, 11)
        at += 16 + nv * 44 + ni * 2
        for _ in range(shapes):
            at += 36 + 8 * struct.unpack_from("<I", data, at + 32)[0]
        if nv == 24414:
            return v[:, :3].astype(float), v[:, 6:8].astype(float)
    raise ValueError("No face in claudia.bin")


def chart():
    """Distance in mm along and across the lip, and the mm per unit of UV."""
    pos, uv = face()
    near = (abs(uv[:, 0] - 0.5) < 0.13) & (abs(uv[:, 1] - SEAM) < 0.075)
    rows, cols = 256, 512
    u = LEFT + WIDTH * (np.arange(cols) + 0.5) / cols
    v = TOP + HEIGHT * (np.arange(rows) + 0.5) / rows
    grid = np.dstack(np.meshgrid(u, v))
    p = LinearNDInterpolator(uv[near], pos[near])(grid)
    du = np.linalg.norm(np.gradient(p, WIDTH / cols, axis=1), axis=2)
    dv = np.linalg.norm(np.gradient(p, HEIGHT / rows, axis=0), axis=2)
    # The lips fold inward near the seam. Nothing is drawn there, but its
    # lengths must not push the visible part of the pattern around.
    out = []
    for upper in (True, False):
        row = np.flatnonzero((v < 1178 / 2048) if upper else (v > 1222 / 2048))
        a, b = du.copy(), dv.copy()
        keep = row[-1] if upper else row[0]
        hidden = slice(keep + 1, rows) if upper else slice(0, keep)
        a[hidden], b[hidden] = a[keep], b[keep]
        a, b = gaussian_filter(a, (6, 14)), gaussian_filter(b, (6, 14))
        s = np.cumsum(a, axis=1) * WIDTH / cols
        s -= s[:, cols // 2, None]
        t = np.cumsum(b, axis=0) * HEIGHT / rows
        t = abs(t - t[keep])
        out.append((s, t, a, b))
    def full(x):
        y, x_ = np.indices(SIZE, float)
        return map_coordinates(x, [(y + 0.5) * rows / SIZE[0] - 0.5, (x_ + 0.5) * cols / SIZE[1] - 0.5],
                               order=1, mode="nearest")
    return [[full(x) for x in half] for half in out]


def noise(rng, s, t, across, along):
    """Smooth noise around 0 with the given wavelengths in mm."""
    table = rng.standard_normal((256, 256))
    return map_coordinates(table, [t / along + 128, s / across + 128], order=3, mode="wrap")


def cells(rng, s, t, across, along):
    """Distance in mm to the border between packed cells, and a value per cell."""
    rows, cols = int(44 / along), int(150 / across)
    y, x = np.mgrid[:rows, :cols].astype(float)
    # Stagger the rows, then scatter the centres.
    x += 0.5 * (y % 2) + rng.uniform(-0.36, 0.36, x.shape) - cols / 2
    y += rng.uniform(-0.42, 0.42, y.shape) - 3
    points = np.column_stack([x.ravel(), y.ravel()])
    where = np.column_stack([(s / across).ravel(), (t / along).ravel()])
    d, near = cKDTree(points).query(where, k=2, workers=4)
    gap = np.linalg.norm(points[near[:, 0]] - points[near[:, 1]], axis=1)
    border = across * (d[:, 1] ** 2 - d[:, 0] ** 2) / (2 * gap)
    return border.reshape(s.shape), rng.random(len(points))[near[:, 0]].reshape(s.shape)


def lip(rng, s, t):
    """Relief in mm, and how deep inside a furrow each texel lies (0-1)."""
    # Wander a little, so no two furrows run parallel.
    bent = s + 0.20 * noise(rng, s, t, 5.0, 3.4) + 0.05 * noise(rng, s, t, 0.9, 1.1)
    down = t + 0.35 * noise(rng, s, t, 1.3, 2.4)
    relief, furrow = np.zeros_like(s), np.zeros_like(s)
    # Long pads between the main furrows, short ones on top of them, and the
    # fine lozenges of the skin itself.
    for across, along, depth, width, mark in [
        (1.25, 6.0, 0.050, 0.075, 0.80),
        (0.62, 2.0, 0.028, 0.055, 0.50),
        (0.21, 0.32, 0.0080, 0.030, 0.20),
    ]:
        border, value = cells(rng, bent, down, across, along)
        amount = depth * smooth(-1.5, 1.3, noise(rng, s, t, 2.4 * across, 0.6 * along))
        cut = np.exp(-border / width)
        relief -= amount * (cut + 0.55 * np.exp(-border / (4 * width)) + 0.25 * value)
        furrow += mark * amount / depth * cut
    relief = gaussian_filter(relief, 1.1) + 0.0010 * noise(rng, s, t, 0.11, 0.12)
    return relief, np.clip(gaussian_filter(furrow, 0.8), 0, 1)


def planes():
    """Slope in x and y, pigment and furrow, each 0-1."""
    rng = np.random.default_rng(586)
    v = TOP + HEIGHT * (np.arange(SIZE[0]) + 0.5)[:, None] / SIZE[0]
    u = LEFT + WIDTH * (np.arange(SIZE[1]) + 0.5)[None] / SIZE[1]
    result = np.zeros((*SIZE, 4))
    for upper, (s, t, du, dv) in zip((True, False), chart()):
        relief, furrow = lip(rng, s, t)
        x = -np.gradient(relief, WIDTH / SIZE[1], axis=1) / du
        y = np.gradient(relief, HEIGHT / SIZE[0], axis=0) / dv
        blotch = 0.6 * noise(rng, s, t, 1.9, 2.6) + 0.4 * noise(rng, s, t, 0.5, 0.7)
        half = (v < SEAM) if upper else (v >= SEAM)
        # Wet skin inside the mouth is smooth.
        dry = smooth(1188, 1172, v * 2048) if upper else smooth(1210, 1222, v * 2048)
        edge = smooth(0.1, 0.088, abs(u - 0.5)) * dry
        plane = np.dstack([x, y, 0.16 * blotch, furrow]) * edge[:, :, None]
        result += plane * half[:, :, None]
    slope = np.clip(0.5 * result[:, :, :2], -0.49, 0.49)
    return [128 / 255 + slope[:, :, 0], 128 / 255 + slope[:, :, 1],
            np.clip(0.5 + result[:, :, 2], 0, 1), 1 - result[:, :, 3]]


if __name__ == "__main__":
    from pack import save

    for channel, plane in zip("xyzw", planes()):
        save("lips-" + channel, plane, 86)
