import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { decodeBody } from './body.js';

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
assert.equal(rig.length,5*16);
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
let sole = Infinity;
for (let i=0; i<count; i++) {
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
console.log('Standing mesh, live joins, floor, orbit, framing and pose continuity passed');
