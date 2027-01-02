import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { decodeBody } from './body.js';
import { createArms, joints, point } from './arms.js';
import { idleSampler } from './idle.js';
import { sample as coldPose, duration as coldDuration, fps as coldRate, edits } from './cold.js';
import { sample as roomPose, duration, fps } from './warning.js';

const { instance } = await WebAssembly.instantiate(await readFile(process.argv[2]));
const { memory, avatar_init, avatar_buffer, avatar_buffer_len, avatar_update,
  avatar_reframe, avatar_set_inset } = instance.exports;
avatar_init();
const floats = id => new Float32Array(memory.buffer, avatar_buffer(id), avatar_buffer_len(id)/4);
const frame = floats(0), mesh = floats(1), input = floats(6), rig = floats(11);
const packet = await readFile(new URL('./body.bin',import.meta.url));
const {base,count,ranges,indices,data,statics} = await decodeBody(new Blob([packet]));
assert.equal(mesh.length,6*base);
assert.equal(floats(2).length,4*base);
assert.equal(rig.length,3*16);
assert.ok(statics.every(Number.isFinite));
let first = 0;
for (const [i,n] of ranges.entries()) {
  const part = indices.subarray(first,first+n);
  first += n;
  assert.ok(part.length && part.some(x=>x>=base));
  if (i<3) {
    const join = part.filter(x=>x<base);
    const [lo,hi] = [[24414,26050],[32267,55903],[55903,base]][i];
    assert.ok(join.length && join.every(x=>x>=lo && x<hi),'joined to the correct portrait panel');
  } else assert.ok(part.every(x=>x>=base));
}
const short = new Int16Array(data.buffer);
const weights = [new Set(),new Set()];
let sole = Infinity;
for (let i=0; i<count; i++) {
  if (data[i*16+9] && data[i*16+14]===0) weights[short[i*8]>0 ? 0 : 1].add(data[i*16+15]);
  if (data[i*16+14]===6) {
    assert.equal(data[i*16+9],0,'feet are planted');
    sole = Math.min(sole,short[i*8+1]/16-22.36);
  }
}
assert.ok(Math.abs(sole+1675.3)<.2,'shoe meets the studio floor');
input.set([390,844,0,0,1]);
input[9]=3;
input[12]=1;
input[13]=24;
avatar_update(0);
const portrait = frame.slice(0,35), pose = rig.slice();
avatar_set_inset(.22);
avatar_reframe();
assert.deepEqual(frame.slice(0,35),portrait,'player clearance must not affect the close-up');
function project(x,y,z) {
  const row = i => frame[i]*x+frame[i+4]*y+frame[i+8]*z+frame[i+12];
  const w = row(3);
  assert.ok(w>0 && row(2)>0 && row(2)<w,'no near or far clipping');
  return [(1+row(0)/w)*.5,(1-row(1)/w)*.5];
}
for (const yaw of [0,Math.PI/2,Math.PI,-Math.PI/2]) {
  input.set([yaw,0,.18],2);
  avatar_reframe();
  assert.ok(project(0,125,-85)[1]>.005,'hair fits');
  for (const x of [-185,185]) for (const z of [-175,113]) {
    const [u,v] = project(x,sole,z);
    assert.ok(u>0 && u<1 && v>.5 && v<.78,'shoes clear the player');
  }
  input[3]=-.60;
  avatar_reframe();
  assert.ok(frame[33]>sole,'orbit stays above ground');
}
assert.deepEqual(rig,pose,'a paused orbit must not animate the body');
input.set([0,0,1],2);
avatar_reframe();
assert.deepEqual(frame.slice(0,35),portrait,'the original lens and lighting return');
input[13]=204;
avatar_update(0);
assert.notDeepEqual(rig,pose);
assert.ok(rig.every(Number.isFinite));
for (const w of weights) {
  assert.ok(w.has(0) && w.has(128) && w.has(255),'skin includes upper arm, forearm and palm');
  assert.ok([...w].some(x=>x>0 && x<128) && [...w].some(x=>x>128 && x<255),'soft elbow and wrist');
}

const buffer = async path=>new Blob([await readFile(path)]).arrayBuffer();
const curves = await buffer(process.argv[3]);
const arms = createArms(curves);
const [,rate,nIdle,nWelcome,nRoom,nCold] = new Uint32Array(curves,0,6);
const source = await buffer(new URL('./expressions.bin',import.meta.url));
const idle = idleSampler(source);
const guide = floats(7), track = floats(10);
const distance = (a,b)=>Math.hypot(...a.map((x,j)=>x-b[j]));
assert.deepEqual([rate,nIdle,nWelcome,nRoom,nCold],[fps,2152,240,duration*fps,coldDuration*coldRate]);
const start = arms(rig,0,0,0).slice();
const mixed = arms(rig,1.52,164.23,.46).slice();
arms(rig,0,0,0,1.2);
assert.deepEqual(arms(rig,1.52,164.23,.46),mixed,'seeking mid-transition is deterministic');
assert.deepEqual(arms(rig,nIdle/fps,0,0),start,'idle wraps exactly');

function inspect(palette,side) {
  assert.ok(palette.every(Number.isFinite));
  for (let j=0; j<3; j++) {
    const pivot = joints[side][j], k = 1+side+2*j;
    assert.ok(distance(point(palette,k,pivot),point(palette,k+2,pivot))<.001,'attached pivot');
  }
  const palm = point(palette,7+side,[side ? -220 : 220,-824,-24]);
  const shoulder = point(palette,1+side,joints[side][0]);
  assert.ok(shoulder[1]-palm[1]>480 && Math.abs(shoulder[2]-palm[2])<125,'hand hangs below arm');
  return palm;
}
for (const [clip,length] of [['idle',nIdle],['welcome',nWelcome],['room',nRoom],['cold',nCold]]) {
  const paths = [[],[]];
  for (let i=0; i<length; i++) {
    const cold=clip==='cold';
    const dt=1/(cold ? coldRate : fps);
    const t=i*dt;
    input[12] = clip==='welcome' ? 1 : 0;
    input[13] = i;
    if (clip==='idle') idle(t,guide,input,false);
    if (clip==='room') roomPose(t,input,track,guide);
    if (cold) coldPose(t,input,track,guide);
    avatar_update(dt);
    const m = arms(rig,t,i,input[12],clip==='room' || cold ? t : null,cold);
    for (const [side,path] of paths.entries()) path.push(inspect(m,side));
  }
  for (const path of paths) {
    if (clip==='idle') path.push(path[0]);
    const lateral = path.map(p=>p[0]);
    if (clip==='idle' || clip==='welcome') assert.ok(Math.max(...lateral)-Math.min(...lateral)>12,'free lateral swing');
    assert.ok(path.slice(1).every((p,i)=> (clip==='cold' && edits.includes(i+1)) || distance(p,path[i])<24),'continuous hand motion in '+clip);
  }
}
console.log('Standing mesh, joins, floor, orbit and bilateral arm motion passed for',nIdle+nWelcome+nRoom+nCold,'frames');
