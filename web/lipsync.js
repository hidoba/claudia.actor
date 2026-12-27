// Copyright (C) 2026 David Dalcu and contributors. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Optional: his face from a speech model instead of core/voice.zig. callable-lipsync (Apache-2.0, https://github.com/callabledev/callable-lipsync)
// hears the sound a moment before the user does and says what the lips, the brows and the head do. It comes from a CDN, and only when
// createLipsync is called. The first half of this file knows nothing about it: any source of ARKit blend shapes can drive him.
import { guide } from './avatar.js';

const CHEST = 23; // in the guide, after the channels
const LIBRARY = 'https://cdn.jsdelivr.net/npm/callable-lipsync@0.9.0/js/web.js';

// In the order of types.Channel. "l" is the viewer's left, which is his right.
const [, , SQUINT_L, SQUINT_R, BROW_UP_L, BROW_UP_R, BROW_DOWN, SMILE_L, SMILE_R, FROWN, CHEEK_RAISE, NOSE_WRINKLE,
  JAW_OPEN, LIPS_PUCKER, LIPS_WIDE, , UPPER_LIP_UP, LOWER_LIP_DOWN, LOWER_LIP_IN] = Array(19).keys();
// The mouth goes through millimeters, because his shapes are not ARKit's: what the ARKit shapes do together, then the channels that do the
// same to him. All on a mouth 50 mm wide: how far the lips part in the middle and at the sides, how far the upper lip rises, how far the
// chin rises, how much wider the mouth gets, how far the lips come forward, and how far the corner on that side rises.
const ARKIT = {
  jawOpen: [22.3, 20.6, 0, -31.2, 0, 0, -7.6],
  mouthFunnel: [11.7, 7.3, 0, 0, -10.1, 3.6, 0],
  mouthPucker: [3.1, 0, 0.6, 0, -11.9, 6.5, -1.5],
  mouthClose: [-21.6, -14.1, 0, 0, 0, 0, 0],
  mouthLowerDown: [6.4, 5.1, 0, 0, 0, 0, 0],
  mouthUpperUp: [3.3, 2.3, 5.2, 0, 2.2, 0, 1.3],
  mouthRollUpper: [-3, -0.3, 0, 0, 0, -8.9, 0],
  mouthShrugUpper: [5.2, 3.5, 5.1, 0, 0, 1.6, 2.2],
  mouthShrugLower: [-5.5, -6.6, 0, 0.8, 0, 3.7, 0],
  mouthPress: [-1, 0, 0, 0, 0, 0, 3],
  mouthStretch: [0, 0, 0, 0, 4.1, -1.7, -2.4],
  mouthDimple: [0.8, 0.2, 0, 0, 5.3, -0.2, 2.6],
  mouthSmile: [0, 0, 0, 0, 2.2, -7.6, 9.4],
  mouthFrown: [0, 0, 0, 0, 0, 0, -7.8],
};
// The same of his channels (core/mesh_morph.zig), with the corner on the viewer's left before the one on the right.
const HIS = [
  [JAW_OPEN, [18.1, 16.3, 0.6, -16.3, -8.6, -2.1, -6.3, -6.3]],
  [LIPS_PUCKER, [-0.7, -4.1, -2.1, 0, -18.8, 5.8, -2.6, -2.6]],
  [LIPS_WIDE, [0, 0.1, 0, 0, 10.6, 0, 0.7, 0.7]],
  [UPPER_LIP_UP, [4.8, 3.8, 4.8, 0, 0, 0.3, 0.1, 0.1]],
  [LOWER_LIP_DOWN, [4.6, 2.4, 0, 0, 0, -0.2, 0, 0]],
  [SMILE_L, [0, 0, 0, 0, 2.7, 0, 4.1, 0]],
  [SMILE_R, [0, 0, 0, 0, 2.7, 0, 0, 4.1]],
  [FROWN, [0, -0.3, 0, 0, 0, 0, -4, -4]],
];
const WEIGHT = [4, 2, 0.5, 0.7, 2, 1.5, 0.5, 0.5]; // how much each of them matters. The parting of the lips is what one reads
const EASE = 6; // keeps channels small that do little for it
// The resting lips behind ARKit weights lie on each other and part only after some of it. His just touch, so without this he would never
// quite close them for m, b and p. Less makes him livelier, more closes them more often.
const OVERLAP = 0.9;
const OPEN = 1.25; // and he opens this much further: his teeth are dark, so small openings hardly show
const HIGHEST = 0.3; // his brows go no further (core/rig.zig), so they get there gently
// The rest of the face goes over one to one or, for his brows, a little stronger, and so does the lower lip that slips under the teeth.
const SHAPES = {
  mouthRollLower: [[LOWER_LIP_IN, 0.8]],
  noseSneer: [[NOSE_WRINKLE, 0.5]],
  cheekSquint: [[CHEEK_RAISE, 0.5]],
  eyeSquint: [[[SQUINT_L, SQUINT_R], 0.5]],
  browInnerUp: [[BROW_UP_L, 1.3], [BROW_UP_R, 1.3]],
  browOuterUp: [[[BROW_UP_L, BROW_UP_R], 0.85]],
  browDown: [[BROW_DOWN, 1.5]],
};

// Returns convert(weights), which turns ARKit weights in the order of `names` into channel weights, the same array each time.
export function fromArkit(names) {
  const moves = [], shapes = [];
  names.forEach((name, i) => {
    const [, shape, side] = /^(.*?)(Left|Right)?$/.exec(name);
    for (const [channel, gain] of SHAPES[shape] ?? []) moves.push([i, channel.length ? channel[side === 'Left' ? 1 : 0] : channel, gain]);
    const mm = ARKIT[shape];
    if (mm) shapes.push([i, [...mm.slice(0, 6), side === 'Left' ? 0 : mm[6], side === 'Right' ? 0 : mm[6]]]);
  });
  // Least squares: `pull` says how the channels stand in for each other.
  const dot = (a, b) => a.reduce((sum, value, k) => sum + WEIGHT[k] ** 2 * value * b[k], 0);
  const pull = HIS.map(([, a], i) => HIS.map(([, b], j) => dot(a, b) + (i === j ? EASE : 0)));
  const out = new Float32Array(19), x = new Float64Array(HIS.length), wanted = new Float64Array(WEIGHT.length);
  return weights => {
    wanted.fill(0);
    for (const [i, mm] of shapes) for (let k = 0; k < mm.length; k++) wanted[k] += weights[i] * mm[k];
    const shut = wanted[0] <= OVERLAP;
    wanted[0] = OPEN * Math.max(0, wanted[0] - OVERLAP);
    wanted[1] = shut ? 0 : OPEN * Math.max(0, wanted[1] - OVERLAP);
    const aim = HIS.map(([, mm]) => dot(mm, wanted));
    // One channel after the other, from where they were: a few rounds settle it, and none leaves 0 to 1.
    for (let round = 0; round < 30; round++) {
      for (let i = 0; i < x.length; i++) {
        let rest = aim[i];
        for (let j = 0; j < x.length; j++) if (j !== i) rest -= pull[i][j] * x[j];
        x[i] = Math.min(1, Math.max(0, rest / pull[i][i]));
      }
    }
    out.fill(0);
    HIS.forEach(([channel], i) => { out[channel] = x[i]; });
    for (const [i, channel, gain] of moves) out[channel] += gain * weights[i];
    if (shut) out[LOWER_LIP_IN] = 0;
    for (const brow of [BROW_UP_L, BROW_UP_R]) out[brow] = HIGHEST * Math.tanh(out[brow] / HIGHEST);
    for (let i = 0; i < out.length; i++) out[i] = Math.min(1, out[i]);
    return out;
  };
}

// The sound goes into `input` and comes out of `output` `delay` seconds later, when his face is ready for it. show() is called before
// each frame. While it has nothing to say, or after stop(), the lips follow core/voice.zig again. hush() keeps him still until all that
// has gone in so far would have come out, for speech that is cut off.
export async function createLipsync(audio, options) {
  const { LipSyncNode } = await import(LIBRARY);
  const node = await LipSyncNode.create(audio, options);
  let convert, quiet = 0;
  const show = () => {
    const weights = node.running && audio.currentTime >= quiet && node.weights(), pose = weights && node.frame();
    guide[0] = pose ? 1 : 0;
    if (!pose) return;
    convert ??= fromArkit(node.names);
    // Rotation vectors of neck and chest, about x, y and z: small enough to stand for pitch, yaw and roll. Then the travel, from meters.
    for (const [to, from] of [[1, 106], [CHEST, 100]]) [guide[to + 1], guide[to], guide[to + 2]] = pose.subarray(from, from + 3);
    for (let i = 0; i < 3; i++) guide[CHEST + 3 + i] = 1000 * pose[115 + i];
    guide.set(convert(weights), 4);
  };
  return {
    node, show, input: node.input, output: node.output,
    get delay() { return node.delay; },
    hush() { quiet = audio.currentTime + node.delay; },
    stop() {
      node.dispose();
      guide[0] = 0;
    },
  };
}
