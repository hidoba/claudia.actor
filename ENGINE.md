# Interfaces

How the parts of super-real fit together: a Zig core compiled to WebAssembly, WGSL shaders, and a small browser host.

## Space
Millimetres. Origin between the outer eye corners, +x to the viewer's right, +y up, +z out of the face. Right handed, counter-clockwise
front faces, clip depth 0..1, depth test less. "Left" always means the viewer's left (x < 0). Colors are linear Rec.709 in shaders.

`core/fit.zig` holds the camera poses of the five reference pictures (view 0 = front) and 3D landmarks. Read it and never copy its numbers.

## Skin UV (rest pose, texture 4096 x 2048)
With q = p - (0, 0, -80): azimuth a = atan2(q.x, q.z), elevation e = asin(q.y / |q|).
Head: u = 0.5 + a / 2pi, v = 0.875 * (90deg - e) / 172deg.
Neck: it begins at elevation e0 = -62deg, rising to -44deg between |a| = 122 and 165deg (`neckTop` in core/mesh_face.zig). It leans back, so there a
is measured around (0, 0, -80 + lean), lean = -0.5 t^2 / (t + 15), t = max(0, -105 - y). u = 0.5 + a / 2pi. v runs evenly along the skin from
0.875 * (90deg - e0) / 172deg at the top to 0.8745 at y = -200. Read positions from the mesh; there is no short inverse.
Ears (strip below v = 0.875): one tile per ear, with U and V in 0..1 per vertex in core/ear.bin.
u = (2048 + 1024 * side + 8.5 + 1007 * U) / 4096 with side 0 for x < 0 and 1 for x > 0, v = (1792 + 8.5 + 239 * V) / 2048. Both ears use the same
layout, so the mirror image of a texel is the one 1024 to the side. The tiles also hold the skin around the ears, up to the hole in the head.
Upper lids (same strip): s = 0 at the outer eye corner to 1 at the inner one, t = 0 at the lash edge to 1 at the crease
under the fold. u = (1032 + 496 * s) / 4096 for the eye at x < 0, (1544 + 496 * s) / 4096 for the eye at x > 0, v = (1800 + 240 * t) / 2048.
That leaves 8 texels around each tile; fill them with the nearest color so mipmaps do not bleed. The strip from u = 0 to 0.25 is free.

## Core ABI
`avatar_init()`, `avatar_update(dt_seconds: f32)`, `avatar_buffer(kind: u32) -> pointer`, `avatar_buffer_len(kind: u32) -> bytes`.
Pointers and lengths never change after init. Kinds:
0 Frame (each update) | 1 Vertex stream (each update) | 2 Static stream | 3 u32 indices | 4 Draw list, in draw order |
5 Strand array (each update) | 6 input, f32 array written by the host:
[0] viewport width px, [1] height px, [2] orbit yaw rad, [3] orbit pitch rad, [4] zoom (1 = reference framing), [5] [6] look target x y
in -1..1, [7] look target active, [8] camera (0 = orbit, 1..5 = exact reference view), [9] freeze (1 = rest pose, no animation; 2 = the same with channel weights from [16..]),
[10] audio sample count this update, [11] mood (0 none, 1 smile, 2 grin, 3 surprise, 4 sad, 5 angry, 6 kiss, 7 wink, 8 nod, 9 shake), [16..] up to 4096 mono samples at 16 kHz.
7 face guide, f32 array written by the host, for a face made elsewhere, such as by a speech model or a face tracker: [0] its share (0 = he moves
by himself, 1 = the mouth and the nods of speech are the guide's), [1..3] turn of the head in rad, on top of his own (toward the viewer's right,
down, counter-clockwise), [4..22] channel weights in the order of types.Channel. Those of the mouth replace his own, the others add to them.
[23..25] turn of the upper body, which carries the head along (rad, as for the head), [26..28] how far it moves (mm: to the viewer's right, up, forward).
Recorded or generated speech: hand the samples over 60 to 80 ms before they are played, so the lips close in time for m, b and p.
Geometry modules expose `pub fn build(gpa: std.mem.Allocator) ![]types.Part`. Indices are local to the part; the core offsets them.

## Rendering
Vertex slot 0: types.Vertex (location 0 pos, 1 normal). Slot 1: types.Static (location 2 uv, 3 = (ao, aux)). aux on skin = thickness in mm.
Vertices arrive already deformed in world space. Shaders are `common.wgsl` + one file. Entry points are `vs` and `fs` unless noted.
Under MSAA, interpolated values overshoot their range where a triangle only touches the edge of a pixel. That gave NaN in the brows and
flickering dots on the skin. Clamp baked per-vertex values where you read them (ao: saturate, aux: max 0). Do not use centroid on skin: it adds
flicker there (on the thin hair ribbons it helps).
1. shadow: depth32float 2048 x 2048, `shadow.wgsl` (vs only), all opaque materials. Its bind group has binding 0 only.
2. scene: 4x MSAA, two rgba16float targets (SceneOut) + depth32float, cleared to 0. Order: `background.wgsl` (3 vertices, no buffers,
   no depth write), skin `skin.wgsl`, eyeball `eye.wgsl`, mouth `mouth.wgsl`, leather/shirt/metal `clothes.wgsl` (`fs_leather`,
   `fs_shirt`, `fs_metal`), hair `hair.wgsl` (no vertex buffers, triangle strip of 14 vertices per instance, one instance per Strand,
   premultiplied blend like the tear, no depth write), tear `eye.wgsl` `fs_tear` (premultiplied blend on targets 0 and 1, rgb only, no depth write).
3. sss: `sss.wgsl` `fs_h` then `fs_v`, full screen, rgba16float. Group 1: binding 0 = resolved scene color, 1 = skin (or the previous pass).
4. post: `post.wgsl` composites color + blurred skin (same group 1), tonemaps, writes sRGB-encoded values to bgra8unorm.
Textures in `web/textures/`, as AVIF. A detail map is four gray images, one per channel (-x -y -z -w), which the host joins again:
skin-albedo (sRGB, no baked light), skin-detail (linear: xy tangent normal, z roughness, w cavity),
background (sRGB), clothes-albedo (sRGB), clothes-detail (linear, same channels), eye (sRGB, irises and whites, group 0 binding 10). Mipmapped, repeat in u, clamp in v, anisotropic.

## Conventions
- No runtime libraries. Zig 0.17.1: pass allocators in, allocate nothing per frame, use @Vector, noalias and struct-of-arrays in hot loops.
- Code that runs once at start stays in slow baseline code until it returns. Put its hot loops in `noinline` functions that are called
  many times, and avoid scalar @min/@max there (WASM calls a library for them).
