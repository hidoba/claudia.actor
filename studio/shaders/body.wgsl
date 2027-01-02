// Standing pose in the portrait's eye-centred millimetres. The upper seam
// reuses the portrait's vertices, including its animated shoulder correctives.
struct Pose {
  chest: mat4x4f,
  shoulder: array<mat4x4f,2>,
  upper: array<mat4x4f,2>,
  forearm: array<mat4x4f,2>,
  hand: array<mat4x4f,2>,
}
override BASE: u32;
@group(0) @binding(0) var<storage,read> rest: array<vec4u>;
@group(0) @binding(1) var<storage,read_write> vertices: array<f32>;
@group(0) @binding(2) var<uniform> pose: Pose;

@compute @workgroup_size(128)
fn standing(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (i >= arrayLength(&rest)) { return; }
  let s = rest[i];
  let p = vec3f(vec3i(vec3u(s.x<<16u,s.x,s.y<<16u)) >> vec3u(16))/16.;
  let n = unpack4x8snorm((s.y>>16u) | (s.z<<16u)).xyz;
  let arm = f32((s.z>>8u)&255u)/255.;
  // No foot motion was recorded. Transfer the chest rotation through
  // the waist to the stationary pelvis, legs and shoes.
  let weight = smoothstep(-690.,-415.,p.y);
  let anchored = p + vec3f(-3.811,-22.36,-8.824);
  var pos = mix(anchored, (pose.chest*vec4f(p,1.)).xyz, weight);
  var nor = mix(n, (pose.chest*vec4f(n,0.)).xyz, weight);
  if (arm > 0.) {
    let side = select(1u,0u,p.x>0.);
    let blend = smoothstep(321.,415.,-p.y);
    let jointWeight = s.w>>24u;
    var joint = pose.shoulder[side]*(1.-blend) + pose.upper[side]*blend;
    if (jointWeight > 128u) {
      let wrist = f32(jointWeight-128u)/127.;
      joint = pose.forearm[side]*(1.-wrist) + pose.hand[side]*wrist;
    } else if (jointWeight != 0u) {
      let elbow = f32(jointWeight)/128.;
      joint = joint*(1.-elbow) + pose.forearm[side]*elbow;
    }
    pos = mix(pos,(joint*vec4f(p,1.)).xyz,arm);
    nor = mix(nor,(joint*vec4f(n,0.)).xyz,arm);
  }
  nor *= inverseSqrt(max(.0001,dot(nor,nor)));
  let j = (BASE+i)*6u;
  vertices[j] = pos.x;
  vertices[j+1u] = pos.y;
  vertices[j+2u] = pos.z;
  vertices[j+3u] = nor.x;
  vertices[j+4u] = nor.y;
  vertices[j+5u] = nor.z;
}
