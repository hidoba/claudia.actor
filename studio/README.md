# Claudia studio portrait

This modification adds a local portrait to [super-real by David Dalcu](https://github.com/ddalcu/super-real). It uses the original WebGPU render passes, Zig SIMD deformer, live rig, audio input, and face guide. The camera, lighting, clothing, eye and skin shading are adapted to the studio shot. The head has eyebrows and eyelashes, with no scalp hair.

## Build and view

Use Zig 0.17.1 and a WebGPU browser. The optional test also uses Node.js. From the repository root with the local asset pack present, run

```sh
zig build -Dclaudia install test
python3 -m http.server 8076 --bind 127.0.0.1 --directory zig-out/claudia
```

Open [the local portrait](http://127.0.0.1:8076/). Drag to orbit, scroll to zoom, or use Controls for expressions and views. The eyes follow the pointer. The normal `zig build` still produces the upstream portrait under `zig-out/web`.

## Preparing the private assets

The public source branch excludes the generated `core/claudia.bin` and `studio/textures/*.avif`. The built WebAssembly module includes the geometry. Keep the output folder with the private assets.

To regenerate the pack, use the Claudia export workstation with NumPy, SciPy, Numba, Pillow with AVIF support and its local native face evaluator. The packer reads the assembled character and studio snapshot once. The browser does not need a native plugin, Unreal, or a model server.

```sh
python3 studio/pack.py --work "$CLAUDIA/work" --base "$NEUTRAL_EXPORT" --runtime "$ASSEMBLED_SO"
```

- `--base` holds the matching neutral LOD0 `Face.json` and `Body.json` in world metres.
- `--runtime` is the trusted local face evaluator with initialize, load_skin, meta, raw, and evaluate_skin entry points.
- `--work` holds the gs175 rig package and blink exports, the studio165 and studio167 textures, the assembled170 torso transform, the cycles171 UV, material and garment exports, and the Brows167C and Sweep164 curves. The packer only reads these files.

The packer checks native neutral and independent blink poses against the exported meshes. It converts the original face topology into Super Real's millimetre space, binds brows and lashes to moving skin edges, and writes 54 named facial channels as sparse offsets. The live guide and audio controls operate on that linear blend. Nonlinear corrective shapes from combined MetaHuman expressions can look different. Studio lighting uses a directional key, spherical harmonic fill, corneal reflections and a shadowed wall. It approximates the original area lights.

The WebAssembly test checks the draw ranges, finite vertex and strand data, independent blinks, jaw opening, live head motion and restoration of the rest pose. No camera or microphone access is needed for these checks.
