// A static root-to-tip point stream with a shared live head pose.
// Instance zero draws the clip and interior. Later instances are hair strips.
struct GroomPose {
  head: mat4x4f,
  left: vec4f,
  right: vec4f,
}
struct Point {
  xy: u32,
  z_width_material: u32,
  tangent_bend: u32,
}
@group(1) @binding(0) var<uniform> pose: GroomPose;
@group(1) @binding(1) var<storage, read> points: array<Point>;
override STEPS: u32;
override CLIP: u32;
override SHADOW: bool = false;
override FINE: bool = false;

struct StrandOut {
  @builtin(position) clip: vec4f,
  @location(0) @interpolate(perspective, centroid) lit: vec3f,
  @location(1) @interpolate(perspective, centroid) shadowUV: vec3f,
  @location(2) edge: vec2f,
}

@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) i: u32) -> StrandOut {
  let index = select(CLIP + (i - 1u) * STEPS + v / 2u, v, i == 0u);
  let p = points[index];
  let rest = vec3f(vec3i(vec3u(p.xy << 16u, p.xy, p.z_width_material << 16u)) >> vec3u(16)) / 128.;
  let kind = (p.z_width_material >> 24u) & 3u;
  let seed = f32(p.z_width_material >> 26u) / 63.;
  let axis = unpack4x8snorm(p.tangent_bend);
  let t = normalize((pose.head * vec4f(axis.xyz, 0.)).xyz);
  let swing = mix(pose.left.xyz, pose.right.xyz, smoothstep(-78., 78., rest.x));
  let pos = (pose.head * vec4f(rest, 1.)).xyz + swing * axis.w;
  let l = frame.sun_dir.xyz;
  let eye = normalize(frame.camera.xyz - pos);
  let light = frame.sun_view_proj * vec4f(pos + l * 1.7, 1.);
  let uvz = light.xyz * vec3f(.5, -.5, 1.) + vec3f(.5, .5, 0.);
  if (i == 0u) {
    let albedo = select(vec3f(.79, .228, .028), vec3f(.012,.009,.006), kind == 3u);
    let diffuse = .42 + .6 * abs(dot(t, l));
    let shine = pow(abs(dot(normalize(l + eye), t)), 28.) * .043;
    let c = select(vec3f(.010, .013, .010), albedo * diffuse + shine, kind >= 2u);
    return StrandOut(frame.view_proj * vec4f(pos, 1.), c, uvz, vec2f(0.,2.));
  }
  let side = select(-1., 1., (v & 1u) == 1u);
  let radius = f32((p.z_width_material >> 16u) & 255u) / 1024.;
  let across = cross(t, select(eye, l, SHADOW));
  let acrossUnit = across * inverseSqrt(max(1.e-6, dot(across, across))) * side;
  if (SHADOW) {
    return StrandOut(frame.sun_view_proj * vec4f(pos + 1.53 * radius * acrossUnit, 1.), vec3f(0.), vec3f(0.), vec2f(0.));
  }
  // Two lobes travelling along the tangent, a pale surface reflection
  // and a wider one tinted by pigment. Variation follows the entire strand.
  let copper = kind == 1u;
  let h = normalize(eye + l * .992);
  let s = dot(t, h) + (seed - .5) * .083;
  let primary = (s + select(.055, .30, copper)) * select(11.9, 13., copper);
  let secondary = (s - .104) * 7.5;
  let glint = exp(-primary * primary) * (.145 + seed * seed * 1.62);
  // The broad reflection in the fill remains visible on the back of the cut.
  let ambientLobe = 9. * (dot(t, eye) + .24 + (seed - .5) * .11);
  let fill = exp(-ambientLobe * ambientLobe) * (.11 + .44 * seed);
  let tint = exp(-secondary * secondary);
  let dye = select(vec3f(.0145, .017, .011), vec3f(.366, .061, .025), copper);
  let sheen = select(vec3f(.030, .037, .041), vec3f(1.23, .62, .31), copper);
  let gloss = select(.86 + .76 * smoothstep(25., 75., rest.y), .10 + .9 * smoothstep(14., 39., rest.y), copper);
  let col = dye * (.75 + seed * .51 + tint * .6) + sheen * (gloss * glint + select(fill, 0., copper));
  let r = radius * frame.params.y;
  let offset = select(radius, (r + .5) / frame.params.y, FINE) * acrossUnit;
  return StrandOut(frame.view_proj * vec4f(pos + offset, 1.), col, uvz, vec2f(side * (r + .5), r));
}

@fragment fn fs(in: StrandOut) -> SceneOut {
  let lit = textureSampleCompareLevel(shadow_map, shadow_samp, in.shadowUV.xy, in.shadowUV.z);
  let a = select(1., saturate(min(in.edge.y * 2., in.edge.y + .5 - abs(in.edge.x))), FINE);
  return SceneOut(vec4f(in.lit * (.56 + .44 * lit) * a, a), vec4f(0.,0.,0.,a));
}
