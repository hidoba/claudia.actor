// Exercise the same ABI as the browser, including the live Guide path.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const { instance } = await WebAssembly.instantiate(await readFile(process.argv[2]));
const { memory, avatar_init, avatar_buffer, avatar_buffer_len, avatar_update } = instance.exports;
avatar_init();
const original = memory.buffer;
const buffer = (id, Type = Float32Array) => new Type(original, avatar_buffer(id), avatar_buffer_len(id) / 4);
const vertices = buffer(1), indices = buffer(3, Uint32Array), draws = buffer(4, Uint32Array);
const strands = buffer(5), input = buffer(6), guide = buffer(7);
const pose = buffer(8);
assert.equal(pose.length, 24);
const count = vertices.length / 6;
assert.equal(buffer(2).length, 4 * count);
assert.ok(indices.every(i => i < count));
assert.equal(indices.length % 3, 0);
assert.ok(strands.length > 0);
const hairCounts = [0, 0, 0];
for (let i = 3; i < strands.length; i += 32) {
  const kind = strands[i];
  assert.ok([0, 1, 2].includes(kind));
  hairCounts[kind]++;
  if (kind === 0) {
    const root = strands[i + 8], tip = strands[i + 28];
    assert.ok(root >= 9 && root < 22 && tip < root, 'fine tapered vellus radius in micrometres');
  }
}
assert.ok(hairCounts.every(n => n > 0), 'vellus, brows and lashes');
let total = 0;
for (let i = 0; i < draws.length; i += 4) {
  assert.equal(draws[i+1], total);
  total += draws[i+2];
}
assert.equal(total, indices.length);

function step() {
  avatar_update(1 / 60);
  assert.equal(memory.buffer, original);
  assert.ok(vertices.every(Number.isFinite) && strands.every(Number.isFinite));
}
input[9] = 1;
step();
const rest = vertices.slice();
const restHairs = strands.slice();
const fixed = pose.slice();
const flash = buffer(0).slice(36, 39);
input[2] = .7;
step();
assert.deepEqual(pose, fixed, 'orbit does not move the hair');
assert.ok(Math.abs(buffer(0)[36]-flash[0]) > .45, 'studio flash follows the camera');
for (let i = 0; i < 3; i++) {
  const axis = [buffer(0)[16+i],buffer(0)[20+i],buffer(0)[24+i]];
  const dot = axis.reduce((s,x,j)=>s+x*buffer(0)[36+j],0) / Math.hypot(...axis);
  assert.ok(Math.abs(dot - (i===2 ? -1 : 0)) < 1e-5, 'flash and shadow projection agree');
}
input[2] = 0;
function force(channel) {
  input[9] = 2;
  input.fill(0, 16);
  input[16 + channel] = 1;
  step();
}
for (const [channel, sign] of [[12, 1], [13, -1]]) {
  force(channel);
  let intended = 0, opposite = 0;
  for (let i = 0; i < vertices.length; i += 6) {
    if (Math.abs(rest[i+1]) > 12 || rest[i+2] < -12) continue;
    const dy = rest[i+1] - vertices[i+1];
    if (rest[i] * sign > 15) intended = Math.max(intended, dy);
    if (rest[i] * sign < -15) opposite = Math.max(opposite, dy);
  }
  assert.ok(intended > 5 && opposite < 1, 'independent blink');
  assert.equal(buffer(0)[sign > 0 ? 79 : 75], 1, 'blink changes the corresponding lid texture');
}
for (const channel of [14,15,16,17,18,19,20,21]) {
  force(channel);
  assert.ok(vertices.some((v,i)=>i%6<3 && Math.abs(v-rest[i])>.05), 'directional lid morph '+channel);
}
force(24);
assert.ok(buffer(0).at(-1) > 10, 'open jaw');
let jawHairs = 0;
for (let i = 0; i < strands.length; i += 32) {
  if (strands[i+3] !== 0) continue;
  if (Math.abs(strands[i+9] - restHairs[i+9]) > 2) jawHairs++;
}
assert.ok(jawHairs > 100, 'vellus follows moving jaw');
input[9] = 0;
guide[0] = 1;
guide[2] = .21;
guide[15 + 32] = guide[15 + 33] = .8;
let lag = 0;
for (let i = 0; i < 36; i++) {
  avatar_update(1 / 60);
  assert.ok(pose.every(Number.isFinite));
  lag = Math.max(lag, Math.hypot(...pose.subarray(16, 19)));
}
assert.ok(lag > .1 && lag < 8, 'ends follow the guide with bounded lag');
step();
assert.ok(vertices.some((v, i) => Math.abs(v - rest[i]) > 8), 'guide moves head');
// Compare the groom matrix to the actual posed left eye, independent of orbit.
for (let k = 0; k < 3; k++) {
  const eye = pose[k+12] - 31.33 * pose[k] - .26 * pose[k+4] - 14.60 * pose[k+8];
  assert.ok(Math.abs(eye - buffer(0)[48+k]) < .001, 'hair follows the skull');
}
guide.fill(0);
input[9] = 1;
step();
assert.deepEqual(vertices, rest);
assert.deepEqual(strands, restHairs);
assert.deepEqual(pose, fixed);
console.log('Claudia WebAssembly passed with', count, 'vertices and', indices.length / 3, 'triangles');

if (process.argv[3]) {
  const data = await readFile(process.argv[3]);
  assert.equal(data.toString('ascii', 0, 4), 'BOB1');
  const n = data.readUInt32LE(4), steps = data.readUInt32LE(8), clip = data.readUInt32LE(12);
  assert.ok(steps >= 2 && n > 0 && clip > 0 && clip % 3 === 0);
  assert.equal(data.length, 16 + 12 * (clip + n * steps));
  const kinds = new Set();
  for (let i = 0; i < clip + n * steps; i++) {
    const off = 16 + i * 12;
    const kind = data[off+7] & 3;
    kinds.add(kind);
    if (i < clip) continue;
    assert.ok(kind < 2);
    const norm = Math.hypot(data.readInt8(off+8), data.readInt8(off+9), data.readInt8(off+10));
    assert.ok(Math.abs(norm - 127) < 1);
    if ((i - clip) % steps === 0) assert.equal(data[off+11], 0, 'anchored root');
  }
  assert.equal(kinds.size, 4, 'black hair, copper, star and pin');
  console.log('Studio cut passed with', n, 'curves and', steps, 'points per curve');
}
