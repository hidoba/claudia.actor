"""Run local GNM head regression and PCA-to-OpenXR on the six source takes (CPU)."""
import argparse
import json
from pathlib import Path
import cv2
import numpy as np
from ai_edge_litert.interpreter import Interpreter

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('model', type=Path)
    parser.add_argument('cache', type=Path)
    parser.add_argument('clips', type=Path, nargs='+')
    parser.add_argument('--stride', type=int, default=1)
    args = parser.parse_args()
    cv2.setNumThreads(1)
    gmr = Interpreter(str(args.model/'gmr/model.tflite'), num_threads=6)
    predict = gmr.get_signature_runner('inference')
    xr = Interpreter(str(args.model/'xr/model.tflite'), num_threads=1)
    xr.allocate_tensors()
    inp = xr.get_input_details()[0]['index']
    out = xr.get_output_details()[0]['index']
    names = json.loads((args.model/'xr/metadata.json').read_text())['output_expression_names']
    for path in args.clips:
        tag = path.stem.split('_')[-1]
        with np.load(args.cache/(tag+'.npz')) as observed:
            points = observed['lm'][:,:468,:2]
        lo, hi = points.min(1), points.max(1)
        vid = cv2.VideoCapture(str(path))
        values, rotations, indices = [], [], []
        for n in range(len(points)):
            ok, frame = vid.read()
            if not ok:
                raise ValueError(f'Truncated clip {path}')
            if n % args.stride and n+1 < len(points):
                continue
            center = (hi[n]+lo[n])*.5
            width = (hi[n]-lo[n]).max()*1.20
            affine = np.column_stack([np.eye(2)*(252/width), 126-center*(252/width)])
            crop = cv2.warpAffine(frame, affine, (252,252), borderMode=cv2.BORDER_REPLICATE)
            result = predict(color_image=cv2.cvtColor(crop,cv2.COLOR_BGR2RGB)[None])
            xr.set_tensor(inp,result['expression.coefficients'])
            xr.invoke()
            values.append(xr.get_tensor(out)[0])
            rotations.append(result['rotations.rotmats'][0])
            indices.append(n)
            if n % 120 == 0:
                print(tag,n,flush=True)
        vid.release()
        values = np.array(values)
        assert np.isfinite(values).all() and len(values[0]) == len(names)
        np.savez(args.cache/(tag+'-gnm.npz'), indices=indices, rotations=rotations,
                 **dict(zip(names,values.T)))

if __name__ == '__main__':
    main()
