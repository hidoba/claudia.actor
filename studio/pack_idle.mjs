// Retarget the gaussian.skin demo recording offline. Use the SDK's own
// verified loader, interpolation, blink timing and three independent loops.
import { readFile,writeFile } from 'node:fs/promises';
import { resolve,basename } from 'node:path';
import { pathToFileURL } from 'node:url';
import { readFileSync } from 'node:fs';
const sdk = resolve(process.argv[2]);
const source = pathToFileURL(sdk+'/src/motion/');
const {loadIdleRecording} = await import(new URL('recording.js',source));
const {loopSeconds, sampleHz} = await import(new URL('gaze-plane.js',source));
const {Euler,Vector3,Quaternion} = await import(new URL('../../node_modules/three/build/three.module.js',source));
const spec = JSON.parse(await readFile(new URL('recording.json',source)));
globalThis.fetch = async url => new Response(await readFile(resolve(sdk,'releases',process.argv[3] || 'v1.7.0','motion',basename(url.pathname))));
const rec = await loadIdleRecording();
const rig = JSON.parse(readFileSync(0,"utf8"));
const channels = (await readFile('core/types.zig','utf8')).split('pub const Channel = enum {')[1].split('}')[0].split(',').map(s=>s.trim()).filter(Boolean);
const names = rec.names.map(k=>k.replace('CTRL_expressions_',''));
const clips=[], data=[];
function add(count,duration,offset,width,fn) {
  clips.push({count,duration,offset,width,index:data.length});
  for(let i=0;i<count;i++) {
    const row=fn(i*duration/count);
    if(row.length!==width||!row.every(Number.isFinite))throw Error('Invalid idle sample');
    data.push(...row);
  }
}
// Head rotation uses the SDK's axis-angle order. Convert to Super Real's
// ZXY convention here so the browser needs no SDK or Three.js runtime.
const duration = rec.sway.duration;
add(Math.round(duration*30),duration,2,3,t=>{
  const [roll,pitch,yaw]=rec.sway.getJitter(t);
  const a=new Vector3(pitch,yaw,roll),theta=a.length();
  const q=new Quaternion().setFromAxisAngle(a.normalize(),theta);
  const e=new Euler().setFromQuaternion(q,'ZXY');
  return [e.y,e.x,e.z];
});
add(Math.round(rec.blink.duration*60),rec.blink.duration,13,2,t=>{
  const b=rec.blink.sample(t);
  return [b.blinkRight,b.blinkLeft];
});
add(Math.ceil(loopSeconds*sampleHz),loopSeconds,11,2,t=>{
  const {point:[x,y,z],micro}=rec.track.at(t);
  return [Math.atan2(x,z)+micro[0],Math.atan2(y,Math.hypot(x,z))+micro[1]];
});
const count = spec.assets.listening.rawBytes / (2*names.length);
add(count,count/spec.fps,15,channels.length,t=>{
  const v=rec.sample(t+count/spec.fps);
  return channels.map(c=>{
    if(c.startsWith('eyes_look') || !rig[c])return 0;
    const entries=Object.entries(rig[c]).filter(([k])=>names.includes(k));
    const numerator = entries.reduce((s,[k,w])=>s+v[names.indexOf(k)]*w,0);
    const denominator = entries.reduce((s,[,w])=>s+w*w,0);
    return Math.min(1,numerator/(denominator||1));
  });
});
// The source often looks to one side for several seconds. Keep the individual
// fixations and microsaccades, removing the local bias with a symmetric window.
// Do this once, including the loop boundary, so it costs nothing per frame.
function centreScan(samples, { index, count, duration }) {
  const radius = Math.round(1.75 * count / duration);
  const raw = samples.slice(index, index + 2*count);
  for (let k=0; k<2; k++) {
    const at = i => raw[2*((i+count)%count)+k];
    let sum = 0;
    for (let i=-radius; i<=radius; i++) sum += at(i);
    for (let i=0; i<count; i++) {
      const offset = at(i) - sum / (2*radius+1);
      const limit = k ? .13 : .16;
      samples[index+2*i+k] = limit * Math.tanh(offset / limit);
      sum += at(i+radius+1) - at(i-radius);
    }
  }
}

// Shape-preserving Hermite slopes keep the head and face velocity continuous
// between recorded samples. A local extremum gets a flat tangent.
const slope = (u,v) => u*v > 0 ? 2*u*v/(u+v) : 0;
// Keep breathing and pupil changes deterministic with a periodic one-minute
// recording. Each inhalation rises over 40% of its cycle and settles slowly.
const cycles=[4.4,4.0,4.75,4.6,4.1,4.5,4.2,4.7,4.95,4.25,4.05,4.4,4.1,4.6];
const period=cycles.reduce((a,b)=>a+b,0);
add(Math.round(period*30),period,83,2,t=>{
  const angle=2*Math.PI*t/period;
  for (const length of cycles) {
    if (t>=length) { t-=length; continue; }
    const phase=t/length;
    const c=phase<.4 ? phase/.4 : (1-phase)/.6;
    const air=phase<.4 ? c*c*(3-2*c) : c*c*c*(4-3*c);
    const pupil=.07*(.42*Math.sin(13*angle+21.6)+.30*Math.sin(28*angle+36.9)
      +.18*Math.sin(47*angle+51.3)+.10*Math.sin(78*angle+71.1));
    return [air,pupil];
  }
});
const samples=new Float32Array(data);
centreScan(samples,clips.find(c=>c.offset===11));
const head=clips.find(c=>c.offset===2);
for(let i=head.index;i<head.index+head.count*3;i+=3) {
  samples[i]=.19*Math.tanh(1.75*samples[i]/.19);
  samples[i+1]=.16*Math.tanh(1.55*samples[i+1]/.16);
  samples[i+2]=.085*Math.tanh(1.85*samples[i+2]/.085);
}
const curves=new Float32Array(4*samples.length);
for(const {index,count,width} of clips) {
  for(let i=0;i<count;i++) for(let k=0;k<width;k++) {
    const at=j=>samples[index+((i+count+j)%count)*width+k];
    const x=at(0), y=at(1), d=y-x, m=slope(x-at(-1),d), p=slope(d,at(2)-y);
    curves.set([x,m,3*d-2*m-p,m+p-2*d],4*(index+i*width+k));
  }
}
if(!curves.every(Number.isFinite))throw Error('Non-finite idle coefficients');
// Durations are baked too. The viewer controls where a glance can land.
let seed=65;
const random=()=>((seed=(Math.imul(seed,1664525)+1013904223)>>>0)/4294967296);
const glances=Array.from({length:128},()=>[.38+.32*random(),3.4+2.4*random()]);
const meta = Buffer.from(JSON.stringify({version:2,clips,glances}));
const header = Buffer.alloc(4+Math.ceil(meta.length/4)*4,32);
header.writeUInt32LE(header.length); meta.copy(header,4);
await writeFile('studio/idle.bin',Buffer.concat([header,Buffer.from(curves.buffer)]));
console.log(clips);
