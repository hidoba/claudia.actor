// Cotton and edge binding share the shirt draw. Coordinates are in rest mm.
struct Cloth {
  @builtin(position) clip: vec4f,
  @location(0) pos: vec3f,
  @location(1) normal: vec3f,
  @location(2) weave: vec3f,
  @location(3) desk: vec3f,
  @location(4) kind: f32,
}

@vertex fn vs(@builtin(vertex_index) vertex:u32, @location(0) p: vec3f, @location(1) n: vec3f, @location(2) uv: vec2f, @location(3) aux: vec2f) -> Cloth {
  return Cloth(frame.view_proj * vec4f(p,1.), p, n, vec3f(uv,aux.y), desk_exposure(vertex).rgb,aux.x);
}

fn cotton(in: Cloth) -> SceneOut {
  let n = normalize(in.normal);
  let v = normalize(frame.camera.xyz - in.pos);
  let ng = select(-n,n,dot(n,v) > 0.);
  let edge = in.weave.z;
  let thread = (in.weave.x + .28*sin(.08*in.weave.y)) * 2.65;
  let relief = sin(thread) * (1.-smoothstep(1.6,3.8,fwidth(thread))) * (1.-.85*edge);
  let strap = smoothstep(56.,68.,abs(in.weave.x));
  let rib = mix(cos(3.62*in.weave.x), sin(2.95*in.weave.y+.41*abs(in.weave.x)), strap);
  // Fade the ribbing as it falls below a pixel in the wide shot.
  let weaveFade = 1.-smoothstep(1700.,3000.,length(frame.camera.xyz));
  let hem = 1.+mix(.026,.11,strap)*edge*rib*weaveFade;
  let dye = select(mix(vec3f(.616,.747,.912),vec3f(.75,.81,.875),edge),
                   mix(vec3f(.76,.43,.36),vec3f(.018,.012,.014),edge),frame.sh[7].w == -2.);
  let color = hem * dye * (1.+.095*relief);
  let lamp = key_at(in.pos);
  let key = lamp.gain * sun_shadow(in.pos,ng) * saturate(.28+.72*dot(ng,lamp.direction));
  var light = ambient(ng) + key * frame.sun_color.rgb;
  if (cold_light()) {
    let shadow=sun_shadow(in.pos,ng);
    let tilt=saturate(dot(ng,lamp.direction));
    let shine=pow(saturate(dot(ng,normalize(v+lamp.direction))),9.);
    let rim=pow(1.-saturate(dot(ng,v)),2.);
    let weave=hem*(1.+.21*relief);
    let black=vec3f(.002,.0016,.0032)+vec3f(.004,.006,.010)*tilt;
    let exposure=lamp.gain*frame.sun_color.rgb;
    let sky=vec3f(.078,.106,.152)*exposure*(.53*shine+.72*rim+.8*tilt*tilt);
    let window=cold_window(in.pos);
    let skylight=saturate(dot(ng,window.direction));
    let back=window_rgb*window.gain*skylight*skylight*(.036+.064*rim);
    return SceneOut(vec4f(weave*(black+sky*shadow*tilt+back),1.),vec4f(0.));
  } else if (desk_light()) {
    let lean = smoothstep(-8.,74.,frame.eye[0].z);
    let window = 1.-smoothstep(-105.,90.,in.pos.x);
    let visible = desk_shadow(in.pos,ng);
    let bulb = lamp.gain*saturate(.17+.83*dot(ng,lamp.direction));
    light = (ambient(ng)*.86 + visible*bulb*frame.sun_color.rgb) *
      vec3f(.5,.4,.32)*(.76+.354*window+.137*lean)*in.desk;
  }
  let shoulder = smoothstep(-240.,-139.,in.pos.y);
  let indirect = vec3f(.994,.893,.807) * (1.-.59*shoulder);
  return SceneOut(vec4f(color*light*select(vec3f(1.),indirect,frame.sh[7].w > .5),1.),vec4f(0.));
}
@fragment fn fs_shirt(in: Cloth) -> SceneOut { return cotton(in); }
// The standing study's black knit shorts, ribbed socks and warm white shoes.
@fragment fn fs_leather(in: Cloth) -> SceneOut {
  let view = normalize(frame.camera.xyz-in.pos);
  let normal = normalize(in.normal);
  let n = select(-normal,normal,dot(normal,view)>0.);
  let k = in.kind;
  let height = in.weave.z;
  let phase = in.weave.x*21.2+.22*sin(height*1.6);
  let rib = sin(phase)*(1.-smoothstep(1.7,4.9,fwidth(phase)));
  let grazing = pow(1.-saturate(dot(view,n)),3.);
  var color = vec3f(.73,.725,.767)*(1.+.045*rib);
  if (k < 4.5) {
    let hem = sin(3.21*height+.6*in.weave.x)*exp(-abs(height-81.)*.38);
    color = select(vec3f(.0048,.0047,.0053),vec3f(.0031,.0032,.0042),k>3.5);
    color *= 1.+.19*hem+.75*grazing;
  } else if (k > 5.5) {
    color = select(vec3f(.54,.51,.47),vec3f(.66,.62,.578),k>6.5);
    if (k > 7.5) { color = vec3f(.718,.696,.646); }
    color *= .78+.22*smoothstep(-3.,2.2,height);
  }
  let lamp = key_at(in.pos);
  let key = lamp.gain*sun_shadow(in.pos,n)*saturate(.20+.80*dot(n,lamp.direction));
  return SceneOut(vec4f(color*(ambient(n)+key*frame.sun_color.rgb),1.),vec4f(0.));
}
@fragment fn fs_metal(in: Cloth) -> SceneOut { return cotton(in); }
