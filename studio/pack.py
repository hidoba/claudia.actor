"""Bake the studio exports into Super Real's rest meshes and OpenXR morphs.

All data stays local. Run from the repository root, see studio/README.md.
"""

import argparse
import ctypes as ct
import json
import struct
from pathlib import Path

import numpy as np
from numba import njit
from PIL import Image
from scipy.interpolate import LinearNDInterpolator
from scipy.spatial import cKDTree
from scipy.spatial.transform import Rotation

import fringe
import lips
import vellus

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "studio/textures"
# Super Real uses millimetres, y up, z toward the viewer. Keep the native
# vertex order across all the controls and UV seams.
ORIGIN = np.array([1.0, 100.0, 1623.0])


def read(path):
    return json.loads(path.read_bytes())


def head(mm):
    return (mm - ORIGIN)[:, [0, 2, 1]]


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def unit(x):
    return x / np.maximum(np.linalg.norm(x, axis=-1, keepdims=True), 1e-10)


def normals(p, t):
    # Weld only for shading. UV seams must keep their separate vertices.
    a, b, c = p[t].transpose(1, 0, 2)
    face = np.cross(b - a, c - a)
    _, inv = np.unique(p.round(4), axis=0, return_inverse=True)
    inv = inv.ravel()
    total = np.zeros_like(p)
    for idx in t.T:
        np.add.at(total, inv[idx], face)
    n = unit(total[inv])
    n[np.linalg.norm(n, axis=1) < 0.5] = [0, 0, 1]
    return n


@njit
def visibility(p, n, tri):
    # Orthographic depth probes for local contact, in millimetres. Limit the
    # range so the open jaw, eyelids and shoulders don't carry a baked shadow.
    lit = np.zeros(len(p))
    total = np.zeros(len(p))
    size = 1280
    zbuf = np.empty((size, size), np.float32)
    for k in range(72):
        y = 2 * (k + 0.5) / 72 - 1
        radius = np.sqrt(1 - y * y)
        u, v = np.cos(k * 2.39996323), np.sin(k * 2.39996323)
        M = np.array(
            [[v, -u * y, u * radius], [0.0, radius, y], [-u, -v * y, v * radius]]
        )
        q = p @ M
        q[:, 0:2] = q[:, 0:2] * 2.1 + size * 0.5
        zbuf.fill(-1e6)
        for a, b, c in tri:
            x, y, z = q[a]
            ux, uy, uz = q[b, 0] - x, q[b, 1] - y, q[b, 2] - z
            vx, vy, vz = q[c, 0] - x, q[c, 1] - y, q[c, 2] - z
            det = ux * vy - uy * vx
            if abs(det) < 1e-8:
                continue
            for j in range(
                max(0, int(np.ceil(y + min(0.0, uy, vy)))),
                min(size, int(y + max(0.0, uy, vy)) + 1),
            ):
                for i in range(
                    max(0, int(np.ceil(x + min(0.0, ux, vx)))),
                    min(size, int(x + max(0.0, ux, vx)) + 1),
                ):
                    s = ((i - x) * vy - (j - y) * vx) / det
                    t = (ux * (j - y) - uy * (i - x)) / det
                    if min(s, t, 1 - s - t) >= 0:
                        zbuf[j, i] = max(zbuf[j, i], z + uz * s + vz * t)
        for i in range(len(p)):
            co = n[i, 0] * M[0, 2] + n[i, 1] * M[1, 2] + n[i, 2] * M[2, 2]
            if co < 0.05:
                continue
            x, y, z = q[i]
            if 0 <= x < size - 0.5 and 0 <= y < size - 0.5:
                d = zbuf[round(y), round(x)] - z
                total[i] += co
                lit[i] += co * (1.0 if d * co < 0.35 else min(1.0, d / 28.0))
    return lit / np.maximum(total, 0.01)


def controls():
    # Project MetaHuman controls onto the channel names consumed by rig.zig.
    result = {
        "jaw_drop": {"jawOpen": 0.85},
        "jaw_sideways_left": {"jawLeft": 1},
        "jaw_sideways_right": {"jawRight": 1},
        "jaw_thrust": {"jawFwd": 1},
        "mouth_left": {"mouthLeft": 1},
        "mouth_right": {"mouthRight": 1},
        "chin_raiser_b": {"jawChinRaiseDL": 1, "jawChinRaiseDR": 1},
        "chin_raiser_t": {"jawChinRaiseUL": 1, "jawChinRaiseUR": 1},
    }
    for side in "LR":
        for name, targets in {
            "brow_lowerer": {"browDown": 0.85},
            "cheek_puff": {"mouthCheekBlow": 1},
            "cheek_raiser": {"eyeCheekRaise": 0.75},
            "cheek_suck": {"mouthCheekSuck": 1},
            "dimpler": {"mouthDimple": 1},
            "eyes_closed": {"eyeBlink": 1},
            "eyes_look_up": {"eyeLookUp": 1},
            "eyes_look_down": {"eyeLookDown": 1},
            "eyes_look_left": {"eyeLookLeft": 1},
            "eyes_look_right": {"eyeLookRight": 1},
            "inner_brow_raiser": {"browRaiseIn": 1},
            "outer_brow_raiser": {"browRaiseOuter": 1},
            "lid_tightener": {"eyeLidPress": 0.46, "eyeSquintInner": 0.32},
            "lip_corner_depressor": {"mouthCornerDepress": 0.82},
            "lip_corner_puller": {"mouthCornerPull": 0.82, "mouthDimple": 0.12},
            "lip_pressor": {"mouthPressU": 0.77, "mouthPressD": 0.77},
            "lip_pucker": {
                "mouthLipsPurseU": 0.57,
                "mouthLipsPurseD": 0.57,
                "mouthFunnelU": 0.5,
                "mouthFunnelD": 0.48,
            },
            "lip_stretcher": {"mouthStretch": 0.75},
            "lip_tightener": {"mouthLipsTightenU": 1, "mouthLipsTightenD": 1},
            "lower_lip_depressor": {"mouthLowerLipDepress": 0.68},
            "nose_wrinkler": {"noseWrinkle": 1},
            "upper_lid_raiser": {"eyeWiden": 0.7},
            "upper_lip_raiser": {"mouthUpperLipRaise": 0.66},
        }.items():
            result[name + "_" + side.lower()] = {
                k + side: v for k, v in targets.items()
            }
        for suffix, prefix, lip in [("b", "D", "Lower"), ("t", "U", "Upper")]:
            key = "_" + side.lower() + suffix
            result["lip_funneler" + key] = {"mouthFunnel" + prefix + side: 1}
            result["lip_suck" + key] = {"mouth" + lip + "LipRollIn" + side: 0.8}
    return result


def morphs(w, runtime):
    package = w / "gs175/rig/native/package"
    assets = read(package / "identity.json")["identityAssets"]
    lib = ct.CDLL(str(runtime.resolve()))
    lib.meta.restype = ct.c_char_p
    lib.raw.restype = ct.POINTER(ct.c_float)
    lib.evaluate_skin.restype = ct.POINTER(ct.c_double)
    buffers = []
    for key, fn in [("behavior", lib.initialize), ("binding", lib.load_skin)]:
        data = (package / assets[key]["uri"]).read_bytes()
        buffers.append(data)
        if not fn(data, len(data)):
            raise ValueError(f"Unable to evaluate {key}")
    names = json.loads(lib.meta())["controls"]
    raw = np.ctypeslib.as_array(lib.raw(), shape=(len(names),))
    neutral = np.array(read(package.parent / "neutral.json")["vertices_world_m"])

    def pose(values):
        raw.fill(0)
        for target, weight in values.items():
            raw[names.index("CTRL_expressions." + target)] = weight
        return np.ctypeslib.as_array(lib.evaluate_skin(), shape=neutral.shape).copy()

    rest = pose({})
    assert np.max(np.linalg.norm(rest - neutral, axis=1)) < 0.0001
    result = {}
    for channel, values in controls().items():
        posed = pose(values)
        if "eyes_closed" in channel:
            source = (
                package.parents[1]
                / "meshes"
                / ("CTRL_expressions_" + next(iter(values)))
                / "Face.json"
            )
            truth = np.array(read(source)["vertices_world_m"])
            assert np.max(np.linalg.norm(posed - truth, axis=1)) < 0.0001
        result[channel] = (posed - rest)[:, [0, 2, 1]] * 1000
    return result


def cloth(w, name):
    # Undo the original shot's torso transform before binding to the live chest.
    rot, trans = read(w / "assembled170/track.json")["p000"]["torso"]
    src = np.load(w / f"cycles171/p000/{name}.npz")
    v = src["pos"] * [100, -100, 100]
    rest = (v - np.array(trans) - [0, -0.27, 140.4]) @ Rotation.from_quat(
        rot
    ).as_matrix()
    p = head((rest + [0, 0, 142.0]) * 10)
    tri = src["tri"]
    # Preserve the trim separately. The fine knit is shaded procedurally.
    keep = tri[p[tri, 1].max(1) > -326]
    if name == "Binding":
        # Discard the submillimetre stitch tubes instead of welding them to
        # the facing. The three broad panels carry the actual rolled trim.
        from scipy.sparse import coo_matrix
        from scipy.sparse.csgraph import connected_components

        graph = coo_matrix(
            (np.ones(tri.size), (tri.ravel(), np.roll(tri, 1, 1).ravel())),
            shape=(len(p), len(p)),
        )
        _, component = connected_components(graph, directed=False)
        keep = keep[np.bincount(component)[component[keep[:, 0]]] > 10000]
    ids = np.unique(keep)
    grid = 2.35 if name == "Knit" else 1.65
    _, inv = np.unique(np.rint(p[ids] / grid).astype(int), axis=0, return_inverse=True)
    inv = inv.ravel()
    # Do not let the interior decimator scallop the armholes or neckline.
    edges = np.sort(
        np.vstack([keep[:, [0, 1]], keep[:, [1, 2]], keep[:, [2, 0]]]), axis=1
    )
    edges, counts = np.unique(edges, axis=0, return_counts=True)
    boundary = np.searchsorted(ids, np.unique(edges[counts == 1]))
    inv[boundary] = inv.max() + 1 + np.arange(len(boundary))
    _, inv = np.unique(inv, return_inverse=True)
    inv = inv.ravel()
    points = np.column_stack([np.bincount(inv, x) / np.bincount(inv) for x in p[ids].T])
    remap = np.zeros(len(p), int)
    remap[ids] = inv
    faces = remap[keep]
    faces = faces[(np.diff(np.sort(faces), axis=1) > 0).all(1)]
    faces = faces[np.unique(np.sort(faces), axis=0, return_index=True)[1]]
    return points, faces


def match_left_cheek(p, n):
    """Match the screen-left hollow to the right in Claudia's neutral head space."""
    x, y, z = p.T
    # The jaw's symmetry plane is x=1.61 mm before subtracting ORIGIN.
    # Sample around the curve of the cheek so the side wall is single-valued too.
    lateral = x - (1.61 - ORIGIN[0])
    radius = np.hypot(lateral, z + 64.)
    dx, dz = lateral / radius, (z + 64.) / radius
    arc = np.arctan2(abs(lateral), z + 64.) * 70.
    outside = (dx * n[:, 0] + dz * n[:, 2] > .5) & (radius > 49)
    right = outside & (x > 12) & (z > -73) & (y < -7) & (y > -74)
    other = LinearNDInterpolator(np.c_[arc[right], y[right]], radius[right])

    # Fade into the ear, the lower lid and the jaw. Leave the mouth corners
    # and their smile motion alone. Only fill where this cheek is deeper.
    weight = smooth(21, 32, -x) * smooth(-64, -49, z)
    weight *= smooth(-14, -24, y) * smooth(-63, -47, y)
    weight *= 1 - smooth(-46, -58, y) * smooth(39, 29, -x)
    i = outside & (weight > 0)
    lift = weight[i] * np.maximum(0, other(arc[i], y[i]) - radius[i])
    if not np.isfinite(lift).all() or lift.max(initial=0) > 4:
        raise ValueError("Unexpected Claudia cheek surface")
    fitted = p.copy()
    fitted[i, 0] += dx[i] * lift
    fitted[i, 2] += dz[i] * lift
    return fitted


def groom(w, skin, n, faces, fitted, uv):
    # The fine hairs grow on the fitted skin. Brows and lashes are curves.
    rows = [row.tobytes() for row in vellus.grow(fitted, normals(fitted, faces), uv, faces)]
    return rows + fringe_rows(w, skin, n)


def fringe_rows(w, skin, n):
    tree = cKDTree(skin)
    rows = []

    def curves(name, kind):
        with (w / (name + ".bin")).open("rb") as f:
            count, length = np.fromfile(f, "<i4", 2)
            v = head(
                np.fromfile(f, "<f4", count * length * 3).reshape(-1, 3) * 10
            ).reshape(count, length, 3)
            radius = np.fromfile(f, "<f4").reshape(count, length) * (
                4.2 if kind == 1 else 3.65
            )
        return v, radius

    for name, kind in [("Brows167C", 1), ("Sweep164", 2)]:
        v, radius = fringe.loosen(kind, *curves(name, kind), skin, n, tree)
        count = len(v)
        # The local x basis must be tangent and must not cross the lid seam.
        d, idx = tree.query(v[:, 0], k=14)
        root = idx[:, 0]
        along = skin[idx] - skin[root, None]
        flat = np.linalg.norm(np.cross(n[root, None], along), axis=2)
        same = (n[root, None] * n[idx]).sum(2)
        quality = flat / np.maximum(d, 0.03) * np.maximum(0, same) ** 3 / (1 + d * 0.3)
        edge = idx[np.arange(count), np.argmax(quality, axis=1)]
        assert np.all(quality.max(1) > 0.01)
        for i in range(count):
            rows.append(
                struct.pack(
                    "<3I24f", root[i], edge[i], kind, *v[i].ravel(), *radius[i]
                )
            )
    return rows


def geometry(w, source, runtime):
    base = read(source / "Face.json")
    face = head(np.array(base["vertices_world_m"]) * 1000)
    tri = np.array(base["triangles"])
    mat = np.array(base["material_indices"])
    uv = np.array(read(w / "cycles171/FaceUV.json")["uv_channels"][0])
    rig = morphs(w, runtime)
    parts = []
    for material, slots in [(0, [0]), (1, [3, 4]), (3, [1]), (2, [5]), (2, [7])]:
        t = tri[np.isin(mat, slots)]
        idx, inv = np.unique(t, return_inverse=True)
        t = inv.reshape(-1, 3)
        p = face[idx]
        n = normals(p, t)
        ao = np.ones(len(p))
        aux = np.zeros(len(p))
        weight = np.ones(len(p))
        if material == 0:
            fitted = match_left_cheek(p, n)
            strands = groom(w, p, n, t, fitted, uv[idx])
            p = fitted
            n = normals(p, t)
            lips = np.searchsorted(idx, [8444, 18636])
            assert list(idx[lips]) == [8444, 18636]
            assert n[p[:, 2].argmax(), 2] > 0.5
            ao = 0.45 + 0.55 * visibility(p, n, t)
            aux = 16 - 13 * smooth(50, 66, abs(p[:, 0])) * smooth(-55, -35, p[:, 1])
            weight = smooth(-184, -95, p[:, 1] + 0.28 * (p[:, 2] + 55))
        if material == 2:
            aux[:] = slots[0]
        shapes = {} if material == 1 else {key: d[idx] for key, d in rig.items()}
        parts.append(
            (material, p, n, np.column_stack([uv[idx], ao, aux]), weight, t, shapes)
        )
    body = read(source / "Body.json")
    p = head(np.array(body["vertices_world_m"]) * 1000)
    t = np.array(body["triangles"])
    idx, inv = np.unique(t[p[t, 1].min(1) > -321], return_inverse=True)
    p, t = p[idx], inv.reshape(-1, 3)
    # Negative u denotes shoulders, outside the face atlas.
    parts.append(
        (
            0,
            p,
            normals(p, t),
            np.tile([-1.0, 0.0, 1.0, 16.0], (len(p), 1)),
            np.zeros(len(p)),
            t,
            {},
        )
    )
    for k, name in enumerate(["Knit", "Binding"]):
        p, t = cloth(w, name)
        attrs = np.column_stack([p[:, 0], p[:, 1], np.ones(len(p)), np.full(len(p), k)])
        parts.append((5, p, normals(p, t), attrs, np.zeros(len(p)), t, {}))
    with (ROOT / "core/claudia.bin").open("wb") as file:
        file.write(struct.pack("<4s4I", b"CLD1", len(parts), *lips, len(strands)))
        for material, p, n, attrs, weights, t, shapes in parts:
            records = []
            for key, delta in shapes.items():
                # Sparse 1/512 mm signed offsets, by name to avoid enum drift.
                q = np.rint(delta * 512)
                active = np.where(np.max(np.abs(q), axis=1) >= 4)[0]
                if not len(active):
                    continue
                assert len(p) < 65536 and abs(q).max() < 32768
                records.append(
                    struct.pack("<32sI", key.encode(), len(active))
                    + np.column_stack([active, q[active]]).astype("<i2").tobytes()
                )
            print(
                "material",
                material,
                len(p),
                "vertices",
                len(t),
                "triangles",
                len(records),
                "morphs",
            )
            vertices = np.column_stack([p, n, attrs, weights])
            assert np.isfinite(vertices).all() and t.max() < len(p)
            file.write(struct.pack("<4I", material, len(p), t.size, len(records)))
            file.write(vertices.astype("<f4").tobytes())
            file.write(t.astype("<u2").tobytes())
            file.writelines(records)
        file.writelines(strands)


def save(name, value, quality=93):
    data = np.uint8(np.clip(value * 255 + 0.5, 0, 255))
    Image.fromarray(data).save(
        OUT / (name + ".avif"),
        quality=quality,
        subsampling="4:4:4",
        speed=7,
        max_threads=3,
    )


def surfaces(w, source):
    # The body occupies UDIM 1002, outside the face atlas. Match the exact
    # triangle subset in geometry(), including duplicate seam vertices.
    OUT.mkdir(exist_ok=True)
    body = read(source / "Body.json")
    atlas = read(w / "cycles171/BodyUV.json")
    assert atlas["triangles"] == body["triangles"]
    p = head(np.array(body["vertices_world_m"]) * 1000)
    t = np.array(body["triangles"])
    idx = np.unique(t[p[t, 1].min(1) > -321])
    uv = np.array(atlas["uv_channels"][0])[idx] - [2,0]
    assert np.all((uv[:,0] < 0) & (uv[:,0] >= -1))
    # Match the face part's shading normal at the 96 shared edge vertices,
    # leaving both UDIM coordinates and their original triangles intact.
    face = read(source / "Face.json")
    ft = np.array(face["triangles"])[np.array(face["material_indices"])==0]
    ids, inv = np.unique(ft, return_inverse=True)
    fp = head(np.array(face["vertices_world_m"])*1000)[ids]
    fn = normals(fp, inv.reshape(-1,3))
    distance, nearest = cKDTree(fp).query(p[idx])
    seam = distance < .25
    assert seam.sum() == 96
    merge = smooth(.25,21.,distance)
    edge = np.where(seam[:,None],fn[nearest],0.)
    np.column_stack([uv, merge, edge]).astype("<f4").tofile(ROOT / "core/shoulders.bin")
    for src, dst in [("body_diffuse", "body"), ("cycles171/T_EnamelStudio169", "enamel")]:
        with Image.open(w / (src+".png")) as tex:
            save(dst, np.asarray(tex.convert("RGB"),np.float32)/255,96)
    for name, channels in [("Normal","xy"), ("DetailNormal","zw")]:
        with Image.open(w / f"cycles171/T_Teeth_{name}.png") as tex:
            for i,ch in enumerate(channels):
                save("dental-"+ch, np.asarray(tex.getchannel(i),np.float32)/255,96)


def rgb(path, size):
    with Image.open(path.with_name(path.name + ".png")) as im:
        return np.asarray(im.convert("RGB").resize((size, size), Image.Resampling.LANCZOS), np.float32) / 255


def encode(v):
    return np.maximum(v, 0.0) ** (1 / 2.2)


# The base colour has a brown band painted from the corner of each nostril to
# the foot of the wing, and the cavity map repeats it. On the face it reads as
# a drawn line. (distance from the midline, row) in 2048 texels.
SILL = [(58, 1071), (80, 1069), (100, 1064), (115, 1055), (125, 1050), (140, 1046), (156, 1040)]


def clear_sill(value, width, feather):
    """Replace the band with the skin on both sides of it."""
    from scipy.ndimage import gaussian_filter

    size = len(value)
    y, x = np.mgrid[990:1110, 824:1224] + 0.5
    u = abs(x - 1024)
    distance = np.full(x.shape, 1e9)
    for (ax, ay), (bx, by) in zip(SILL, SILL[1:]):
        dx, dy = bx - ax, by - ay
        t = np.clip(((u - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy), 0, 1)
        distance = np.minimum(distance, np.hypot(u - ax - t * dx, y - ay - t * dy))
    step = 2048 // size
    mask = 1 - smooth(width, width + feather, distance)
    # Keep clear of the lower edge of the opening.
    mask *= smooth(1.16, 1.3, np.hypot((u - 78) / 36, (y - 1030) / 27))
    mask = mask.reshape(120 // step, step, 400 // step, step).mean((1, 3))
    region = (slice(990 // step, 1110 // step), slice(824 // step, 1224 // step))
    part = value[region]
    flat = part.reshape(*part.shape[:2], -1)
    known = np.maximum(1 - mask, 1e-4) ** 2
    # Only borrow from skin. The opening itself is much darker.
    yy, xx = y[::step, ::step], abs(x[::step, ::step] - 1024)
    known = known * (np.hypot((xx - 78) / 42, (yy - 1028) / 35) > 1)
    sigma = 11 / step
    fill = np.dstack([gaussian_filter(flat[:, :, c] * known, sigma) for c in range(flat.shape[2])])
    fill /= np.maximum(gaussian_filter(known, sigma), 1e-6)[:, :, None]
    flat += (fill - flat) * mask[:, :, None]
    value[region] = flat.reshape(part.shape)
    return value


def clear_nostril(value, hole=False):
    """Replace the rings painted around each nostril with one soft gradient.

    The base colour has a brown arch over the opening and a second ring under
    it. The normal map has a raised ridge and ripples inside the same ring. At
    eye level they look like lines drawn on the rim. Shadow and occlusion
    already shade the opening.
    """
    from scipy.ndimage import gaussian_filter

    step = 2048 / len(value)
    region = (slice(int(940 / step), int(1116 / step)), slice(int(824 / step), int(1224 / step)))
    part = value[region]
    flat = part.reshape(*part.shape[:2], -1)
    y, x = (np.mgrid[: part.shape[0], : part.shape[1]] + 0.5) * step
    u, y = abs(x + 824 - 1024), y + 940
    ring = np.hypot((u - 80) / 46, (y - 1026) / 37)
    known = smooth(1.02, 1.3, ring) + 1e-5
    # The atlas ends below the outer corner of the wing.
    fill = np.dstack([gaussian_filter(flat[:, :, c] * known, 13 / step) for c in range(flat.shape[2])])
    fill /= gaussian_filter(known, 13 / step)[:, :, None]
    if hole:
        depth = smooth(0.84, 0.30, np.hypot((u - 80) / 46, (y - 1028) / 37))[:, :, None]
        fill *= (1 - depth) + depth * np.array([0.20, 0.060, 0.045])
    flat += (fill - flat) * (1 - smooth(1.0, 1.3, ring))[:, :, None]
    value[region] = flat.reshape(part.shape)
    return value


def clear_muzzle(skin):
    """Even out the skin around the lips.

    The studio base color has a grey, streaked patch above each lip corner
    and a green rim under the lower lip. A smile stretches both and they
    read as stubble. Borrow the tone from the chin and cheeks around them
    and keep part of the fine detail.
    """
    from scipy.ndimage import gaussian_filter, median_filter

    region = (slice(1000, 1480), slice(660, 1388))
    part = skin[region]
    v, u = (np.mgrid[1000:1480, 660:1388] + 0.5) / 2048
    side = abs(u - 0.5)
    ring = np.hypot(side, (v - 0.586) * 1.5)
    redness = part[:, :, 1] / np.maximum(0.01, part[:, :, 0])
    lips = smooth(0.118, 0.098, np.hypot(side, (v - 0.586) * 1.95)) * smooth(0.50, 0.36, gaussian_filter(redness, 3))
    nose = smooth(0.098, 0.082, side) * smooth(0.532, 0.518, v)
    weight = smooth(0.176, 0.128, ring) * (1 - nose)
    known = smooth(0.118, 0.140, ring) * smooth(0.215, 0.18, ring) * (1 - smooth(0.112, 0.092, side) * smooth(0.55, 0.53, v)) + 1e-5
    tone = np.dstack([median_filter(part[:, :, c], 9) for c in range(3)])
    fill = np.dstack([gaussian_filter(tone[:, :, c] * known, 46) for c in range(3)])
    fill /= gaussian_filter(known, 46)[:, :, None]
    # Blur within the skin only, so the lips don't bleed into the detail.
    dry = (1 - lips) ** 2 + 1e-4
    soft = np.dstack([gaussian_filter(part[:, :, c] * dry, 5) for c in range(3)]) / gaussian_filter(dry, 5)[:, :, None]
    fine = np.clip(part / np.maximum(soft, 0.01), 0.75, 1.15)
    even = fill * (1 + 0.45 * (fine - 1))
    part += (even - part) * (weight * (1 - lips))[:, :, None]
    # The source edge runs through ochre. Blend straight from lip to skin.
    inside = lips**3 + 1e-4
    rose = np.dstack([gaussian_filter(part[:, :, c] * inside, 7) for c in range(3)]) / gaussian_filter(inside, 7)[:, :, None]
    core = smooth(0.86, 0.995, gaussian_filter(lips, 3))[:, :, None]
    edge = even + (rose + (part - rose) * core - even) * lips[:, :, None]
    part += (edge - part) * weight[:, :, None] * (1 - core)
    return skin


def face_maps(w):
    OUT.mkdir(exist_ok=True)
    # Keep the UE UVs. The browser decodes albedo in sRGB and samples the
    # four detail channels as independent linear planes.
    # Lip174 is the corrected studio atlas. Its basename is shared with
    # the old atlas, but the transition at the Cupid's bow is different.
    skin = rgb(w / "studio174/Skin167_B6", 2048) ** 2.2
    # Tint the lip once in linear light. A second threshold on the tinted
    # colour in the fragment shader used to brighten the upper lip border.
    v, u = np.ogrid[0:1:2048j, 0:1:2048j]
    ratio = skin[:, :, 1] / np.maximum(0.01, skin[:, :, 0])
    mask = smooth(0.104, 0.074, np.hypot(u - 0.5, (v - 0.586) * 1.95)) * smooth(0.45, 0.19, ratio)
    upper = smooth(0.581, 0.559, v)
    rose = skin * [1.095, 0.572, 0.456] + [0.018, 0.05, 0.05]
    rose *= 1 + upper[:, :, None] * [0.0, 0.25, 0.19]
    skin += (rose - skin) * mask[:, :, None]
    # Keep the rose-to-skin transition neutral. The source blue channel
    # falls off first here, which otherwise leaves a narrow orange fringe.
    border = 4 * mask * (1 - mask) * upper
    skin += border[:, :, None] * [0.028, 0.026, 0.044]
    save("skin-albedo", encode(clear_nostril(clear_sill(clear_muzzle(skin), 7, 7), hole=True)), 98)
    # UE normal maps point along +v in green. Super Real uses -v.
    normal = clear_nostril(clear_sill(rgb(w / "studio165/OralNormal165", 1024), 6, 6))
    for i, channel in enumerate("xy"):
        save("skin-detail-" + channel, 128/255 + (1 - 2*i) * (normal[:, :, i] - 0.5), 98)
    wet = rgb(w / "cycles171/T_Vermilion", 1024)[:, :, 0]
    # The cavity red plane marks recesses and green marks ridges.
    cavity = rgb(w / "cycles171/T_Face_Editable_Cavity_8", 1024)[:, :, 0]
    from scipy.ndimage import gaussian_filter

    pits = cavity - gaussian_filter(cavity, 4)
    save("skin-detail-z", 0.395 - 0.078 * np.clip(wet * 2, 0, 1) + 0.11 * pits)
    save("skin-detail-w", clear_nostril(clear_sill(1 - 0.39 * np.maximum(pits, 0), 11, 5)), 96)


def textures(w, micro, source):
    from scipy.ndimage import gaussian_filter

    face_maps(w)

    # Independent tile at original resolution. Keep XY, recess and ridge
    # data linear through browser decoding, mip generation and filtering.
    def tile(asset):
        matches = [p for p in micro.glob(asset + "*.png") if p.stem == asset or p.stem.startswith(asset + "_")]
        if len(matches) != 1:
            raise ValueError(f"Expected one {asset} texture in {micro}")
        with Image.open(matches[0]) as im:
            assert im.size == (1024, 1024)
            return np.asarray(im.convert("RGB"), np.float32) / 255

    slopes = tile("T_SkinMicro3_N")
    relief = tile("T_skinMicro3_CAV")
    for i, channel in enumerate("xy"):
        plane = slopes[:, :, i]
        save("skin-micro-" + channel, 128/255 + (1 - 2*i) * (plane - plane.mean()), 96)
    save("skin-micro-z", relief[:, :, 0])
    save("skin-micro-w", relief[:, :, 1])
    surfaces(w, source)
    # Keep the 2x2 eye atlas. The MetaHuman B mask carries the radial
    # fibres in red and the secondary pattern in green. No flash or pupil
    # is painted on the iris, so both can respond to the live rig.
    eye = np.zeros((1024, 1024, 3), np.float32)
    y, x = (np.indices((512, 512), dtype=np.float32) - 255.5) / 256
    r = np.hypot(x, y)
    pattern = rgb(w / "cycles171/T_Iris_B_M", 512)
    fibre = (pattern[:, :, 0] - 0.44) * 1.48 + (pattern[:, :, 1] - 0.74) * 0.58
    density = (0.76 + 0.24 * smooth(0.24, 0.54, r)) * (1 + fibre)
    density *= 1 - 0.63 * smooth(0.67, 0.88, r)
    iris = density[:, :, None] * [0.094, 0.136, 0.188]
    eye[:512, :512] = iris
    eye[:512, 512:] = iris[:, ::-1]
    white = rgb(w / "cycles171/T_EyeSclera_D", 1024)[256:768, 256:768]
    veins = white - gaussian_filter(white, (3, 3, 0))
    eye[512:, :512] = np.clip(white + 0.95 * veins, 0, 1) ** 2.2 * [0.78, 0.85, 1.02]
    # V10 unfolds the lid pigment during a blink. Its complete variation
    # fits in the spare quadrant at native resolution. Two 256 x 128
    # patches per row, from closed to open, aligned with the face UVs.
    for row, name in enumerate(("Skin163", "Skin167_B2", "Skin167_B4", "Skin167_B6")):
        with Image.open(w / "studio174" / (name + ".png")) as im:
            if im.size != (2048, 2048):
                raise ValueError(f"{name} must be the 2048 studio atlas")
            for side, x0 in enumerate((640, 1152)):
                patch = im.crop((x0, 656, x0 + 256, 784)).convert("RGB")
                u, v = 512 + side * 256, 512 + row * 128
                eye[v:v+128, u:u+256] = (np.asarray(patch, np.float32) / 255) ** 2.2
    save("eye", encode(eye), 98)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--base", type=Path, required=True)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--micro", type=Path, required=True)
    args = parser.parse_args()
    geometry(args.work, args.base, args.runtime)
    textures(args.work, args.micro, args.base)
    for channel, plane in zip("xyzw", lips.planes()):
        save("lips-" + channel, plane, 86)
