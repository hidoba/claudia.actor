"""Pack the private, GNM-derived Studio v10 performance and its fixed-camera solve."""

import argparse
import ctypes as ct
import io
import json
import struct
import subprocess
import wave
import zipfile
from pathlib import Path

import numpy as np
from scipy.spatial.transform import Rotation
from pack import ROOT, head, read

BONES = ("spine_04", "neck_01", "neck_02", "head")
RANK = 36
FPS = 24
COUNT = 240


def bindings(data, names):
    # Native face binding v1. Use the actual skin weights for the neck
    # and propagate manual translations through the facial joint hierarchy.
    magic, version, nv, nb, nj, nvar, ns, _, _ = struct.unpack_from("<9I", data)
    assert (magic, version, nb) == (0x45524E4F, 1, len(names))
    offset = 36 + (nv * 3 + nb * 32) * 8 + nj * 40
    parents = np.frombuffer(data, "<i4", nb, offset)
    offset += (nb + nj + nvar) * 4
    vertices = np.frombuffer(data, "<i4", ns, offset)
    joints = np.frombuffer(data, "<i4", ns, offset + 4 * ns)
    weights = np.frombuffer(data, "<f8", ns, offset + 8 * ns)
    assert parents[0] == -1 and np.all(parents[1:] < np.arange(1, nb))
    group = np.zeros(nb, int)
    for i, name in enumerate(names):
        group[i] = BONES.index(name) if name in BONES else group[parents[i]]
    skin = np.zeros((nv, 4))
    np.add.at(skin, (vertices, group[joints]), weights)
    assert np.max(abs(skin.sum(1) - 1)) < .001

    def translate(offsets):
        movement = np.zeros((nb, 3))
        for name, vec in offsets.items():
            movement[names.index(name)] = vec
        for i in range(1, nb):
            movement[i] += movement[parents[i]]
        delta = np.zeros((nv, 3))
        np.add.at(delta, vertices, weights[:, None] * movement[joints])
        return delta * 10  # Unreal cm to mm

    return skin, translate


def expressions(work, runtime, track):
    mesh = read(work / "gs175/meshes/neutral/Face.json")
    package = work / "gs175/rig/native/package"
    assets = read(package / "identity.json")["identityAssets"]
    library = ct.CDLL(str(runtime.resolve()))
    library.meta.restype = ct.c_char_p
    library.raw.restype = ct.POINTER(ct.c_float)
    library.evaluate_skin.restype = ct.POINTER(ct.c_double)
    behavior, binding = [(package / assets[k]["uri"]).read_bytes() for k in ("behavior", "binding")]
    if not library.initialize(behavior, len(behavior)) or not library.load_skin(binding, len(binding)):
        raise ValueError("Native rig could not load Claudia")
    names = [b["name"] for b in mesh["evaluated_bones"]]
    skin, translate = bindings(binding, names)
    controls = json.loads(library.meta())["controls"]
    control_id = {n.replace("CTRL_expressions.", "CTRL_expressions_"): i for i, n in enumerate(controls)}
    raw = np.ctypeslib.as_array(library.raw(), shape=(len(controls),))
    raw.fill(0)
    vertices = np.asarray(read(package.parent / "neutral.json")["vertices_world_m"])
    rest = np.ctypeslib.as_array(library.evaluate_skin(), shape=vertices.shape).copy()
    assert np.max(abs(rest - vertices)) < .0001
    tri = np.asarray(mesh["triangles"])
    materials = np.asarray(mesh["material_indices"])
    # Match the order of the packed parts. Globes use eye bones separately.
    ids = {i: np.unique(tri[materials == i]) for i in (0, 1, 5, 7)}
    neck_weights = skin[ids[0]]
    selected = np.concatenate(list(ids.values()))
    motion = np.empty((COUNT, len(selected), 3), np.float32)
    for i, frame in enumerate(track):
        raw.fill(0)
        for k, v in frame["face"].items():
            raw[control_id[k]] = v
        posed = np.ctypeslib.as_array(library.evaluate_skin(), shape=vertices.shape)
        shift = (posed - rest) * 1000 + translate(frame["offsets"])
        motion[i] = shift[selected][:, [0, 2, 1]]
    assert np.isfinite(motion).all()
    # Factor the 240 nonlinear solves into a small bank of 3D morphs.
    # Retain physical pose units and limit each coefficient to [-1, 1].
    matrix = motion.reshape(COUNT, -1)
    _, vectors = np.linalg.eigh(matrix @ matrix.T)
    axes = vectors[:, ::-1][:, :RANK].copy()
    scale = np.max(abs(axes), axis=0)
    coeff = axes / scale
    modes = (axes.T @ matrix) * scale[:, None]
    modes = modes.reshape(RANK, -1, 3)
    q = np.rint(modes * 1024)
    assert np.max(abs(q)) < 32768
    q[np.max(abs(q), axis=2) < 2] = 0
    diff = (coeff @ q.reshape(RANK, -1)) / 1024 - matrix
    error = np.linalg.norm(diff.reshape(COUNT, -1, 3), axis=2)
    print("3D solve error in mm, RMS / p99 / max", np.sqrt(np.mean(error**2)),
          np.percentile(error, 99), error.max())
    assert np.max(error) < .24
    return neck_weights, coeff, dict(zip(ids, np.split(q, np.cumsum([len(x) for x in ids.values()])[:-1], axis=1)))


def joints(base, positions):
    # Express each absolute, evaluated joint in the web mesh's basis.
    rows = []
    swap = np.eye(3)[[0, 2, 1]]
    for name in BONES:
        neutral = np.asarray(base["Body"][name])
        quat = np.array([p["body_rot"][name] for p in positions])
        rot = swap @ (Rotation.from_quat(quat).as_matrix() @ neutral[:3, :3]) @ swap
        q = Rotation.from_matrix(rot).as_quat()
        for i in range(1, len(q)):
            if np.dot(q[i-1], q[i]) < 0:
                q[i] *= -1
        xyz = head(np.array([p["body"][name] for p in positions]) * 10)
        rows.extend([q, xyz])
    return np.column_stack(rows)


def enamel(track):
    # Studio169 material curves from Oral165. The lighting adjustments
    # are part of the take, separate from the reconstructed jaw pose.
    rows = []
    for i in range(COUNT):
        f = track[f"p{i:03}"]
        assert f["source_frame"] == i
        def value(key):
            return f["face"].get("CTRL_expressions_"+key, 0)
        def pair(key):
            return (value(key+"L")+value(key+"R"))*.5
        reveal = np.clip((pair("mouthCornerPull")-.32)/.65,0,1)
        opened = np.clip((value("jawOpen")-.155)/.15,0,1)
        rounded = np.clip((pair("mouthLipsPurseU")-.17)/.22,0,1)
        bounce = f.get("dental_bounce",0)
        shade = f.get("dental_shade",0)
        rows.append([1.018+.056*reveal-.047*opened-.075*rounded+.16*bounce-shade,
                     1.63-.43*reveal+.07*opened+.39*rounded-.57*bounce])
    assert np.isfinite(rows).all()
    np.asarray(rows,"<f4").tofile(ROOT / "core/enamel.bin")


def pack(studio, runtime):
    with zipfile.ZipFile(studio / "Claudia-Studio-Fixed-Camera-Motion.zip") as z:
        def entry(name):
            return z.read("ClaudiaStanding/" + name)

        solve = json.loads(entry("standing.json"))
        base = json.loads(entry("base/base.json"))
        poses = [json.loads(row) for row in entry("master/positions.jsonl").splitlines()]
    with zipfile.ZipFile(studio / "Claudia-Studio-v10-Motion.zip") as z:
        original = json.loads(z.read("track.json"))
        with np.load(io.BytesIO(z.read("gnm-keyframes.npz"))) as gnm:
            assert np.array_equal(gnm["frame"], np.arange(0, COUNT, 3))
            assert np.isfinite(gnm["expression"]).all()
    enamel(original)
    track = [solve["track"][f"p{i:03}"] for i in range(COUNT)]
    assert len(poses) == COUNT and solve["fps"] == FPS and solve["size"] == [720, 960]
    for i, (t, p) in enumerate(zip(track, poses)):
        assert p["frame"] == t["source_frame"] == i
        assert np.allclose(p["camera"], solve["camera"])
        assert all(t[k] == original[f"p{i:03}"][k] for k in ("face", "eyes", "offsets"))
        assert (t["fx"], t["cx"], t["cy"]) == (3120, 360, 500)
    neck, coeff, modes = expressions(studio / "work", runtime, track)
    curves = np.array([[t["face"]["CTRL_expressions_" + control + s]
                        for control in ("eyeBlink", "eyeLookUp") for s in "RL"] for t in track])
    keys = np.column_stack([joints(base, poses),
                            np.radians([np.ravel(t["eyes"]) for t in track]), curves,
                            np.radians([[t["swing"], t["sway"]] for t in track]), coeff])
    assert keys.shape == (COUNT, 38 + RANK) and np.isfinite(keys).all()
    pivot = head(np.array([base["Body"][k][3][:3] for k in BONES]) * 10)
    assert np.allclose(solve["basis"], [[1,0,0],[0,.029666244,-.99955986],[0,-.99955986,-.029666244]])
    assert np.allclose(solve["camera"], [-.3675273,131.4436597,157.8626282])
    data = io.BytesIO()
    data.write(struct.pack("<4s3I", b"GNM1", COUNT, FPS, RANK))
    data.write(pivot.astype("<f4").tobytes())
    data.write(keys.astype("<f4").tobytes())
    mixed = np.where(neck[:, 3] < .99999)[0]
    data.write(struct.pack("<I", len(mixed)))
    for i in mixed:
        data.write(struct.pack("<I3f", i, *neck[i, :3]))
    for slot in (0, 1, 5, 7):
        data.write(struct.pack("<I", modes[slot].shape[1]))
        for mode in modes[slot]:
            idx = np.nonzero(np.any(mode, axis=1))[0]
            data.write(struct.pack("<I", len(idx)))
            data.write(np.column_stack([idx, mode[idx]]).astype("<i2").tobytes())
    audio = ROOT / "studio/performance.wav"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-nostdin", "-i", str(studio / "Claudia-Studio-v10.mp4"),
                    "-map", "0:a:0", "-t", "10", "-c:a", "pcm_s16le", "-ar", "48000", str(audio)], check=True)
    with wave.open(str(audio)) as clip:
        assert clip.getnframes() == 480000
    print("Motion bytes", (ROOT / "core/performance.bin").write_bytes(data.getvalue()), "neck vertices", len(mixed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--studio", type=Path, required=True)
    parser.add_argument("--runtime", type=Path, required=True)
    args = parser.parse_args()
    pack(args.studio, args.runtime)
