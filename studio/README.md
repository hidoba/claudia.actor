# Claudia studio portrait

This modification adds a local portrait to [super-real by David Dalcu](https://github.com/ddalcu/super-real). It uses the original WebGPU render passes, Zig SIMD deformer, live rig, audio input, and face guide. The camera, lighting, clothing, eye and skin shading are adapted to the studio shot. Both Claudia builds include eyebrows and eyelashes.

## Build and view

Use Zig 0.17.1 and a WebGPU browser. The optional test also uses Node.js. With the local asset pack present, run these commands from the repository root for the studio bob and star clip.

```sh
zig build -Dhair install test
python3 -m http.server 8077 --bind 127.0.0.1 --directory zig-out/claudia-hair
```

Open [Claudia with hair](http://127.0.0.1:8077/). **Controls → Hair** switches between Full (24,576 curves), Light (12,288 curves), and Off. **Turn** orbits the camera. **Shake** and **Nod** move the head and the hair tips. Use **Skin** for a 3.55× close-up or **Cheek L** and **Cheek R** for angled views. **Front** resets the camera.

To leave scalp hair and the clip out of the download, use the smaller build.

```sh
zig build -Dclaudia install test
python3 -m http.server 8076 --bind 127.0.0.1 --directory zig-out/claudia
```

Open [the local portrait](http://127.0.0.1:8076/). Drag to orbit, scroll to zoom, or use Controls for expressions and views. The eyes follow the pointer. The normal `zig build` still produces the upstream portrait under `zig-out/web`.

**Controls → Render resolution** reports actual canvas pixels and the percentage of native width. Claudia defaults to **Native**, which includes the screen's device pixel ratio. Select **Auto** to trade resolution for frame rate on slower hardware.

## Studio v10 performance

With the private motion and voice pack present, build and serve the animated portrait locally.

```sh
zig build -Dhair -Dperformance install test
python3 -m http.server 8084 --bind 127.0.0.1 --directory zig-out/claudia-hair
```

Select **Play v10** for the ten-second take. The original recording drives the clock, including while muted. Drag the timeline to inspect a pose, pause to orbit the 3D scene, or choose **Live** to return to the interactive rig. No webcam, microphone or inference server is needed for playback.

The take reuses the studio GNM face solve with its gaze, blink and lip corrections. The fixed-camera solve supplies the head, two neck joints and upper spine. Torso movement was estimated from the visible upper body. There is no lower-body capture. The WebGPU renderer interpolates between 240 poses at 24 fps and reskins the character on each display frame. The camera stays fixed until you move it. **Follow my face** uses the separate live GNM guide.

To regenerate the take on the export workstation, run the following after preparing the character assets. This step requires FFmpeg, the native evaluator, the matching `work/gs175` rig, `Claudia-Studio-v10-Motion.zip`, `Claudia-Studio-Fixed-Camera-Motion.zip` and `Claudia-Studio-v10.mp4` under the studio directory.

```sh
python3 studio/pack_performance.py --studio "$CLAUDIA" --runtime "$ASSEMBLED_SO"
```

The packer evaluates the corrected expressions, factors the animated mesh offsets into 36 sparse shapes, checks reconstruction error and writes `core/performance.bin` and `studio/performance.wav`. Keep both files and the resulting site private. The playback test exercises the compiled WebAssembly over the full take and checks camera stability, head scale, independent torso motion, blinks, speech, seeking and restoration of the live rig.

## Preparing the private assets

The public source branch excludes the generated `core/claudia.bin`, `studio/textures/*.avif`, and `studio/groom.bin`. The built WebAssembly module includes the geometry. Keep the output folder with the private assets.

To regenerate the pack, use the Claudia export workstation with NumPy, SciPy, Numba, Pillow with AVIF support and its local native face evaluator. The packer reads the assembled character and studio snapshot once. The browser does not need a native plugin, Unreal, or a model server.

```sh
python3 studio/pack.py --work "$CLAUDIA/work" --base "$NEUTRAL_EXPORT" --runtime "$ASSEMBLED_SO" --micro "$SKIN_TEXTURES"
python3 studio/pack_groom.py --work "$CLAUDIA/work"
```

- `--base` holds the matching neutral LOD0 `Face.json` and `Body.json` in world metres.
- `--runtime` is the trusted local face evaluator with initialize, load_skin, meta, raw, and evaluate_skin entry points.
- `--work` holds the gs175 rig package and blink exports, the studio165 normal, the corrected `studio174/Skin167_B6.png` base color, the assembled170 torso transform, the cycles171 UV, material and garment exports, and the Brows167C, Sweep164 and VellusFace curves. The packer only reads these files.
- `--micro` contains the MetaHuman skin tiles `T_SkinMicro3_N.png` and `T_skinMicro3_CAV.png` exported at the native 1024 × 1024 resolution. An underscore and export hash before the extension are also accepted.

The packer checks native neutral and independent blink poses against the exported meshes. It converts the original face topology into Super Real's millimetre space, binds brows and lashes to moving skin edges, and writes 62 named facial channels as sparse offsets. Eight channels move the eyelids with the gaze. The live guide and audio controls operate on that linear blend. Nonlinear corrective shapes from combined MetaHuman expressions can look different. The default camera matches the opening frame of Studio v10. The key light and shadow projection follow the camera, with spherical harmonic fill approximating the studio bounce.

The studio packer fills Claudia's screen-left cheek hollow to the depth of the opposite cheek in the neutral mesh. It carries the fine facial hairs with the surface and rebuilds the skin normals and ambient occlusion. Rebuild `core/claudia.bin` to apply the adjustment to both live and recorded poses. Existing motion and texture packs still work.

The WebAssembly test checks the draw ranges, finite vertex and strand data, independent blinks, jaw opening, live head motion and restoration of the rest pose. No camera or microphone access is needed for these checks.

## Eyes

The studio eye atlas uses the original `cycles171/T_Iris_B_M.png` fibre mask and `cycles171/T_EyeSclera_D.png` sclera. The fourth tile stores both eyelids from the 2048-pixel `studio174` textures `Skin163.png`, `Skin167_B2.png`, `Skin167_B4.png` and `Skin167_B6.png`. The two lids blend through these levels independently. Rebuild both the private geometry and texture packs when upgrading to the v10 eye shaders. The iris, pupil and flash reflection follow the cornea in real time. Off-axis refraction and soft shadows are approximations.

The lid occlusion and tear film follow the original animated meshes. The inner corner samples its rest position and the lower waterline uses the artist's U coordinate. Their highlights fade with each lid independently. Studio lashes draw over this film, with a soft contact shadow at the roots.

## Skin and hair rendering

The Lip174 atlas repairs the transition from the philtrum to the upper lip. The packer applies the lip color once in linear light and feathers it into the skin. Rebuild the private texture pack and site together when upgrading from the older studio167 atlas. The shader uses the lip mask for surface relief only.

Both builds retain the 2048 × 2048 studio base color and the 1024 × 1024 face normal. The shader adds high-frequency relief using the tiled micro normal, cavity and ridge channels and a UV-anchored pore profile. Its gradient affects both lobes of the skin reflection. This is shading detail, so pores do not displace the mesh silhouette. The studio skin pass reuses the texture binding left free by the procedural shirt.

Short, tapered facial hairs use the existing rigid skin-edge binding. The packer combines the original face groom down to the chin with a repeatable area-weighted sample of shorter cheek and nose hairs. The browser applies strand coverage to the scattered skin light after diffusion to keep the fine edges sharp. Turning off scalp hair leaves this layer visible.

The optional groom packer reads `Claudia.bin` from the studio working directory and the neutral `Star.json` and `Pin.json` from `gs175/meshes/neutral`. It selects a repeatable subset of the 98,760 curves, keeping extra detail in the copper streak and bangs. It builds an inset surface from fibre density at the back and sides to prevent gaps at lower strand counts.

WebGPU renders the main ribbons with depth writes, then blends the fine hairs with subpixel coverage. A smaller set casts shadows. The full and light modes share one GPU buffer. Switching to Light reduces draw work while keeping the same download size. The packed cut adds about 10 MB at the default settings.

Buffer 8 supplies a 96-byte uniform containing the live head transform and two damped offsets. The shader blends these across the lower locks. The roots and clip follow the skull directly. Tip motion approximates inertia and has no strand-to-strand or shoulder collision solver.
