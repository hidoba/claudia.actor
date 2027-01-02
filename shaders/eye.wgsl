// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Eyeballs, and what the lids carry over them: shade, the pink inner corner and tears. The mesh only supplies coverage: the
// cornea, iris and pupil are ray traced from frame.eye and frame.gaze. Colors come from eye_tex.
struct Varyings {
  @builtin(position) clip: vec4f,
  @location(0) pos: vec3f,
  @location(1) normal: vec3f,
  @location(2) uv: vec2f,
  @location(3) @interpolate(flat) side: u32,
  @location(4) @interpolate(flat) kind: u32,
  @location(5) rest_x: f32,
}

// mm along the gaze from the eye center. The cornea is a tighter sphere set into the eyeball.
const EYE_RADIUS = 12.0;
const CORNEA_RADIUS = 7.8;
const CORNEA_CENTER = 5.35;
const LIMBUS = 10.45;  // depth where the two spheres meet
const IRIS = 10.0;     // depth of the iris plane
const F0 = 0.025;
// Layout of eye_tex.
const PUPIL = 1.2;
const IRIS_RADIUS = 5.8;
const IRIS_TILE = 6.5;
const WHITE_TILE = 1.04;
const MIRROR = vec2f(100.0, 60.0); // degrees
const GLARE = 80.0;

const SHADE = 1u;
const FLESH = 2u;

@vertex fn vs(@location(0) pos: vec3f, @location(1) normal: vec3f, @location(2) uv: vec2f, @location(3) ao_aux: vec2f) -> Varyings {
  let side = u32(distance(pos, frame.eye[1].xyz) < distance(pos, frame.eye[0].xyz));
  let kind = u32(ao_aux.y + 0.5);
  var p = pos;
  if (STUDIO && kind == 5u) {
    // Clear the moving cornea along the view ray so the sheet still
    // projects exactly onto its lid edges in oblique views.
    p += normalize(frame.camera.xyz - p) * (1.1 * (1. - smoothstep(.24,.47,abs(uv.x-.5))));
  }
  if (kind == SHADE) { // lay the sheet onto the eye, wherever it looks
    let d = normalize(pos - frame.eye[side].xyz);
    let c = dot(d, frame.gaze[side].xyz);
    let q = CORNEA_RADIUS * CORNEA_RADIUS - CORNEA_CENTER * CORNEA_CENTER * (1.0 - c * c);
    p = frame.eye[side].xyz + d * (max(EYE_RADIUS, CORNEA_CENTER * c + sqrt(q)) + 0.08);
  }
  // The linear lid morph cuts slightly into the dome midway through a
  // blink. Recess just the coverage mesh along the ray while it crosses.
  // Keep the optical intersection and the projected silhouette unchanged.
  var coverage = p;
  if (STUDIO && kind == 0u && frame.sh[7].w < 0.) {
    let closed = frame.sh[side+2u].w;
    let overlap = smoothstep(.08,.42,closed)*(1.-smoothstep(.72,.98,closed));
    coverage += normalize(p-frame.camera.xyz)*(1.36*overlap);
  }
  return Varyings(frame.view_proj * vec4f(coverage, 1.0), p, normal, uv, side, kind, ao_aux.x);
}

// `at` runs from -1 to 1 across a tile, y up. `size` = tile size in mm on the surface, which picks the mip level, `sharpen` levels finer.
fn tile(index: vec2f, at: vec2f, size: f32, sharpen: f32) -> vec3f {
  let uv = (index + clamp(at, vec2f(-0.98), vec2f(0.98)) * vec2f(0.5, -0.5) + 0.5) * 0.5;
  return textureSampleLevel(eye_tex, samp, uv, log2(512.0 / (size * frame.params.y)) - sharpen).rgb;
}
// What a wet surface mirrors. A tighter curve squeezes more of the surroundings into a millimetre.
fn mirrored(r: vec3f, radius: f32) -> vec3f {
  let at = vec2f(atan2(r.x, r.z), asin(clamp(r.y, -1.0, 1.0))) * 57.29578 / MIRROR;
  return GLARE * tile(vec2f(1.0), at, radius * 1.75, 1.4);
}
fn fresnel(nv: f32) -> f32 {
  return F0 + (1.0 - F0) * pow(1.0 - nv, 5.0);
}

// Compact studio flash reflected by the corneal dome. Filter its angular
// extent over a pixel to retain the catchlight at portrait distance.
fn flash(n: vec3f, v: vec3f, l: vec3f, radius: f32) -> vec3f {
  let offsetY = select(.72,.22,frame.sh[7].w > .5);
  let delta = (reflect(-v,n) - l) * (.5 * radius) + vec3f(.22,offsetY,0.);
  let size = .147;
  let variance = size*size + .21 * dot(fwidth(delta),fwidth(delta));
  let spot = exp(-dot(delta,delta)/variance);
  let offset = delta - vec3f(-.29,.185,0.);
  let flare = exp(-dot(offset,offset)/variance);
  return vec3f(.93,.99,1.) * ((9.5*spot + 6.5*flare)*size*size/variance + .041*exp(-dot(delta,delta)*2.1));
}

// Interpolated without a polar seam. Samples stay attached to the iris
// even when the pupil dilates or the specular reflection crosses them.
fn iris_noise(p: vec2f) -> f32 {
  let cell = floor(p);
  let u = smoothstep(vec2f(0.),vec2f(1.),fract(p));
  let q = dot(cell,vec2f(1.,157.)) + vec4f(0.,1.,157.,158.);
  let h = fract(q*.1031);
  let a = h*(h+33.33);
  let v = fract(a*(a+a));
  let row = mix(v.xz,v.yw,u.x);
  return mix(row.x,row.y,u.y);
}

// A relief approximation to the stroma beneath the clear corneal dome.
// The refracted sightline intersects the fibres and pigment at different
// depths. Light arrives through the same curved surface from the key.
fn iris_relief(at: vec2f, slope: vec2f, key: vec3f, pupil: f32, radius: f32,
               base: vec3f, side: u32, power: f32) -> vec3f {
  let span = max(radius-pupil,.1);
  let u = (length(at)-pupil)/span;
  let radial = at/max(.01,length(at));
  let lift = .36*exp(-pow(abs((u-.24)/.28),2.))+.09;
  let front = at-lift*slope;
  let dir = front/max(.01,length(front));
  let tangent = vec2f(-dir.y,dir.x);
  let x = (length(front)-pupil)/span;
  let grain = iris_noise(front*3.1+dir*11.)-.5;
  let axis = dir + vec2f(f32(side)*1.83,.57) + tangent*grain*.039;
  let fan = iris_noise(axis*8.6+vec2f(1.7,-.4)*x);
  let arch = .26+.16*(fan-.5)+.063*(iris_noise(axis*31.)-.5);
  let band = exp(-pow(abs((x-arch)/.165),2.));
  let pleat = iris_noise(axis*22.+tangent*(x*2.7+.68*fan));
  let fine = iris_noise(axis*67.+vec2f(4.3,1.9)*x);
  let crypt = smoothstep(.44,.77,fan*.51+pleat*.49)*exp(-pow(abs((x-arch)/.25),2.));
  // The key refracts inward at the cornea. Ridges tipped toward it catch
  // light while the recessed pigment lies behind the raised collarette.
  let dome = normalize(vec3f(front, sqrt(max(1.,77.1-dot(front,front)))));
  let light = -refract(-key,dome,1./1.336);
  let relief = (pleat-.5)*1.4+(fine-.5)*.81;
  let ridge = normalize(vec3f(tangent*relief+dir*(x-arch)*band*4.,1.));
  let diffuse = saturate(dot(light,ridge));
  let edge = 1.-.67*smoothstep(.59,1.,u);
  let shade = (.49+.66*fan+.48*pleat+.34*grain)*edge*(1.-.78*crypt);
  let fibers = tile(vec2f(f32(side),0.),dir*(1.93+x*(radius-1.93))/IRIS_TILE,
                    2.*IRIS_TILE,-.1);
  let outer = mix(base,fibers,.62)*vec3f(1.05,1.16,.94);
  let gold = vec3f(1.94,1.41,.63)*fibers;
  let surface = mix(outer,gold,band*(.68+.46*pleat));
  let inner = mix(.37,1.,smoothstep(arch-.087,arch+.017,x))*(.72+.56*fine);
  let scatter = .19 + power*(.46*diffuse+.79*saturate(-dot(radial,key.xy)));
  return surface * (scatter*shade*inner*(1.-.38*radial.y));
}

@fragment fn fs(in: Varyings) -> SceneOut {
  let gaze = frame.gaze[in.side].xyz;
  let axis = normalize(frame.eye[1].xyz - frame.eye[0].xyz);
  let right = select(normalize(cross(vec3f(0.,1.,0.),gaze)), normalize(axis - dot(axis,gaze)*gaze), STUDIO);
  let up = cross(gaze, right);
  // The MetaHuman globe is larger than the stock eye. Offset the optical
  // model in eye space without moving the eyeball mesh or the rig pivot.
  let offset = select(.51,.32,STUDIO && frame.sh[7].w > .5);
  let center = frame.eye[in.side].xyz + select(vec3f(0.), offset*right + .39*up + 1.1*gaze, STUDIO);
  let pupil = frame.gaze[in.side].w * select(.75,.723,STUDIO);
  let radius = select(CORNEA_RADIUS,8.78,STUDIO);
  let v = normalize(frame.camera.xyz - in.pos);
  let oblique = 1.-saturate(dot(gaze,v));
  let handheld = STUDIO && frame.sh[7].w < -1.5;
  let portrait = select(0.,smoothstep(9.3,11.,frame.camera.w),STUDIO && frame.sh[7].w < 0.);
  let windowLight = select(portrait,1.,handheld);
  let irisRadius = select(IRIS_RADIUS,6.38-.65*oblique+windowLight*(.31+.52*oblique),STUDIO);
  let key = key_at(in.pos);
  let l = key.direction;

  // Where the view ray enters the cornea sphere.
  let p = in.pos - center;
  let o = p - gaze * CORNEA_CENTER;
  let b = dot(o, v);
  let reach = b * b - dot(o, o) + radius * radius;
  let hit = o + v * (sqrt(max(reach, 0.0)) - b);
  let height = dot(hit, gaze) + CORNEA_CENTER;
  let clear = select(0.0, smoothstep(LIMBUS - 0.55, LIMBUS + 0.35, height), reach > 0.0);

  let n_white = normalize(in.pos - frame.eye[in.side].xyz);
  let n = normalize(mix(n_white, hit / radius, clear));
  let nv = saturate(dot(n, v));

  let visibility = shadow_at(in.pos, n_white, 1.);
  let sunlit = visibility * key.gain;

  let q = vec2f(dot(n_white, right) * (f32(in.side) * 2.0 - 1.0), dot(n_white, up));
  let white = tile(vec2f(0.0, 1.0), q / WHITE_TILE, 2.0 * WHITE_TILE * EYE_RADIUS, 0.6);
  let white_light = white * (ambient(n_white) + frame.sun_color.rgb * (sunlit * saturate(dot(n_white, l) * 0.7 + 0.3) * 0.8));

  // Iris, seen through the cornea. The pupil squeezes the baked pattern outward.
  let bent = refract(-v, hit / radius, 1.0 / 1.336);
  let enter = hit + gaze * CORNEA_CENTER;
  let deep = enter + bent * ((IRIS - height) / min(dot(bent, gaze), -0.1));
  let at = vec2f(dot(deep, right), dot(deep, up));
  let r = length(at);
  let inner = select(PUPIL,1.93,STUDIO);
  let baked = max(inner + (r - pupil) * (irisRadius - inner) / (irisRadius - pupil), 0.0);
  let iris = tile(vec2f(f32(in.side), 0.0), at * (baked / max(r, 0.01) / IRIS_TILE), 2.0 * IRIS_TILE, select(.6,-.15,STUDIO));
  let aperture = smoothstep(pupil - 0.2, pupil + 0.15, r);
  // The cornea focuses the sun onto the far side of the iris.
  let across = vec2f(dot(l, right), dot(l, up));
  let caustic = smoothstep(-0.2, 1.0, dot(at, -across) / IRIS_RADIUS) * 2.5 * saturate(dot(gaze, l) + 0.35);
  var iris_light = iris * aperture * (ambient(gaze) + frame.sun_color.rgb * (sunlit * (0.25 * saturate(dot(gaze, l)) + caustic)));

  var white_color = white_light;
  var irisMask = smoothstep(IRIS_RADIUS + 0.5, IRIS_RADIUS - 0.5, r);
  if (STUDIO) {
    let fill = ambient(gaze) + frame.sun_color.rgb * sunlit * saturate(dot(gaze,l)) * (.34 + .23*saturate(-at.y/irisRadius));
    iris_light = mix(vec3f(.0115,.0165,.0095) * (.64 + .92*ambient(gaze)), iris * fill * vec3f(.94,.94,.98), aperture);
    // Keep the original web iris atlas in Wide. Only the extreme
    // close-up in Macro needs the additional procedural fibres.
    if (frame.sh[7].w < 0. && !handheld) {
      let slope = vec2f(dot(bent,right),dot(bent,up))/max(.14,-dot(bent,gaze));
      let light = normalize(l+vec3f(-.27,.23,0.));
      let incoming = vec3f(dot(light,right),dot(light,up),dot(gaze,light));
      let stroma = iris_relief(at,slope,incoming,pupil,irisRadius,iris,in.side,sunlit);
      let edge = smoothstep(pupil-.065,pupil+.072,r);
      iris_light = mix(vec3f(.001,.002,.003),stroma,edge);
    }
    irisMask = 1. - smoothstep(irisRadius - 1.05, irisRadius + .88, r);
    // The temple side sits in shadow. Anchor the falloff to the eye
    // sockets so that it stays put when the character looks around.
    let inward = normalize(frame.eye[1u-in.side].xyz - center);
    let nasal = smoothstep(-.52,.62,dot(n_white,inward));
    let facing = saturate(dot(n_white,v));
    let edge = 1.-smoothstep(.26,.86,facing);
    white_color *= mix(vec3f(.86,.64,.62),vec3f(1.19,1.09,1.07),nasal)
                 * mix(vec3f(.97),vec3f(.73,.59,.56),edge);
    white_color += vec3f(.036,.012,.009)*edge;
    // The v10 studio material lifts the exposed sclera in upward and side glances.
    let raised = smoothstep(.12,.31,frame.sh[4u+in.side].w);
    let side = smoothstep(.32,.615,-dot(axis,v));
    white_color *= 1. + .46*raised + vec3f(.455,.27,.31)*side;
    if (handheld) {
      // Soft window bounce on the exposed globe. Keep the shadow at
      // the lid margin and sample the sclera atlas through the falloff.
      let opening = 1.-smoothstep(.42,.95,frame.sh[2u+in.side].w);
      let window = opening*smoothstep(.15,.83,facing);
      white_color += white*vec3f(.235,.261,.254)*window;
      iris_light += iris*.21*window*aperture;
    } else if (frame.sh[7].w > .5) {
      white_color *= vec3f(.95,.91,.93);
    }
    if (handheld || frame.sh[7].w > .5) {
      iris_light *= mix(vec3f(.067),vec3f(.96,1.02,1.14),aperture);
    }
  }
  if (cold_light()) {
    // Keep the iris readable under the cool window reflection.
    white_color *= vec3f(.67,.68,.74);
    iris_light *= vec3f(.32,.355,.39);
  }
  if (desk_light()) {
    // The brow screens the panel as she leans forward. The warm
    // white and the upper-lid occlusion are lit independently.
    let lean = smoothstep(-8.,74.,frame.eye[in.side].z);
    let lampSide = select(vec3f(.941,1.,1.014),vec3f(1.007,.976,.936),in.side == 1u);
    white_color *= mix(vec3f(.647,.566,.554),vec3f(.492,.377,.349),lean)*lampSide;
    // Exposure samples of the visible sclera. The upper lid shades the
    // desk reflection as the eyes reopen and again on the second line.
    let f = frame.camera.w*24.;
    let opening = smoothstep(23.,28.,f)*(1.-smoothstep(27.,43.,f));
    let first = smoothstep(23.,28.,f)*(1.-smoothstep(45.,61.,f));
    let pause = smoothstep(56.,74.,f)*(1.-smoothstep(83.,94.,f));
    let second = smoothstep(88.,94.,f)*(1.-smoothstep(96.,112.,f));
    let release = smoothstep(105.,121.,f);
    white_color *= 1.-vec3f(.164,.25,.30)*first-vec3f(.138,.153,.156)*opening
                  +vec3f(.10,.158,.183)*pause-.098*second+vec3f(.11,.164,.243)*release;
    iris_light *= vec3f(.691,.438,.289)*(.883+.222*lean);
  }
  let body = mix(white_color, iris_light, irisMask * smoothstep(LIMBUS - 0.9, LIMBUS - 0.5, height) * f32(reach > 0.0));
  let f = fresnel(select(nv,max(.39,nv),STUDIO));
  var wet = mirrored(reflect(-v, n), mix(EYE_RADIUS, CORNEA_RADIUS, clear)) * f
    + min(frame.sun_color.rgb * sunlit * ggx(n, v, l, 0.12, vec3f(F0)), vec3f(12.0));
  if (STUDIO) {
    // At oblique angles the flash can land on the wet sclera.
    let lamp = catch_at(in.pos);
    let power = select(1.,lamp.gain,frame.sh[6].w > 0.);
    // Keep the macro catchlight off the pupil as the lens comes head on.
    let source = select(lamp.direction,normalize(lamp.direction+vec3f(-.32,.29,0.)),frame.sh[7].w < 0.);
    wet = flash(n,v,source,mix(EYE_RADIUS,radius,clear)) * visibility * power * select(.53,1.24,frame.sh[7].w>.5) + vec3f(.0015,.0018,.0016);
    if (frame.sh[7].w < 0.) {
      // A small round catchlight and the oblique reflection of the
      // light strip travel across the wet surface independently.
      let ray = reflect(-v,n);
      let d = ray-source;
      let spot = 1.-smoothstep(.023,.055,length(d))+.08*exp(-dot(d,d)*62.);
      let strip = (ray.xy-vec2f(-.58,.35))*vec2f(5.,29.);
      let panel = (1.-smoothstep(.5,1.32,length(strip)))*smoothstep(.28,.65,ray.z);
      let reflection = vec3f(2.5)*spot + vec3f(.37,.4,.43)*panel*(.1+smoothstep(.036,.16,oblique)) + vec3f(.014,.019,.024)*saturate(ray.y);
      wet = vec3f(.001,.002,.002) + visibility*power*reflection*(.61+15.*f);
      // The soft window and its dividers move across the cornea as she
      // turns away from the close light and back towards the viewer.
      let end = windowLight;
      let pane = select(vec2f(dot(ray,vec3f(.88,.02,.47)),ray.y-.19),
                        vec2f(dot(ray,vec3f(.62,-.09,.78)),ray.y-.037),handheld);
      let bounds = 1.-smoothstep(vec2f(.27,.39),vec2f(.36,.49),abs(pane)*select(1.,1.62,handheld));
      let bars = smoothstep(.006,.032,abs(abs(pane.x+.046)-.119));
      let glass = bounds.x*bounds.y*select(bars,.45+.55*bars,handheld)*smoothstep(.22,.67,ray.z);
      let sky = (.35+.47*smoothstep(-.4,.2,pane.y))*vec3f(.17,.21,.23);
      let glints = .79*(1.-smoothstep(.043,.081,length(pane-vec2f(-.19,.13))));
      wet += end*power*(.31+.69*visibility)*(.46+16.*f)*(glass*sky+glints);
      let rim = vec2f(dot(ray,vec3f(.86,0.,-.51)),ray.y-.15);
      let softbox = 1.-smoothstep(vec2f(.20,.29),vec2f(.26,.39),abs(rim));
      let window = softbox.x*softbox.y*smoothstep(.22,.62,ray.z)*smoothstep(.007,.03,abs(rim.x-.036));
      wet += end*power*window*vec3f(.078,.093,.106)*(.38+14.*f);
      if (handheld) {
        // The small, cool pane sits to the left of the main reflection.
        let spec = (pane-vec2f(-.03,-.103))*vec2f(13.,10.);
        wet += vec3f(.42,.58,.86)*exp(-dot(spec,spec))*smoothstep(.26,.64,ray.z)*(.48+.52*visibility);
        wet += glass*vec3f(.21,.35,.55)*(.35+10.*f)*(.38+.62*visibility);
      }
      wet *= 1.-.24*end;
    }
  }
  if (cold_light()) {
    let ray=reflect(-v,n);
    let dotRay=(ray.xy-vec2f(-.18,.136))*vec2f(10.,11.);
    let strip=(ray.xy-vec2f(.079,.21))*vec2f(4.5,26.);
    wet=wet*.405+vec3f(.86,.95,1.)*smoothstep(.42,.82,ray.z)*(.53+.47*visibility)*
       (2.1*exp(-dot(dotRay,dotRay))+.53*exp(-dot(strip,strip)));
  }
  if (desk_light()) { wet *= .55;
    let glint = (reflect(-v,n).xy-vec2f(-.19,.176))*vec2f(10.,11.);
    wet += vec3f(.93,.88,.79)*exp(-dot(glint,glint))*visibility; }
  return SceneOut(vec4f(body * (1.0 - f) + wet, 1.0), vec4f(0.0));
}

// Light left on the eye `mm` below the upper lid, `along` from the outer to the inner corner. The colors in eye_tex are divided by the same.
fn shade(mm: f32, along: f32) -> f32 {
  return pow(saturate(mm / 5.0), 1.5) * (0.5 + 0.5 * smoothstep(0.0, 0.28, along));
}

// Claudia's studio tear film. The four curved wet patches share a local
// coordinate system with the sculpted inner corner on each side.
fn meniscus(in: Varyings, footprint: vec3f) -> vec3f {
  let side = in.side == 1u;
  let s = select(-1.,1.,side);
  let rest = vec2f(in.rest_x+1.,in.uv.y);
  let origin = select(vec2f(-19.01,-5.25),vec2f(20.74,-4.67),side);
  let view = normalize(frame.camera.xyz-in.pos);
  let lamp = catch_at(in.pos);
  let h = normalize(view+select(frame.sun_dir.xyz,lamp.direction,frame.sh[6].w > 0.));
  let axis = normalize(frame.eye[1].xyz-frame.eye[0].xyz);
  let slope = vec2f(s*dot(h,axis),h.y)/max(.37,h.z);
  var p = (rest-origin)*vec2f(s,1.);
  p += vec2f(.024*sin(6.7*p.x+10.2*p.y+s),.029*sin(7.9*p.x)+.015*sin(18.7*p.y));
  let patches = array(vec4f(-.8,-.01,1.35,.90),vec4f(.46,-.135,1.26,.91),
                      vec4f(-.26,1.19,.99,.88),vec4f(1.62,.03,.85,.78));
  let lobes = array(vec3f(.145,.08,.53),vec3f(.08,.18,1.15),vec3f(.28,.11,.72),vec3f(.18,.04,.62));
  var light = 0.;
  for (var i=0u;i<4u;i++) {
    let local = (p-patches[i].xy)/patches[i].zw;
    let delta = local+lobes[i].xy-slope;
    let blur = .29 * footprint.xy/patches[i].zw;
    let variance = vec2f(.251*.251,.219*.219)+blur*blur;
    let response = exp(-dot(delta/variance,delta))*.251*.219*inverseSqrt(variance.x*variance.y);
    light += response*lobes[i].z*(1.-smoothstep(.33,1.58,dot(local,local)));
  }
  let sparkle = .75+.21*sin(14.4*p.x+5.7*p.y)*sin(11.*p.y-s)+.11*sin(p.y*6.4+p.x*8.);
  let bed = p*vec2f(.68,1.67);
  let fold = (p-vec2f(1.47,.72))/vec2f(.26,.64);
  let arc = fold.x+.42*fold.y*fold.y-slope.x;
  let petal = (p-vec2f(.94,1.22))*vec2f(2.75,3.8)-slope;
  let bulb = (p-vec2f(.68,.53))*vec2f(.48,.83);
  var corner = light*select(1.,lamp.gain,frame.sh[6].w > 0.)*vec3f(1.,.85,.77)*sparkle*select(.43,.88,side);
  corner += vec3f(.119,.032,.019)*exp(-dot(bed,bed)) + vec3f(.084,.051,.041)*exp(-arc*arc-fold.y*fold.y);
  corner += vec3f(.24,.18,.16)*exp(-dot(petal,petal));
  corner *= 1.-.33*smoothstep(.22,.74,abs(slope.x));
  corner += vec3f(.081,.022,.015)*exp(-dot(bulb,bulb))*(.78+.21*sparkle);

  // The lower strip has its own U range on each side. Filter the thin
  // moving return to preserve energy when it is narrower than one pixel.
  let span = select(.0281,.0317,side);
  let band = (in.uv.x-select(.13354,.38305,side))/span;
  let along = abs(rest.x-1.61);
  let t = along-31.45;
  let edge = smoothstep(20.3,23.5,along)*(1.-smoothstep(40.9,45.1,along));
  let waves = sin(vec4f(1.79,4.63,7.13,.83)*t+vec4f(.44,1.2,-2.16,-.51)*s);
  let curve = .069*t+.047*waves.x+.023*waves.y;
  let focus = exp(-pow(abs((curve-slope.x)/.237),2.));
  let v = band-.60+.042*waves.w+.018*waves.x+.015*waves.y-.14*(slope.y-.12);
  let blur = .33*footprint.z/span;
  let width = sqrt(.098*.098+blur*blur);
  let rim = .098/width*exp(-v*v/(width*width));
  let broken = saturate(.64+.25*waves.w+.23*waves.x+.17*waves.y+.12*waves.z);
  let center = t+select(.48,.36,side)-10.6*slope.x;
  let bead = exp(-center*center/.102-slope.x*slope.x/.17);
  let film = edge*(rim*((.096+.93*focus)*broken+1.48*bead)+.045*exp(-v*v/.10));
  return smoothstep(.08,.71,h.z)*(.83*corner+vec3f(.81,.8,.8)*film);
}

// Additive water film and premultiplied lid occlusion.
@fragment fn fs_tear(in: Varyings) -> SceneOut {
  let footprint = fwidth(vec3f(in.rest_x,in.uv.yx));
  if (STUDIO && in.kind == 7u) {
    let open = 1. - frame.sh[in.side].w;
    let rim = select(select(1.,1.62,frame.sh[7].w < -1.5),select(.67,.38,cold_light()),frame.sh[7].w < -2.5);
    return SceneOut(vec4f(meniscus(in,footprint)*open*rim,0.),vec4f(0.));
  }
  if (in.kind == 5u) {
    // The studio occlusion sheet already moves with both lids. v is
    // distance between the lid edges and u runs from temple to tear duct.
    let top = 1. - smoothstep(-.05,.42,in.uv.y);
    let outer = 1. - smoothstep(.16,.42,in.uv.x);
    let inner = smoothstep(.65,.855,in.uv.x);
    let edge = smoothstep(-.04,.08,in.uv.y)*(1.-smoothstep(.85,1.,in.uv.y));
    let upper = select(.54,.84,frame.sh[7].w < -1.5);
    let dark = saturate(upper*top + .72*outer + .46*inner) * edge * (1.-frame.sh[in.side].w);
    // Warm reflected light from the inner lid keeps the wet corner
    // translucent where the upper and lower folds come together.
    let bounce = mix(vec3f(.03,.026,.018),vec3f(.33,.096,.091),inner);
    return SceneOut(vec4f(bounce*dark,dark),vec4f(0.));
  }
  if (in.kind == SHADE) {
    let dark = 1.0 - shade(in.uv.y, in.uv.x);
    let bounce = vec3f(0.0035, 0.0018, 0.0008) * smoothstep(0.0, 1.0, in.uv.y); // from the skin around
    return SceneOut(vec4f(bounce * dark, dark), vec4f(vec3f(0.0), dark));
  }
  let open = 1.0 - frame.sh[in.side].w; // closed lids hide the wet edge, and only the lashes show
  let v = normalize(frame.camera.xyz - in.pos);
  let n = normalize(in.normal);
  // The bright sky he faces, as one soft spot: the curves are too small for a picture of it.
  let facing = saturate(dot(n, normalize(v + vec3f(0.24, 0.34, 0.9))));
  let key = key_at(in.pos);
  let gloss = frame.sh[0].rgb * (1.5 * exp((facing - 1.0) * 9.0)) + min(frame.sun_color.rgb * (key.gain * sun_shadow(in.pos, n) * ggx(n, v, key.direction, 0.2, vec3f(F0))), vec3f(8.0));
  if (in.kind == FLESH) {
    let cover = 0.85 * open * smoothstep(0.0, 0.9, in.uv.y);
    let color = vec3f(0.36, 0.26, 0.27) * ambient(n) * (0.4 + 0.6 * smoothstep(0.0, 0.3, in.uv.x)) + gloss * 0.05;
    return SceneOut(vec4f(color * cover, cover), vec4f(vec3f(0.0), cover));
  }
  let film = open * smoothstep(0.0, 0.3, in.uv.y);
  return SceneOut(vec4f(gloss * film * in.uv.x, 0.12 * film), vec4f(vec3f(0.0), 0.12 * film));
}
