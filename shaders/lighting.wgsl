// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Lighting helpers for every scene material; hosts prepend this file after common.wgsl.
// Units: sun_color and ambient() have 1/pi folded in, ggx() has NdotL and pi folded in. A lit surface is therefore
//   albedo * (sun_color * max(dot(n, l), 0) * sun_shadow + ambient(n) * ao) + sun_color * sun_shadow * ggx(n, v, l, ...)

const SHADOW_TEXEL = 1.0 / 2048.0;

// Compact smooth kernel. Its outer taps fade to zero as the footprint
// crosses the light's texel grid. A gather covers a 2 by 2 square.
fn shadow_weight(d: vec2f) -> vec2f {
  let t = saturate(1.-d*d/16.);
  return t*t*t;
}

fn face_visibility(pos:vec3f,clip: vec3f, n: vec3f, softness: f32) -> f32 {
  let size = vec2f(textureDimensions(face_depth));
  let uv = clip.xy*vec2f(.5,-.5)+.5;
  let pixel = uv*size;
  let base = floor(pixel-.5)-2.;
  // Compare to the tangent plane at the receiver. This prevents the
  // steep sides of the eye from shadowing themselves. The soft depth
  // interval in mm lets a lid pass continuously over the cornea.
  let light = (frame.sun_view_proj * vec4f(n,0.)).xy * vec2f(300.,-360.);
  let cosine = saturate(dot(n,select(frame.sun_dir.xyz,key_at(pos).direction,cold_light())));
  let slope = light*vec2f(600.,720.)/(face_scale()*size*max(.22,cosine));
  // The animated lid sheet supplies contact occlusion at the wet edge.
  // Roll off depth comparisons there to avoid shading the rim twice.
  let bias = select(.14+.48*(1.-cosine),.4+.85*(1.-cosine),cold_light());
  let interval = mix(vec2f(-.12,.18),vec2f(-.04,1.35),softness)+bias;
  var amount = 0.;
  var norm = 0.;
  for (var y=0;y<4;y++) {
    let cy = base.y+2.*f32(y);
    let dy = cy-pixel.y+vec2f(-.5,.5);
    let wy = shadow_weight(dy);
    for (var x=0;x<4;x++) {
      let cx = base.x+2.*f32(x);
      let dx = cx-pixel.x+vec2f(-.5,.5);
      let wx = shadow_weight(dx);
      var w = wx.xyyx * wy.yyxx;
      if (cold_light()) {
        let q = max(vec4f(0.), 1.-abs(dx.xyyx)/1.62)*max(vec4f(0.),1.-abs(dy.yyxx)/1.62);
        w=q*q;
      }
      let st = vec2f(cx,cy)/size;
      let z = textureGather(face_depth,face_samples,st);
      let gap = (clip.z-z)*1120. + dx.xyyx*slope.x + dy.yyxx*slope.y;
      let visible = 1.-smoothstep(vec4f(interval.x),vec4f(interval.y),gap);
      let opacity = textureGather(0,fringe_opacity,face_samples,st);
      amount += dot(w,visible*(1.-opacity));
      norm += dot(w,vec4f(1.));
    }
  }
  return amount/norm;
}

// Lit fraction, 0..1. n is the geometric normal; it pushes the lookup off the surface to avoid self shadowing.
// 5x5 tent from 9 bilinear comparisons (Castano, "Shadow Mapping Summary").
fn stage_shadow(pos: vec3f, n: vec3f) -> f32 {
  let slope = 1.0 - saturate(dot(n,select(frame.sun_dir.xyz,key_at(pos).direction,cold_light())));
  let clip = light_ndc(pos + n * (0.35 + 0.9 * slope));
  let st = (clip.xy * vec2f(0.5, -0.5) + 0.5) * 2048.0;
  let base = floor(st + 0.5);
  let f = st + 0.5 - base;
  let o = (base - 0.5) * SHADOW_TEXEL;
  let w0 = 4.0 - 3.0 * f;
  let w2 = 1.0 + 3.0 * f;
  let p0 = ((3.0 - 2.0 * f) / w0 - 2.0) * SHADOW_TEXEL;
  let p1 = ((3.0 + f) / 7.0) * SHADOW_TEXEL;
  let p2 = (f / w2 + 2.0) * SHADOW_TEXEL;
  let z = clip.z;
  let row0 = w0.x * tap(o + vec2f(p0.x, p0.y), z) + 7.0 * tap(o + vec2f(p1.x, p0.y), z) + w2.x * tap(o + vec2f(p2.x, p0.y), z);
  let row1 = w0.x * tap(o + vec2f(p0.x, p1.y), z) + 7.0 * tap(o + vec2f(p1.x, p1.y), z) + w2.x * tap(o + vec2f(p2.x, p1.y), z);
  let row2 = w0.x * tap(o + vec2f(p0.x, p2.y), z) + 7.0 * tap(o + vec2f(p1.x, p2.y), z) + w2.x * tap(o + vec2f(p2.x, p2.y), z);
  return (w0.y * row0 + 7.0 * row1 + w2.y * row2) / 144.0;
}
fn shadow_at(pos: vec3f, n: vec3f, softness: f32) -> f32 {
  if (STUDIO && frame.sh[7].w < 0.) {
    let p = face_clip(pos);
    let edge = max(abs(p.x),abs(p.y));
    if (edge < .98) {
      let light = face_visibility(pos,p.xyz,n,softness);
      if (edge < .87) { return light; }
      return mix(light,stage_shadow(pos,n),smoothstep(.87,.98,edge));
    }
  }
  return stage_shadow(pos,n);
}
fn sun_shadow(pos: vec3f, n: vec3f) -> f32 {
  return shadow_at(pos,n,0.);
}
fn tap(uv: vec2f, z: f32) -> f32 {
  return textureSampleCompareLevel(shadow_map, shadow_samp, uv, z);
}

// Warning's residual illumination follows material points, even inside
// an exposure. Each key occupies 35 rows in vertex index order. Loading
// in the vertex pass also avoids filtered samples crossing atlas edges.
@group(0) @binding(16) var light_track: texture_2d<f32>;
fn desk_key(vertex:u32, key:i32) -> vec4f {
  let row = 35*clamp(key,0,72) + i32(vertex >> 11u);
  return textureLoad(light_track,vec2i(i32(vertex & 2047u),row),0);
}
fn desk_exposure(vertex:u32) -> vec4f {
  if (!STUDIO || !desk_light()) { return vec4f(1.,1.,1.,0.); }
  let phase = clamp(frame.camera.w * 12.,0.,71.5);
  let i = i32(phase);
  let t = fract(phase);
  let u = 1.-t;
  // Cubic B-spline in log irradiance. Positive weights prevent
  // overshoots, including on the dark side of the nose.
  let a = u*u*u;
  let b = 4.-6.*t*t+3.*t*t*t;
  let c = 4.-6.*u*u+3.*u*u*u;
  let d = t*t*t;
  let term = (a*desk_key(vertex,i-1)+b*desk_key(vertex,i)
             +c*desk_key(vertex,i+1)+d*desk_key(vertex,i+2))/6.;
  return vec4f(exp2((255.*term.rgb-128.)/81.),.5*term.a);
}

// Disk key on the desk set. Near the head, retain the fine shadow map.
// On the collar and shoulders a small blocker search sets the penumbra
// in stage millimetres. Use the same fixed tap pattern at every exposure.
fn desk_shadow(pos:vec3f, ng:vec3f) -> f32 {
  let uvz = frame.sun_view_proj * vec4f(pos+ng*1.1,1.);
  let uv = uvz.xy*vec2f(.5,-.5)+.5;
  let unit = vec2f(1./600.,1./720.);
  var gap = 0.;
  var weight = 0.;
  for (var k=0;k<12;k++) {
    let a = 2.399963*f32(k);
    let st = uv + vec2f(cos(a),sin(a))*unit*(7.*sqrt(.5+f32(k)));
    let z = textureLoad(shadow_map,vec2i(st*2048.),0);
    let d = clamp((uvz.z-z)*1120.,0.,245.);
    let blocker = smoothstep(13.,47.,d);
    gap += d*blocker;
    weight += blocker;
  }
  let radius = clamp(.097*gap/(1.+weight),1.75,22.);
  let slope = (frame.sun_view_proj*vec4f(ng,0.)).xy * vec2f(300.,-360.) / max(.44,dot(ng,frame.sun_dir.xyz));
  var lighting = 0.;
  for (var k=0;k<32;k++) {
    let a = 2.399963*f32(k);
    let offset = vec2f(cos(a),sin(a))*sqrt((.5+f32(k))/32.)*radius;
    let receiver = uvz.z + (dot(offset,slope)-1.-.12*length(offset))/1120.;
    lighting += tap(uv+offset*unit,receiver);
  }
  return lighting/32.;
}

// Sky and ground light. frame.sh is irradiance already convolved with the cosine lobe, divided by pi, with the basis
// constants folded in, in the order 1, y, z, x, xy, yz, 3zz-1, xz, xx-yy.
fn sh_light(n: vec3f, linear: f32, quadratic: f32) -> vec3f {
  let a = frame.sh[1].rgb * n.y + frame.sh[2].rgb * n.z + frame.sh[3].rgb * n.x;
  let b = frame.sh[4].rgb * (n.x * n.y) + frame.sh[5].rgb * (n.y * n.z) + frame.sh[6].rgb * (3.0 * n.z * n.z - 1.0)
    + frame.sh[7].rgb * (n.x * n.z) + frame.sh[8].rgb * (n.x * n.x - n.y * n.y);
  return max(frame.sh[0].rgb + a * linear + b * quadratic, vec3f(0.0));
}
// Light arriving around the normal, for diffuse.
fn ambient(n: vec3f) -> vec3f {
  return sh_light(n, 1.0, 1.0);
}
// Light arriving around a reflection vector, for specular: undoes part of the cosine blur. Multiply by env_brdf().
fn ambient_specular(r: vec3f, roughness: f32) -> vec3f {
  return sh_light(r, mix(1.5, 1.0, roughness), mix(3.0, 1.0, roughness));
}

// Specular reflection of a light from l: GGX with the height-correlated visibility approximation and Schlick Fresnel.
fn ggx(n: vec3f, v: vec3f, l: vec3f, roughness: f32, f0: vec3f) -> vec3f {
  let h = normalize(v + l);
  let nl = saturate(dot(n, l));
  let nv = max(dot(n, v), 0.02);
  let nh = saturate(dot(n, h));
  let a = roughness * roughness;
  let d = a / (nh * nh * (a * a - 1.0) + 1.0);
  let vis = 0.5 / mix(2.0 * nl * nv, nl + nv, a);
  let f = f0 + (1.0 - f0) * pow(1.0 - saturate(dot(v, h)), 5.0);
  return f * (d * d * vis * nl);
}

// Share of uniform surrounding light reflected toward the viewer (Karis, "Physically Based Shading on Mobile").
fn env_brdf(nv: f32, roughness: f32, f0: vec3f) -> vec3f {
  let r = vec4f(1.0, 0.0425, 1.04, -0.04) - roughness * vec4f(1.0, 0.0275, 0.572, -0.022);
  let k = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y;
  return f0 * (k * -1.04 + r.z) + (k * 1.04 + r.w);
}

// Scene radiance that post.wgsl turns back into this (linear) photo color at exposure 1.
fn photo_to_scene(c: vec3f) -> vec3f {
  return select(c, 0.35 - 0.65 * log(max(1.0 - c, vec3f(0.002)) / 0.65), c > vec3f(0.35));
}

// Where background_tex shows the unit direction d, pointing away from the camera or the reflecting point.
// Straight behind him (-z) is u = 0.5, +x is right, the sky is up. Texels are densest around the horizon and behind him,
// where the camera looks.
fn background_uv(d: vec3f) -> vec2f {
  let side = d.x / max(length(d.xz), 1e-5);
  return vec2f(0.5 + (atan2(d.x, -d.z) + 0.5 * side) * 0.15915494, 0.5 - 0.625 * d.y / (abs(d.y) + 0.25));
}

// Shared by the studio background pass and the unfiltered backdrop in
// the DOF composite. Both evaluate the same flash shadow at this pixel.
// The studio sweep meets the soles at y = -1675.3 mm. The footprints are
// in world space, so contact stays put while the camera orbits or pans.
fn studio_floor(wall: vec3f, ray: vec3f, vignette: f32) -> vec3f {
  let eye = frame.camera.xyz;
  if (ray.y >= -.0001 || eye.y < -1675.3) { return wall; }
  let hit = eye.xz + ray.xz*((-1675.3-eye.y)/ray.y);
  let forward = dot(hit,normalize(eye.xz));
  let sweep = smoothstep(-820.,-300.,forward);
  if (sweep == 0.) { return wall; }
  let p = vec2f(abs(hit.x+4.811),hit.y+8.824);
  // Heel and forefoot use the fitted sole outlines, including toe-out.
  let axis = vec2f(36.,198.);
  let foot = p-vec2f(132.,-134.);
  let u = saturate(dot(foot,axis)/dot(axis,axis));
  let radius = mix(44.,58.,u);
  let d = length(foot-u*axis)-radius;
  let contact = 1.-smoothstep(-15.,34.,d);
  let soft = exp(-max(0.,d)*.015);
  // The key casts the lower leg and trainer away from the lamp.
  let lamp = frame.sun_dir.xyz*frame.sun_dir.w;
  let ankle = vec2f(select(-138.,128.,hit.x > -4.811),-119.);
  let delta = hit-ankle;
  let projection = (ankle-lamp.xz)/(lamp.y+1675.3);
  let h = clamp(dot(delta,projection)/dot(projection,projection),0.,530.);
  let spread = 38.+h*.26;
  let shade = (1.-smoothstep(0.,530.,h))*
    (1.-smoothstep(49.-spread,49.+spread,length(delta-h*projection)));
  let grey = vec3f(.331,.35,.373)*(1.-.14*vignette);
  let floor = grey*(1.-.67*contact)*(1.-.32*soft)*(1.-.44*shade);
  return mix(wall,floor,sweep*smoothstep(1650.,2500.,length(eye)));
}

fn studio_wall(pixel: vec2f, direction: vec3f) -> vec3f {
  let ray = normalize(direction);
  let vignette = dot(pixel * frame.viewport.zw - .5, pixel * frame.viewport.zw - .5);
  var wall = vec3f(.426, .458, .497) * (1.0 - .14 * vignette);
  if (ray.z < -.1 && frame.camera.z > -439.) {
    let pos = frame.camera.xyz + ray * ((-439. - frame.camera.z) / ray.z);
    let uv = (frame.sun_view_proj * vec4f(pos, 1.)).xy * vec2f(.5, -.5) + .5;
    let edge = max(abs(uv.x - .5), abs(uv.y - .5));
    var shadow = 0.;
    if (edge < .53) {
      // Soft-edged rectangular flash. A value of 1 in the cleared map means air.
      let rotation = 6.283 * fract(52.982 * fract(dot(pixel,vec2f(.06711056,.00583715))));
      for (var k = 0u; k < 24u; k++) {
        let a = 2.399963 * f32(k) + rotation;
        let sample_uv = uv + vec2f(cos(a),sin(a)) * sqrt(f32(k) + .5) * vec2f(.008,.0055);
        shadow += 1. - textureSampleCompareLevel(shadow_map, shadow_samp, sample_uv, .99999);
      }
    }
    // Indirect light bounced from the floor softens the wall shadow at the cove.
    let bounce = (1.-smoothstep(-1630.,-960.,pos.y))*smoothstep(1850.,3900.,length(frame.camera.xyz));
    wall *= 1. - shadow * (.85/24.) * smoothstep(.53,.45,edge) * (1.-.86*bounce) * vec3f(.96,1.,1.07);
  }
  if (frame.sh[7].w == 0. && dot(frame.camera.xyz,frame.camera.xyz) > 1650.*1650.) {
    return studio_floor(wall,ray,vignette);
  }
  // The lens widens onto the darker studio after the extreme close-up.
  if (frame.sh[7].w < 0.) {
    let room = mix(vec3f(.012,.017,.016),vec3f(.078,.102,.097),smoothstep(-.27,.14,ray.y));
    wall = mix(wall,room,smoothstep(9.3,10.95,frame.camera.w));
  }
  if (frame.sh[7].w < -1.5) {
    wall = mix(vec3f(.012,.008,.006), vec3f(.079,.050,.034), smoothstep(-.4,.4,ray.y));
  }
  return wall;
}
