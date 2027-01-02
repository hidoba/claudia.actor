# Claudia studio portrait

This fork adds the [Claudia portrait](https://claudia.actor) to [super-real by David Dalcu](https://github.com/ddalcu/super-real). It uses the original WebGPU render passes, Zig SIMD deformer, live rig and recorded face guide. The camera, lighting, clothing, eye and skin shading are adapted to the studio shot. Both Claudia builds include eyebrows and eyelashes.

## Build and view

Run these commands from the root of the [`claudia` branch](https://github.com/hidoba/claudia.actor/tree/claudia). The [local setup guide](../README.md#run-it-locally) shows how to clone it.

For the public site build, start with the [v10 performance](#studio-v10-performance). The commands below build the listening idle with the bob and star clip. Use Zig 0.17.1, Node.js 24, Python 3 and a WebGPU browser.

```sh
zig build -Dhair install test
python3 -m http.server 8077 --bind 127.0.0.1 --directory zig-out/claudia-hair
```

Open [Claudia with hair](http://127.0.0.1:8077/). Drag to orbit around the initial head position. Right-drag up or down to reframe vertically. Scroll or pinch to zoom. For the recorded performance, use the [v10 build](#studio-v10-performance).

To leave scalp hair and the clip out of the download, use the smaller build.

```sh
zig build -Dclaudia install test
python3 -m http.server 8076 --bind 127.0.0.1 --directory zig-out/claudia
```

Open [the local portrait](http://127.0.0.1:8076/). The face follows the loaded motion automatically. The normal `zig build` still produces the upstream portrait under `zig-out/web`.

The canvas starts at the display pixel ratio. **Hair resolution → Auto** targets 60 FPS by normally scaling the hair buffer between 50% and 100% in each dimension. **Native** keeps the hair at full resolution. Strand count adjusts independently. The face, eyebrows, eyelashes and facial hairs stay at native resolution in both modes. The upper-left FPS counter counts completed GPU frames, including while playback is paused. The browser can still present them unevenly. Both idle and v10 limit outstanding work to two frames on desktop and one on iOS. Auto checks sustained frame times before allocating a larger layer and waits 12 seconds before retrying a size that caused renewed frame drops.

The live player starts with 100% hair density (99,186 strands). After a 1.6 second warmup, two consecutive 1.2 second windows below 15 FPS reduce the strand count one step at a time through 75%, 50% and 30%. A manual selection or a URL setting such as `?strands=75` locks that density. You can manually select 30%, 50%, 75% or 100% during playback. Each setting draws a stable subset of the main hair and flyaways and adjusts shadow work. The hair download and GPU buffer size stay the same. At 30% strands, sustained drops below 15 FPS cap Auto at 40% and then 30% resolution. Native stays at full resolution.

**Hair anti-aliasing** defaults to **Low** to reduce sparkle during motion. **High** softens more detail. Both settings reduce the variation of subpixel highlights and filter the scalp hair and its coverage together after skin diffusion. At native resolution on desktop the filtered hair pass reuses the scene’s 4× MSAA colour buffer and opaque depth after the scene resolves. Reduced-resolution hair needs its own depth pass to match the sample grid. At full resolution, the groom draws directly into the scene when both hair anti-aliasing and depth of field are off. Depth of field needs the separate hair opacity even with hair anti-aliasing off. The filter uses only the current frame and is independent of motion blur. Portrait F exports bypass it.

### iPhone and iPad

On iOS, the renderer uses one GPU device and one sample per pixel. Hair starts at 50% resolution. Local and production builds load `groom-mobile.bin` with 13 controls per short strand and 29 per flyaway. The renderer samples them into 15 and 23 points, respectively, and preserves all strands, the clip and the guide motion. If the device is lost, the renderer retries once with a one-megapixel canvas limit on iOS. A second loss shows a Retry button.

## Loading progress

The startup bar counts the WebAssembly module, motion, hair, audio, textures and shaders included in the selected build. `web/publish.sh` records their combined file size in the page so the total appears before the first response arrives. The viewer counts bytes as it reads them, then keeps the completed bar visible during renderer setup. HTTP compression and caching can reduce the network transfer. The counter measures the files the viewer receives after HTTP decompression, excluding the page and its JavaScript.

The build packs the v6 idle keyframes and both sets of hair controls with `studio/pack-runtime.mjs`. The loader uses `DecompressionStream` to unpack the selected files. It restores the cubic coefficients and the original hair controls once at startup. The packer verifies an exact round trip against every source byte. A mismatch fails the build.

## Renderer performance checks

Facial hair follows the deformed skin in a compute pass. The original CPU path remains available during recovery and with `?fibres=cpu`. Desktop draws the opaque bob near to far, retaining the selected strand IDs. Fine strands and shadows keep their original order. Use `?order=original` for comparison or `?order=front` to try sorting on iOS.

At 1.35× zoom and above, the vertex shader can skip work on points outside the view when both adjacent segments are also entirely outside the same clip plane. This includes a margin for guide motion and strand radius. `?crop=off` disables the early exit. The shadow pass always includes offscreen casters.

The optional `?lighting=shared` path shades each ribbon point once and caches the result for both edges. It uses roughly 68 MB of extra GPU memory on desktop and 19 MB on iOS. The extra traffic made it slower in the initial RTX 3090 tests, so it remains experimental.

## Depth of field

In the studio hair build, **Controls → Depth of field** defaults to **On** at **f/4**. Select **Off** to disable the effect. Moving **Aperture** turns it back on. Open toward f/1.2 for stronger blur or stop down toward f/16 for a deeper range of sharp detail. Exposure stays fixed. Motion blur has its own switch.

Focus follows the nearer iris in the posed head and eases onto the back of the bob as the head turns away. The lens travels halfway in about 130 ms and 90% in about 300 ms, measured in inverse distance. A closer subject gives shallower focus at the same aperture. Zoom crops the existing lens.

The lens saves the face and body before the groom reuses the depth buffer. Each scalp strand writes a signed blur radius weighted by its opacity, including transparent flyaways that leave the depth buffer untouched. The renderer filters the two layers independently, then combines them in depth order over the unfiltered studio wall and flash shadow. Where a cheek hides part of the hair, the filter estimates hair color from the visible portion. It cannot recover exact detail behind an occluder.

The fixed Poisson disk uses 24 taps plus the center at half resolution. In-focus pixels stay at native resolution. The blur radius is capped at 2.5% of the image height or 32 pixels, whichever is smaller. The lens reuses the lighting and diffusion buffers. Turning it off releases the extra textures. Portrait F exports bypass the effect.

## Webcam simulation

**Controls → Simulate webcam** starts off and applies to both live sequences. It softens fine skin detail before the hair composite. With **Motion blur** on, the simulated shutter uses a 1/30 s exposure and fractional samples along each motion vector. Turning the simulation off restores the 1/60 s exposure. Depth of field remains independent.

The simulation encodes and decodes the rendered canvas locally with WebCodecs VP8 at up to 30 fps. It preserves the camera aspect ratio within a 720p pixel budget and uses 720 kbit/s at 1280 × 720. No camera or microphone is accessed. If VP8 is unavailable the panel reports this and the visual effects stay active. Turning the simulation off closes the encoder and decoder and removes the decoded image.

## My room

The [live player](https://claudia.actor/) and the `-Dhair -Dperformance` build include three sequences. **Welcome to my page** starts in idle. Select **My room** or open [the direct link](https://claudia.actor/?sequence=room) to play “I was trying to warn”. Press **Play** if the browser blocks audio on arrival. Drag to orbit during playback or while paused. The return arrow resets My room to the first pose and Welcome to idle.

The six-second dialogue pairs `warning.wav` with 144 camera and pose samples in `warning-track.js`. The player projects `warning-room.png` behind the character and interpolates the lighting in `warning-light.bin`. The room projection and corner credit remain visible when depth of field is off. The performance tests check the projected room bounds, lighting stability, head and shoulder motion, blinks and speech timing.

## Cold Light

[Cold Light](https://claudia.actor/?sequence=cold) starts with the recorded camera. The return arrow resets the shot. Use **Full body** or open the [standing view](https://claudia.actor/?sequence=cold&time=9.68&zoom=0.16) to inspect the shoulder and arm movement. Choose **Recorded shot** to go back. The lower body uses a planted stance.

The player samples 369 poses at 30 Hz against `cold.wav`. Camera, head, arms, wind and motion blur share five edit boundaries. The [profile at 8 seconds](https://claudia.actor/?sequence=cold&time=8) holds until the [cut at 8.6 seconds](https://claudia.actor/?sequence=cold&time=8.6). On eye contact, the rig aims each eye toward the lens and slightly relaxes the lower lid. She looks down at 10.8 seconds and lifts her eyes again around 11.7 seconds.

The camera projects one photograph of the blinds onto a plane behind the figure. The top light casts the shadows on the face, chest and shoulders. The hair solver applies the crosswind in world space. This sequence uses tracked upper arms and simulates elbow and wrist motion separately for each shot.

## Idle and motion blur

The performance build starts with Claudia’s six expression takes. It plays an 89.67-second silent loop at a source rate of 24 Hz, interpolated at display rate. Playback follows takes 1, 5, 2, 3, 4, 6, putting the forward lean second. Take numbers here and in the calibration files refer to the original upload order. Clip 1 starts at frame 0. Clips 2 through 6 start at frame 24. A 16- or 20-frame transition blends local face shapes and joint transforms at each cut, including the wrap. The eyes lead the head and the torso follows. Press **Play** in **Welcome to my page** for the separate recording. In builds without a performance pack, the gaussian.skin listening tracks still play.

The motion comes from the original 640 × 360 clips. MediaPipe Face Landmarker estimates rigid pose, both irises, eyelids and facial motion. The GNM head regressor supplies independent OpenXR facial controls, including asymmetric lip motion. The fitter combines those with measured eye edges, mouth landmarks and studio poses. Manual keys cover glances, eyelid timing, the bite in take 2 and changes in smile intensity. `expression_fit.csv` holds the measured residuals of the initial render by take and frame for the final offline correction. Reuse this calibration with these six takes. Running the final error report through the fitter again would apply a different calibration. In take 3 a hand hides the smile, so the mouth channels interpolate between frames 295 and 308. The rig covers the face, skull, neck, upper torso and shoulders. It has no hands or lower body. The visible shoulder line and clothing edges guide the chest and arm transforms. The pelvis stays fixed. A lumbar link follows an arc during the close approach in take 5. Shoulder slope, shirt edges and the head turn guide the rotations. The skeleton carries both neck joints and the head along fixed-length links. Independent clavicle turns lift the upper arms, shirt and shoulders relative to the torso. The camera, focal length and head scale stay fixed unless the viewer changes the camera.

For the kiss around 34 seconds, the fitter measures lip span and height separately. It blends two closed poses as the lips project forward and relax into the smile.

The fitter measures the bright, low-saturation tooth area inside the lips. It combines that measurement with lip separation, corner width and height, cheek lift and left-right asymmetry. This lets a small smile stay closed without suppressing a later jaw opening. At load time, the base mesh and the shared colour, roughness and normal coordinates taper the sides of the lower lip. This preserves the centre and the lip contact line for the idle loop and recorded playback. The closed and parted smiles have separate cheek, dimple and lip corrections in the mesh. Both smile shapes soften forward projection at the cheek pad before applying the fold detail, retaining cheek lift and wrinkle weights. A separate correction preserves lip volume when the corners stretch, tapering to zero at the lip seam. The shader follows each side’s smile weight to shade the folds, fading with the expression. The version 6 idle asset holds 136 channels per pose. Channel 131 releases the lip tuck independently of cheek compression during the held smile at the end of take 3.

Claudia’s smile shapes reduce upward and backward travel at the lip corners and support the outer upper lip as it stretches. The recorded performance shares its motion basis with speech, so the rig measures the rise of the two lip junctions and blends in the smile correction gradually. Recorded spans above 68 mm ease toward 71 mm using the existing dental arch controls. The playback checks measure width, height, recess and upper lip depth in millimetres.

For these six takes, `corner_fit.csv` records the uncapped horizontal lip span and residual corner travel in millimetres. Measure the span between skin vertices 8029 and 9271 along the local head X axis. For spans over 68 mm, first ease the width toward 70 mm. Align the reference by lip centre, eye line and scale, then compare landmarks 61 and 291 with the projected seam vertices. Solve for each side’s inward and upward displacement using the projected effect of a 1 mm step along each morph. The fitter smooths those residuals and bakes them into channels 132–135, ordered from screen left to right in the front view. Recalibrate if the face topology or underlying expression tracks change.

The browser loads the full motion before the first frame. Camera movement adjusts eye contact within reach of the viewer. Only the listening fallback adds pointer glances. The six tracked takes keep their own glances. Only the eyes respond to the camera. The head and shoulders retain their tracked motion. No webcam is used.

### Recreate or check the expression loop

Keep the supplied clip names. Set `MOVIES` to the six file paths in upload order as a Bash array. Set `MODEL` to the CPU face landmarker task and `WORK` to a local working directory. Rebuilding the pose data requires NumPy, SciPy, OpenCV, MediaPipe and ai-edge-litert. Set `GNM` to the model folder containing `gmr` and `xr`. The app builds from the included binaries without these tools.

```sh
python3 studio/observe_idle.py "$WORK" "$MODEL" "${MOVIES[@]}"
python3 studio/observe_gnm.py "$GNM" "$WORK" "${MOVIES[@]}"
python3 studio/pack_expressions.py "$WORK"
zig build -Dhair -Dperformance install test
```

For reproducible comparison sheets, use Node with Playwright, sharp and FFmpeg. Set `CHROMIUM` to the local Chromium executable. The capture script requires an NVIDIA adapter and uses a private loopback page. It steps through exact pose times with cursor glances and motion blur disabled. The motion comparison uses a fixed camera gate. In the expression sheets, source and rendered crops are centred separately and scaled by face size using the same reference roll. The source is on the left. Frame numbers are zero-based. The 112 transitions have no reference image. When the side frames are present, the script pairs front and profile for these samples.

```sh
export __NV_PRIME_RENDER_OFFLOAD=1 __VK_LAYER_NV_optimus=NVIDIA_only __GLX_VENDOR_LIBRARY_NAME=nvidia
export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json
node studio/review_expressions.cjs zig-out/claudia-hair "$WORK/web" all
node studio/review_expressions.cjs zig-out/claudia-hair "$WORK/web-side" all 90
python3 studio/check_expressions.py "$WORK" "$WORK/web" "$MODEL"
node studio/sheets_expressions.cjs "$WORK/web" "$WORK/sheets" "${MOVIES[@]}"
```

**Motion blur → On** uses a centred exposure of about 1/60 s. It projects the skinned mesh against its last pose and uses the projected head transform for the bob. Velocity is sampled at half resolution, while the scene and output stay at native resolution. The blur skips stills, pauses and discontinuous seeks. Select **Off** to compare without it.

## Studio Portrait F

The neutral pose uses zero eye rotation, relaxed shoulders and the fixed p000 lighting rig. With the performance pack installed, the neck combines the fitted character’s skin weights with the recorded rig’s two neck joints. The 900 × 1200 gate uses 5996 px focal lengths, a centred principal point and a downward pitch of 9.65°. The standalone portrait scales this calibration to the viewport height.

The standalone portrait uses one exposure, 4× MSAA, a gray review background and a shader approximation of the studio finish. The web materials approximate Unreal’s scattering, cloth and hair reflections. The camera, flash, fill, bounce and catchlight positions are in eye-centred millimetres. The v10 build uses the video lens, flash, wall and tone mapping from the first visible frame. The offscreen still export retains the Portrait F calibration.

The interactive v10 studio meters the flash at the opening eye midpoint. Direct illumination uses the inverse square of each surface point's distance to the fixed flash, with the nearby catchlight evaluated separately on the skin and eyes. During the first 1.48 seconds, two side lights lead into the metered key and room fill. Reduced motion skips this reveal. Once it finishes, the wall and exposure are fixed. Zooming has no effect on incident light. The ambient room fill uses spherical harmonics and both lights share a filtered orthographic shadow map. This approximates the original studio without a second shadow pass.

For the still, `renderPortrait()` renders 15 samples at the native gate with the studio subpixel offsets and flash pattern. Each sample uses both a black and a white background to recover fine strand transparency. The returned Float32Array contains mean linear RGB and transmittance in the layout used by the studio resolver. The export requires browser support for Float16Array. Run this in the browser console when playback is inactive.

```js
const { renderPortrait } = await import(new URL('avatar.js', document.baseURI));
const plate = await renderPortrait();
const link = document.createElement('a');
link.download = 'portrait.rgba32f';
link.href = URL.createObjectURL(new Blob([plate]));
link.click();
setTimeout(() => URL.revokeObjectURL(link.href), 5000);
```

With the studio Python environment active and `CLAUDIA` pointing to the studio directory, run the following alongside the downloaded plate.

```sh
PYTHONPATH="$CLAUDIA/code" FILM161=1 STUDIO168=1 STUDIO162=1 python - <<'END'
from develop import film_response
import cv2, numpy as np
plate = np.fromfile("portrait.rgba32f", "<f4").reshape(1200, 900, 4)
alpha = (1 - plate[..., 3]).clip(0, 1)
rgb = film_response(plate[..., :3] / np.maximum(alpha[..., None], .003), "r000", native=True)
assert cv2.imwrite("WebGPU-Portrait-F.png", np.dstack((rgb[..., ::-1], np.rint(alpha*255).astype("uint8"))))
END
```

### Portrait shoulders and neck

The site uses the fitted character’s shoulder contours and neck on the portrait mesh. The collar fit preserves the shirt neckline, head scale and recorded camera. It loads once from `core/collar.bin`, which is included in the repository. The full player adds the standing mesh from `studio/body.bin`.

To rebake after a character change, use NumPy and the matching LOD0 export. `FITTED_BODY` holds the fitted `controls.bin`, `patch.bin` and `skeleton.json`. `BASE` holds the neutral `Face.json` and `Body.json` used for the portrait. The packer matches the vertex order of both skin draws, then stores position offsets, normals and neck influences.

```sh
python3 studio/pack_collar.py "$FITTED_BODY" "$BASE"
```

### Standing figure

The default close-up uses the original portrait camera. Scroll or pinch out in Welcome, or open [the full figure](https://claudia.actor/?zoom=0.18). The camera moves back and lowers its orbit centre toward the waist. The floor is at the fitted sole height. The player reserves space for the transport when framing the full figure. My room keeps its own camera.

The body packet extends the existing skin and tank top at their open edges. WebGPU uses the live chest and shoulder transforms and the fitted GNM elbow and wrist weights. The hips and feet stay planted. The renderer skips the additional draw calls in the initial close-up.

The recordings do not track hands. For Welcome and My room, `pack-arms.mjs` samples the recorded shoulder movement, including the idle transitions, and simulates each arm as three damped links under gravity. The hands swing closer together once they clear the thighs. The fingers keep their relaxed rest pose. The browser samples `swing.bin` with the same clocks and transition weights as the face, so pausing, seeking and changing the frame rate preserve the pose.

To repack after a fit change, use NumPy and SciPy with the local calibration exports and fitted body assets. The public build uses the finished packet directly.

```sh
python3 studio/pack_body.py "$CLAUDIA_WORK" "$FITTED_BODY"
```

## Studio v10 performance

The claudia branch includes the packed character, voice and motion. Build and serve the animated portrait locally.

```sh
zig build -Dhair -Dperformance install test
python3 -m http.server 8084 --bind 127.0.0.1 --directory zig-out/claudia-hair
```

Select **Welcome to my page** and press **Play** for the ten-second take. Playback blends in over 300 ms. The original recording drives the clock, with display timestamps smoothing small audio clock jumps. Drag the timeline to inspect a pose or pause to orbit the 3D scene. At the end, or when you click the curved return arrow, the rig blends back into interactive idle over 850 ms. The blend combines local face shapes before applying the skeleton and smoothly rotates the joints. Play, seek, replay and return preserve the current zoom and angle. Releasing a drag keeps the last view.

The take reuses the studio GNM face solve with its gaze, blink and lip corrections. The fixed-camera solve supplies the head trajectory and forward lean. The offline bake projects the original v10 shoulders through the original lens and matches the shoulder contour through the fixed lens at six columns. It adjusts the ribcage position and roll in 3D and distributes the change through both neck joints, leaving the head path intact. The shirt follows the ribcage as it does in the Unreal take. Each upper arm rotates around its own pivot, with skin weights and four corrective shapes fitted to the evaluated shoulder surface. Torso movement was estimated from the visible upper body. There is no lower-body capture. The packers precompute cubic coefficients from the 240 studio poses at 24 fps and from the idle recordings. The page loads the entire performance in WebAssembly and waits for the full idle clip before its first draw. Audio downloads in parallel and the player waits for the local audio blob. Playback evaluates the curves at the audio time and skins the character at display rate. It needs no motion requests during playback or seeking. The camera stays fixed until you move it.

To regenerate the take on the export workstation, run the following after preparing the character assets. This step requires FFmpeg, the native evaluator, the matching `work/gs175` rig, `Claudia-Studio-v10-Motion.zip`, `Claudia-Studio-Fixed-Camera-Motion.zip` and `Claudia-Studio-v10.mp4` under the studio directory. Set `STANDING_TAKE` to the matching fixed-camera export containing `base`, `standing.json`, `master/positions.jsonl` and the evaluated `master/mesh/p*Body.xyz` and `p*Face.xyz` files. Only repacking needs the original mesh sequence.

```sh
python3 studio/pack_performance.py --studio "$CLAUDIA" --runtime "$ASSEMBLED_SO"
python3 studio/pack_shoulders.py "$STANDING_TAKE" --v10 "$CLAUDIA/Claudia-Studio-v10-Motion.zip"
```

The packer evaluates the corrected expressions, factors the animated mesh offsets into 36 sparse shapes, checks reconstruction error and writes `core/performance.bin` and `studio/performance.wav`. The shoulder packer uses the resulting neck weights to separate arm motion from neck motion and writes the final playback curves, idle weight shift, both local arm tracks and their bindings to `core/arms.bin`. Run the shoulder packer again whenever the input performance changes. The playback test exercises the compiled WebAssembly over the full take and checks camera stability, head scale, independent torso motion, blinks, speech, seeking and restoration of the live rig.

The packer also writes `core/enamel.bin` from the expression, occlusion and light curves in the v10 motion archive. The teeth use the 2048-pixel enamel, normal and detail maps. The playback check measures the separation at all 96 shoulder seam vertices across the take and checks the upper-arm span and compares projected shoulder heights at x = 40 and 680 against the 720 × 960 Unreal v10 frames, including the opening, turn, forward lean and ending.

## Rebuilding the runtime assets

The public branch contains the packed runtime assets. The rebuild steps below require the original production files, which are kept outside the repository. You can skip them when building and testing the viewer.

To regenerate the pack, use the Claudia export workstation with a C++17 compiler (g++ with OpenMP), NumPy, SciPy, Numba, Pillow with AVIF support and its local native face evaluator. The packer reads the assembled character and studio snapshot once. The browser does not need a native plugin, Unreal, or a model server.

```sh
python3 studio/pack.py --work "$CLAUDIA/work" --base "$NEUTRAL_EXPORT" --runtime "$ASSEMBLED_SO" --micro "$SKIN_TEXTURES"
python3 studio/pack_groom.py --work "$CLAUDIA/work"
python3 -B -c 'import sys,json;sys.path.insert(0,"studio");import pack;print(json.dumps(pack.controls()))' | node studio/pack_idle.mjs "$GAUSSIAN_SKIN_SDK" v1.7.0
```

- `--base` holds the matching neutral LOD0 `Face.json` and `Body.json` in world metres. Use the fixed-camera base with 1,636 shoulder vertices. The packer matches the body UVs and seam normals to this mesh in `core/shoulders.bin`.
- `GAUSSIAN_SKIN_SDK` points to the local SDK checkout with its Three.js dependency installed. Node 24 reads the verified motion assets from the specified release to generate `studio/idle.bin`.
- `--runtime` is the trusted local face evaluator with initialize, load_skin, meta, raw, and evaluate_skin entry points.
- `--work` holds the gs175 rig package and blink exports, the studio165 normal, the corrected `studio174/Skin167_B6.png` base color, the assembled170 torso transform, the cycles171 UV, material and garment exports, and the Brows167C and Sweep164 curves. The packer only reads these files.
- `--micro` contains the MetaHuman skin tiles `T_SkinMicro3_N.png` and `T_skinMicro3_CAV.png` exported at the native 1024 × 1024 resolution. An underscore and export hash before the extension are also accepted.

The packer checks native neutral and independent blink poses against the exported meshes. It converts the original face topology into Super Real's millimetre space, binds brows and lashes to moving skin edges, and writes 62 named facial channels as sparse offsets. Eight channels move the eyelids with the gaze. The idle guide and expressions operate on that linear blend. During setup, the rig reduces the overlapping cheek motion in the GNM controls and captured smile shapes. The eyelids and wrinkle maps keep their original expression signals. Nonlinear corrective shapes from combined MetaHuman expressions can look different. The performance build places the live rig at the opening spine, neck and head transforms. The same camera covers idle, interaction and the entire take. The studio flash and shadow projection stay fixed when the viewer orbits the camera.

The studio packer fills Claudia's screen-left cheek hollow to the depth of the opposite cheek in the neutral mesh. It rebuilds the skin normals and ambient occlusion. Rebuild `core/claudia.bin` to apply the adjustment to both live and recorded poses. Existing motion and texture packs still work.

The WebAssembly test checks the draw ranges, finite vertex and strand data, independent blinks, jaw opening, live head motion and restoration of the rest pose. No camera or microphone access is needed for these checks.

## Eyes

The studio eye atlas uses the original `cycles171/T_Iris_B_M.png` fibre mask and `cycles171/T_EyeSclera_D.png` sclera. The fourth tile stores both eyelids from the 2048-pixel `studio174` textures `Skin163.png`, `Skin167_B2.png`, `Skin167_B4.png` and `Skin167_B6.png`. The two lids blend through these levels independently. Rebuild both the geometry and texture packs when upgrading to the v10 eye shaders. The iris, pupil and flash reflection follow the cornea in real time. Off-axis refraction and soft shadows are approximations.

The lid occlusion and tear film follow the original animated meshes. The inner corner samples its rest position and the lower waterline uses the artist's U coordinate. Their highlights fade with each lid independently. Studio lashes draw over this film, with a soft contact shadow at the roots.

## Skin and hair rendering

The Lip174 atlas repairs the transition from the philtrum to the upper lip. The packer applies the lip color once in linear light and feathers it into the skin. Rebuild the texture pack and site together when upgrading from the older studio167 atlas. The shader uses the lip mask for surface relief only.

Both builds retain the 2048 × 2048 studio base color and the 1024 × 1024 face normal. The shader repeats the tiled micro normal, cavity and ridge channels 44 times across the face chart, the value of Micro Skin Tiling in the MetaHuman skin material. At a lower count its crossed furrows enlarge into visible triangles. Recesses in the tile and the face cavity map dim the reflection, and the face cavity also tints the pores a soft red, most on the nose. Part of the key's shading across the fine normal is restored after skin diffusion, which would otherwise blur it away. This is shading detail, so pores do not displace the mesh silhouette. The studio skin pass reuses the texture binding left free by the procedural shirt.

The tile fades out down the neck and is absent from the shoulders, where its relief read as enlarged pores. `clear_sill` in `pack.py` removes a brown band that the studio base color and the cavity map both carry from the corner of each nostril to the foot of the wing.

`studio/lips.py` authors a 2048 × 1024 surface for the lips alone (`lips-{x,y,z,w}.avif`: slope, pigment and furrows), about 0.025 mm per texel. The atlas has only some 400 × 160 texels there and no larger source exists, so this detail is invented rather than recovered. The furrows are laid out in millimetres on the mesh, which keeps their width constant where the UVs stretch. Run `python3 studio/lips.py` after changing the face mesh or its UVs.

The fine glints on the bob follow the distance along each strand in millimetres, from a strand length kept in the third byte of its slot. They used to come from a hash at each ribbon point. Those points crowd together on bends and spread out on straight runs, which repeated the pattern in one place and stretched it in the other.

Claudia’s shoulders use the body diffuse texture from UDIM 1002 with fine surface relief. The neck uses the original face UVs. Eyebrows retain their skin attachments and have individual curvature, pigment, taper and highlights. `studio/fringe.py` varies the source brows and lashes separately on each side. The lashes gather into uneven points, mostly at the outer end. The brows are fitted to a trace of the front photo, compared at the photo’s head tilt: the `PHOTO` table holds their lower edge, upper edge and density. Hairs are copied or dropped until the density matches, then moved over the skin onto the traced edges. Under the studio flash, `shaders/hair.wgsl` also warms the brow colour to match the photo. The upper lid crease follows the same photo: `crease` in `core/claudia.zig` lifts the fold onto the traced line, and `shaders/skin.wgsl` keeps the painted line on the edge of the fold while the eye is open. Its darkness is set by comparing photo and render at the same blur. Run `python3 studio/fringe.py --work "$CLAUDIA/work" core/claudia.bin` to redo them without repacking the face.

Short, tapered facial hairs use the existing rigid skin-edge binding. `studio/vellus.py` grows about 28,000 of them from repeatable regional rules for density, length and direction. They are fullest over the lip, chin and jaw, sparse on the nose, and clear of the vermilion, lid margins and nostrils. Run `python3 studio/vellus.py core/claudia.bin` to regrow them without repacking the face. The browser applies strand coverage to the scattered skin light after diffusion to keep the fine edges sharp. The build without scalp hair also includes this layer.

The groom packer reads `work/ClaudiaCrown183.curves`, the point and width stream used to write the Groom F Alembic. It applies the opening transform from `code/portrait-F.json` and packs the six-point clip and backing from `gs175/meshes/neutral`. The offline fitter reduces the 39 samples on each of the 91,461 short strands to 19 controls on desktop or 13 on iOS. The 7,725 flyaways use 41 or 29 controls from 150 samples. Each control takes eight bytes. The root, midpoint and tip remain fixed for guide motion.

At load time the renderer samples the cubic splines directly into the ribbon buffer. Desktop uses 55 points per short strand and 81 per flyaway. The resulting buffers use 67.89 MB on desktop and 18.61 MB on iOS. Each lower black strand gets a repeatable trim of up to 3.5 mm and a slight bend over its final 9–12 mm. WebGPU blends fine hairs over a depth-writing core. At normal zoom the experimental desktop renderer uses a 366 kB index table to skip the least curved interior point in each of twelve groups. It retains all six final segments and all flyaway samples. At 1.65× effective zoom (camera zoom times hair render scale) all 55 points return. Detail drops again below 1.5×. Portrait captures always use the full curves and preserve this live zoom state. The shadow map uses alternate points on one in eight short strands and one in five flyaways. Use `?geometry=full&proxy=off` to test the original geometry budgets.

The renderer estimates exposure to ambient light along 26 directions through a grid of 8 mm cells. It stores a six-bit exposure value with each ten-bit interpolation coordinate. It also limits isolated subpixel highlights. Low and High estimate the strand direction from image gradients to filter along the fibres. With depth of field enabled, `?direction=exact` instead stores the projected strand tangents alongside the lens radius for a sharper result. This setting adds six bytes per hair pixel per sample plus the resolve. The depth-of-field control and motion blur remain independent.

The portrait uses the two-link hanging hair solver from Claudia Studio. It groups the full bob into 252 guide slots by angle, root height and cut height. Only occupied guides are simulated. The motion filter weights each guide by its strand count and holds the last speed when paused. The solver runs in metres with a 3.35 Hz response and a 31 mm displacement limit. The long locks are extended by up to 16 mm in the rest groom, with the largest adjustment at the sides. The tangent is rebuilt before packing. The two links respond independently to world gravity as the skull tilts. The groom shader bends each lock and updates its tangent using the same guide in the shadow and colour passes. The roots and clip follow the skull. Transverse drag opposes sideways motion. The guide tips have soft contact and sliding friction against three capsules attached to the posed neck and shoulders. Individual fibres can still intersect, especially within a lock.
