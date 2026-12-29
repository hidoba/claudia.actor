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
const count = vertices.length / 6;
assert.equal(buffer(2).length, 4 * count);
assert.ok(indices.every(i => i < count));
assert.equal(indices.length % 3, 0);
assert.ok(strands.length > 0);
for (let i = 3; i < strands.length; i += 32) assert.ok([1, 2].includes(strands[i]), 'only brows and lashes');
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
}
force(24);
assert.ok(buffer(0).at(-1) > 10, 'open jaw');
input[9] = 0;
guide[0] = 1;
guide[2] = .21;
guide[15 + 32] = guide[15 + 33] = .8;
for (let i = 0; i < 36; i++) avatar_update(1 / 60);
step();
assert.ok(vertices.some((v, i) => Math.abs(v - rest[i]) > 8), 'guide moves head');
guide.fill(0);
input[9] = 1;
step();
assert.deepEqual(vertices, rest);
console.log('Claudia WebAssembly passed with', count, 'vertices and', indices.length / 3, 'triangles');
