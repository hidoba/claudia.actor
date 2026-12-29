// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Shared by every pass: hosts prepend this file to each shader. Mirrored by types.Frame in core/types.zig.
// The optional studio portrait shares the renderer and all its buffer layouts.
override STUDIO: bool = false;
struct Frame {
  view_proj: mat4x4f,
  sun_view_proj: mat4x4f,
  camera: vec4f,          // position in mm, w = time in seconds
  sun_dir: vec4f,         // unit vector toward the sun
  sun_color: vec4f,       // linear radiance
  viewport: vec4f,        // width, height, 1/width, 1/height
  eye: array<vec4f, 2>,   // viewer's left then right: center in mm, w = radius
  gaze: array<vec4f, 2>,  // unit gaze direction, w = pupil radius in mm
  sh: array<vec4f, 9>,    // ambient rgb; w of 0,1 = closure, 2,3 = studio blink, 4,5 = look up, 6 = flash offset in mm, 8 = studio hair visible
  params: vec4f,          // x = exposure, y = pixels per mm at the face, z = how far the upper lip is raised, w = gap between the lips; in mm, less when they are pushed forward
}
struct SceneOut {
  @location(0) color: vec4f, // linear radiance, without skin diffuse
  @location(1) skin: vec4f,  // rgb = skin diffuse radiance, a = view depth in mm on skin, 0 elsewhere
}
@group(0) @binding(0) var<uniform> frame: Frame;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var shadow_samp: sampler_comparison;
@group(0) @binding(3) var shadow_map: texture_depth_2d;
@group(0) @binding(4) var skin_albedo: texture_2d<f32>;
@group(0) @binding(5) var skin_detail: texture_2d<f32>;
@group(0) @binding(6) var background_tex: texture_2d<f32>;
@group(0) @binding(7) var<storage, read> hair: array<vec4f>;
@group(0) @binding(8) var clothes_albedo: texture_2d<f32>;
@group(0) @binding(9) var clothes_detail: texture_2d<f32>;
@group(0) @binding(10) var eye_tex: texture_2d<f32>; // irises and whites
