// Claudia's mouth has its own UV-mapped teeth, gingiva and tongue.
struct Oral {
  @builtin(position) clip: vec4f,
  @location(0) pos: vec3f,
  @location(1) normal: vec3f,
  @location(2) uv: vec2f,
}

@vertex fn vs(@location(0) p: vec3f, @location(1) n: vec3f, @location(2) uv: vec2f) -> Oral {
  return Oral(frame.view_proj * vec4f(p, 1.), p, n, uv);
}

@fragment fn fs(in: Oral) -> SceneOut {
  let tex = textureSample(clothes_albedo,samp,in.uv).rgb;
  let color = mix(vec3f(dot(tex,vec3f(.25,.55,.2))),tex,.65);
  let n = normalize(in.normal);
  let v = normalize(frame.camera.xyz - in.pos);
  let l = frame.sun_dir.xyz;
  let key = sun_shadow(in.pos,n) * frame.sun_color.rgb;
  let light = key*saturate(dot(n,l)) + ambient(n)*(.12+.46*smoothstep(0.,6.,frame.params.w));
  return SceneOut(vec4f(light*color+key*ggx(n,v,l,.39,vec3f(.022)),1.),vec4f(0.));
}
