import {edits, fps as shotRate} from './cold.js';

// Fitted GNM Body 4 joint centres in the same eye-centred millimetres as
// the portrait. The first pivot is on the humerus at the end of the collar.
export const joints = [
  [[163,-311,-120.3],[204.45,-515.83,-108.68],[221.91,-759.96,-27.47]],
  [[-165,-311,-120.3],[-206.45,-515.82,-108.68],[-223.91,-759.96,-27.47]],
];
export const channels = 18; // pitch, yaw and roll per link, two chains
export const precision = 16384;

export function point(m,k,[x,y,z]) {
  const b = k*16;
  return [0,1,2].map(j=>m[b+j]*x+m[b+4+j]*y+m[b+8+j]*z+m[b+12+j]);
}

// Absolute rotations in world space. Attach each link to the parent's
// transformed pivot, so interpolation and crossfades never change length.
export function link(out,side,level,pitch,yaw,roll) {
  const [x,y,z] = joints[side][level];
  const base = (3+2*level+side)*16, prev = base-32;
  const cx = Math.cos(pitch), sx = Math.sin(pitch);
  const cy = Math.cos(yaw), sy = Math.sin(yaw);
  const cz = Math.cos(roll), sz = Math.sin(roll);
  out[base] = cy*cz; out[base+1] = sz; out[base+2] = -sy*cz;
  out[base+4] = -cy*sz*cx+sy*sx; out[base+5] = cz*cx; out[base+6] = sy*sz*cx+cy*sx;
  out[base+8] = cy*sz*sx+sy*cx; out[base+9] = -cz*sx; out[base+10] = cy*cx-sy*sz*sx;
  for (let j=0; j<3; j++) {
    const a = prev+j, b = base+j;
    out[b+12] = out[a+12] + (out[a]-out[b])*x + (out[a+4]-out[b+4])*y + (out[a+8]-out[b+8])*z;
  }
  out[base+15] = 1;
}

// Sampling uses the actual animation clocks. There is no state to reset
// after a pause, a seek, a slow frame or an orbit back into the wide shot.
export function createArms(bytes) {
  const [magic,fps,idleCount,welcomeCount,roomCount,coldCount] = new Uint32Array(bytes,0,6);
  const keys = new Int16Array(bytes,24);
  if (magic!==0x324d5241 || fps!==24 || !idleCount || !welcomeCount || !roomCount || !coldCount ||
      keys.length!==(idleCount+welcomeCount+roomCount+coldCount)*channels) throw Error('Invalid arm tracks');
  const out = new Float32Array(9*16);
  const angles = new Float32Array(channels);
  const cuts=[...edits,coldCount];
  function sample(start,n,t,loop,weight) {
    const f = loop ? t%n : Math.min(n-1,Math.max(0,t));
    const i = Math.floor(f), u = f-i;
    const a = (start+(i===0 ? (loop ? n-1 : 0) : i-1))*channels;
    const b = (start+i)*channels;
    const c = (start+(loop ? (i+1)%n : Math.min(n-1,i+1)))*channels;
    const d = (start+(loop ? (i+2)%n : Math.min(n-1,i+2)))*channels;
    for (let j=0; j<channels; j++) {
      const first = keys[b+j], next = keys[c+j];
      const v = (next-first)*u*u*(3-2*u)+first +
        .5*u*(1-u)*((next-keys[a+j])*(1-u)-(keys[d+j]-first)*u);
      angles[j] = weight===1 ? v/precision : angles[j]+(v/precision-angles[j])*weight;
    }
  }
  return (rig,idleTime,playhead,amount,shotTime,cold=false) => {
    if (cold) {
      const t=Math.max(0,Math.min(coldCount-1,shotTime*shotRate));
      let start=0;
      for(const end of cuts){
        if(t < end-.5 || end===coldCount){
          sample(idleCount+welcomeCount+roomCount+start,end-start,t-start,false,1);
          break;
        }
        start=end;
      }
    } else if (shotTime!=null) {
      sample(idleCount+welcomeCount,roomCount,shotTime*fps,false,1);
    } else {
      if (amount<1) sample(0,idleCount,idleTime*fps,true,1);
      if (amount>0) sample(idleCount,welcomeCount,playhead,false,amount);
    }
    out.set(rig);
    // The upper-arm rotation is measured directly in Cold Light.
    // Carry it across the upper mesh seam without a second rotation
    // halfway along the humerus. Elbows and wrists retain their own pivots.
    if (cold) out.set(rig.subarray(16,48),48);
    for (let i=cold ? 2 : 0; i<6; i++) link(out,i%2,i>>1,angles[3*i],angles[3*i+1],angles[3*i+2]);
    return out;
  };
}
