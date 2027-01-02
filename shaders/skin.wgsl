// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
struct Varyings {
  @builtin(position) clip: vec4f,
  @location(0) pos: vec3f,
  @location(1) normal: vec3f,
  @location(2) uv: vec2f,
  @location(3) ao_thickness: vec2f,
  @location(4) desk: vec4f,
}

@vertex fn vs(@builtin(vertex_index) vertex:u32, @location(0) pos: vec3f, @location(1) normal: vec3f, @location(2) uv: vec2f, @location(3) ao_aux: vec2f) -> Varyings {
  // The contact shadow is that of open eyes. A closing lid and the skin above it unfold from their crease into the light.
  var lit = 0.0;
  for (var i = 0; i < 2; i++) {
    lit = max(lit, 0.7 * frame.sh[i].w * smoothstep(31.0, 21.0, distance(pos, frame.eye[i].xyz)));
  }
  return Varyings(frame.view_proj * vec4f(pos, 1.0), pos, normal, uv, vec2f(max(ao_aux.x, lit), ao_aux.y), desk_exposure(vertex));
}

const F0 = vec3f(0.028);
const RIM = vec3f(1.2, 0.6, 0.07);
const GOLD = vec3f(3.0, 1.75, 0.35);
const PALE = vec3f(1.2, 0.95, 1.3);
const SKY_DIR = vec3f(0.17, 0.62, 0.766);
@group(0) @binding(11) var torso_albedo: texture_2d<f32>;
@group(0) @binding(15) var lip_detail: texture_2d<f32>; // slope, pigment and furrows, see studio/lips.py
const LIPS = vec4f(.4, .536, .2, .1); // its rectangle in the face atlas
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

// Smooth random relief and its analytic tangent-space gradient. A different
// aspect ratio gives the vermilion short vertical furrows. Fade below the
// pixel footprint so the specular lobe stays stable during a dolly.
fn micro_relief(grid: vec2f) -> vec3f {
  let pixel = fwidth(grid);
  let visible = 1. - smoothstep(.3,1.,max(pixel.x,pixel.y));
  if (visible <= 0.) { return vec3f(0.); }
  let cell = vec2u(vec2i(floor(grid)));
  let base = cell.x * 1597334677u + cell.y * 3812015801u;
  var bits = vec4u(base) + vec4u(0u,1597334677u,3812015801u,1114383182u);
  bits = (bits ^ (bits >> vec4u(16u))) * 2246822519u;
  let h = vec4f(bits ^ (bits >> vec4u(13u))) * (1./4294967296.) - .5;
  let p = fract(grid);
  let s = p*p*(3.-2.*p);
  let row = mix(h.xz,h.yw,s.x);
  let slope = vec2f(mix(h.y-h.x,h.w-h.z,s.y),row.x-row.y)*6.*p*(1.-p);
  return vec3f(slope,mix(row.x,row.y,s.y))*visible;
}

// Isotropic gradient noise for the thin lid. A compact, smooth kernel at
// each simplex corner avoids the flat axes of interpolated square cells.
// Return height and its analytic slopes in the same orientation as bump().
fn lid_grain(p: vec2f, footprint: vec2f) -> vec3f {
  let weight = 1. - smoothstep(.26,.86,max(footprint.x,footprint.y));
  if (weight <= 0.) { return vec3f(0.); }
  let cell = floor(p + (p.x+p.y)*.3660254);
  let d = p - cell + (cell.x+cell.y)*.21132487;
  let step = select(vec2f(0.,1.),vec2f(1.,0.),d.x>d.y);
  let x = vec3f(d.x,d.x-step.x+.21132487,d.x-.57735027);
  let y = vec3f(d.y,d.y-step.y+.21132487,d.y-.57735027);
  let ix = vec3u(vec3i(cell.x + vec3f(0.,step.x,1.)));
  let iy = vec3u(vec3i(cell.y + vec3f(0.,step.y,1.)));
  var h = ix*1597334677u + iy*3812015801u;
  h = (h ^ (h >> vec3u(16u))) * 2246822519u;
  h = h ^ (h >> vec3u(13u));
  let gx = vec3f(h & vec3u(65535u))*(2./65535.)-1.;
  let gy = vec3f(h >> vec3u(16u))*(2./65535.)-1.;
  let a = max(vec3f(0.),.5-x*x-y*y);
  let cubed = a*a*a;
  let kernel = cubed*a;
  let ramp = gx*x+gy*y;
  let radial = 8.*cubed*ramp;
  let gradient = vec2f(dot(kernel,gx)-dot(radial,x),dot(radial,y)-dot(kernel,gy));
  return vec3f(.24*gradient,dot(kernel,ramp))*(80.*weight);
}

// Each small convex patch reflects the lamp over a narrow area. Scatter
// centres independently, allowing highlights to overlap across grid edges.
fn lid_glints(grid: vec2f, pixel: vec2f) -> f32 {
  let fade = 1.-smoothstep(.2,.62,max(pixel.x,pixel.y));
  if (fade <= 0.) { return 0.; }
  let origin = floor(grid);
  var sum = 0.;
  for (var y=-1; y<=1; y++) {
    for (var x=-1; x<=1; x++) {
      let bin = origin + vec2f(f32(x),f32(y));
      var r = fract(bin.xyx*vec3f(.1031,.1030,.0973));
      r += dot(r,r.yxz+33.33);
      r = fract((r.xxy+r.yxx)*r.zyx);
      let delta = grid - (bin + .02 + .96*r.xy);
      let skew = fract(r.z*23.)-.5;
      let sigma = vec2f(.191,.216) * (.71+.56*fract(r.z*17.));
      let q = vec2f(delta.x + skew*delta.y,delta.y)/sigma;
      sum += exp(-.5*dot(q,q))*(.22+.89*r.z);
    }
  }
  return min(1.3,sum)*fade;
}

// A sparse field of shallow depressions about 0.1–0.25 mm across. The
// gradient of the same height profile that occludes light turns the normal
// inwards. UV anchors follow expressions and avoid repeating the pore tile.
fn follicle(grid: vec2f) -> vec3f {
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

// Edge of the upper lid fold on the crease of the front photo, in skin
// texels every 16 from 144 to 352 off the centre. Her right eye, then her left.
const FOLD = array<f32,28>(
  733.,728.,717.,710.,702.5,700.,700.6,702.2,706.,709.5,718.,727.5,731.,735.,
  731.,724.5,713.8,709.,702.8,700.,700.6,702.2,706.,710.2,717.5,725.,731.,736.);

fn foldEdge(side: u32, u: f32) -> f32 {
  let x = clamp((u-144.)/16.,0.,12.999);
  let i = i32(x);
  let t = x-f32(i);
  let k = i32(side)*14;
  let a = FOLD[k+max(i-1,0)];
  let b = FOLD[k+i];
  let c = FOLD[k+i+1];
  let d = FOLD[k+min(i+2,13)];
  return b + .5*t*(c-a + t*(2.*a-5.*b+4.*c-d + t*(3.*(b-c)+d-a)));
}

@fragment fn fs(in: Varyings) -> SceneOut {
  // Shift only the thin pigment at the fold, together with the normal map
  // and every lid texture used during a blink. Distances are skin texels.
  var creaseFade = 0.;
  var foldLine = 0.;
  var foldFlat = 0.;
  var skinUV = in.uv;
  if (STUDIO && in.uv.y>.31 && in.uv.y<.38) {
    let side = u32(in.uv.x>.5);
    let u = abs(in.uv.x-.5)*2048.;
    let inner = max(0.,225.-u);
    let outer = max(0.,u-242.);
    let fold = 695.5 + .0059*inner*inner + .056*inner + .002*outer*outer;
    let span = smoothstep(143.,195.,u)*(1.-smoothstep(292.,348.,u));
    let open = 1.-smoothstep(.24,.83,frame.sh[side+2u].w);
    let smile = span*open*frame.smile[side]*select(1.2,6.6,side==1u);
    // The painted line lies above the edge of the fold and leaves it at the
    // outer corner. Bring it down to the edge, which follows the photo.
    let painted = fold - 1.5 + 6.5*smoothstep(225.,180.,u) + 5.*smoothstep(270.,320.,u);
    let edge = foldEdge(side,u);
    let reach = smoothstep(152.,184.,u)*(1.-smoothstep(318.,352.,u));
    let shift = open*reach*(edge+1.5-painted) + smile;
    let off = 2048.*in.uv.y - painted - shift;
    creaseFade = span*open*(1.-smoothstep(5.,19.,abs(off)));
    skinUV.y -= shift*(1.-smoothstep(3.,select(40.,28.,off>0.),abs(off)))/2048.;
    // One thin line along the edge. The paint runs out before the fold does.
    // It fades upwards over the roll of the fold, which is foreshortened in
    // the middle.
    let line = 2048.*in.uv.y-edge+1.;
    let roll = smoothstep(176.,214.,u)*(1.-.45*smoothstep(268.,304.,u));
    let soft = line/select(mix(5.,10.5,roll),4.4,line>0.);
    foldLine = open*smoothstep(146.,166.,u)*(1.-smoothstep(304.,346.,u))*exp(-soft*soft)*mix(select(.68,.56,side==1u),.74,smoothstep(184.,214.,u));
    // The normal map has its own groove higher up, which reads as a second fold.
    let over = 2048.*in.uv.y-edge;
    foldFlat = .9*open*smoothstep(145.,172.,u)*(1.-smoothstep(318.,352.,u))*smoothstep(-34.,-20.,over)*(1.-smoothstep(4.,14.,over));
  }
  var albedo = textureSampleBias(skin_albedo, samp, skinUV, select(0., -.38, STUDIO)).rgb;
  let painted = albedo;
  let uvX = dpdx(in.uv);
  let uvY = dpdy(in.uv);
  let handheld = STUDIO && frame.sh[7].w < -1.5;
  // The bias, the widened roughness below and the soft ridge keep the glints from blinking while he moves.
  var detail = textureSampleBias(skin_detail, samp, skinUV, select(1.1, -.40, STUDIO));
  var relief = 1.;
  var face = 0.;
  var lip = 0.;
  var closeLid = 0.;
  var upperLid = 0.;
  var lidFleck = 0.;
  var unfolded = 0.;
  var wingFade = 0.;
  var tissue = 0.;
  var cavity = 0.;
  var nostril = 0.;
  if (STUDIO) {
    // Sample the two nearest V10 fold levels as the lid closes. The spare
    // eye tile holds four rows on the same texel grid as the skin atlas.
    let side = u32(in.uv.x>.5);
    let lidUV = skinUV*2048. - vec2f(640.+512.*f32(side),656.);
    let d = min(lidUV,vec2f(256.,128.)-lidUV);
    let closure = frame.sh[side+2u].w;
    let down = select(0.,smoothstep(12.95,13.4,frame.camera.w)*(1.-smoothstep(14.9,15.5,frame.camera.w)),frame.sh[7].w < 0.);
    let amount = max(smoothstep(.16,.96,closure),.59*down);
    unfolded = amount*smoothstep(1.,11.,min(d.x,d.y));
    let lod = clamp(log2(7.5/frame.params.y),0.,3.);
    if (unfolded>.0001) {
      let level = 3.*(1.-amount);
      let uv = (vec2f(512.+256.*f32(side),512.+128.*floor(level))+lidUV)/1024.;
      let a = textureSampleLevel(eye_tex,samp,uv,lod);
      let b = textureSampleLevel(eye_tex,samp,uv+vec2f(0.,.125),lod);
      // The open fold tile and base skin are slightly different. Blend
      // into the atlas continuously as the first fold starts to move.
      let weight = select(1.,smoothstep(0.,1./3.,amount),frame.sh[7].w < 0.);
      albedo = mix(albedo,mix(a.rgb,b.rgb,fract(level)),weight*smoothstep(1.,11.,min(d.x,d.y)));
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
               - vec3f(.028,-.010,-.006) * duct - vec3f(.054,-.031,-.018) * inner
               - vec3f(.085,.15,.19) * margin - vec3f(.24,.18,.19) * upper * (1.-unfolded)
               + vec3f(.125,.042,.078) * unfolded;
    // The studio albedo has a dark stripe extending beyond the physical
    // opening. Soften its outer end on skin that faces out of the fold.
    let wingUV = vec2f(centre,region.y)*2048. - vec2f(116.,1017.);
    let line = vec2f(wingUV.x/14.3,(wingUV.y-.90*wingUV.x)/11.);
    wingFade = exp(-dot(line,line))*smoothstep(.88,.987,in.ao_thickness.x);
    albedo += wingFade * max(vec3f(.472,.175,.133)-albedo,vec3f(0.))*.81;
    // Ease the pigment in the caruncle without tinting the wet reflections.
    tissue = max(inner,duct);
    let pigment = dot(albedo,vec3f(.213,.715,.072));
    albedo = mix(albedo,vec3f(pigment),.16*tissue);
    detail.z = mix(detail.z,.69,.8*max(lid,inner));
    detail = vec4f(mix(detail.xy,vec2f(128./255.),.58*unfolded),detail.zw);

    // Ease the dark core of the painted crease as it reaches the lashes.
    albedo *= 1. + creaseFade*(.12+.37*frame.smile[side]);
    detail = vec4f(mix(detail.xy,vec2f(128./255.),foldFlat),detail.zw);
    albedo *= 1. - foldLine*vec3f(-.42,.06,.16);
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
    if (handheld) {
      // Wide v5's soft shadow at the upper lash roots. The upper lid
      // carries this strip with the strands as the eye closes.
      let liner = smoothstep(.331,.369,region.y)*(1.-smoothstep(.375,.382,region.y));
      albedo *= 1.-lid*liner*vec3f(.67,.75,.66)*select(1.,.58,frame.sh[7].w < -2.5);
    }
    nostril = face * smoothstep(1.35, .85, length((vec2f(abs(region.x-.5),region.y)*2048. - vec2f(80.,1036.))/vec2f(44.,40.)));
    if (frame.sh[7].w < 0. && !handheld) {
      // SkinMicro3 has a distinct crisscross pattern. Confine all four
      // channels to the temples, outer jaw and neck, away from the soft
      // central face. The masks live in bind UVs, including through blinks.
      let outerFace = smoothstep(.135,.245,centre) * (1.-smoothstep(.26,.35,centre));
      let temple = 1.-smoothstep(.29,.387,region.y);
      let lattice = mix(.34,outerFace*(.13+.26*temple+.24*jaw)*(1.-orbital),face);
      let tile = textureSampleBias(clothes_detail,samp,in.uv*select(27.,48.,torso),-.35);
      let cavity = (tile.z-.19)*lattice;
      let ridge = (tile.w-.14)*lattice;
      let soft = max(orbital,max(lid,duct));
      let density = (.19+.29*cheek+.27*nose+.09*jaw)*(1.-.86*soft)*(1.-lip);
      let grid = in.uv*438. + .39*sin(in.uv.yx*vec2f(793.,667.)) + .16*sin(in.uv*vec2f(1187.,1111.));
      let pores = follicle(grid)*density;
      // Independent fine grain over the sparse pores. Sample both fields
      // before mixing so a moving mask never stretches the grain itself.
      let grain = micro_relief(in.uv*select(1820.,3890.,torso));
      let furrow = micro_relief(in.uv*vec2f(1250.,190.) + .31*sin(in.uv.yx*vec2f(460.,223.)));
      // Choose the lid material by framing. Supersampling a portrait
      // should leave the same tint and sheen as the native-size preview.
      let lidScale = select(0.,1920.*frame.params.y/frame.viewport.y,frame.sh[7].w < 0.);
      closeLid = max(lid,.63*orbital)*smoothstep(8.,29.,lidScale);
      let grainWeight = .037-.012*soft-.006*forehead+.052*closeLid;
      detail.z -= .11*closeLid;
      var lidRelief = 1.;
      let texel = fwidth(region);
      if (lidScale > 7. && orbital > 0. && region.y > .304 && region.y < .375) {
        // Unskew the upper-lid island in bind space. Compensate for the
        // denser texels at the lash line as the fold stretches over the eye.
        let high = smoothstep(.304,.324,region.y)*(1.-smoothstep(.371,.375,region.y));
        upperLid = high*orbital*smoothstep(7.,24.,lidScale);
        let offset = region.y-.34;
        let u = (centre-.107-.30*offset-3.5*offset*offset)*412.;
        let v = offset*456.-121.*max(0.,offset-.009);
        let p = vec2f(u,v);
        // One shared footprint in millimetres. Compute the derivatives
        // before branching so only the eye region needs the extra samples.
        let pixel = vec2f((texel.x+.32*texel.y)*412.,texel.y*select(456.,335.,offset>.009));
        let broad = lid_grain(p*vec2f(.28,.44)+5.24, pixel*vec2f(.28,.44));
        let tissue = lid_grain(p*vec2f(.79,1.12)+15., pixel*vec2f(.79,1.12));
        let surface = p + .095*broad.zx + .018*tissue.yz;
        let peaks = lid_grain(surface*vec2f(3.7,2.77), pixel*vec2f(3.7,2.77));
        let fine = lid_grain(surface*vec2f(6.7,5.3)+7.1, pixel*vec2f(6.7,5.3));
        let dust = lid_grain(p*15.25+3.45,pixel*15.25);
        let height = .76*peaks.z+.37*fine.z+.13*dust.z;
        // The creases follow the orbital arc. Their depth, taper and
        // alignment change independently toward the corner of the eye.
        let arc = v-.013*(u-1.)*(u-1.)+.052*u+.19*broad.z+.072*tissue.z;
        let ripple = lid_grain(vec2f(.58*u,arc*2.9)+1.2,pixel*vec2f(.58,2.9));
        let dist = (vec3f(arc) - vec3f(-1.28,1.98,5.86)
          - u*vec3f(.038,-.092,.064) - .053*ripple.z)/vec3f(.193,.228,.232);
        let lines = exp(-dist*dist)*vec3f(.91,.92,.21)*saturate(.81+.31*broad.z+.26*tissue.z);
        let troughs = dot(lines,vec3f(1.));
        let slope = dot(dist,lines);
        let marginMM = v+.27*broad.z+.142*tissue.z+.047*peaks.z;
        let flush = smoothstep(4.52,8.71,marginMM);
        let roots = smoothstep(10.03,11.9,marginMM);
        // The thin skin over the marginal arcade shows through in patches.
        let blood = smoothstep(-.05,.48,.58*broad.z+.53*tissue.z+.26*ripple.z+.09*peaks.z);
        let capillary = exp(-pow(abs(marginMM-8.05+.122*u+.52*broad.z),2.)*12.);
        let branch = exp(-pow(abs(marginMM-9.2-.098*u+.30*tissue.z+.33*broad.z),2.)*7.);
        let red = flush*blood+.7*capillary*smoothstep(-3.,.5,u)+.67*branch*(1.-smoothstep(1.,3.,abs(u)));
        let browSide = 1.-smoothstep(-.4,6.6,v);
        let warm = (1.-smoothstep(.67,3.98,v)) * (1.-smoothstep(-1.6,4.6,u));
        let shade = smoothstep(1.,5.4,u)*(1.-smoothstep(-4.9,-1.7,v));
        let bias = select(-1.,1.,side==1u);
        let reliefSlope = vec2f(bias,1.)*(.021*peaks.xy+.013*fine.xy+.008*dust.xy
          + vec2f(.006*ripple.x,.016*ripple.y+.071*slope));
        // Small raised patches catch the strip light, while the
        // troughs and soft skin around them retain a diffuse sheen.
        let glint = lid_glints((surface+.024*peaks.yx)*vec2f(4.82,4.4)+12.,pixel*vec2f(4.82,4.4));
        let spread = smoothstep(.16,.82,closure);
        let rolled = smoothstep(.345,.361,region.y);
        let exposed = mix(.067+.54*rolled*(1.-smoothstep(.365,.372,region.y)),1.-.91*flush,spread);
        lidFleck = (.72*glint+.17*pow(saturate(.17+height),2.))*(1.-.94*troughs)*exposed;
        detail = vec4f(mix(detail.xy,vec2f(128./255.)+reliefSlope,upperLid),
          mix(detail.z,.61-.18*lidFleck+.043*troughs,upperLid),detail.w);
        let tone = vec3f(.294,.398,.246)*warm - vec3f(.11,.12,.143)*browSide*smoothstep(.3,4.5,u);
        let tintLid = (tone-.43*shade)*spread
          + vec3f(.062,.065,-.071) + .091*broad.z+.066*tissue.z
          - vec3f(.121,.221,.245)*troughs - vec3f(.078,.43,.33)*red
          - vec3f(.15,.303,.102)*flush*spread - vec3f(.185,.047,.044)*roots + vec3f(.106,.133,.119)*rolled*(1.-spread);
        albedo *= 1. + upperLid*max(vec3f(-.87),tintLid);
        // The moving lash roots already provide contact shadows. Keep the
        // lower lid's pigment and relief independent of upper lid travel.
        lidRelief += upperLid*(.082*height+.031*ripple.z-.134*troughs);
        let falloff = .055+.945*(1.-smoothstep(-2.3,4.27,u+.66*broad.z));
        let highlight = 1.23-.8*smoothstep(-1.,4.8,v);
        lidFleck *= falloff*mix(1.,highlight,spread)*(1.+.28*tissue.z+.25*ripple.z);
      }
      // At lip distance the small vertical folds break up the reflection.
      let closeLip = select(0.,lip*smoothstep(9.,32.,frame.params.y),frame.sh[7].w < 0.);
      let micro = (grainWeight*(1.-upperLid)+.033*closeLip)*grain + (lip+.68*closeLip)*furrow*vec3f(.063,.015,.083);
      let slope = (detail.xy - 128./255.) * (.84 + .48 * lip + .18 * face * (1.-lip))
                + (tile.xy-128./255.)*(.50*lattice) + micro.xy + .58*pores.xy;
      detail = vec4f(slope+128./255., detail.z + .014*face*(1.-lip) + .056*cavity - .041*ridge + .095*pores.z - .41*micro.z,detail.w);
      relief = clamp(1. - .285*cavity + .122*ridge + .53*(detail.w-.98) - .42*pores.z + 1.6*micro.z, .54, 1.12);
      relief *= lidRelief;
    } else {
      // MetaHuman repeats this tile 44 times over the face chart. Its crossed
      // furrows then bound bumps about half a millimetre wide, and read as
      // grain. Larger cells look like triangles.
      let tile = textureSampleBias(clothes_detail, samp, in.uv * 44., -.35);
      // The nose is finer and smoother than the cheeks around it.
      let fine = max(nose,smoothstep(.105,.07,centre)*smoothstep(.43,.46,region.y)*smoothstep(.525,.50,region.y));
      // Pores belong to the face. They thin out down the neck, and the
      // shoulders have none that the eye can see.
      let weight = face * (1. - .93 * lip) * (1. - .7 * lid) * (1. - .25 * fine) * (1. - .8 * nostril);
      let pore = (tile.z - .19) * weight;
      let ridge = (tile.w - .14) * weight;
      let slope = (detail.xy - 128./255.) * (1.5 * (1.-lip) + .75 * lip) + (tile.xy - 128./255.) * (.72 * weight);
      detail = vec4f(slope + 128./255., detail.z + .014 * face * (1.-lip) + .05 * pore - .03 * ridge, detail.w);
      // Recesses lose their reflection. Their pigment stays warm.
      cavity = max(pore,0.) + (2.5 + 4. * fine) * max(.98-detail.w,0.);
      relief = clamp(1. - .07 * pore + .53 * (detail.w - .98), .6, 1.1);
      albedo *= 1. - face*(1.-lip)*((1.5 + 3.5 * fine)*max(.98-detail.w,0.) + .07*max(pore,0.))*vec3f(.45,1.,1.1);
      // The lining of the cheeks, seen past the last teeth, gets little light.
      albedo *= 1. - .78*smoothstep(.13,.11,max(min(region.x,1.-region.x),region.y));
      if (lip > 0.) {
        // The atlas has too few texels here. Take only the broad colour from
        // it, and the surface from a patch ten times as fine as the normal map.
        let soft = textureSampleLevel(skin_albedo, samp, skinUV, 1.7).rgb;
        albedo *= mix(vec3f(1.), soft/max(painted,vec3f(.01)), .8*lip);
        let pads = textureSampleGrad(lip_detail, samp, saturate((region-LIPS.xy)/LIPS.zw), uvX/LIPS.zw, uvY/LIPS.zw);
        let furrow = lip * (1. - pads.w) * .62;
        detail = vec4f(detail.xy + 1.6*lip*(pads.xy - 128./255.), detail.z - .05*lip + .11*furrow, detail.w);
        albedo *= 1. + lip*(pads.z-.5)*vec3f(.45,.85,.80) - furrow*vec3f(.15,.30,.26);
        relief *= 1. - .30*furrow;
        cavity += .5*furrow;
      }
    }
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
  // Diffusion erases relief finer than its radius. Restore part of the
  // key's shading across the fine normal after the blur.
  if (STUDIO) { relief *= clamp(1. + .7 * (1.-.5*lip) * (dot(n,l)-dot(ng,l)), .7, 1.25); }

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
  var collarLight = 1.;
  if (facing > 0.0) {
    // Where the sun skims the skin, every ridge shades the slope behind it.
    let ridge = smoothstep(0.0, 1.4, nl / (max(level, 0.0) + 0.08));
    shadow = shadow_at(in.pos, ng, .68*max(creaseFade,upperLid));
    var light = mix(shadow, 1., select(0., .45 * smoothstep(.69,.78,atlas.y), STUDIO && !cold_light()));
    if (desk_light()) {
      let body = smoothstep(92.,120.,frame.eye[0].y-in.pos.y);
      if (body>0.) {
        collarLight = desk_shadow(in.pos,ng);
        light = mix(light,collarLight,body);
      }
    }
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
    let clip = light_ndc(in.pos);
    var entry = textureLoad(shadow_map, vec2i((clip.xy * vec2f(0.5, -0.5) + 0.5) * 2048.0), 0);
    var transmission = 1.;
    if (STUDIO && frame.sh[7].w < 0.) {
      // Hair attenuates incident light. It is not extra tissue thickness.
      let p = face_clip(in.pos);
      if (all(abs(p.xy)<vec2f(.98))) {
        let uv = p.xy*vec2f(.5,-.5)+.5;
        let z = textureGather(face_depth,face_samples,uv);
        let f = fract(uv*vec2f(textureDimensions(face_depth))-.5);
        entry = mix(mix(z.w,z.z,f.x),mix(z.x,z.y,f.x),f.y);
        transmission = 1.-textureSampleLevel(fringe_opacity,samp,uv,0.).x;
      }
    }
    let depth_per_mm = select(length(vec3f(frame.sun_view_proj[0].z, frame.sun_view_proj[1].z, frame.sun_view_proj[2].z)),
                              max(1.e-6,abs(light_ndc(in.pos+l).z-clip.z)), cold_light());
    let mm = max(max((clip.z - entry) / depth_per_mm, in.ao_thickness.y), 0.0);
    diffuse += transmission * frame.sun_color.rgb * key.gain * exp(-mm * vec3f(0.3, 0.6, 1.2)) * (0.28 - 0.28 * dot(ng, l));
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
      // The side window has its own colour, independent of the warm key.
      if (handheld) {
        compact = vec3f(.42,.46,.62)*(.14+.86*shadow*facing)
                * lamp.gain * saturate(cosine + 2.*open*open - 1.);
      } else {
        compact = frame.sun_color.rgb * vec3f(1.,.931,.826) * lamp.gain
                * shadow * facing * saturate(cosine + 2. * open * open - 1.);
      }
      diffuse += .07 * (compact * cosine - lit * nl) * (1. - mirror.x * clear);
    }
    let tight = ggx(n,v,compactDir,max(.257,rough * .84),F0);
    let wide = ggx(normalize(mix(n,ng,.58)),v,l,rough * 1.16,F0);
    shine = compact * (.31 * tight * relief) + lit * (1.57 * wide) + ambient_specular(reflect(-v,n),rough)*mirror;
    shine *= 1. - .62*saturate(cavity);
    let edge = 1. - smoothstep(.27, .96, slant);
    // Allow indirect light around the cheeks and nose. Attenuate it
    // where the fringe and side locks also block the studio key.
    let fill = -.008 + .029 * clamp(ng.x, -.6, .6) + .06 * ng.y;
    let side = abs(atlas.x-.5);
    // The brow and temple masks approximate occlusion from the fringe in
    // the front photo. The exposed temple turns out from under that shadow.
    let lateral = abs(dot(v, normalize(frame.eye[1].xyz-frame.eye[0].xyz)));
    let profile = smoothstep(.40,.96,lateral) * face;
    let flashFacing = smoothstep(.20,.93,dot(v,l));
    let exposed = select(0., profile * mix(.65,1.,flashFacing), portrait);
    let fringe = 1.-.84*exposed;
    let temple = smoothstep(.029,.095,side) * smoothstep(.34,.27,atlas.y);
    let ear = smoothstep(.262,.324,side) * smoothstep(.64,.55,atlas.y);
    let occlusion = frame.sh[8].w * max(.43 * temple * fringe,.58 * ear)
                  * smoothstep(.17,.22,atlas.y) * (1.-.44 * shadow);
    diffuse *= 1. + face * (fill - edge * vec3f(.124,.135,.149) - occlusion);
    shine *= (1. - face * occlusion) * (1. - .75*unfolded*(1.-closeLid));
    shine += closeLid*.16*compact*ggx(n,v,compactDir,.36,F0);
    // An offset source skims the ridges, breaking the frontal highlight
    // into broad, soft falloff and small reflections on individual peaks.
    if (upperLid > 0.) {
      let strip = normalize(compactDir+vec3f(-.26,.205,0.));
      let reflectance = ggx(normalize(mix(n,ng,.72)),v,strip,.54,F0);
      let lamp = catch_at(in.pos);
      let sheen = lamp.gain*frame.sun_color.rgb*vec3f(1.,.945,.851)*smoothstep(.02,.49,dot(ng,lamp.direction));
      shine = mix(shine,shine*.30 + compact*reflectance*(.18+.92*lidFleck) + sheen*.375*lidFleck,upperLid);
    }
    // The dry folds beside the mouth shouldn't reflect like the wet lip.
    let crease = length((vec2f(abs(atlas.x-.5), atlas.y)-vec2f(.095,.611))*vec2f(1.28,1.));
    shine *= 1. - .91 * face * (1.-lip) * smoothstep(.084,.027,crease);
    // A grazing view sees the recessed lip junction and nostril rim
    // through less skin. Restore some of the contact the diffuse blur
    // removes. Use rest UV for attachment and the head axis for angle.
    let seam = (1.-smoothstep(.012,.024,abs(atlas.y-.584))) *
               (1.-smoothstep(.050,.092,side));
    let contact = seam * (1.-smoothstep(.5,5.,frame.params.w));
    let wing = vec2f((side-.063)/.022,(atlas.y-.486)/.022);
    let alar = exp(-dot(wing,wing));
    let fold = vec2f((side-.080)/.011,(atlas.y-.490)/.024);
    let creaseSide = exp(-dot(fold,fold));
    let rim = (1.-smoothstep(.002,.011,abs(atlas.y-.499))) *
              smoothstep(.012,.029,side) * (1.-smoothstep(.048,.061,side));
    let socket = vec2f((side-.128)/.043,(atlas.y-.379)/.019);
    let lashLine = exp(-dot(socket,socket))*(1.-unfolded);
    let lidShadow = lashLine*(1.-exposed);
    relief *= 1.-profile*(.40*contact+.29*rim+.18*lidShadow);
    // The wing already receives the studio key and both skin lobes.
    // Avoid a second highlight when the face turns into the flash.
    // Keep a small amount of wrap when the key is grazing the nose.
    let wingTone = mix(.11,-.28,flashFacing);
    diffuse *= 1.+profile*(wingTone*alar-.13*contact-.31*lidShadow);
    shine *= 1.-profile*(.47*contact+.68*lashLine);
    shine *= 1.-.86*profile*creaseSide;
    relief *= 1.-.14*profile*creaseSide;
    // The rim mask overlaps the inside wall of the nostril.
    // Follow the recessed surface with the rest-pose occlusion, so neither
    // the rim fill nor the environment reflection lights up the cavity.
    let recess = (vec2f(side,atlas.y)*2048. - vec2f(79.,1030.))/vec2f(34.,23.);
    let vestibule = (1.-smoothstep(.76,1.30,length(recess)))
                  * (1.-smoothstep(.74,.924,in.ao_thickness.x));
    diffuse += profile*rim*(1.-slant)*vec3f(.15,.14,.12)*(1.-vestibule);
    shine *= (1.-.99*vestibule) * (1.-.72*nostril);
    // Leave a warm transition at the sill before the deep shadow.
    let wall = vestibule * smoothstep(.69,.85,in.ao_thickness.x);
    albedo += wall*vec3f(.15,.040,.026) + vestibule*vec3f(.019,.006,.003);
    diffuse *= 1.-vestibule*vec3f(.06,.60,.65);
    relief *= 1.-.19*vestibule;
    diffuse *= 1. + profile*lip*vec3f(.04,-.10,-.13);
    if (frame.sh[7].w < 0.) {
      if (cold_light()) {
        // Diffuse sky, cool floor bounce and the same hard key as the groom.
        let panel=incident(vec3f(-153.,46.,346.)-in.pos,389.*389.);
        let bounceLight=vec3f(.322,.496,.602)*panel.gain*(.57+.43*saturate(dot(ng,panel.direction)));
        diffuse=(.84*diffuse+bounceLight*bounce)*vec3f(.99,1.08,.996)*(1.-.56*contact);
        let window=cold_window(in.pos);
        let rimLight=saturate(dot(ng,window.direction));
        let windowEnergy=window_rgb*window.gain*rimLight;
        let reflected=ggx(ng,v,window.direction,.465,F0);
        diffuse+=windowEnergy*bounce*rimLight*1.35;
        shine+=windowEnergy*reflected*4.;
        diffuse*=mix(vec3f(1.),vec3f(.94,1.04,1.16),lip);
        relief=mix(1.,relief,.52);
        shine*=.29;
      } else if (desk_light()) {
        // Warm overhead softbox, fill from the desk and ceiling spill.
        // Keep the eye socket occlusion, eyelid folds and the lip junction
        // in material coordinates. The light moves over them in stage space.
        let eyes = .5*(frame.eye[0].xyz+frame.eye[1].xyz);
        let across = normalize(frame.eye[1].xyz-frame.eye[0].xyz);
        let upAxis = normalize(vec3f(0.,1.,0.)-across*across.y);
        let eyeHeight = dot(in.pos-eyes,upAxis);
        let localX = dot(in.pos-eyes,across);
        let lean = smoothstep(-8.,74.,eyes.z);
        let below = smoothstep(82.,125.,-eyeHeight);
        let outer = smoothstep(31.,73.,abs(localX));
        let shoulder = outer*below;
        let chin = smoothstep(73.,96.,-eyeHeight)*(1.-smoothstep(102.,124.,-eyeHeight));
        let left = 1.-smoothstep(-128.,76.,localX);
        let panel = normalize(vec3f(-.19,-.66,1.));
        let upLight = saturate(dot(ng,panel));
        let neck = below*(1.-outer);
        diffuse *= vec3f(.843,.697,.65)+shoulder*vec3f(.21,.26,.315);
        diffuse += vec3f(.334,.242,.241)*upLight*(1.-.81*below);
        diffuse *= 1.-smoothstep(9.,42.,eyeHeight)*(.134+.115*lean);
        // The chin and the bob also block the low fill above the collar.
        diffuse *= 1.-(.197+.056*(1.-collarLight))*neck;
        diffuse += vec3f(.39,.30,.286)*chin*(1.-outer)*(1.-smoothstep(-.4,.31,ng.y));
        diffuse *= 1.+shoulder*(mix(-.23,.33,left)*(1.-lean)-.094);
        let lowerLip = smoothstep(.58,.607,atlas.y);
        diffuse *= 1.+lip*(vec3f(.252,.35,.805)-lowerLip*vec3f(.44,.366,.46)-vec3f(.09,.083,.061)*lowerLip*(1.-lean));
        diffuse *= 1.-.62*contact;
        let socketUV = (vec2f(side,atlas.y)-vec2f(.123,.388))/vec2f(.055,.058);
        diffuse *= 1.+vec3f(-.084,.239,.21)*exp(-dot(socketUV,socketUV));
        relief = mix(1.,relief,.47);
        relief *= 1.-.25*contact;
        // A broad skin lobe and a small reflection from the near panel.
        let windowDir = normalize(vec3f(-.17,.39,1.));
        let reflected = ggx(normalize(mix(n,ng,.74)),v,windowDir,.43,vec3f(.024));
        shine = .19*shine+vec3f(.575,.514,.46)*reflected*shadow*(.46+.54*open);
        shine *= 1.-.82*contact;
        // Occlusion just outside the tear film stays attached to the lid.
        let marginUV = vec2f((side-.123)/.062,(atlas.y-.384)/.008);
        let edgeFilm = exp(-dot(marginUV,marginUV))*(1.-unfolded);
        diffuse *= 1.-edgeFilm*vec3f(.46,.51,.51);
        shine *= 1.-.64*edgeFilm;
        let lipEdge = (atlas.y-.587)/.006;
        relief *= 1.-.38*lip*exp(-lipEdge*lipEdge)*(1.-smoothstep(0.,2.8,frame.params.w));
      } else if (!handheld) {
        shine *= 1.+.42*lip;
        let window = smoothstep(9.4,11.,frame.camera.w);
        let wrap = saturate(dot(ng,normalize(vec3f(-.62,.28,1.)))*.62+.38);
        diffuse *= 1.+window*(vec3f(.43,.45,.48)*wrap-.13);
        shine *= 1.-.23*window;
      } else {
        diffuse *= vec3f(1.68,1.70,1.66);
        // The key already casts its own shadow. Keep only the contact
        // occlusion here instead of shading the jaw a second time.
        diffuse *= mix(1.,mix(.77,1.,smoothstep(.48,.99,open)),face);
        // Narrow side window and softer return, measured in stage mm.
        // Estimate how much the face blocks the grazing light from the
        // eye line, so the far side of the nose stays out of the beam.
        let eyeAxis = normalize(frame.eye[1].xyz-frame.eye[0].xyz);
        let lateral = dot(in.pos-frame.eye[0].xyz,eyeAxis);
        let spill = 1.-smoothstep(-2.,19.,lateral);
        let beam = (in.pos.yz+vec2f(109.,109.))/vec2f(25.,41.);
        let flag = (in.pos.z-.58*in.pos.y+45.)/43.;
        let flux = spill*exp(-.90*dot(beam,beam)-.65*flag*flag)
                 * saturate(dot(ng,vec3f(-.946,.003,.325)));
        let ray = reflect(-v,normalize(mix(ng,n,.78)));
        let strip = vec2f(ray.z+.04,ray.y-.064)*vec2f(2.48,2.1);
        let lamp = exp(-dot(strip,strip))*saturate(-ray.x);
        // The eyebrow and cheek roll limit the reflection of the top
        // pane. The broader diffuse return continues down to the jaw.
        let up = normalize(vec3f(0.,1.,0.)-eyeAxis*eyeAxis.y);
        let below = dot(frame.eye[0].xyz-in.pos,up);
        let visible = smoothstep(7.,18.,below)*(1.-smoothstep(27.,48.,below));
        shine += (vec3f(.21,.32,.49)*lamp+vec3f(.51,.68,.85)*pow(lamp,5.))*flux*visible;
        diffuse += vec3f(.54,.44,.74)*flux;
        let edgeBeam = (in.pos.yz+vec2f(113.,104.))/vec2f(31.,33.);
        let bounceLight = spill*exp(-dot(edgeBeam,edgeBeam))*saturate(dot(ng,vec3f(-.37,.0,.929)));
        diffuse += vec3f(.40,.29,.62)*bounceLight;
        // Low warm reflector and the softer light above the phone.
        let offset = (in.pos.y+175.)/35.;
        let card = exp(-offset*offset)*(.5+.5*shadow);
        diffuse += vec3f(.54,.375,.425)*card*saturate(dot(ng,normalize(vec3f(-.22,-1.,.55))));
        let top = smoothstep(-128.,-72.,in.pos.y)*(.57+.43*shadow);
        diffuse += vec3f(.37,.329,.26)*top*saturate(dot(ng,normalize(vec3f(-.44,-.28,1.))));
        let nearEdge = 1.-smoothstep(-205.,-152.,in.pos.x);
        let returnLight = saturate(dot(ng,normalize(vec3f(.05,-.46,1.))));
        diffuse += vec3f(.15,.199,.265)*returnLight*nearEdge*(1.-.6*shadow);
        // Reflect both sources in the moving lip surface.
        let reflection = reflect(-v,n);
        let small = (reflection.xy - vec2f(-.12,-.49))*vec2f(6.7,6.1);
        shine += vec3f(.34,.265,.32)*lip*exp(-dot(small,small))*saturate(reflection.z);
        let panel = (reflection.xy - vec2f(-.74,-.45))*vec2f(3.3,4.);
        shine += vec3f(.56,.44,.60)*lip*(1.-smoothstep(.38,1.3,length(panel)))*smoothstep(.25,.55,reflection.z);
        // The two inner cheek islands sit above the tear ducts in the
        // skin atlas. Only a little red bounce reaches behind the teeth.
        if (side > .39 && atlas.y < .076) {
          diffuse *= vec3f(.10,.038,.045);
          shine *= .03;
        }
      }
    }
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
      let cavity = .30*exp(-d*d-a*a) + .20*exp(-e*e-b*b) + .10*exp(-f*f-r*r);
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
      let tuck = select(frame.smile.w,0.,frame.sh[7].w < -2.5);
      let furrow = (side-.174+.018*b)/.008;
      let shade = tuck*(.08*exp(-furrow*furrow-b*b)+.08*exp(-f*f-r*r));
      diffuse *= 1. - shade;
      relief *= 1. - shade;
      let peak = lower*lip*exp(-pow(side/.029,2.))*select(frame.smile.z,0.,frame.sh[7].w < -2.5);
      shine *= 1. + 2.65*peak;
      diffuse *= 1. + peak * vec3f(.21,.23,.23) - lip*select(frame.smile.z,0.,frame.sh[7].w < -2.5)*vec3f(.082,.092,.057);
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
      // The cheek falloff was fitted head-on. At grazing views it
      // suppresses the upper cheek twice, exaggerating the nasal edge.
      let cheekTurn = smoothstep(.48,.98,lateral)*face*(1.-smoothstep(.246,.30,side));
      // In a turn the nose crosses the studio's world-space vignette.
      // Let the key reach the bridge and lids without lifting the wing.
      let sideFlash = profile*flashFacing;
      let midFace = smoothstep(.27,.34,atlas.y)*(1.-smoothstep(.555,.645,atlas.y))
                  * (1.-smoothstep(.12,.22,side));
      let frontPlane = (1.-smoothstep(.085,.176,side))*(1.-smoothstep(.663,.79,atlas.y));
      let sideFalloff = smoothstep(46.,65.,-in.pos.x)*face
                      * (1.-max(cheekTurn*malar,sideFlash*max(midFace,frontPlane)));
      // Only lift exposed skin. Keep the hairline, nasal wing and lips clear.
      let brow = smoothstep(.22,.32,atlas.y)*(1.-smoothstep(.365,.428,atlas.y))
               * smoothstep(.038,.091,side)*(1.-smoothstep(.222,.285,side));
      let bridge = smoothstep(.29,.355,atlas.y)*(1.-smoothstep(.415,.475,atlas.y))
                 * (1.-smoothstep(.03,.10,side));
      // Attenuate the broad correction near the hair roots. Keep the
      // occlusion itself on the hair and lift the exposed lid underneath.
      let browLight = exposed*brow;
      let lidLight = smoothstep(.305,.356,atlas.y)*(1.-smoothstep(.37,.414,atlas.y));
      let cheekShade = mix(.13,-.14-.12*flashFacing,cheekTurn);
      diffuse *= mix(vec3f(1.079,1.077,.994),vec3f(1.073,1.019,.892),face)
                * (1.-.11*upper*(1.-browLight)-cheekShade*malar-.16*edge-.077*under-.18*shoulder-.21*sideFalloff)
                * (1.+.086*upper*central-.29*temples*fringe-.082*lip);
      diffuse *= 1.+sideFlash * (vec3f(.25,.215,.18)*bridge+vec3f(.075,.040,-.009)*midFace);
      // Retain the fold and pore texture while recovering indirect light
      // lost to the frontal lid tint and occlusion in the socket.
      diffuse += (vec3f(.45,.418,.39)+vec3f(.44,.36,.28)*lidLight)
               * browLight * (1.-smoothstep(.56,1.26,diffuse.g))
               * mix(.57,1.,smoothstep(.66,.99,lateral));
      let jawline = smoothstep(.648,.681,atlas.y) * smoothstep(.787,.73,atlas.y);
      // A chin viewed in profile catches the studio key on its front plane.
      // Keep the undersurface in shadow as it turns away from the viewer.
      let chin = smoothstep(.619,.675,atlas.y)*(1.-smoothstep(.72,.80,atlas.y))
               * (1.-smoothstep(.096,.205,side)) * smoothstep(-.77,-.18,ng.y);
      let chinLight = chin * exposed;
      diffuse *= 1. - .21*jawline*(1.-chinLight) - .063*shoulder;
      diffuse += vec3f(.24,.19,.16)*chinLight;
      let jawSide = smoothstep(.073,.151,side)*(1.-smoothstep(.20,.29,side))
                  * smoothstep(.51,.589,atlas.y)*(1.-smoothstep(.69,.78,atlas.y));
      diffuse *= 1.+.09*jawSide*exposed;
      let cheekTop = malar * smoothstep(.09,.17,side)*(1.-smoothstep(.22,.27,side))
                   * (1.-smoothstep(.436,.494,atlas.y));
      diffuse += sideFlash * vec3f(.21,.255,.29)*cheekTop*smoothstep(.75,.99,lateral);
      diffuse += (profile-sideFlash) * malar * vec3f(.12,.12,.083) * (1.-smoothstep(.205,.27,side));
      // Restore the warmer cheek and forehead balance of the portrait.
      let frontal = face*(1.-smoothstep(.26,.75,lateral));
      diffuse *= 1.+frontal*(vec3f(.125,.14,.02)*malar*(1.-smoothstep(.18,.25,side))
                            +vec3f(.10,.12,.03)*upper*central+.17*alar);
      diffuse *= 1.+vec3f(.018,.035,-.057)*midFace*face;
      let infraorbital = smoothstep(.372,.410,atlas.y)*(1.-smoothstep(.42,.477,atlas.y))
                       * smoothstep(.043,.08,side)*(1.-smoothstep(.12,.187,side));
      diffuse *= 1.+vec3f(.034,.12,.02)*mix(.36,1.,exposed)*infraorbital;
      diffuse *= 1. + vec3f(.046,-.065,-.14)*lip - vec3f(.064,.021,.032)*upper
                    + .041*smoothstep(.57,.62,atlas.y)*face;
      let philtrum = central * smoothstep(.488,.515,atlas.y) * smoothstep(.566,.535,atlas.y);
      shine *= mix(.83,1.12 + .08*lip,face)
             * (1.-.29*upper*(1.-browLight)-.29*malar*(1.-.60*exposed)-.22*lip-.39*under-.67*philtrum);
      shine *= 1.+.37*sideFlash*cheekTop*smoothstep(.92,.995,lateral);
    }
    if (face>0. && side<.12 && atlas.y>.41 && atlas.y<.57) {
      diffuse += wingFade*(1.-.88*profile)*vec3f(.246,.219,.20)*(1.-smoothstep(.48,1.3,diffuse.g));
      // The sill faces the camera in profile, while the actual cavity
      // remains recessed. Restore the light lost under the overhanging rim.
      let nasalUV = vec2f(side,atlas.y)*2048.;
      let column = (nasalUV-vec2f(46.,1033.))/vec2f(18.,24.);
      let baseLight = .74 * profile * exp(-dot(column,column)) * (1.-vestibule);
      diffuse += baseLight * vec3f(1.03,.86,.81);
      albedo += baseLight * vec3f(.149,.079,.065);
      // Blend the ridge into the wing without a second frontal crease.
      let slope = nasalUV-vec2f(114.5,1010.5);
      let contactUV = vec2f(slope.x/13.6,(slope.y-1.15*slope.x)/8.6);
      let contactLine = profile * exp(-dot(contactUV,contactUV));
      diffuse *= 1.-.94*contactLine;
      // Keep the soft fill on the exposed outer wing. The overhang
      // beside the nostril already receives light from the skin lobes.
      let dome = (nasalUV-vec2f(155.,988.))/vec2f(22.,15.);
      diffuse += profile*exp(-dot(dome,dome))*vec3f(.62,.50,.44)*smoothstep(.05,.70,slant);
      let underWing = (nasalUV-vec2f(134.,1035.))/vec2f(19.,17.);
      diffuse += profile*exp(-dot(underWing,underWing))*vec3f(.23,.18,.15);
      // Reduce the bright band above the columella and let some light
      // reach the philtrum. Keep both lobes fixed on the skin as it turns.
      let frontRim = (1.-profile)*face;
      let frontalBase = 1.-smoothstep(.26,.75,lateral);
      let blendBase = frontalBase * (1.-smoothstep(0.,35.,nasalUV.x));
      let rollUV = (nasalUV-vec2f(0.,1016.))/vec2f(35.,24.);
      let baseUV = (nasalUV-vec2f(0.,1058.))/vec2f(47.,21.);
      let wrapLight = mix(1.,.30,blendBase)*exp(-dot(rollUV,rollUV))
                    + .49*frontalBase*exp(-dot(baseUV,baseUV));
      diffuse += vec3f(.42,.325,.28)*frontRim*wrapLight;
      let tuckedUV = (nasalUV-vec2f(26.,1043.))/vec2f(17.,14.);
      let archUV = (nasalUV-vec2f(78.,1005.))/vec2f(23.,7.5);
      let interiorUV = (nasalUV-vec2f(80.,1041.))/vec2f(24.,23.);
      let innerShadow = .40*exp(-dot(tuckedUV,tuckedUV));
      let archShadow = .81*exp(-dot(archUV,archUV))+.9*exp(-dot(interiorUV,interiorUV));
      diffuse *= 1.-frontRim*min(.95,innerShadow+archShadow)*vec3f(.88,1.,1.);
      // Recover the contact lost to subsurface scattering at the arch.
      relief *= 1.-.46*frontRim*archShadow;
    }
    // Both UV charts meet under the lid. Subdue the bright edge of the
    // exposed corner in profile, keeping the separate water glints.
    let tucked = tissue * smoothstep(.38,.87,lateral);
    let glare = smoothstep(.047,.29,diffuse.g*albedo.g);
    diffuse *= 1.-tucked * (.16+.56*glare);
    shine *= 1.-.62*tucked;
  }
  if (desk_light()) {
    diffuse *= in.desk.rgb;
    let shape = clamp(1.+.85*dot(n-ng,v)+.45*(.5-rough),.76,1.27);
    shine = shine*in.desk.rgb + vec3f(.98,.951,.915)*in.desk.a*shape;
  }
  // Half of the texture's brightness variation skips the blur in sss.wgsl, so freckles and pores stay crisp.
  // Creases are darkened after the blur, which would fill them with light again.
  let crisp = sqrt(dot(albedo, vec3f(0.2126, 0.7152, 0.0722)) * 4.0 + 0.01);
  relief *= 1.-foldLine;
  shine *= 1.-foldLine;
  return SceneOut(vec4f(min(shine * clear, vec3f(6.0)), crisp * relief * smoothstep(0.1, 0.8, detail.w)), vec4f((diffuse * albedo + 0.5 * rim) / crisp, 1.0 / in.clip.w));
}
