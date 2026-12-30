"""Compare a range of the third expression take with its fixed-gate WebGPU render.
Run the fit from the RealDenseFace checkout with that package on PYTHONPATH.
Fit with flame2023_Open.pkl OUT_DIR SOURCE_MP4 RENDER_DIR [RENDER_DIR ...].
Score with --score model.npz SOURCE_NPZ RENDER_NPZ [RENDER_NPZ ...].
"""
import argparse
from pathlib import Path
import cv2
import numpy as np


def stream(path, start, end):
    # Both measurements use the centre square of the original 640 x 360 gate.
    if path.is_file():
        video = cv2.VideoCapture(str(path))
        video.set(cv2.CAP_PROP_POS_FRAMES, start-712)
        try:
            for n in range(start, end):
                ok, im = video.read()
                if not ok:
                    raise ValueError(f'Truncated clip at {n}')
                yield im[:, 140:500]
        finally:
            video.release()
    else:
        for n in range(start, end):
            im = cv2.imread(str(path / f'{n}.jpg'))
            # Area filter to the acquisition resolution before fitting.
            yield cv2.resize(im[:814], (318, 360), interpolation=cv2.INTER_AREA)


def fit(path, dest, predictor, solver, start, end):
    fields = ('vertex_coord', 'vertex_coord_log_var', 'vertex_depth', 'vertex_depth_log_var', 'face_bbox')
    frames = []
    for im in stream(path, start, end):
        w = (360-im.shape[1])//2
        im = cv2.copyMakeBorder(im, 0, 0, w, w, cv2.BORDER_REPLICATE)
        rgb = cv2.cvtColor(im, cv2.COLOR_BGR2RGB)
        obs = predictor.run(rgb, frames[-1].face_bbox) if frames else predictor.infer_image(rgb)
        frames.append(obs)
    data = {field: np.stack([getattr(o, field) for o in frames]) for field in fields}
    from common.types import InferenceOutput
    inputs = InferenceOutput(**data, image_width=360, image_height=360)
    camera = solver._build_config_camera(360, 360, float(np.degrees(2*np.arctan(.5/3.2))))
    fit = solver.fit_sequence(inputs, camera=camera)
    x = fit.x.detach().cpu().numpy().reshape(len(frames),118)
    assert np.isfinite(x).all()
    np.savez_compressed(dest, **data, x=x, identity=fit.identity.cpu().numpy().reshape(300),
                        frames=np.arange(start, end))
    print(path.name, len(frames), x.shape, flush=True)


def score(model, reference, renders):
    """Report the held smile. The reference determines the same vertex set for all runs."""
    with np.load(model) as mesh:
        basis = mesh['shapedirs'][:, :, 300:400] * 1000.0
        front = mesh['v_template'][:, 2] > .033
    with np.load(reference) as ref:
        indices = ref['frames']
        selected = np.flatnonzero((indices >= 1045) & (indices < 1072))
        if not np.array_equal(indices[selected], np.arange(1045, 1072)):
            raise ValueError('Need frames 1045 to 1071 for the held smile')
        anchor = selected[11]  # 44 s at 24 Hz
        front &= ref['vertex_coord_log_var'][anchor, :, 0] < -6
        uv = ref['vertex_coord'][selected]
        expressions = ref['x'][selected, :100]

    # Roll-corrected coordinates in the 416 x 320 inspection crop at 44 s.
    # These ellipses are specific to take 3. Exclude the earlier hand occlusion.
    c, s = np.cos(.356), np.sin(.356)
    x, y = ((uv[11] - [180, 180]) * 2.26 @ np.array([[c, s], [-s, c]]) + [258, 174]).T
    x = abs(x - 237)

    def region(u, v, w, h):
        return front & (((x-u)/w)**2 + ((y-v)/h)**2 < 1)

    lips = region(25, 231, 35, 21)
    corners = region(64, 214, 11, 11) | region(85, 216, 10, 14)
    cheeks = region(93, 155, 25, 29) | region(110, 207, 13, 22)
    groups = {'smile': lips | corners | cheeks, 'lips': lips, 'corners': corners,
              'cheeks': cheeks, 'eyes': region(71, 92, 42, 18)}
    print('render,region,frames,vertices,mean_projected_px,mean_expression_mm')
    for path in renders:
        with np.load(path) as take:
            if not np.array_equal(indices, take['frames']):
                raise ValueError(f'Frame mismatch for {path}')
            projection = take['vertex_coord'][selected] - uv
            delta = take['x'][selected, :100] - expressions
        # Apply the coefficient differences to one neutral FLAME basis. This
        # excludes identity and rigid rotations, including the jaw and eyes.
        shape = np.einsum('vcd,fd->fvc', basis, delta, optimize=True)
        for label, mask in groups.items():
            px = np.linalg.norm(projection[:, mask], axis=-1).mean()
            mm = np.linalg.norm(shape[:, mask], axis=-1).mean()
            print(f'{path.stem},{label},{len(selected)},{mask.sum()},{px:.4f},{mm:.4f}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('model',type=Path)
    parser.add_argument('out',type=Path)
    parser.add_argument('tracks',nargs='+',type=Path)
    parser.add_argument('--start',type=int,default=1015)
    parser.add_argument('--end',type=int,default=1072)
    parser.add_argument('--score', action='store_true',
                        help='CPU only. Pass model.npz, reference.npz and one or more fitted render NPZs.')
    args = parser.parse_args()
    if args.score:
        score(args.model, args.out, args.tracks)
        return
    import torch
    import common.fix_chumpy  # noqa: F401
    from tracker import (FaceBoxConfig, FLAMEConfig, GNFlameOptimizer, GNFlameOptimizerConfig,
                         RealDenseFaceInferenceConfig, RealDenseFaceInferencer, load_fitting_config)
    if not (736 <= args.start < args.end <= 1072):
        raise ValueError('Expected source frames from take 3')
    args.out.mkdir(exist_ok=True,parents=True)
    cv2.setNumThreads(1)
    if not torch.cuda.is_available() or torch.version.cuda is None:
        raise RuntimeError('NVIDIA CUDA required')
    print(torch.cuda.get_device_name(0), flush=True)
    fl = FLAMEConfig(flame_model_path=str(args.model),flame_assets_path="weights/flame/flame_assets.npz",
                     num_expressions=100)
    predictor = RealDenseFaceInferencer(
        RealDenseFaceInferenceConfig(model_config_path="configs/model/vitb.yaml",
            model_weights_path="weights/realdenseface/vitb.pth",flame=fl,device="cuda",compile_model=False),
        FaceBoxConfig(model_weights_path="weights/facebox/face_box.pth",device="cuda"))
    cfg = load_fitting_config("configs/fitting/video_offline.yaml", GNFlameOptimizerConfig,
                             flame=fl,device="cuda")
    solver = GNFlameOptimizer(cfg)
    with torch.inference_mode():
        for path in args.tracks:
            fit(path, args.out/(path.stem+'.npz'), predictor, solver, args.start, args.end)


if __name__ == '__main__':
    main()
