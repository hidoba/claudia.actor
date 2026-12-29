// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
struct Varyings {
  @builtin(position) clip: vec4f,
  @location(0) pos: vec3f,
  @location(1) normal: vec3f,
  @location(2) uv: vec2f,
  @location(3) ao_thickness: vec2f,
}

@vertex fn vs(@location(0) pos: vec3f, @location(1) normal: vec3f, @location(2) uv: vec2f, @location(3) ao_aux: vec2f) -> Varyings {
  // The contact shadow is that of open eyes. A closing lid and the skin above it unfold from their crease into the light.
  var lit = 0.0;
  for (var i = 0; i < 2; i++) {
    lit = max(lit, 0.7 * frame.sh[i].w * smoothstep(31.0, 21.0, distance(pos, frame.eye[i].xyz)));
  }
  return Varyings(frame.view_proj * vec4f(pos, 1.0), pos, normal, uv, vec2f(max(ao_aux.x, lit), ao_aux.y));
}

const F0 = vec3f(0.028);
const RIM = vec3f(1.2, 0.6, 0.07);
const GOLD = vec3f(3.0, 1.75, 0.35);
const PALE = vec3f(1.2, 0.95, 1.3);
const SKY_DIR = vec3f(0.17, 0.62, 0.766);
const SKY_COLOR = vec3f(3.40, 1.53, 1.44);

// slope is x along +u, y along -v. The tangent frame comes from screen derivatives, so it follows the animated surface without vertex
// tangents.
fn bump(pos: vec3f, n: vec3f, uv: vec2f, slope: vec2f) -> vec3f {
  let across = cross(n, dpdy(pos));
  let down = cross(dpdx(pos), n);
  let du = dpdx(uv);
  let dv = dpdy(uv);
  let t = across * du.x + down * dv.x;
  let b = across * du.y + down * dv.y;
  let scale = inverseSqrt(max(max(dot(t, t), dot(b, b)), 1e-20));
  return normalize((t * slope.x - b * slope.y) * scale + n * sqrt(max(1.0 - dot(slope, slope), 0.01)));
}

// A sparse field of shallow depressions about 0.1–0.25 mm across. The
// gradient of the same height profile that occludes light turns the normal
// inwards. UV anchors follow expressions and avoid repeating the pore tile.
fn follicle(uv: vec2f) -> vec3f {
  let grid = uv * 348. + .24 * sin(uv.yx * vec2f(478.,387.));
  let cell = floor(grid);
  var r = fract(cell.xyx * vec3f(.1031, .1030, .0973));
  r += dot(r,r.yxz + 33.33);
  r = fract((r.xxy + r.yxx) * r.zyx);
  let p = fract(grid) - (.26 + .48 * r.xy);
  let sigma = .076 + .078 * r.z;
  let t = p * vec2f(1.,.86) / sigma;
  let radius = dot(t,t);
  let depth = smoothstep(.10,.86,fract(r.x * 17.31 + r.y * 5.96));
  let visible = 1. - smoothstep(.16, .69, max(fwidth(grid.x),fwidth(grid.y)));
  let falloff = exp(-.58 * radius) * (1. - smoothstep(.16,.26,max(abs(p.x),abs(p.y))));
  let pit = falloff * depth * visible;
  return vec3f(t * vec2f(-.55,.47) * pit, pit);
}

@fragment fn fs(in: Varyings) -> SceneOut {
  var albedo = textureSampleBias(skin_albedo, samp, in.uv, select(0., -.38, STUDIO)).rgb;
  // The bias, the widened roughness below and the soft ridge keep the glints from blinking while he moves.
  var detail = textureSampleBias(skin_detail, samp, in.uv, select(1.1, -.40, STUDIO));
  var relief = 1.;
  var face = 0.;
  var lip = 0.;
  if (STUDIO) {
    let shoulder = mix(vec3f(.452,.228,.167),vec3f(.567,.342,.277),
      select(smoothstep(.94,.82,in.uv.y),0.,in.uv.x < 0.));
    face = select(smoothstep(.072,.243,1.-in.uv.y),0.,in.uv.x < 0.);
    albedo = mix(shoulder, albedo*vec3f(.816,.884,1.035),face);
    detail = mix(vec4f(128./255.,128./255.,.606,1.),detail,face);
    lip = smoothstep(.093,.055,length((in.uv-vec2f(.5,.586))*vec2f(1.,1.95))) * smoothstep(.47,.19,albedo.g/max(.01,albedo.r));
    albedo *= mix(vec3f(1.),vec3f(1.19,.88,.68),lip);
    // Broad variation in the studio skin tint, in the original face UVs.
    // Keep the nose and brow light and let the temples fall into shadow.
    let centre = abs(in.uv.x - .5);
    let forehead = smoothstep(.16,.06,centre) * smoothstep(.367,.295,in.uv.y);
    let nose = smoothstep(.085,.028,centre) * smoothstep(.33,.395,in.uv.y) * smoothstep(.54,.467,in.uv.y);
    let upperLip = smoothstep(.59,.55,in.uv.y) * lip;
    let jaw = smoothstep(.48,.60,in.uv.y) * smoothstep(.74,.665,in.uv.y);
    albedo *= 1. + vec3f(.19,.117,.144) * forehead + vec3f(.22,.216,.23) * nose
               + vec3f(.53,.73,.68) * upperLip - (.047 + .089 * centre) * jaw * (1.-lip);

    // The studio knit is procedural, leaving texture slot 9 for the
    // tileable MetaHuman micro normal, cavity and ridge channels.
    let tile = textureSampleBias(clothes_detail, samp, in.uv * 17., -.35);
    let weight = face * (1. - .93 * lip) * (1. - .24 * forehead) * mix(.75,1.,smoothstep(2.,6.,frame.params.y));
    let cheek = smoothstep(.37,.45,in.uv.y) * smoothstep(.59,.48,in.uv.y);
    let pores = follicle(in.uv) * weight * (.26 + .54 * cheek + .29 * nose);
    let pore = (tile.z - .19) * weight;
    let ridge = (tile.w - .14) * weight;
    let slope = (detail.xy - 128./255.) * (.84 + .48 * lip) + (tile.xy - 128./255.) * (.36 * weight);
    detail = vec4f(slope + .5 * pores.xy + 128./255., detail.z + .048 * pore - .034 * ridge + .081 * pores.z, detail.w);
    relief = clamp(1. - .245 * pore + .102 * ridge + .53 * (detail.w - .98) - .38 * pores.z, .54, 1.12);
  }
  let ng = normalize(in.normal);
  let v = normalize(frame.camera.xyz - in.pos);
  let n = bump(in.pos, ng, in.uv, detail.xy * 2.0 - 256.0 / 255.0);
  let dx = dpdx(n);
  let dy = dpdy(n);
  let l = frame.sun_dir.xyz;
  let nv = saturate(dot(n, v));

  // Normals that vary inside one pixel widen the highlight instead of flickering (Tokuyoshi and Kaplanyan).
  let a = detail.z * detail.z;
  let variance = dot(dx, dx) + dot(dy, dy);
  let rough = sqrt(sqrt(saturate(a * a + min(select(.5, .104, STUDIO) * variance, .18))));

  // Creases and pores hide the sun at grazing angles, and hide the sky everywhere.
  // Clamped here and below because a triangle that only touches the edge of a pixel is read outside its range.
  let open = saturate(in.ao_thickness.x) * detail.w;
  let nl = saturate(dot(n, l));
  // Bumps just past the terminator still catch the sun, further round nothing does and the shadow lookup is skipped.
  let level = dot(ng, l);
  let facing = saturate(level * 6.0 + 0.6);
  var skim = vec3f(0.0);
  var lit = vec3f(0.0);
  if (facing > 0.0) {
    // Where the sun skims the skin, every ridge shades the slope behind it.
    let ridge = smoothstep(0.0, 1.4, nl / (max(level, 0.0) + 0.08));
    let shadow = sun_shadow(in.pos, ng);
    let light = mix(shadow, 1., select(0., .45 * smoothstep(.69,.78,in.uv.y), STUDIO));
    skim = frame.sun_color.rgb * (facing * light * ridge);
    lit = skim * saturate(nl + 2.0 * open * open - 1.0);
  }
  // Light bounced inside a crease picks up skin color (Jimenez et al., "Practical Realtime Strategies for Accurate Indirect Occlusion").
  let bounce = max(vec3f(open), ((open * (2.0404 * albedo - 0.3324) + (-4.7951 * albedo + 0.6417)) * open + (2.7552 * albedo + 0.6903)) * open);

  let mirror = env_brdf(nv, rough, F0);
  // Nothing bright is left to mirror inside a fold, and reflections in the last sliver before an outline flicker.
  // What is not reflected there enters the skin.
  let slant = saturate(dot(ng, v));
  let clear = open * open * saturate(4.0 * slant);
  // Toward an outline the skin turns to what lies behind it, like the lip under the nose, whose light the ambient term lacks.
  let toward = normalize(n + v * (2.0 * smoothstep(0.6, 0.0, slant)));
  var diffuse = (lit * nl + ambient(toward) * bounce) * (1.0 - mirror.x * clear);
  // Sun shining through ears and nostrils. The shadow map knows how far the light has traveled inside, or that the head is in the way.
  if (in.ao_thickness.y < 12.0) {
    let clip = frame.sun_view_proj * vec4f(in.pos, 1.0);
    let entry = textureLoad(shadow_map, vec2i((clip.xy * vec2f(0.5, -0.5) + 0.5) * 2048.0), 0);
    let depth_per_mm = length(vec3f(frame.sun_view_proj[0].z, frame.sun_view_proj[1].z, frame.sun_view_proj[2].z));
    let mm = max(max((clip.z - entry) / depth_per_mm, in.ao_thickness.y), 0.0);
    diffuse += frame.sun_color.rgb * exp(-mm * vec3f(0.3, 0.6, 1.2)) * (0.28 - 0.28 * dot(ng, l));
  }

  // When the sun stands behind him, light enters at the edge and leaves toward the camera: a golden rim that sss.wgsl gives a
  // soft inner border, partly kept sharp for the texture. The glints are gold there too, and as pale as the sun from every other side.
  let against = saturate(-dot(v, l)) * saturate(-dot(v, l));
  let rim = skim * RIM * (against * open * pow(1.0 - slant, 1.3));
  let glint = lit * mix(PALE, GOLD, against) * ggx(n, v, l, rough, F0);

  // The bright sky in front of him is too compact for the ambient term, so its reflection is a second, soft light, wider than
  // the skin alone would make it. Forehead and nose are oily, folds and cheeks dry: twice the shine per 0.14 of roughness.
  let oil = exp2((0.54 - detail.z) * 7.0);
  var shine = glint + 0.5 * rim + ambient_specular(reflect(-v, n), rough) * mirror + SKY_COLOR * oil * ggx(n, v, SKY_DIR, min(rough * 1.2, 1.0), F0);
  if (STUDIO) {
    // A compact flash reflection over a broader skin sheen. The fine
    // normal affects the highlights even where subsurface light spreads.
    let tight = ggx(n,v,l,max(.257,rough * .84),F0);
    let wide = ggx(normalize(mix(n,ng,.58)),v,l,rough * 1.16,F0);
    shine = lit * (.31 * tight * relief + 1.57 * wide) + ambient_specular(reflect(-v,n),rough)*mirror;
    let edge = 1. - smoothstep(.27, .96, slant);
    let fill = .038 + .122 * clamp(ng.x, -.6, .6) + .076 * ng.y;
    diffuse *= 1. + face * (fill - edge * vec3f(.38,.34,.32));
  }
  // Half of the texture's brightness variation skips the blur in sss.wgsl, so freckles and pores stay crisp.
  // Creases are darkened after the blur, which would fill them with light again.
  let crisp = sqrt(dot(albedo, vec3f(0.2126, 0.7152, 0.0722)) * 4.0 + 0.01);
  return SceneOut(vec4f(min(shine * clear, vec3f(6.0)), crisp * relief * smoothstep(0.1, 0.8, detail.w)), vec4f((diffuse * albedo + 0.5 * rim) / crisp, 1.0 / in.clip.w));
}
