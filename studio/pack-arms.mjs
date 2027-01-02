// Bake against the actual portrait solve, including the transitions inside
// the idle loop. Only the small angle tracks are needed at render time.
import {readFile,writeFile} from 'node:fs/promises';
import {idleSampler} from './idle.js';
import {sample as roomPose,duration,fps as idleRate} from './warning.js';
import {sample as coldPose,duration as coldDuration,fps as shotFps,edits as cuts} from './cold.js';
import {channels,joints,link,point,precision} from './arms.js';

const {instance} = await WebAssembly.instantiate(await readFile(process.argv[2]));
const {memory,avatar_init,avatar_buffer,avatar_buffer_len,avatar_update} = instance.exports;
avatar_init();
const floats = i=>new Float32Array(memory.buffer,avatar_buffer(i),avatar_buffer_len(i)/4);
const input = floats(6), guide = floats(7), track = floats(10), bones = floats(11);
const idleBytes = await readFile(new URL('./expressions.bin',import.meta.url));
const idle = idleSampler(idleBytes.buffer.slice(idleBytes.byteOffset,idleBytes.byteOffset+idleBytes.length));
const {count} = JSON.parse(idleBytes.subarray(4,idleBytes.readUInt32LE(0))).clips[0];
const clamp = (x,lo,hi)=>Math.max(lo,Math.min(hi,x));
const smooth = x=>{ const a=clamp(x,0,1); return a*a*(3-2*a); };
const pos = x=>.5*(x+Math.sqrt(x*x+64));

// Small-angle damped pendulum, driven by its parent's acceleration in mm/s².
// The absolute rest angle follows gravity even during a pronounced torso lean.
// Smooth the measured accelerations before integration, keeping their timing.
function pendulum(anchor,axis,target,loop,armLength,omega,damping,sign,limit,fps) {
  const n = anchor.length;
  const at = i=>loop ? (i+n)%n : clamp(i,0,n-1);
  const x = anchor.map((_,i)=>[1,4,6,4,1].reduce((s,w,k)=>s+w*anchor[at(i+k-2)][axis]/16,0));
  const accel = x.map((p,i)=>(x[at(i-1)]-2*p+x[at(i+1)])*fps*fps);
  const result = [];
  let angle = target[0], velocity = 0;
  // Run a lead-in lap to settle both ends of a periodic recording.
  for (let k=loop ? -n : 0; k<n; k++) {
    const i = at(k);
    const drive = sign*accel[i]/armLength;
    const goal = target[i]+limit*Math.tanh(drive/(limit*omega*omega));
    for (let j=0; j<6; j++) {
      const dt = 1/(fps*6);
      velocity += dt*(omega*omega*(goal-angle)-2*damping*omega*velocity);
      angle += dt*velocity;
    }
    if (k>=0) result.push(angle);
  }
  return result;
}

// Upper arm, forearm, then hand. The effective lever includes the mass of
// the lower links. Angles are in radians and the angular rate is in rad/s.
const links = [
  {length:435, rate:5.65, loss:.59, pitch:.055, roll:.099, follow:[.11,.78,.025], free:[.055,.102], limit:[.19,.15]},
  {length:240, rate:8.25, loss:.68, pitch:.058, roll:.010, follow:[.07,.60,.015], free:[.060,.109], limit:[.15,.12]},
  {length:110, rate:12.0, loss:.72, pitch:.099, roll:.005, follow:[.035,.42,.01], free:[.020,.045], limit:[.13,.10]},
];

function bake(n,loop,prepare,tracked=false) {
  const fps=tracked ? shotFps : idleRate;
  input[9]=3;
  const frames = Array.from({length:n},(_,i)=>{
    prepare(i);
    avatar_update(1/fps);
    const m = new Float32Array(9*16);
    m.set(bones);
    return m;
  });
  const result = new Int16Array(n*channels);
  for (const side of [0,1]) {
    const sign = side===0 ? 1 : -1;
    const root = frames.map(m=>point(m,1+side,joints[side][0]));
    const yaw = frames.map(m=>Math.atan2(m[8],m[10]));
    const roll = frames.map(m=>Math.asin(clamp(m[17+16*side],-1,1)));
    const pitch = frames.map(m=>Math.atan2(m[22+16*side],m[21+16*side]));
    // Once the hands clear the thighs the arms can hang closer together.
    const free = root.map(p=>smooth((p[2]+109)/164));
    let pivot = root;
    for (const [level,boneInfo] of links.entries()) {
      if (tracked && level===0) {
        pivot=frames.map(m=>{
          m.set(m.subarray(16+side*16,32+side*16),48+side*16);
          return point(m,1+side,joints[side][1]);
        });
        continue;
      }
      // The elbow remains slightly flexed, the hand relaxes below the wrist.
      // Keep a small amount of the filmed shoulder intent on the upper arm.
      const {length,rate,loss,follow,limit} = boneInfo;
      const px = pitch.map((a,i)=>boneInfo.pitch+a*follow[0]+free[i]*boneInfo.free[0]);
      const pz = roll.map((a,i)=>a*follow[2]+sign*(boneInfo.roll-free[i]*boneInfo.free[1]));
      const rx = pendulum(pivot,2,px,loop,length,rate,loss,1,limit[0],fps);
      const rz = pendulum(pivot,0,pz,loop,length,rate,loss,-1,limit[1],fps);
      const ry = pendulum(pivot,0,yaw.map(a=>a*follow[1]),loop,length,rate,loss,0,.1,fps);
      const next = [];
      for (let i=0; i<n; i++) {
        const m = frames[i], bone = 3+level*2+side;
        const place = () => link(m,side,level,rx[i],ry[i],rz[i]);
        place();
        if (level<2) {
          const end = joints[side][level+1];
          const target = point(m,bone,end);
          // Keep clearance as the arm passes the ribs and the hip. The
          // constraint relaxes in front, where the hand can swing freely.
          const radius = level===0 ? 193-19*smooth((target[2]+65)/112) :
            235-59*smooth((target[2]+59)/140);
          const overlap = radius-sign*(target[0]+4.811);
          rz[i] += sign*pos(overlap)/Math.max(150,pivot[i][1]-target[1]);
          place();
          next.push(point(m,bone,end));
        }
        const offset = i*channels+3*(level*2+side);
        for (const [k,v] of [rx[i],ry[i],rz[i]].entries()) {
          if (!Number.isFinite(v) || Math.abs(v)>=2) throw Error('Invalid arm solve at '+i);
          result[offset+k] = Math.round(v*precision);
        }
      }
      pivot = next;
    }
  }
  return Buffer.from(result.buffer);
}

const welcomeFrames = 240, roomFrames = Math.round(duration*idleRate);
const coldFrames = Math.round(coldDuration*shotFps);
const edits=[0,...cuts,coldFrames];
const clips = [
  bake(count,true,i=>idle(i/idleRate,guide,input,false)),
  bake(welcomeFrames,false,i=>{input[12]=1; input[13]=i;}),
  bake(roomFrames,false,i=>roomPose(i/idleRate,input,track,guide)),
  ...edits.slice(1).map((end,j)=>bake(end-edits[j],false,i=>coldPose((edits[j]+i)/shotFps,input,track,guide),true)),
];
const header = new Uint32Array([0x324d5241,idleRate,count,welcomeFrames,roomFrames,coldFrames]);
await writeFile(process.argv[3],Buffer.concat([Buffer.from(header.buffer),...clips]));
