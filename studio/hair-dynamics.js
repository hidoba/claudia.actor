// Hanging guide solver from Claudia-Studio-Portrait/sdk/hair-dynamics.js.
// Two masses on the captured groom. Coordinates in the integrator are world metres,
// with +Z up. Camera matrices never enter the simulation.
export function createHangingHair(hair, pose, rotations) {
  const count = hair.rootFace.length;
  const positions = new Float64Array(6 * count), velocities = new Float64Array(6 * count);
  // Root position, two rest segment vectors, and rotated rest up, per guide.
  const previous = new Float64Array(12 * count), current = new Float64Array(12);
  const rootSlots = Int32Array.from(hair.rootFace, face => 12 * pose.slots.get(face));
  const lengths = new Float64Array(2 * count), stiffness = new Float64Array(2 * count);
  const damping = new Float64Array(2 * count);
  for (let g = 0; g < count; g++) {
    const o = g*6, j = g*3;
    for (let s = 0; s < 2; s++) {
      const t = o + 3*s;
      lengths[2*g+s] = Math.hypot(hair.restJoint[j]-hair.rootTip[t],
        hair.restJoint[j+1]-hair.rootTip[t+1], hair.restJoint[j+2]-hair.rootTip[t+2]);
    }
    const length = lengths[2*g] + lengths[2*g+1];
    const rate = hair.frequencyHz * Math.sqrt(0.24 / Math.max(0.035, length));
    for (let s = 0; s < 2; s++) {
      const omega = 2*Math.PI * Math.min(5, rate * (s === 0 ? 1.65 : 0.93));
      stiffness[2*g+s] = omega*omega;
      damping[2*g+s] = 2*omega*(s === 0 ? 0.78 : 0.64);
    }
  }
  const local = new Float64Array(12), driver = new Float64Array(12);
  const rigidEnd = new Float64Array(3), parent = new Float64Array(3), node = new Float64Array(3);
  const displacement = new Float64Array(3);
  return function step(model, dt, enabled, texture) {
    const reset = !enabled || !Number.isFinite(dt) || dt < 0 || dt > 0.25;
    const steps = reset ? 1 : Math.max(1, Math.ceil(dt*120));
    const h = reset ? 0 : dt/steps;
    let maxLag = 0;
    for (let g = 0; g < count; g++) {
      const o = 6*g, j = 3*g, history = 12*g, q = 16*g;
      const m = pose.matrix, rest = hair.rootTip, joint = hair.restJoint;
      for (let k = 0; k < 3; k++) {
        const a = rootSlots[g]+4*k, b = rotations[g]+4*k;
        local[k] = m[a]*rest[o]+m[a+1]*rest[o+1]+m[a+2]*rest[o+2]+m[a+3];
        local[3+k] = m[b]*(joint[j]-rest[o])+m[b+1]*(joint[j+1]-rest[o+1])+m[b+2]*(joint[j+2]-rest[o+2]);
        local[6+k] = m[b]*(rest[o+3]-joint[j])+m[b+1]*(rest[o+4]-joint[j+1])+m[b+2]*(rest[o+5]-joint[j+2]);
        local[9+k] = m[b+2];
      }
      for (let b = 0; b < 12; b += 3) {
        for (let k = 0; k < 3; k++) {
          current[b+k] = model[k]*local[b]+model[4+k]*local[b+1]+model[8+k]*local[b+2]
            + (b === 0 ? model[12+k] : 0);
        }
      }
      for (let n = 1; n <= steps; n++) {
        const u = n/steps;
        for (let k = 0; k < 12; k++)
          driver[k] = n === steps ? current[k] : previous[history+k]+u*(current[k]-previous[history+k]);
        for (let k = 0; k < 3; k++) parent[k] = rigidEnd[k] = driver[k];
        for (let s = 0; s < 2; s++) {
          const b = 3+3*s, v = o+3*s, idx = 2*g+s, len = lengths[idx];
          // The groom already hangs under gravity in its captured pose. Rotate its
          // material support with the scalp, but keep gravitational loading world-down.
          const compliance = enabled ? len*(s === 0 ? 0.20 : 0.44) : 0;
          const spring = stiffness[idx], drag = damping[idx];
          for (let k = 0; k < 3; k++) {
            const goal = driver[b+k]+compliance*(driver[9+k]-(k === 2 ? 1 : 0));
            if (reset) node[k] = goal;
            else {
              const x = positions[v+k];
              node[k] = x-parent[k]+h*(velocities[v+k]+h*spring*(parent[k]+goal-x))/(1+h*drag);
            }
          }
          // Fixed link length. The bend limit keeps the strand in its captured
          // neighbourhood; cap the *state*, so saturation can't store a later snap.
          const norm = Math.hypot(node[0],node[1],node[2]);
          const scale = norm > 1e-9 ? len/norm : 0;
          for (let k = 0; k < 3; k++)
            node[k] = (scale ? node[k]*scale : driver[b+k])-driver[b+k];
          const swing = Math.hypot(node[0],node[1],node[2]);
          const limit = Math.min(len*(s === 0 ? 0.32 : 0.48),
            hair.maxLagM*len/Math.max(1e-9,lengths[2*g]+lengths[2*g+1]));
          const mix = Math.min(1,limit/Math.max(1e-10,swing));
          for (let k = 0; k < 3; k++) node[k] = driver[b+k]+node[k]*mix;
          const normalize = len/Math.max(1e-10,Math.hypot(node[0],node[1],node[2]));
          for (let k = 0; k < 3; k++) {
            rigidEnd[k] += driver[b+k];
            parent[k] += node[k]*normalize;
            if (reset) velocities[v+k] = 0;
            else if (h > 0) velocities[v+k] = (parent[k]-positions[v+k])/h;
            positions[v+k] = parent[k];
            displacement[k] = parent[k]-rigidEnd[k];
          }
          if (n === steps) {
            maxLag = Math.max(maxLag, Math.hypot(displacement[0],displacement[1],displacement[2]));
            for (let k = 0; k < 3; k++) {
              texture[q+4*s+k] = enabled ? model[4*k]*displacement[0]+model[4*k+1]*displacement[1]+model[4*k+2]*displacement[2] : 0;
              texture[q+8+4*s+k] = 0.5*local[b+k]/Math.max(0.000025,len*len);
            }
          }
        }
      }
      previous.set(current,history);
    }
    return enabled ? maxLag : 0;
  };
}


// Map the densely sampled WebGPU bob to hanging guides. Group by azimuth,
// cut height and root height so neighbouring strands bend together.
export function bobDynamics(blob, shortPoints = 39, longPoints = 150) {
  const [,short,long,clip] = new Uint32Array(blob,0,4);
  const xyz = new Int16Array(blob,16);
  const count = 16*6*2;
  const slots = new Uint32Array(1+short+long);
  const members = new Uint32Array(count);
  const rootTip = new Float64Array(6*count), restJoint = new Float64Array(3*count);
  // mm (+Y up) to the portrait solver's metres (+Z up).
  function add(dst, j, p) {
    dst[j] += xyz[p]/128000;
    dst[j+1] -= xyz[p+2]/128000;
    dst[j+2] += xyz[p+1]/128000;
  }
  for(let i=1, p=6*clip;i<=short+long;i++){
    const n=i<=short?shortPoints:longPoints, tip=p+6*(n-1);
    const sector = Math.floor(8 + 8/Math.PI*Math.atan2(xyz[tip],xyz[tip+2]+96*128))%16;
    const row = Math.min(5,Math.max(0,Math.floor((xyz[tip+1]/128+174)/34)));
    const g = sector + row*16 + (xyz[p+1]<72*128 ? 96 : 0);
    slots[i]=g;
    members[g]++;
    add(rootTip,g*6,p);
    add(restJoint,g*3,p+6*Math.floor(n/2));
    add(rootTip,g*6+3,tip);
    p+=6*n;
  }
  for(let i=0;i<count;i++){
    if (!members[i]) continue;
    for(let k=0;k<6;k++) rootTip[6*i+k]/=members[i];
    for(let k=0;k<3;k++) restJoint[3*i+k]/=members[i];
  }
  const hair = {rootTip,restJoint,rootFace:new Uint32Array(count),frequencyHz:3.35,maxLagM:.031};
  const identity = {matrix:[1,0,0,0,0,1,0,0,0,0,1,0], slots:new Map([[0,0]])};
  const simulate = createHangingHair(hair,identity,new Uint32Array(count));
  const values = new Float32Array(count*16);
  const transform = new Float64Array(16);
  let ready=false;
  function advance(p) {
    const m=transform;
    for (let k=0;k<4;k++){
      const j=[0,8,4,12][k], s=[1,-1,1,.001][k];
      m[4*k]=p[j]*s; m[4*k+1]=-p[j+2]*s; m[4*k+2]=p[j+1]*s;
    }
    const lag=simulate(m,ready ? p[16] : -1,true,values);
    ready=true;
    return lag;
  }
  return {advance,values,slots};
}
