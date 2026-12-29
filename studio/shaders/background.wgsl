// The studio wall sits 339 mm behind the world origin. Project the live
// shadow map onto it so the silhouette follows turns, tilts and gestures.
struct Backdrop {
  @builtin(position) clip: vec4f,
  @location(0) ray: vec3f,
}

@vertex fn vs(@builtin(vertex_index) i: u32) -> Backdrop {
  let p = vec2f(f32(i & 1u) * 4.0 - 1.0, f32(i & 2u) * 2.0 - 1.0);
  let rows = transpose(frame.view_proj);
  let ray = cross(rows[1].xyz - p.y * rows[3].xyz, rows[0].xyz - p.x * rows[3].xyz);
  return Backdrop(vec4f(p, 1.0, 1.0), ray);
}

@fragment fn fs(in: Backdrop) -> SceneOut {
  let ray = normalize(in.ray);
  let vignette = dot(in.clip.xy * frame.viewport.zw - .5, in.clip.xy * frame.viewport.zw - .5);
  var wall = vec3f(.426, .458, .497) * (1.0 - .14 * vignette);
  if (ray.z < -.1 && frame.camera.z > -439.) {
    let pos = frame.camera.xyz + ray * ((-439. - frame.camera.z) / ray.z);
    let uv = (frame.sun_view_proj * vec4f(pos, 1.)).xy * vec2f(.5, -.5) + .5;
    let edge = max(abs(uv.x - .5), abs(uv.y - .5));
    var shadow = 0.;
    if (edge < .53) {
      // Soft-edged rectangular flash. A value of 1 in the cleared map means air.
      let rotation = 6.283 * fract(52.982 * fract(dot(in.clip.xy,vec2f(.06711056,.00583715))));
      for (var k = 0u; k < 24u; k++) {
        let a = 2.399963 * f32(k) + rotation;
        let sample_uv = uv + vec2f(cos(a),sin(a)) * sqrt(f32(k) + .5) * vec2f(.008,.0055);
        shadow += 1. - textureSampleCompareLevel(shadow_map, shadow_samp, sample_uv, .99999);
      }
    }
    wall *= 1. - shadow * (.68/24.) * smoothstep(.53,.45,edge) * vec3f(.94,.98,1.04);
  }
  return SceneOut(vec4f(wall,1.),vec4f(0.));
}
