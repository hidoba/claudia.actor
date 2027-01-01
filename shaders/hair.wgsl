// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// One camera-facing ribbon per types.Strand. Light is computed per point; only the sun shadow is looked up per pixel.
// Point w holds the radius in whole micrometers plus the brightness of the hair there as the fraction, see pack() in core/hair.zig.
struct Varyings {
  @builtin(position) clip: vec4f,
  // Centroid keeps the light in range on hairs that barely touch a pixel, which would flash otherwise.
  @location(0) @interpolate(perspective, centroid) sky: vec4f, // a = radius in px
  @location(1) @interpolate(perspective, centroid) sun: vec4f, // a = opacity
  @location(2) pos_side: vec4f, // w = px from the middle of the hair
  @location(3) @interpolate(flat) root_normal: vec3f,
  @location(4) @interpolate(perspective, centroid) bleed: vec4f, // light that the skin blur adds on the hair, a = px beside it in which it shades the skin
}

// Depth of field blurs the lashes with the scalp hair, at their own distance.
// 0 draws every strand, 1 leaves the lashes out, 2 draws only the lashes.
override LASHES: i32 = 0;

const FUZZ = 0.0;
const BROW = 1.0;
const LASH = 2.0;
override LENS_FIBRE: bool = false;
override LASH_START: u32 = 0u;
const SHUT_LASH = 4.0;

@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) i: u32) -> Varyings {
  let first = i * 8u + 1u;
  let look = hair[first - 1u];
  if (LASHES > 0 && (LASHES == 2) != (look.w == LASH || look.w == SHUT_LASH)) {
    return Varyings(vec4f(0.,0.,-1.,1.),vec4f(0.),vec4f(0.),vec4f(0.),vec3f(0.,0.,1.),vec4f(0.));
  }
  // The lens draw has 16 intervals along each curved shaft. The normal
  // draw keeps the compact six-point groom and skips these strands.
  let split = STUDIO && frame.sh[7].w < 0. && frame.optics.z > 0. && (look.w == LASH || look.w == FUZZ);
  // The original Wide lashes started at 9670. Keep each fibre's
  // density, taper and curl when a new brow or vellus groom precedes it.
  let id = select(i, i-LASH_START+9670u, LENS_FIBRE && look.w == LASH);
  let seed = fract(f32((id*2654435761u)>>8u)/16777216.);
  let upper = smoothstep(43.,62.,floor(hair[first+1u].w));
  let shut = max(frame.sh[0].w,frame.sh[1].w);
  let handheld = STUDIO && frame.sh[7].w < -1.5;
  let density = mix(select(.68,.94,frame.sh[7].w < -2.5),select(select(.235,.52,handheld),.30,frame.sh[7].w < -2.5),upper);
  if (split != LENS_FIBRE || (split && look.w == LASH && seed > density+.18*upper)) {
    var empty: Varyings;
    empty.clip = vec4f(0.,0.,-1.,1.);
    return empty;
  }
  let k = clamp(v / 2u, 1u, 6u);
  let u = select(f32(k-1u)*.2, f32(v/2u)/16., LENS_FIBRE && look.w == LASH);
  var p = hair[first + k];
  let macroLash = STUDIO && frame.sh[7].w < 0. && look.w == LASH;
  var t = normalize(hair[first + clamp(k + 1u, 2u, 6u)].xyz - hair[first + k - min(k - 1u, 1u)].xyz);
  if (macroLash) {
    // Sample a cubic through the groom's root and tip. Use its tangent
    // to turn the ribbon smoothly around the tight curl of the lower lid.
    // A small fixed change of reach and splay per follicle breaks up
    // clusters while both control points follow the lid rotation.
    let skew = fract(f32((i*2246822519u)>>8u)/16777216.)-.5;
    let axis = normalize(frame.eye[1].xyz-frame.eye[0].xyz);
    let root = hair[first+1u].xyz;
    let a = mix(hair[first+1u].xyz,hair[first+3u].xyz,u);
    let b = mix(hair[first+3u].xyz,hair[first+4u].xyz,u);
    let c = mix(hair[first+4u].xyz,hair[first+6u].xyz,u);
    let ab = mix(a,b,u);
    let bc = mix(b,c,u);
    let outer = smoothstep(25.,44.,abs(dot(root-.5*(frame.eye[0].xyz+frame.eye[1].xyz),axis)));
    let reach = select(1.,mix(1.09,.79,upper),frame.sh[7].w < -2.5)*(.84+.24*fract(seed*53.))*select(1.,1.+(.05+.27*outer)*upper,handheld);
    var splay = axis * (.59*skew);
    // As the lid rolls shut, the lash base turns down and the tip
    // continues out over the lower lid. Preserve its measured length.
    let side = u32(distance(root,frame.eye[1].xyz)<distance(root,frame.eye[0].xyz));
    let blink = upper*smoothstep(.19,.89,frame.sh[side+2u].w);
    let forward = normalize(cross(axis,vec3f(0.,1.,0.)));
    let down = cross(axis,forward);
    let chord = hair[first+6u].xyz-root;
    let extent = length(chord);
    let fall = (forward*.80+down*(.67+.27*skew))*extent+axis*dot(chord,axis)*.67;
    let curl = (forward*.14-down*.306+axis*(skew*.31))*extent;
    // At halfway the lashes point nearly at the lens. Line up the
    // projected tangents so the tips do not fold over the shafts.
    let mid = 4.*blink*(1.-blink);
    let straight = normalize(mix(chord,fall+curl,blink))*extent;
    let path = mix(mix(mix(ab,bc,u)-root,u*(fall+curl*u),blink),straight*u,.88*mid);
    let tangent = mix(mix(3.*(bc-ab),fall+2.*u*curl,blink),straight,.88*mid);
    // Each follicle emerges at its own height across the narrow
    // anterior margin. Carry this offset through the curl.
    let inset = (.66+.74*fract(seed*37.))*blink*smoothstep(.35,.91,blink);
    var base = forward*(1.33*inset+.35*blink)-down*inset;
    if (handheld) {
      // The outside fan sweeps toward the temples, the inner row
      // emerges close to the rim and curves gently away from it.
      let outwards = axis*select(-1.,1.,side==1u);
      splay += upper*(outwards*(3.74*outer+.84*skew) + down*(.56+.9*skew+1.1*outer))*(1.-.55*blink);
      base += upper*(1.-blink)*(.63*down+.22*forward);
      if (frame.sh[7].w < -2.5) {
        splay -= upper*(1.-blink)*(2.1*outer*outwards+down*(1.15+1.42*outer+skew*2.35));
        base *= .56;
      }
    }
    p = vec4f(root + path*reach + splay*u*u + base*(1.-u) - down*(mid*.54*(1.-u)),hair[first+1u].w);
    t = normalize(tangent*reach+2.*u*splay+down*mid*.54-base);
  }
  let to_eye = normalize(frame.camera.xyz - p.xyz);
  let key = key_at(p.xyz);
  let l = key.direction;
  let up = normalize(hair[first + 1u].xyz - hair[first].xyz);

  // Azimuthal lobes: mirror reflection, light passing through, light bouncing inside (Karis, "Physically Based Hair Shading").
  let sl = dot(l, t);
  let sv = dot(to_eye, t);
  let cl = l - sl * t;
  let cv = to_eye - sv * t;
  let cos_phi = dot(cl, cv) / sqrt(dot(cl, cl) * dot(cv, cv) + 1e-4);
  let around = sqrt(saturate(0.5 + 0.5 * cos_phi));
  // The photo's brown, for the studio flash it was matched under.
  let warm = STUDIO && look.w == BROW && frame.sh[7].w > .5;
  let color = look.rgb * fract(p.w) * select(vec3f(1.), vec3f(3.03,1.30,.68), warm);
  let mirror = 0.25 * around * 0.09 * lobe(sl + sv + 0.07, 0.14);
  let through = 1.6 * exp(-3.65 * cos_phi - 3.98) * sqrt(color) * lobe(sl + sv - 0.035, 0.25);
  let inside = exp(17.0 * cos_phi - 16.78) * color * lobe(sl + sv - 0.14, 0.3);
  // Light scattered between neighbouring hairs. Hairs stay lit a little beyond the terminator of the skin.
  let wrap = saturate(dot(up, l) * 0.5 + 0.5) * sqrt(saturate(1.0 - sl * sl));
  let day = smoothstep(-0.12, 0.12, dot(up, l));
  var sun = frame.sun_color.rgb * day * (color * wrap * 0.5 + (mirror + through + inside) * 1.5);

  if (STUDIO) {
    sun = frame.sun_color.rgb * day * (color * wrap * .66 + mirror * .62 + inside * .6);
  }
  let lash = STUDIO && look.w == LASH;
  // Extra coverage near the lash roots, tapering into separate fine tips.
  let taper = (1.-.86*pow(u,1.42))*(1.-smoothstep(.88,1.,u));
  let spread = select(mix(1.08,.94,smoothstep(2.,6.,f32(k))),
                      select(.45,mix(1.17,select(.82,1.08,handheld),upper),LENS_FIBRE)*(.85+.39*fract(seed*17.))*taper,macroLash);
  let brow = STUDIO && look.w == BROW;
  let emergence = select(1.,(.29+.71*smoothstep(.01,.138,u))*(1.-.13*shut),macroLash);
  let radius = emergence * floor(p.w) * 0.001 * frame.params.y * select(select(1.,1.14,brow),spread,lash);
  // The original portrait only needs fuzz along the outline. The root decides for the whole hair.
  let slant = abs(dot(up, normalize(frame.camera.xyz - hair[first].xyz)));
  var opacity = select(1.0, smoothstep(0.2, 0.1, slant), look.w == FUZZ);
  if (look.w == SHUT_LASH) { opacity = frame.sh[select(0, 1, distance(p.xyz, frame.eye[1].xyz) < distance(p.xyz, frame.eye[0].xyz))].w; }
  // Mostly mirrored sky, so less tinted than the light on skin.
  let fill = ambient(normalize(normalize(cv) + up));
  var sky = color * mix(fill, vec3f(dot(fill, vec3f(0.3, 0.5, 0.2))), 0.7);
  if (STUDIO && look.w != FUZZ) {
    // Let skin show through the thinner, more isolated hairs.
    opacity *= select(.94,.88,lash);
    if (frame.sh[7].w > .5) {
      sun *= .21;
      opacity *= 1.09;
    }
    if (brow) {
      // Soft secondary reflection along the shaft, strongest over the
      // curved midsection. The skin remains visible at fine tips.
      let rim = lobe(sl + sv - .17,.29) * around * (.5+.5*wrap);
      // Stable cuticle variation, independent of the camera and expression.
      let flash = select(1.,.32,frame.sh[7].w > .5);
      let gloss = (.006+.025*seed*seed) * lobe(sl+sv-.10*seed,.16+.15*seed);
      sun += frame.sun_color.rgb * day * flash * (gloss + (.004 + .040*sqrt(color)) * rim);
      sky += color * (.12+.82*seed) * mix(.4,1.,smoothstep(1.,3.,f32(k)));
      opacity *= mix(.91,.67,smoothstep(4.,6.,f32(k)));
      let axis = normalize(frame.eye[1].xyz-frame.eye[0].xyz);
      let base = hair[first+1u].xyz - .5*(frame.eye[0].xyz+frame.eye[1].xyz);
      opacity *= 1.-.30*smoothstep(45.,57.,abs(dot(base,axis)));
    }
    if (lash) {
      // The outside fan has more overlapping strands. Reduce coverage
      // there, using the root so the tip keeps its taper through a blink.
      let axis = normalize(frame.eye[1].xyz-frame.eye[0].xyz);
      let root = hair[first].xyz - .5*(frame.eye[0].xyz+frame.eye[1].xyz);
      opacity *= 1.-.25*smoothstep(35.,45.,abs(dot(root,axis)));
      if (frame.sh[7].w > .5) {
        // Several rows project onto the same lid at grazing angles.
        // Reduce their combined opacity, retaining the dark lash roots.
        let overlap = smoothstep(.60,.99,abs(dot(axis,to_eye)));
        opacity *= 1.-overlap*mix(.20,.53,smoothstep(1.,4.,f32(k)));
      }
      // Let the first segment emerge gradually from the lid.
      if (macroLash) {
        opacity *= (.85+.15*fract(17.*seed))*smoothstep(.006,.15,u);
        // Broad reflections along the fibre, strongest through the curl.
        sun += frame.sun_color.rgb*day*around*(.014+.025*seed)*lobe(sl+sv-.16,.19);
        if (LENS_FIBRE && seed > density) { opacity *= smoothstep(.1,.77,shut); }
        opacity *= 1.+.16*shut;
      }
    }
    sky += select(vec3f(.44),vec3f(1.19,1.32,.93),lash) * color;
    if (macroLash) {
      sun *= 1.-.71*shut;
      sky *= mix(vec3f(1.),vec3f(.72,.426,.362),shut);
      if (handheld) {
        sun *= .32;
        sky *= .33;
      }
    }
    if (frame.sh[7].w < -2.5 && look.w == BROW) {
      opacity *= 1.24;
      sky *= .45;
      sun *= .47;
    } else if (handheld && look.w == BROW) { opacity *= .81; }
    if (frame.sh[7].w < -2.5 && lash) { opacity *= 1.02; }
    if (frame.sh[7].w > .5) { sky *= .17; }
  }
  if (STUDIO && look.w == FUZZ) {
    // Translucent hairs also catch the flash over the face. Keep the
    // projected radius physical and let the existing coverage fade them.
    let rim = pow(1.0 - slant, 2.0);
    let sheen = lobe(sl + sv - .07, .42);
    let scatter = smoothstep(-.4,.4,dot(up,l));
    sky = sqrt(color) * fill * (.59 + .48 * rim);
    sun = sqrt(color) * frame.sun_color.rgb * scatter * (.48 + .67 * sheen + rim * .56);
    opacity = (.17 + .53 * smoothstep(2.,9.,frame.params.y)) * (.69 + .31 * rim);
    // Warm translucent shafts with a darker base. The soft grazing
    // reflection gets brighter as hairs lift clear of the silhouette.
    let magnify = select(0.,smoothstep(8.,30.,frame.params.y),frame.sh[7].w < 0.);
    let scatterTint = mix(vec3f(.064,.037,.021),vec3f(.78,.61,.48),seed);
    let sheenWeight = .32+.54*rim+.14*seed;
    sun = mix(sun,scatterTint*frame.sun_color.rgb*scatter*(.54+sheen*(.46+.64*rim)),magnify);
    sky = mix(sky,scatterTint*fill*sheenWeight+vec3f(.15,.128,.10)*rim,magnify);
    opacity *= mix(1.,(1.46+.33*seed+.21*rim)*(.43+.57*smoothstep(0.,.29,u)),magnify);
    if (handheld) { opacity *= .22; }
  }

  var bleed = select(vec4f(0.0), vec4f(fill * vec3f(0.13, 0.03, 0.015) * saturate(dot(up, to_eye)), 8.0 * radius), look.w == SHUT_LASH);
  // Fade a narrow contact shadow into the lit skin between lash roots.
  if (brow) { bleed.a = 2.8 * radius * (1.-smoothstep(1.,5.,f32(k))); }
  if (lash) { bleed.a = 4.4 * radius * (1.-smoothstep(.2,.8,u)); }
  // Integrate the narrow ribbons over a soft pixel footprint at portrait
  // distance. Preserve their energy and leave the rest of the face sharp.
  if (lash || brow) { bleed.r = select(.35,.03,frame.sh[7].w > .5)*(1.-smoothstep(3.,9.,frame.params.y)); }
  if (macroLash) {
    bleed.r += (.011+.027*shut)*frame.params.y;
    bleed.a *= 1.-.21*shut;
    // Short longitudinal catches on the round shafts. The extra
    // channels are unused for the skin diffusion pass in studio.
    let band = 1.-smoothstep(.008,.066,abs(u-.176-.11*fract(5.*seed)));
    bleed.g = (.009+.71*pow(fract(seed*41.),4.))*band*upper*shut;
    // At mid-blink the shaft sweeps across the lens axis. Broaden
    // the footprint at that angle, resolving the resting lashes again
    // at both ends of the blink.
    let travel = smoothstep(.16,.53,shut)*(1.-smoothstep(.53,.87,shut));
    bleed.b = upper*travel*frame.params.y*(.137+.1*u);
  }
  if (STUDIO && look.w == FUZZ && frame.sh[7].w < 0.) {
    bleed.a = 2.8*radius*(1.-smoothstep(0.,.54,u));
    bleed.r = .003*frame.params.y;
  }
  let from_middle = (f32(v & 1u) * 2.0 - 1.0) * (radius + 0.5 + bleed.a + select(0.,bleed.r,STUDIO));
  let pos = p.xyz + normalize(cross(t, to_eye)) * (from_middle / frame.params.y);
  var clip = frame.view_proj * vec4f(pos, 1.0);
  if (opacity == 0.0 && !macroLash) { clip = vec4f(0.0, 0.0, -1.0, 1.0); }
  return Varyings(clip, vec4f(sky, radius), vec4f(sun * key.gain, opacity), vec4f(p.xyz, from_middle), up, bleed);
}

fn lobe(x: f32, width: f32) -> f32 {
  return exp(-0.5 * x * x / (width * width)) / (2.5066 * width);
}

fn fibre(in: Varyings) -> SceneOut {
  let lit = sun_shadow(in.pos_side.xyz + in.root_normal, in.root_normal);
  // Share of the pixel that the hair covers, so hairs thinner than a pixel fade out evenly. The limits matter on partly covered pixels,
  // where multisampling evaluates the inputs a little outside the ribbon.
  let from_middle = abs(in.pos_side.w);
  let halfPixel = .5 + select(0.,in.bleed.r,STUDIO);
  let alpha = saturate(min(in.sky.a + halfPixel - from_middle, 2.0 * in.sky.a)/(2.*halfPixel)) * saturate(in.sun.a);
  let shaded = 0.4 * saturate(in.sun.a) * min(in.bleed.a, 1.0) * saturate((in.sky.a + 0.5 + in.bleed.a - from_middle) / (in.bleed.a + 0.5));
  let side = min(from_middle / max(in.sky.a, 0.5), 1.0);
  let round = 0.45 + 0.7 * sqrt(1.0 - side * side);
  let occlude = select(max(alpha, shaded), 0., STUDIO);
  let coverage = alpha + select(0., .135*shaded*(1.-alpha), STUDIO);
  // Tight reflection across the cylindrical shaft, fading at both edges.
  let flash = select(0.,in.bleed.g*exp(-7.*side*side),STUDIO && LENS_FIBRE);
  let tint = select(in.bleed.rgb,vec3f(0.),STUDIO);
  return SceneOut(vec4f((max(in.sky.rgb + in.sun.rgb * lit, vec3f(0.0)) * round + flash*vec3f(.97,.93,.8) - tint) * alpha, coverage), vec4f(0.0, 0.0, 0.0, occlude));
}

@fragment fn fs(in: Varyings) -> SceneOut { return fibre(in); }

// Keep the optical radius of a lash independent of the iris, sclera or
// lid behind it. The lens integrates it once with the other fine strands.
@fragment fn fs_fine(in: Varyings) -> SceneOut {
  let c = fibre(in).color;
  let focus = frame.optics.z*(1.-frame.optics.y*in.clip.w);
  let r = clamp(select(focus,-in.bleed.b,in.bleed.b>abs(focus)),-frame.optics.w,frame.optics.w);
  return SceneOut(c,vec4f(r*c.a,0.,0.,c.a));
}
