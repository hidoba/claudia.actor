// A static root-to-tip point stream with a shared live head pose.
// Instance zero draws the clip and backing. Later instances are hair strips.
struct GroomPose {
  head: mat4x4f,
  params: vec4f, // dt, opaque order offset, crop padding in mm, render scale
  filterParams: vec4f, // x = anti-flicker strength, abs(y) = width, negative for simplified curves, zw = clip plane scales
}
struct Point {
  xy: u32,
  z_width_material: u32,
  tangent_bend: u32,
}
@group(1) @binding(0) var<uniform> pose: GroomPose;
@group(1) @binding(1) var<storage, read> points: array<Point>;
struct GuideBend { middle: vec4f, end: vec4f, first: vec4f, second: vec4f }
struct Dynamics { guides: array<GuideBend,252>, slot: array<u32> }
@group(1) @binding(2) var<storage, read> motion: Dynamics;
override SHORT: u32;
override CLIP: u32;
override SHORT_POINTS: u32;
override LONG_POINTS: u32;
override DIRECTIONAL: bool;
override PROXY: bool;
override MASK_OFFSET: u32;
override SHADOW: bool = false;
override COVERAGE_SIZE: f32 = 0.;
override FINE: bool = false;

struct StrandOut {
  @builtin(position) clip: vec4f,
  @location(0) @interpolate(perspective, centroid) lit: vec3f,
  @location(1) @interpolate(perspective, centroid) shadowUV: vec3f,
  @location(2) edge: vec4f, // side and radius in px, mm along the strand, sheen of the cuticle flecks (negative on copper)
  @location(3) flow: vec2f,
}

const BLACK_SHEEN = vec3f(.193, .230, .251);
const COPPER_SHEEN = vec3f(1.34, .61, .26);

fn hash(x: f32) -> f32 {
  var p = fract(x * .1031);
  p *= p + 33.33;
  return fract(p * (p + p));
}
fn noise(x: f32) -> f32 {
  let i = floor(x);
  let f = x - i;
  return mix(hash(i), hash(i + 1.), f * f * (3. - 2. * f));
}
// Brightness of the cuticle, 1/5 on average. Measured in millimetres along
// the strand, so its grain is the same on a tight bend, where the points
// crowd together, and on a straight run, where they are far apart.
fn cuticle(mm: f32) -> f32 {
  let n = .56 * noise(mm * .105) + .44 * noise(mm * .43 + 71.3);
  let n2 = n * n;
  return 1.78 * n2 * n2;
}

override REUSE: bool = false;
override RESOLVE_SCALE: f32 = 1.;
struct LightSample { r: f32, g: f32, b: f32, flecks: f32 }
@group(1) @binding(3) var<storage, read> lighting: array<LightSample>;

@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) instance: u32) -> StrandOut {
  var i = instance;
  if (!SHADOW && !FINE && i != 0u && pose.params.y > 0.) {
    i = motion.slot[u32(pose.params.y)+instance];
  }
  var k = v / 2u;
  if (i != 0u) {
    if (SHADOW && PROXY && COVERAGE_SIZE==0.) {
      k *= 2u;
    } else if (!SHADOW && i <= SHORT && pose.filterParams.y < 0.) {
      let block = min(12u,k/3u);
      let local = k-3u*block;
      let skip = (motion.slot[MASK_OFFSET+i-1u] >> (block*2u)) & 3u;
      k += block + select(0u,1u,block<12u && local>=skip);
    }
    return ribbon(2u*k+(v & 1u),i);
  }
  return ribbon(v,i);
}

fn ribbon(v:u32, i:u32) -> StrandOut {
  let start = select((i - 1u) * SHORT_POINTS, SHORT * SHORT_POINTS + (i - 1u - SHORT) * LONG_POINTS, i > SHORT);
  let index = select(CLIP + start + v / 2u, v, i == 0u);
  let p = points[index];
  let rest = vec3f(vec3i(vec3u(p.xy << 16u, p.xy, p.z_width_material << 16u)) >> vec3u(16)) / 128.;
  // The accessory still stores its material in the vertex.
  let strandBinding = motion.slot[i];
  let wispy=cold_light() && i>SHORT && i<=SHORT+102u;
  var thin=0.;
  if (!SHADOW && !wispy && i != 0u && pose.params.z > 0.) {
    let center = frame.view_proj * (pose.head * vec4f(rest,1.));
    let padding = (f32(strandBinding >> 24u)*select(1.,2.,pose.filterParams.y<0.)+pose.params.z)*pose.filterParams.zw;
    if (any(abs(center.xy) > vec2f(center.w)+padding)) {
      // Both adjacent segments are wholly beyond the same clip plane.
      // Keep that plane exclusion even if only one endpoint exits early.
      return StrandOut(center,vec3f(0.),vec3f(0.),vec4f(0.),vec2f(0.));
    }
  }
  let material = select((strandBinding >> 8u) & 255u, p.z_width_material >> 24u, i == 0u);
  let kind = material & 3u;
  let seed = f32(material >> 2u) / 63.;
  let axis = unpack4x8snorm(p.tangent_bend);
  var x = rest;
  var tangent = axis.xyz;
  var along = 0.;
  var speed = 0.;
  var tip = 1.;
  let openness = f32((p.z_width_material >> 24u) & 63u)/63.;
  if (i != 0u) {
    let g = motion.guides[strandBinding & 255u];
    let f = f32(((p.tangent_bend >> 22u) & 0x3fcu) | (p.z_width_material >> 30u)) / 1023.;
    tip = smoothstep(.87,.98,f);
    speed = mix(g.middle.w,g.end.w,saturate(2.*f-1.));
    // Half the strand length fills eight spare bits. Each strand starts at
    // its own place in the noise, so neighbours never share a pattern.
    along = f * 2. * f32((strandBinding >> 16u) & 255u) + 4096. * fract(f32(i) * .61803399);
    let upper = f <= .5;
    let u = select(2.*f-1.,2.*f,upper);
    let w = select(vec2f(1.+u*u*(u-2.),u*(.5+u*(1.-.5*u))),
                   vec2f(u*u*(3.-2.*u),.5*u*u*(u-1.)),upper);
    let dw = select(vec2f(2.*u*(3.*u-4.),1.+u*(4.-3.*u)),
                    vec2f(12.*u*(1.-u),u*(3.*u-2.)),upper);
    // Head-local Z-up metres to the renderer's Y-up millimetres.
    let toHead = vec3f(1.,1.,-1.);
    let flex = mix(.13,1.,1.-smoothstep(-80.,35.,rest.y));
    let offset = (w.x*g.middle.xyz + w.y*g.end.xyz).xzy * toHead;
    let slope = (dw.x*g.middle.xyz + dw.y*g.end.xyz).xzy * toHead;
    let link = select(g.second.xyz,g.first.xyz,upper).xzy * toHead;
    x += 1000.*flex*offset;
    tangent += flex*slope*dot(link,tangent);
    if (cold_light()) {
      // Loose fibres travel further than the guide, pinned to the same scalp.
      let time=frame.camera.w;
      let sweep=smoothstep(4.72,5.51,time)*(1.-smoothstep(6.64,7.27,time));
      let air=.36+.77*max(sweep,smoothstep(10.47,11.38,time));
      let phase=rest.x*.028+time*7.7+seed*1.3;
      let fringe=smoothstep(-29.,22.,rest.z)*smoothstep(-26.,17.,rest.y);
      let loose=smoothstep(.88,.99,seed);
      let fly=(1.03+1.95*fringe+7.6*loose)*air*(1.-smoothstep(42.,92.,rest.y));
      let amp=fly*(.86+.38*sin(phase)+.15*sin(phase*2.39+seed*7.));
      let free=1.-smoothstep(-2.,54.,rest.x)*(1.-fringe);
      let flutter=vec3f(-2.86*free,1.79+1.12*sin(phase*.77),.48+fringe-.98*(1.-free))*amp;
      x+=f*f*flutter;
      tangent+=flutter*f/max(18.,f32((strandBinding >> 16u) & 255u));
      if(wispy){
        // Three clumps share the wind field. The free ends trail the temples.
        let id=f32(i-SHORT-1u);
        let lock=floor(id/34.);
        let noise=fract(id*.618034);
        let flyaway=noise-.5;
        let fringeLift=smoothstep(4.65,5.51,time)*(1.-smoothstep(6.65,7.36,time));
        let endWave=smoothstep(10.31,11.67,time);
        let slip=.84*max(fringeLift,endWave);
        let root=select(select(vec3f(48.,70.,-13.),vec3f(-55.,73.,-26.),lock==1.),vec3f(32.,81.,1.),lock==2.);
        let side=select(1.,-1.,lock==1.);
        let sweepTime=time*5.7+lock*1.9+.32*noise;
        let wave=sin(sweepTime)*.44+sin(sweepTime*.46)*.51+.21*sin(sweepTime*1.67+noise);
        let lateral=select(10.,6.,lock==2.)*air*wave;
        let endX=select(select(75.-48.*slip,-80.-29.*slip,lock==1.),66.-66.*slip,lock==2.);
        let endZ=select(select(-21.+53.*slip,-7.+21.*slip,lock==1.),3.+31.*slip,lock==2.);
        let a=root+vec3f(3.*flyaway,noise,2.*flyaway);
        let b=a+vec3f(side*32.-slip*18.,-38.,20.+32.*slip);
        let c=vec3f(endX+13.*side+1.6*lateral,10.+7.*wave,endZ+10.+6.*slip);
        let d=vec3f(endX+2.15*lateral+8.*flyaway,select(-76.,18.,lock==2.)+18.*wave,endZ+10.*flyaway);
        let q=f32(v/2u)/f32(LONG_POINTS-1u);
        let u=q*(.84+.16*seed)*(.11+.89*smoothstep(.35,1.75,time));
        let ab=mix(a,b,u);
        let bc=mix(b,c,u);
        let cd=mix(c,d,u);
        x=mix(mix(ab,bc,u),mix(bc,cd,u),u);
        x.x+=flyaway*u*(6.*sin(4.*u+seed)+4.*sin(7.*u+time*3.));
        tangent=normalize(mix(bc,cd,u)-mix(ab,bc,u));
        thin=(.032+.027*seed)*(1.-smoothstep(.72,1.,q));
      }
    }
  }
  let t = normalize((pose.head * vec4f(tangent, 0.)).xyz);
  let pos = (pose.head * vec4f(x, 1.)).xyz;
  let key = key_at(pos);
  let l = select(select(key.direction, normalize(frame.sun_dir.xyz * frame.sun_dir.w - pos), frame.sh[7].w > .5), frame.sun_dir.xyz, SHADOW && !cold_light());
  let eye = normalize(frame.camera.xyz - pos);
  let light=light_ndc(pos+l*select(1.7,1.35,cold_light()));
  let uvz = light.xyz * vec3f(.5, -.5, 1.) + vec3f(.5, .5, 0.);
  if (i == 0u) {
    let albedo = select(vec3f(.555, .183, .033), vec3f(.012,.009,.006), kind == 3u);
    let diffuse = .42 + .6 * key.gain * abs(dot(t, l));
    let shine = pow(abs(dot(normalize(l + eye), t)), 28.) * .043;
    let c = select(vec3f(.010, .013, .010), albedo * diffuse + shine * key.gain, kind >= 2u);
    return StrandOut(frame.view_proj * vec4f(pos, 1.), c, uvz, vec4f(0.,2.,0.,0.),vec2f(0.));
  }
  let side = select(-1., 1., (v & 1u) == 1u);
  let width = select(abs(pose.filterParams.y), 1., i > SHORT);
  let radius = select(f32((p.z_width_material >> 16u) & 255u) / 1024. * width,thin,wispy) * select(1.,select(4.,6.4,PROXY && i<=SHORT),SHADOW && COVERAGE_SIZE==0.);
  let across = cross(t, select(eye, l, SHADOW));
  let acrossUnit = across * inverseSqrt(max(1.e-6, dot(across, across))) * side;
  if (SHADOW) {
    if (COVERAGE_SIZE>0.) {
      // Project a true-width strand with one extra texel at either edge.
      // Integrating its footprint in the fragment keeps very thin tips
      // from switching on and off as they cross shadow texel centres.
      let scale = max(.001,length(face_clip(pos+acrossUnit).xy-face_clip(pos).xy)*.5*COVERAGE_SIZE);
      let r = radius*scale;
      let clip = face_clip(pos + (radius+1./scale)*acrossUnit);
      return StrandOut(clip,vec3f(0.),vec3f(0.),vec4f(side*(r+1.),r,0.,0.),vec2f(0.));
    }
    return StrandOut(frame.sun_view_proj * vec4f(pos + radius * acrossUnit, 1.), vec3f(0.), vec3f(0.), vec4f(0.), vec2f(0.));
  }
  let pixels = frame.params.y * pose.params.w;
  let r = radius * pixels;
  // Minimum projected width only inside dense locks. Fade to the real
  // fibre radius at the tips, silhouette and for every fine strand.
  let core = (1.-smoothstep(.30,.47,openness))*(1.-tip);
  let solidWidth = max(radius,core*.215/pixels);
  let offset = select(solidWidth, (r + .5) / pixels, FINE) * acrossUnit;
  let vertex = frame.view_proj * vec4f(pos + offset,1.);
  let edge = vec2f(side * (r + .5),r);
  // Orient the filter on the actual projected curve. The signed direction
  // is arbitrary, so choose the same hemisphere on neighbouring strands.
  let dt = frame.view_proj * vec4f(t,0.);
  // Normalization cancels the perspective derivative's w² denominator.
  // Keep the numerator finite even for points crossing the camera plane.
  let axisPx = (dt.xy*vertex.w-vertex.xy*dt.w)*frame.viewport.xy*vec2f(1.,-1.);
  let flow = select(vec2f(0.),axisPx * inverseSqrt(max(1.e-7,dot(axisPx,axisPx))) *
      select(-1.,1.,axisPx.y>=0.) * (.55+.45*speed),DIRECTIONAL);
  if (REUSE) {
    let c = lighting[index-CLIP];
    return StrandOut(vertex,vec3f(c.r,c.g,c.b),uvz,vec4f(edge,along,c.flecks),flow);
  }
  // Two lobes travelling along the tangent, a pale surface reflection
  // and a wider one tinted by pigment. Variation follows the entire strand.
  let copper = kind == 1u;
  let h = normalize(eye + l * .992);
  let s = dot(t, h) + (seed - .5) * select(.169,.138,copper);
  // Filter highlights by the strand radius at the final output size.
  // Broadening the lobe slightly also reduces flashes as a fine strand
  // turns through the light between exposures. Preserve the lobe integral.
  let subpixel = 1. - smoothstep(.18, .64, r/RESOLVE_SCALE);
  let spread = select(1.,1.+.22*subpixel,RESOLVE_SCALE>1.);
  let primary = (s + select(.055, .114, copper)) * select(1.44/.121, 11., copper)/spread;
  let secondary = (s - .104) * 7.5;
  let seed2 = seed * seed;
  let glint = exp(-primary * primary) * select(mix(.175, .48, seed2 * seed2), .145 + seed2 * 1.62, copper)/spread;
  // The broad reflection in the fill remains visible on the back of the cut.
  let ambientLobe = 9. * (dot(t, eye) + .24 + (seed - .5) * .11);
  let fill = exp(-ambientLobe * ambientLobe) * (.11 + .44 * seed);
  let tint = exp(-secondary * secondary);
  let dye = select(vec3f(.00430, .00495, .00530), vec3f(.46, .062, .013), copper);
  let sheen = select(BLACK_SHEEN, COPPER_SHEEN, copper);
  let crown = smoothstep(86.,135.,rest.y);
  let gloss = select(.84 + .14*smoothstep(25.,75.,rest.y) - .73*crown,
                     .10 + .9*smoothstep(14.,39.,rest.y), copper);
  // Dark fibres absorb most of the incident light. Let individual
  // cuticles catch the flash, especially along the outer silhouette.
  let absorption = select(.017, .35 + .70*seed, copper);
  let strand = select(1.,.51,i > SHORT);
  // A fleck can change the brightness of a subpixel hair by an order of
  // magnitude. The light here carries their mean (1/5). Fade the rest out
  // before rasterizing, keeping strand-to-strand variation and both moving
  // specular lobes.
  // Hairs weave over each other. If a dim one crosses a bright one, the
  // bright one breaks into a row of dashes, so keep neighbours comparable.
  let body = (.44 + 2.05 * seed2) * strand;
  let highlight = select(body * (.45 + 3.1*.2), .19 + 3.7*.2, copper);
  // Interactive and playback use a different transfer curve without
  // the portrait film toe. Keep the same black point on those views.
  // Lower the diffuse floor on the dark bob under the desk lamp. Leave
  // copper pigment, the clip and the moving specular lobes independent.
  let deskBlack = !copper && frame.sh[7].w < -2.5;
  let floorColor = select(vec3f(.012,.015,.010),vec3f(.0033,.0034,.0032),deskBlack);
  let toe = select(floorColor,vec3f(0.),copper || frame.sh[7].w > .5);
  // Approximate surface reflection, transmitted light and tinted internal
  // reflection in the existing vertex pass. Use the exposed solid angle
  // for indirect attenuation and keep the cast shadow map for the key.
  let visible = smoothstep(.08,.70,openness);
  let grazing = 1.-saturate(dot(eye,h));
  let g2 = grazing*grazing;
  let fresnel = 1.+4.*g2*g2*grazing;
  let transmission = saturate(-dot(eye,l));
  let scatter = mix(select(.38,.84,copper),1.08,visible);
  let rim = transmission*transmission*visible*key.gain;
  let pigment = dye*absorption;
  let internal = sqrt(pigment)*(.011*tint+.026*rim);
  // Recover the flash as a smooth band across neighbouring fibres. Keep
  // the response modest at the ends and fade it when the key is behind.
  let facing = smoothstep(-.2,.72,dot(eye,l));
  let exposure = mix(.55+.21*facing,1.08,visible);
  let broad = select(.028+.045*smoothstep(0.,60.,rest.y),.15,copper)*strand;
  let band = exp(-.72*primary*primary)*broad*facing;
  let reflection = gloss*key.gain*(glint*highlight*fresnel*exposure+band);
  let col = toe*mix(.80,1.03,visible) + pigment*scatter*(.75+seed*.51+tint*.6*key.gain)
          + sheen*(reflection+select(fill*.016*scatter,0.,copper)) + internal*scatter;
  // A hard, bright specular lobe crossing one sample can dominate an
  // entire pixel. Roll off only the unresolved peaks, before resolving.
  let amount = subpixel*pose.filterParams.x;
  let energy = 1.+.14*amount;
  // Copper carries bright pigment as well as specular light. Applying the
  // black hair's shoulder to both made that lock look dull in direct light.
  let shoulder = select(select(2.75,3.8,deskBlack),.57,copper);
  let rolloff = energy/(1.+amount*max(0.,col.g-.045)*shoulder);
  if (cold_light()) {
    // The existing longitudinal cuticle distributions respond to the
    // incident radiance. Only the direct lobes use the shadow map.
    let spectral=frame.sun_color.rgb*key.gain;
    let incidence=sqrt(saturate(1.-dot(t,l)*dot(t,l)));
    let window=cold_window(pos);
    let halfDir=normalize(eye+window.direction);
    let angle=dot(t,halfDir)+.068+(seed-.5)*.11;
    let sky=visible*window.gain*exp(-48.*angle*angle)*sqrt(saturate(1.-pow(abs(dot(t,window.direction)),2.)));
    let diffuse=pigment*scatter*(.54+.48*seed)+internal*scatter+toe;
    let primaryLobe=(glint*highlight+band)*fresnel;
    let secondaryLobe=tint*sqrt(pigment)*.36;
    let direct=spectral*incidence*(.283*primaryLobe+.45*secondaryLobe+.16*pigment);
    let filtered=direct/(1.+.22*amount*direct.g);
    return StrandOut(vertex,diffuse+filtered,uvz,vec4f(edge,along,sky),flow);
  }
  let stable = col * rolloff;
  let flecks = gloss*key.gain*glint*fresnel*exposure * select(body*3.1,-3.7,copper)
             * (1.-saturate(pose.filterParams.x*(1.+.62*speed))*subpixel);
  return StrandOut(vertex,stable,uvz,vec4f(edge,along,flecks*rolloff),flow);
}

// Accumulate optical coverage in front of the nearest solid surface.
// The overlap of [-r,r] with a two-texel box has constant integrated
// area for any sub-texel shift. The blend multiplies transmittances.
@fragment fn fs_coverage(in: StrandOut) -> @location(0) vec4f {
  let a = .84*saturate(min(in.edge.y, .5*(in.edge.y+1.-abs(in.edge.x))));
  return vec4f(a);
}

fn shade_strand(in: StrandOut) -> vec4f {
  let uv = in.shadowUV.xy;
  let z = in.shadowUV.z;
  var lit = textureSampleCompareLevel(shadow_map, shadow_samp, uv, z);
  // The shadow map stays at a fixed size even for supersampled movies.
  // Integrate neighbouring visibility so its sparse strands don't sparkle.
  if (RESOLVE_SCALE>1. || frame.sh[7].w < -2.5) {
    let d = vec2f(.95,.48)/vec2f(textureDimensions(shadow_map));
    let e = vec2f(-d.y,d.x);
    lit = .2*(lit + textureSampleCompareLevel(shadow_map,shadow_samp,uv+d,z)
                  + textureSampleCompareLevel(shadow_map,shadow_samp,uv-d,z)
                  + textureSampleCompareLevel(shadow_map,shadow_samp,uv+e,z)
                  + textureSampleCompareLevel(shadow_map,shadow_samp,uv-e,z));
  }
  let a = select(1., saturate(min(in.edge.y * 2., in.edge.y + .5 - abs(in.edge.x))), FINE);
  let sheen = select(BLACK_SHEEN, COPPER_SHEEN, in.edge.w < 0.) * abs(in.edge.w);
  // A hair is round. Wide enough on screen, it darkens towards its sides.
  let x = in.edge.x / max(in.edge.y, .5);
  let curve = 1. + .5 * smoothstep(.8, 2.6, in.edge.y) * (.333 - min(x * x, 1.));
  let color = (in.lit + sheen * (cuticle(in.edge.z) - .2)) * curve;
  if (cold_light()) {
    let indirect = min(color,vec3f(.004,.0045,.005));
    return vec4f((mix(indirect,in.lit*curve,lit)+.065*window_rgb*in.edge.w)*a,a);
  }
  return vec4f(color * (.56 + .44 * lit) * a, a);
}

@fragment fn fs_layer(in: StrandOut) -> @location(0) vec4f {
  return shade_strand(in);
}

// Transparent hairs must not write Z, but do contribute to the lens.
// Fragment position.w is reciprocal view distance, including for wisps
// over an empty backdrop. Blend radius with exactly the colour coverage.
struct LensStrand {
  @location(0) color: vec4f,
  @location(1) radius: vec4f,
}
@fragment fn fs_layer_lens(in: StrandOut) -> LensStrand {
  let c = shade_strand(in);
  let r = clamp(frame.optics.z*(1.-frame.optics.y*in.clip.w),-frame.optics.w,frame.optics.w);
  return LensStrand(c,vec4f(r*c.a,in.flow*c.a,c.a));
}

@fragment fn fs(in: StrandOut) -> SceneOut {
  let color = shade_strand(in);
  return SceneOut(color, vec4f(0.,0.,0.,color.a));
}
