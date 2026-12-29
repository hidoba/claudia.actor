// Check the full take using the same shared buffers as the WebGPU renderer.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const { instance } = await WebAssembly.instantiate(await readFile(process.argv[2]));
const { memory, avatar_init, avatar_buffer, avatar_buffer_len, avatar_update } = instance.exports;
avatar_init();
const original = memory.buffer;
const buffer = (id, Type = Float32Array) => new Type(original, avatar_buffer(id), avatar_buffer_len(id) / 4);
const frame = buffer(0), mesh = buffer(1), strands = buffer(5), input = buffer(6);
const indices = buffer(3, Uint32Array), draws = buffer(4, Uint32Array);
const shirt = draws.findIndex((material, i) => i % 4 === 0 && material === 5);
assert.ok(shirt >= 0);
const top = indices[draws[shirt + 1]] * 6;
const separation = () => Math.hypot(frame[48]-frame[52], frame[49]-frame[53], frame[50]-frame[54]);
input.set([720, 960]);
input[9] = 1;
avatar_update(0);
const rest = mesh.slice(), span = separation();
input[12] = 1;
function step(n) {
  input[13] = n;
  avatar_update(1 / 24);
  assert.equal(memory.buffer, original);
  assert.ok(frame.every(Number.isFinite));
  assert.ok(Math.abs(separation() - span) < .001, 'constant head scale');
  for (const k of [56, 60]) assert.ok(Math.abs(Math.hypot(...frame.subarray(k,k+3)) - 1) < .0001);
}
step(0);
const camera = frame.slice(0,16), origin = frame.slice(32,35), opening = mesh.slice();
const head = [], torso = [], gap = [], blink = [];
for (let n = 0; n < 240; n++) {
  step(n);
  assert.deepEqual(frame.subarray(0,16), camera);
  assert.deepEqual(frame.subarray(32,35), origin);
  assert.ok(mesh.every(Number.isFinite));
  for (let i = 0; i < strands.length; i++) assert.ok(Number.isFinite(strands[i]));
  head.push((frame[50]+frame[54])*.5);
  torso.push(mesh[top+2]);
  gap.push(frame[103]);
  blink.push(frame[75]);
}
const range = a => Math.max(...a) - Math.min(...a);
assert.ok(range(head) > 180 && range(torso) > 110, 'head and torso lean forward');
assert.ok(range(head.map((v,i) => v-torso[i])) > 45, 'independent motion of the neck');
assert.ok(gap[0] < 1 && Math.max(...gap) > 8 && range(blink) > .9, 'mouth and eyelids move');
step(150.25);
assert.ok(Math.abs(frame[50]*.5 + frame[54]*.5 - (.75*head[150]+.25*head[151])) < .01);
step(0);
assert.deepEqual(mesh, opening, 'seeking is independent of playback history');
input[12] = 0;
avatar_update(0);
assert.deepEqual(mesh, rest, 'live rig restored');
console.log('Studio playback passed for 240 poses, subframe sampling, seeking and live reset');
