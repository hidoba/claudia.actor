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
@group(0) @binding(11) var torso_albedo: texture_2d<f32>;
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

// Three shallow folds outside the canthus. The longitudinal taper and
// transverse profile are in skin texels, so the creases move with the face.
// Return the normal slope in tangent space and a small cavity term.
fn smileLines(uv: vec2f, side: u32) -> vec3f {
  let p = vec2f(abs(uv.x-.5),uv.y)*2048. - vec2f(364.,785.);
  let footprint = fwidth(p);
  let lift = smoothstep(.30,.99,frame.eye_smile[side]);
  if (lift<=0. || p.x< -34. || p.x>112. || abs(p.y)>80.) { return vec3f(0.); }
  let signU = select(-1.,1.,side==1u);
  let squeeze = smoothstep(.08,.44,frame.eye_smile[side+2u]);
  let amount = 1.25*lift*(.72+.28*squeeze);
  // A short upper fold, the main crease and a softer one below it.
  let t = p.x;
  let start = vec3f(-1.,-11.,-22.);
  let end = vec3f(78.,106.,74.) + signU*vec3f(-5.,4.,6.);
  let taper = smoothstep(start,start+vec3f(25.,32.,32.),vec3f(t))
            * (1.-smoothstep(end*vec3f(.47,.46,.32),end,vec3f(t)));
  let curve = vec3f(.0009,-.0017,-.0030);
  let slope = vec3f(-.19,.20,.63) + signU*vec3f(.025,-.03,.04);
  let axis = vec3f(-5.,5.,15.) + t*(slope+curve*t);
  let tangent = slope+2.*t*curve;
  let width = vec3f(2.05,2.65,2.7);
  let pixel = footprint.y+abs(tangent)*footprint.x;
  let sigma = sqrt(width*width+.10*pixel*pixel);
  let d = (p.y-axis)/sigma;
  let grooves = amount*vec3f(.74,1.,.87)*taper*exp(-.5*d*d)*width/sigma;
  let gradient = d*grooves*width/sigma;
  return vec3f(signU*dot(gradient,tangent),dot(gradient,vec3f(1.)),dot(grooves,vec3f(1.)));
}

@fragment fn fs(in: Varyings) -> SceneOut {
  // Shift only the thin pigment at the fold, together with the normal map
  // and every lid texture used during a blink. Distances are skin texels.
  var creaseFade = 0.;
  var skinUV = in.uv;
  if (STUDIO && in.uv.y>.31 && in.uv.y<.38) {
    let side = u32(in.uv.x>.5);
    let u = abs(in.uv.x-.5)*2048.;
    let inner = max(0.,225.-u);
    let outer = max(0.,u-242.);
    let fold = 695.5 + .0059*inner*inner + .056*inner + .002*outer*outer;
    let dist = 2048.*in.uv.y - fold;
    let span = smoothstep(143.,195.,u)*(1.-smoothstep(292.,348.,u));
    let open = 1.-smoothstep(.24,.83,frame.sh[side+2u].w);
    let shift = span*open*(2.+frame.smile[side]*select(1.2,6.6,side==1u));
    creaseFade = span*open*(1.-smoothstep(5.,19.,abs(dist-shift)));
    skinUV.y -= shift*(1.-smoothstep(2.,27.,abs(dist)))/2048.;
  }
  var albedo = textureSampleBias(skin_albedo, samp, skinUV, select(0., -.38, STUDIO)).rgb;
  // The bias, the widened roughness below and the soft ridge keep the glints from blinking while he moves.
  var detail = textureSampleBias(skin_detail, samp, skinUV, select(1.1, -.40, STUDIO));
  var relief = 1.;
  var face = 0.;
  var lip = 0.;
  var unfolded = 0.;
  if (STUDIO) {
    // Sample the two nearest V10 fold levels as the lid closes. The spare
    // eye tile holds four rows on the same texel grid as the skin atlas.
    let side = u32(in.uv.x>.5);
    let lidUV = skinUV*2048. - vec2f(640.+512.*f32(side),656.);
    let d = min(lidUV,vec2f(256.,128.)-lidUV);
    let amount = smoothstep(.16,.96,frame.sh[side+2u].w);
    unfolded = amount*smoothstep(1.,11.,min(d.x,d.y));
    let lod = clamp(log2(7.5/frame.params.y),0.,3.);
    if (unfolded>.0001) {
      let level = 3.*(1.-amount);
      let uv = (vec2f(512.+256.*f32(side),512.+128.*floor(level))+lidUV)/1024.;
      let a = textureSampleLevel(eye_tex,samp,uv,lod);
      let b = textureSampleLevel(eye_tex,samp,uv+vec2f(0.,.125),lod);
      albedo = mix(albedo,mix(a.rgb,b.rgb,fract(level)),smoothstep(1.,11.,min(d.x,d.y)));
    }
    // UDIM 1002 is bound to the moving shoulders, with the original
    // neck UVs on the head side of the seam. Preserve the studio tint.
    let torso = in.uv.x < 0.;
    let surface = textureSampleBias(torso_albedo,samp,in.uv+vec2f(1.,0.),-.25).rgb;
    let tint = select(albedo/vec3f(.696,.38,.26),surface/vec3f(.185,.174,.165),torso);
    let fade = select(1.-smoothstep(.955,.992,in.uv.y),saturate(in.ao_thickness.y-16.),torso);
    let variation = clamp(mix(vec3f(1.),tint,fade*select(.55,.38,torso)),vec3f(.61),vec3f(1.17));
    let shoulder = variation * mix(vec3f(.452,.228,.167),vec3f(.567,.342,.277),
      select(smoothstep(.94,.82,in.uv.y),0.,in.uv.x < 0.));
    face = select(smoothstep(.072,.243,1.-in.uv.y),0.,in.uv.x < 0.);
    albedo = mix(shoulder, albedo*vec3f(.816,.884,1.035),face);
    detail = mix(vec4f(128./255.,128./255.,.606,1.),detail,select(.46*fade+.54*face,0.,torso));
    let region = select(in.uv,vec2f(0.,1.),torso);
    lip = smoothstep(.093,.055,length((region-vec2f(.5,.586))*vec2f(1.,1.95))) * smoothstep(.47,.19,albedo.g/max(.01,albedo.r));
    // Broad variation in the studio skin tint, in the original face UVs.
    let centre = abs(region.x - .5);
    let forehead = smoothstep(.105,.025,centre) * smoothstep(.367,.295,region.y);
    let nose = smoothstep(.085,.028,centre) * smoothstep(.33,.395,region.y) * smoothstep(.54,.467,region.y);
    let cheek = smoothstep(.37,.45,region.y) * smoothstep(.59,.48,region.y);
    let orbital = 1. - smoothstep(.047,.096,length((vec2f(centre,region.y)-vec2f(.121,.375))*vec2f(1.,1.67)));
    // The tear ducts also have separate UV islands above the scalp.
    let duct = 1. - smoothstep(.005,.017,distance(vec2f(centre,region.y),vec2f(.079,.382)));
    let inner = 1. - smoothstep(.009,.025,distance(vec2f(centre,region.y),vec2f(.476,.125)));
    let lid = 1. - smoothstep(.036,.065,length((vec2f(centre,region.y)-vec2f(.121,.379))*vec2f(1.,2.8)));
    let margin = lid * (1.-smoothstep(.004,.016,abs(region.y-.378)));
    let upper = lid * (1.-smoothstep(.375,.382,region.y)) * smoothstep(.35,.368,region.y);
    let jaw = smoothstep(.663,.724,region.y) * smoothstep(.80,.74,region.y);
    let tip = 1. - smoothstep(.008,.028,distance(vec2f(centre,region.y),vec2f(0.,.471)));
    albedo *= 1. + vec3f(.18,.10,.14) * forehead + vec3f(.18,.16,.18) * nose + .122 * tip
               + vec3f(.086,.065,.082) * cheek * smoothstep(.052,.10,centre)
               - vec3f(.17,.024,.021) * orbital * smoothstep(.069,.103,centre) - .17 * jaw
               + vec3f(.22,.056,.055) * duct + vec3f(.16,-.062,-.074) * inner
               - vec3f(.085,.15,.19) * margin - vec3f(.24,.18,.19) * upper * (1.-unfolded)
               + vec3f(.125,.042,.078) * unfolded;
    detail.z = mix(detail.z,.69,.8*max(lid,inner));
    detail = vec4f(mix(detail.xy,vec2f(128./255.),.58*unfolded),detail.zw);

    // Ease the dark core of the painted crease as it reaches the lashes.
    albedo *= 1. + creaseFade*(.12+.37*frame.smile[side]);
    // Same arc as FoldDriver in performance.zig. Keep the roll less glossy
    // than the tear line while retaining the natural skin texture.
    let x = (centre*2048.-277.)/104.;
    let y = region.y*2048.-848.+34.*x*x-4.*x;
    let smile = smoothstep(.08,.75,frame.smile[side]);
    let band = (1.-smoothstep(.62,1.08,abs(x)))*smoothstep(793.,813.,region.y*2048.);
    let cushion = band*(1.-smoothstep(3.,39.,abs(y+15.)));
    let trough = band*(1.-smoothstep(0.,14.,abs(y-10.)));
    let warmth = band*(1.-smoothstep(12.,44.,abs(y-7.)));
    albedo *= 1.+(.16+.84*smile)*(cushion*vec3f(.02,.09,.08)-.25*trough+warmth*vec3f(.08,.14,.08));
    detail.z += cushion*.19;
    // The studio knit is procedural, leaving texture slot 9 for the
    // tileable MetaHuman micro normal, cavity and ridge channels.
    let tile = textureSampleBias(clothes_detail, samp, in.uv * select(17.,48.,torso), -.35);
    let weight = (.45+.55*face) * (1. - .93 * lip) * (1. - .24 * forehead) * mix(.75,1.,smoothstep(2.,6.,frame.params.y));
    let pores = follicle(in.uv) * weight * (.26 + .54 * cheek + .29 * nose);
    let pore = (tile.z - .19) * weight;
    let ridge = (tile.w - .14) * weight;
    let slope = (detail.xy - 128./255.) * (.84 + .48 * lip + .18 * face * (1.-lip)) + (tile.xy - 128./255.) * (.50 * weight);
    detail = vec4f(slope + .61 * pores.xy + 128./255., detail.z + .014 * face * (1.-lip) + .056 * pore - .041 * ridge + .095 * pores.z, detail.w);
    relief = clamp(1. - .285 * pore + .122 * ridge + .53 * (detail.w - .98) - .45 * pores.z, .54, 1.12);
    let lines = smileLines(region,side);
    detail = vec4f(detail.xy + .082*lines.xy, detail.z + .105*lines.z, detail.w*(1.-.15*lines.z));
    relief *= 1.-.31*lines.z;
  }
  let ng = normalize(in.normal);
  let v = normalize(frame.camera.xyz - in.pos);
  let n = bump(in.pos, ng, in.uv, detail.xy * 2.0 - 256.0 / 255.0);
  let atlas = select(in.uv,vec2f(0.,1.),STUDIO && in.uv.x<0.);
  let dx = dpdx(n);
  let dy = dpdy(n);
  let portrait = STUDIO && frame.sh[7].w > .5;
  let key = key_at(in.pos);
  let l = select(key.direction, normalize(frame.sun_dir.xyz * frame.sun_dir.w - in.pos), portrait);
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
  var shadow = 1.;
  if (facing > 0.0) {
    // Where the sun skims the skin, every ridge shades the slope behind it.
    let ridge = smoothstep(0.0, 1.4, nl / (max(level, 0.0) + 0.08));
    shadow = sun_shadow(in.pos, ng);
    let light = mix(shadow, 1., select(0., .45 * smoothstep(.69,.78,atlas.y), STUDIO));
    skim = frame.sun_color.rgb * (key.gain * facing * light * ridge);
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
    diffuse += frame.sun_color.rgb * key.gain * exp(-mm * vec3f(0.3, 0.6, 1.2)) * (0.28 - 0.28 * dot(ng, l));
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
    var compact = lit;
    var compactDir = l;
    if (frame.sh[6].w > 0.) {
      // Split out the nearby catchlight from the calibrated direct light.
      // Studio166 uses 9.15 lm with diffuse scale .098. Relative to the
      // 24.5 lm rectangular key this supplies ~7% at the opening mark.
      let lamp = catch_at(in.pos);
      let cosine = saturate(dot(n,lamp.direction));
      compactDir = lamp.direction;
      compact = frame.sun_color.rgb * vec3f(1.,.931,.826) * lamp.gain
              * shadow * facing * saturate(cosine + 2. * open * open - 1.);
      diffuse += .07 * (compact * cosine - lit * nl) * (1. - mirror.x * clear);
    }
    let tight = ggx(n,v,compactDir,max(.257,rough * .84),F0);
    let wide = ggx(normalize(mix(n,ng,.58)),v,l,rough * 1.16,F0);
    shine = compact * (.31 * tight * relief) + lit * (1.57 * wide) + ambient_specular(reflect(-v,n),rough)*mirror;
    let edge = 1. - smoothstep(.27, .96, slant);
    // Allow indirect light around the cheeks and nose. Attenuate it
    // where the fringe and side locks also block the studio key.
    let fill = -.008 + .029 * clamp(ng.x, -.6, .6) + .06 * ng.y;
    let side = abs(atlas.x-.5);
    let temple = smoothstep(.029,.095,side) * smoothstep(.34,.27,atlas.y);
    let ear = smoothstep(.262,.324,side) * smoothstep(.64,.55,atlas.y);
    let occlusion = frame.sh[8].w * max(.43 * temple,.58 * ear) * smoothstep(.17,.22,atlas.y) * (1.-.44 * shadow);
    diffuse *= 1. + face * (fill - edge * vec3f(.124,.135,.149) - occlusion);
    shine *= (1. - face * occlusion) * (1. - .75*unfolded);
    // The dry folds beside the mouth shouldn't reflect like the wet lip.
    let crease = length((vec2f(abs(atlas.x-.5), atlas.y)-vec2f(.095,.611))*vec2f(1.28,1.));
    shine *= 1. - .91 * face * (1.-lip) * smoothstep(.084,.027,crease);
    // The compressed cheek blocks ambient light at the fold. Use material
    // coordinates so the small groove stays with its own patch of skin.
    let lift = select(frame.smile.x,frame.smile.y,atlas.x>.5)*face;
    if (lift>.001 && side<.22 && atlas.y>.44 && atlas.y<.72) {
      let a = (atlas.y-.577)/.027;
      let d = (side-.124+.012*a*a-.005*a)/.009;
      let b = (atlas.y-.583)/.036;
      let e = (side-.165+.012*b+.006*b*b)/.010;
      let r = (atlas.y-.542)/.036;
      let f = (side-.111-.026*r+.012*r*r)/.008;
      let cavity = .48*exp(-d*d-a*a) + .38*exp(-e*e-b*b) + .19*exp(-f*f-r*r);
      let compression = lift*(.66+.075*lift);
      let occluded = compression*cavity;
      diffuse *= 1. - .61*occluded;
      relief *= 1. - .58*occluded;
      shine *= 1. - saturate(occluded*3.);
      // Rolled-out lower lip catches the studio key over a broader area.
      let cushion = length((vec2f(side, atlas.y)-vec2f(.102,.616))*vec2f(1.,1.16));
      diffuse *= 1. + .16*lift*smoothstep(.068,.015,cushion);
      let vermilion = lip*lift;
      let fullness = smoothstep(.112,.034,side) * smoothstep(.55,.607,atlas.y)*smoothstep(.648,.614,atlas.y);
      diffuse *= 1. + fullness * lift * vec3f(.21,.24,.21);
      diffuse *= 1. + vermilion*vec3f(.22,.24,.21);
      let lower = smoothstep(.592,.607,atlas.y)*smoothstep(.634,.617,atlas.y);
      shine *= 1. + .15*lower*vermilion - .33*vermilion*(1.-lower);
      let tuck = frame.smile.w;
      let furrow = (side-.174+.018*b)/.008;
      let shade = tuck*(.15*exp(-furrow*furrow-b*b)+.16*exp(-f*f-r*r));
      diffuse *= 1. - shade;
      relief *= 1. - shade;
      let peak = lower*lip*exp(-pow(side/.029,2.))*frame.smile.z;
      shine *= 1. + 2.65*peak;
      diffuse *= 1. + peak * vec3f(.21,.23,.23) - lip*frame.smile.z*vec3f(.082,.092,.057);
      // The bunched cheek turns toward the key, just above the fold.
      let cheek = vec2f((side-.132)/.052,(atlas.y-.481)/.042);
      shine *= 1. + 0.40*tuck*exp(-dot(cheek,cheek));
    }
    if (portrait) {
      // Fixed p000 fill and bounce positions in eye-centred millimetres.
      let toFill = normalize(vec3f(347.511,-225.553,409.854) - in.pos);
      let toBounce = normalize(vec3f(-514.076,113.562,533.767) - in.pos);
      let room = .085 * dot(ng,toFill) + .061 * dot(ng,toBounce);
      diffuse *= .95 + room - .152 * face + .08 * lip;
      // The material atlas was fitted for the video response. Balance
      // its green and blue channels before the single-shot film curve.
      let upper = face * smoothstep(.41,.32,atlas.y);
      let malar = smoothstep(.37,.45,atlas.y) * smoothstep(.56,.49,atlas.y)
                 * smoothstep(.054,.125,abs(atlas.x-.5));
      let under = smoothstep(.647,.713,atlas.y) * smoothstep(.823,.721,atlas.y);
      let shoulder = (1.-face) * smoothstep(55.,103.,abs(in.pos.x));
      let central = smoothstep(.15,.057,abs(atlas.x-.5));
      let temples = smoothstep(.093,.147,abs(atlas.x-.5)) * face * smoothstep(.39,.30,atlas.y);
      let sideFalloff = smoothstep(46.,65.,-in.pos.x)*face;
      diffuse *= mix(vec3f(1.079,1.077,.994),vec3f(1.073,1.019,.892),face)
                * (1.-.11*upper-.13*malar-.16*edge-.077*under-.18*shoulder-.21*sideFalloff)
                * (1.+.086*upper*central-.29*temples-.082*lip);
      let jawline = smoothstep(.648,.681,atlas.y) * smoothstep(.787,.73,atlas.y);
      diffuse *= 1. - .21*jawline - .063*shoulder;
      diffuse *= 1. + vec3f(.046,-.065,-.14)*lip - vec3f(.064,.021,.032)*upper
                    + .041*smoothstep(.57,.62,atlas.y)*face;
      let philtrum = central * smoothstep(.488,.515,atlas.y) * smoothstep(.566,.535,atlas.y);
      shine *= mix(.83,1.12 + .08*lip,face) * (1.-.29*upper-.29*malar-.22*lip-.39*under-.67*philtrum);
    }
  }
  // Half of the texture's brightness variation skips the blur in sss.wgsl, so freckles and pores stay crisp.
  // Creases are darkened after the blur, which would fill them with light again.
  let crisp = sqrt(dot(albedo, vec3f(0.2126, 0.7152, 0.0722)) * 4.0 + 0.01);
  return SceneOut(vec4f(min(shine * clear, vec3f(6.0)), crisp * relief * smoothstep(0.1, 0.8, detail.w)), vec4f((diffuse * albedo + 0.5 * rim) / crisp, 1.0 / in.clip.w));
}
