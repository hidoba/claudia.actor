import {sample as cold, sampleWindow, fps as coldRate, duration as coldDuration} from './cold.js';
import {coldTrack} from './cold-track.js';
// Check the full take using the same shared buffers as the WebGPU renderer.
import assert from 'node:assert/strict';
import { idleSampler } from './idle.js';
import { sample as warning, duration as warningDuration, fps as warningRate } from './warning.js';
import { roomProjection, warningTrack } from './warning-track.js';
import { gunzipSync } from 'node:zlib';
import { autofocus, focusTarget, lensPyramid, optics } from './lens.js';
import { webcamSize } from './stream.js';
import { readFile } from 'node:fs/promises';

const { instance } = await WebAssembly.instantiate(await readFile(process.argv[2]));
const { memory, avatar_init, avatar_buffer, avatar_buffer_len, avatar_update } = instance.exports;
avatar_init();
const original = memory.buffer;
const buffer = (id, Type = Float32Array) => new Type(original, avatar_buffer(id), avatar_buffer_len(id) / 4);
const sat = buffer(2);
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
const stage = () => [...frame.slice(0,35), ...frame.slice(36,43), frame[91], frame[95], frame[100]];
const initial = stage(), eyes = frame.slice(48,56);
const flashRange2 = () => [0,1,2].reduce((sum,i) =>
  sum + (frame[36+i]*frame[39] - .5*(frame[48+i]+frame[52+i]))**2, 0);
assert.ok(Math.abs(frame[91]/flashRange2() - 1) < .00001, 'flash calibrated at the opening pose');
assert.equal(frame[95], 0);
assert.ok(Math.abs(frame[0]*360-3120) < .001, 'v10 lens from the first frame');
// Check corresponding boundary points for gaps throughout the take.
const join = [];
for(let j=24414; j<24414+1636; j++) {
  if(sat[j*4+3]!==16)continue;
  const p=j*6;
  let closest=Infinity, match;
  for(let q=0;q<24414*6;q+=6) {
    const d=(rest[p]-rest[q])**2+(rest[p+1]-rest[q+1])**2+(rest[p+2]-rest[q+2])**2;
    if(d<closest){closest=d;match=q;}
  }
  join.push([p,match]);
}
assert.equal(join.length,96);
let maxGap=0;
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
assert.deepEqual(stage(), initial, 'the first frame keeps the lens, light and wall');
assert.deepEqual(frame.slice(48,56), eyes, 'same head placement as the first frame');
assert.deepEqual(mesh.slice(top,top+3), rest.slice(top,top+3), 'same shoulder placement');
const camera = frame.slice(0,16), origin = frame.slice(32,35), opening = mesh.slice();
// Intersect the actual projected skin triangles at both v10 shoulder columns.
// The shirt and hair can obscure the skin in the final colour image.
function shoulderHeights() {
  const x = new Float32Array(26050), y = new Float32Array(26050);
  for (let i=0; i<x.length; i++) {
    const k = i*6;
    const clip = j => frame[j]*mesh[k]+frame[4+j]*mesh[k+1]+frame[8+j]*mesh[k+2]+frame[12+j];
    x[i]=360*(1+clip(0)/clip(3));
    y[i]=480*(1-clip(1)/clip(3));
  }
  return [40,680].map(column => {
    let top = Infinity;
    for (let k=draws[1]; k<draws[1]+draws[2]; k+=3) {
      for (let j=0; j<3; j++) {
        const a=indices[k+j], b=indices[k+(j+1)%3];
        if ((x[a]<column)===(x[b]<column)) continue;
        const height=y[a]+(column-x[a])*(y[b]-y[a])/(x[b]-x[a]);
        if (height>630) top=Math.min(top,height);
      }
    }
    return top;
  });
}
// Top of each shoulder in the 720 x 960 original v10 render (not the
// later standing solve). The head path and lens are independently locked.
const shoulderReference = new Map([
  [0,[750,752]], [20,[742,762]], [40,[747,757]], [87,[754,739]],
  [133,[753,748]], [166,[756,756]], [184,[742,749]], [190,[729,736]],
  [194,[724,724]], [200,[724,714]], [204,[730,708]], [208,[733,710]],
  [218,[738,712]], [230,[741,718]], [239,[741,723]],
]);
// Both arm pivots still travel with the ribcage. Their relative separation
// reflects the recorded upper-arm rotations irrespective of the roll.
// In the fitted rest mesh, the two arm landmarks sit this far inboard
// of their counterparts in the original solve, in millimetres.
const spanReduction = 2.462 + 2.457;
const spans = new Map([
  [0,Math.hypot(403.670,.971,3.797)],
  [87,Math.hypot(397.161,9.569,-71.590)],
  [218,Math.hypot(403.440,-12.738,5.123)],
  [239,Math.hypot(403.464,-11.912,5.391)],
]);
const head = [], torso = [], gap = [], blink = [];
for (let n = 0; n < 240; n++) {
  step(n);
  const lipSpan = Math.hypot(...[0,1,2].map(j=>mesh[9271*6+j]-mesh[8029*6+j]));
  assert.ok(lipSpan < 71, 'recorded smile stays within the calibrated width at '+n);
  if (n === 228) assert.ok(lipSpan > 67, 'recorded grin still spreads the lips');
  assert.deepEqual(stage(), initial, 'the lights and exposure stay fixed');
  if (n === 220) assert.ok(frame[91]/flashRange2() > 1.20, 'lean reaches the brighter part of the flash');
  assert.deepEqual(frame.subarray(0,16), camera);
  assert.deepEqual(frame.subarray(32,35), origin);
  assert.ok(mesh.every(Number.isFinite));
  for (let i = 0; i < strands.length; i++) assert.ok(Number.isFinite(strands[i]));
  if (shoulderReference.has(n)) {
    const target = shoulderReference.get(n);
    const heights = shoulderHeights();
    for (const [i,y] of heights.entries())
      assert.ok(Math.abs(y-target[i]) < 4, 'v10 shoulder '+i+' at '+n+' got '+y+' expected '+target[i]);
  }
  if (n === 0) {
    const x = Array.from({length:1636}, (_, i) => mesh[(24414+i)*6]);
    const width = Math.max(...x) - Math.min(...x);
    assert.ok(Math.abs(width - 417) < 2, 'opening shoulder width in mm: '+width);
  }
  if (spans.has(n)) {
    const actual = Math.hypot(...[0,1,2].map(k=>mesh[25892*6+k]-mesh[26041*6+k]));
    assert.ok(Math.abs(actual - (spans.get(n) - spanReduction)) < .03, 'arm separation at '+n);
  }
  head.push((frame[50]+frame[54])*.5);
  torso.push(mesh[top+2]);
  for(const [p,q] of join) maxGap=Math.max(maxGap,Math.hypot(mesh[p]-mesh[q],mesh[p+1]-mesh[q+1],mesh[p+2]-mesh[q+2]));
  gap.push(frame[103]);
  blink.push(frame[75]);
}
assert.ok(maxGap < .25, 'face / shoulder separation in mm: '+maxGap);
console.log('Maximum shoulder seam displacement (mm)',maxGap);
const range = a => Math.max(...a) - Math.min(...a);
assert.ok(range(head) > 180 && range(torso) > 110, 'head and torso lean forward');
assert.ok(range(head.map((v,i) => v-torso[i])) > 45, 'independent motion of the neck');
assert.ok(gap[0] < 1 && Math.max(...gap) > 8 && range(blink) > .9, 'mouth and eyelids move');
step(150.25);
const depth = () => (frame[50]+frame[54])*.5;
const expected = (-9*head[149]+111*head[150]+29*head[151]-3*head[152])/128;
assert.ok(Math.abs(depth()-expected) < .01, 'cubic subframe matches the local trajectory');
const jumps = [];
for (let i=1; i<239; i++) {
  step(i-.05);
  const a = depth();
  step(i+.05);
  jumps.push(Math.abs(depth()+a-2*head[i])/.05);
}
assert.ok(jumps.sort((a,b)=>a-b)[225] < .12, 'head velocity remains continuous at pose boundaries');
step(0);
assert.deepEqual(mesh, opening, 'seeking is independent of playback history');
input[12] = 0;
avatar_update(0);
assert.deepEqual(mesh, rest, 'live rig restored');
assert.deepEqual(stage(), initial);
// The visible orbit anchor belongs to the opening pose, even once she leans.
const skull = buffer(8);
// Track the same point on each cheek in skull space, even through the lean.
const cheekVertices = [11414, 16404];
const headLocal = (v, axis) => [0,1,2].reduce((sum,j) =>
  sum + skull[axis+j]*(mesh[6*v+j]-skull[12+j]),0);
const restCheeks = cheekVertices.map(v => [headLocal(v,0),headLocal(v,4),headLocal(v,8)]);
const pivot = [0,1,2].map(i => skull[12+i] - 30*skull[4+i] - 75*skull[8+i]);
function project() {
  const clip = i => pivot.reduce((s,x,j) => s + x*frame[4*j+i], frame[12+i]);
  return [clip(0)/clip(3), clip(1)/clip(3)];
}
const start = project();
const guide = buffer(7);
const bytes = await readFile(new URL('./idle.bin',import.meta.url));
const recording = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset+bytes.byteLength);
const idle = idleSampler(recording);
assert.equal(guide.length,136);
const cycle = new Float32Array(guide.length);
const breathe = [], pupils = [];
for (let i=0; i<300; i++) {
  idle(i/30,cycle);
  breathe.push(cycle[83]);
  pupils.push(cycle[84]);
}
assert.ok(range(breathe)>.99 && range(pupils)>.04, 'baked breathing and pupil movement');
// Sample inside the minimum glance and after the maximum possible duration.
// Check the precomputed glance timing against the live cursor position.
function glances(yaw, free) {
  const follow = idleSampler(recording), alone = idleSampler(recording);
  const a = new Float32Array(guide.length), b = new Float32Array(guide.length);
  const near = [0,0,yaw,0,1,.9,.4,1], away = [...near.slice(0,7),0];
  const differences = [];
  for (let i=0; i<=120; i++) {
    follow(i/60,a,near,free);
    alone(i/60,b,away,free);
    differences.push(Math.abs(a[11]-b[11]));
  }
  return differences;
}
const gaze = glances(0,true);
assert.ok(gaze[40] === 0 && gaze[60] > .1 && gaze[120] < .001, 'cursor glance then back to viewer');
assert.ok(glances(0,false).every(x=>x===0), 'ignore drags');
assert.ok(glances(1.3,true).every(x=>x===0), 'ignore cursor behind reach');
// Change only the camera and test the live eye ray separately from the neck.
// Both samplers use the same recorded motion, without a mouse fixation.
const tracking = idleSampler(recording), reference = idleSampler(recording);
const facing = new Float32Array(guide.length), still = new Float32Array(guide.length);
for (let i=0; i<=360; i++) {
  const view = [720,960,i<165 ? .56 : -.3,i<165 ? .1 : -.2,1.4];
  tracking(i/60, facing, view, i>=60 && i!==165);
  reference(i/60, still, [720,960,0,0,1], true);
  assert.deepEqual(facing.slice(2,11),still.slice(2,11),'no head or shoulder pursuit during or after orbit');
}
input[9] = 3;
guide.set(still);
guide[11]=guide[12]=0;
avatar_update(1/60);
const skullAtRest = skull.slice(0,16), frontRay = frame[56];
// Pausing must pin gaze and skin too. An ordinary zero-dt solve follows the lens.
const frozenFrame = frame.slice(), frozenMesh = mesh.slice(), frozenHair = skull.slice();
input[2] = .25;
instance.exports.avatar_reframe();
assert.notDeepEqual(frame.slice(0,16), frozenFrame.slice(0,16));
assert.deepEqual(frame.slice(48,64), frozenFrame.slice(48,64));
assert.equal(frame[35], frozenFrame[35]);
assert.deepEqual(skull, frozenHair);
assert.deepEqual(mesh, frozenMesh);
input[2] = 0;
instance.exports.avatar_reframe();
assert.deepEqual(frame, frozenFrame);
input[2] = .25;
avatar_update(0);
assert.ok(frontRay-frame[56]>.22, 'gaze centre follows the orbit on the same frame');
assert.deepEqual(skull.slice(0,12),skullAtRest.slice(0,12),'orbit alone never steers the skull');
input.set([.36,-.18,1.42],2);
input[9] = 3;
avatar_update(0);
const orbit = stage();
assert.notDeepEqual(orbit,initial);
assert.ok(project().every((v,i) => Math.abs(v-start[i]) < 1e-5), 'orbit and zoom keep the original pivot');
// A vertical drag translates the image at any zoom without rotating the head.
const unpanned = project(), fixedCamera = frame.slice(32,35), fixedSkull = skull.slice(0,16);
input[input.length-1] = .125;
avatar_update(0);
const panned = project();
assert.ok(Math.abs(unpanned[0]-panned[0]) < 1e-5);
assert.ok(Math.abs(unpanned[1]-panned[1]-.25*input[4]) < 1e-5);
assert.deepEqual(frame.slice(32,35), fixedCamera);
assert.deepEqual(skull.slice(0,16), fixedSkull);
input[input.length-1] = 0;
avatar_update(0);
assert.deepEqual(stage(), orbit);
const turns = [], lids = [], shoulders = [];
for (let i=0; i<110; i++) {
  idle(i/10,guide,input);
  avatar_update(1/10);
  assert.deepEqual(stage(), orbit, 'idle leaves the camera and lighting alone');
  shoulders.push(mesh[25587*6+2] - mesh[25956*6+2]);
  turns.push(frame[48]);
  lids.push(frame[75]);
  for (const [p,q] of join)
    assert.ok(Math.hypot(mesh[p]-mesh[q],mesh[p+1]-mesh[q+1],mesh[p+2]-mesh[q+2]) < .25, 'idle neck seam');
}
assert.ok(range(shoulders)>7 && range(shoulders)<23,'subtle alternating shoulder movement in idle');
assert.ok(range(turns)>1 && range(lids)>.7, 'recorded idle moves and blinks');
// Transition directly from the final smile to moving idle at 60 Hz.
input[12] = 1;
step(239);
let previous = frame.slice(48,51);
for (let i=1; i<=51; i++) {
  const t = i/51;
  input[12] = 1 - t*t*t*(10 + t*(-15 + 6*t));
  idle(11+i/60,guide,input);
  avatar_update(1/60);
  assert.deepEqual(stage(), orbit);
  assert.ok(mesh.every(Number.isFinite));
  assert.ok(Math.abs(separation()-span) < .001, 'return keeps head rigid');
  const eye = frame.slice(48,51);
  assert.ok(Math.hypot(...eye.map((v,k) => v-previous[k])) < 16, 'continuous return');
  previous = eye;
  for (const [p,q] of join)
    assert.ok(Math.hypot(mesh[p]-mesh[q],mesh[p+1]-mesh[q+1],mesh[p+2]-mesh[q+2]) < .25, 'return neck seam');
}
for (const mode of [3,0,1]) {
  input[9] = mode;
  for (const playing of [0,1,0]) {
    input[12] = playing;
    step(207);
    assert.deepEqual(stage(), orbit, 'playback and return preserve the selected view and light');
  }
}
console.log('Studio playback passed for 240 poses, subframe sampling, seeking, orbit, smooth return and live reset');

// Check the actual studio idle, including all six bridges and the wrap.
const trackedBytes = await readFile(new URL('./expressions.bin',import.meta.url));
const tracked = idleSampler(trackedBytes.buffer.slice(trackedBytes.byteOffset,trackedBytes.byteOffset+trackedBytes.byteLength));
const meta = JSON.parse(trackedBytes.subarray(4,trackedBytes.readUInt32LE(0)).toString());
assert.equal(meta.version,6);
assert.equal(meta.regions.length,6);
const sources = ['ef8621c8','bf702ebf','0470b5c9','e24532e5','644dfa2d','7170e7ac'];
assert.deepEqual(meta.regions.map(r=>sources.indexOf(r.source)+1),[1,5,2,3,4,6]);
assert.deepEqual(meta.regions.map(r=>r.start),[0,24,24,24,24,24]);
assert.equal(meta.regions.reduce((n,r)=>n+r.count,0),2040);
const {count,duration}=meta.clips[0];
assert.equal(count,2152);
assert.equal(duration,count/24);
input.set([720,960,0,0,1]);
input[9]=3;
input[12]=0;
const recordedLids=[], recordedLip=[], recordedTorso=[], relativeHeight=[];
let seam=0;
const lengths=[];
const pelvis=[-4.81148148,-709.14697266,-21.04709625];
// Identify poses by upload number and raw frame so a new edit keeps checking
// the same expressions, regardless of lead-in trims or transition lengths.
function at(take,frame) {
  const r = meta.regions.find(r => r.source===sources[take-1]);
  assert.ok(frame>=r.start && frame<r.start+r.count);
  return r.offset+frame-r.start;
}
const contactFrames=new Set([60,144,192,288,at(2,172),at(2,244),at(3,32),at(3,183),at(3,200),
  at(5,260),at(6,120),at(6,144),at(6,318)]);
const compression=at(3,42), heldSmile=at(3,344);
const kiss=at(2,122), kissRelease=at(2,138);
const lipChecks=new Set([151,154,at(2,59),at(2,65),compression,at(4,225)]);
const wideSmiles=new Set([at(2,157),at(2,162),at(3,294),at(3,301),at(3,307)]);
const releaseStart=at(3,319), releaseEnd=at(4,24);
const shift=at(2,100), tuck=at(2,181), glanceUp=at(4,205), lastSmile=at(6,240);
const chestDepth=[];
for(let i=0;i<count;i++){
  const t=i/24;
  tracked(t,guide,input,false);
  assert.ok(guide.every(Number.isFinite));
  assert.equal(guide[85],1);
  assert.equal(guide[83],0, 'tracked body never scales');
  const lumbar=Math.hypot(...pelvis.map((x,j)=>guide[90+j]-x));
  assert.ok(Math.abs(lumbar-Math.hypot(240,55))<.001 && Math.abs(guide[90]-pelvis[0])<.001,'fixed pelvis at '+i);
  if(contactFrames.has(i)) assert.ok(Math.hypot(guide[11]-guide[127],guide[12]-guide[128])<.11,'lens contact at '+i);
  if(i===shift) assert.ok(guide[68]>.5,'asymmetric mouth shift');
  if(i===tuck) assert.ok(Math.min(guide[59],guide[61])>1.45,'lower lip tuck');
  if(i===heldSmile) assert.equal(guide[131],1,'relaxed lips during the held smile');
  if(i<releaseStart || i>=releaseEnd) assert.equal(guide[131],0,'lip release stays in take three');
  if(i===glanceUp) assert.ok(guide[12]>.4,'second upward glance');
  for(const k of [90,97,104]) {
    const length=Math.hypot(...[0,1,2].map(j=>guide[k+j+7]-guide[k+j]));
    if (!i) lengths[k]=length;
    assert.ok(Math.abs(length-lengths[k])<.001,'fixed bone lengths at '+i);
  }
  chestDepth.push(guide[113]);
  avatar_update(1/24);
  assert.deepEqual(stage(),initial);
  assert.ok(Math.abs(separation()-span)<.001, 'rigid head through the idle');
  // Head-local width at the two lip commissures, independent of orbit and roll.
  const cornerWidth = Math.abs([0,1,2].reduce((sum,j) =>
    sum + skull[j]*(mesh[9271*6+j]-mesh[8029*6+j]),0));
  assert.ok(cornerWidth < 70.1, 'bounded smile at '+i);
  const meanCorner = axis => (headLocal(8029,axis)+headLocal(9271,axis))*.5;
  const cornerHeight = meanCorner(4) - .5*(headLocal(18638,4)+headLocal(8442,4));
  const cornerDepth = headLocal(18638,8)-meanCorner(8);
  assert.ok(cornerHeight < 9.5, 'corners stay close to the lip opening at '+i);
  assert.ok(cornerDepth < 23.2, 'corners do not recede too far at '+i);
  if (i===251) {
    const openingHeight = headLocal(18638,4)-headLocal(8442,4);
    assert.ok(cornerHeight > 5 && openingHeight > 9 && openingHeight < 12, 'preserve the open smile');
    assert.ok(headLocal(9986,8) > -5 && headLocal(19204,8) > -1, 'outer upper lip retains volume');
  }
  if (i===kiss) {
    assert.ok(cornerWidth > 37 && cornerWidth < 40, 'kiss keeps the lip corners apart');
    assert.ok(headLocal(12268,8)>21 && headLocal(8891,8)>19, 'both lips project forward');
    const seamGap = headLocal(18638,4)-headLocal(8442,4);
    assert.ok(seamGap > -.9 && seamGap < 0, 'lip contact without crushing the lower lip');
  }
  if (i===kissRelease) assert.ok(cornerWidth>41 && cornerWidth<47, 'gradual release into smile');
  for (const [k,v] of cheekVertices.entries()) {
    const [x,y,z] = restCheeks[k];
    const rise = headLocal(v,4)-y, advance = headLocal(v,8)-z;
    assert.ok(advance < 4.2 && rise < 8, 'excessive cheek movement on side '+k+' at '+i);
    if (i===245) {
      assert.ok(Math.abs(headLocal(v,0)-x) < 4.3, 'wide smile keeps the side profile');
      assert.ok(advance < 1.8, 'smile shapes do not double the forward motion');
    }
    if (i===compression) {
      assert.ok(advance > .3 && advance < 1.7, 'natural cheek depth during compression');
      assert.ok(rise > 4 && rise < 7, 'smile still lifts the cheek');
      assert.ok(frame[108+k] > .9 && frame[110+k] > .3, 'smiling eye wrinkle drivers retained');
    }
  }
  if (lipChecks.has(i)) {
    // At small openings the dry lower lip must sit in front of the incisors.
    // Compare the lip pad to the enamel along the head-local forward axis.
    const local = (v,axis) => skull[axis]*mesh[v*6] + skull[axis+1]*mesh[v*6+1] + skull[axis+2]*mesh[v*6+2];
    const pad = 8325, x = local(pad,0);
    const mouth = draws.findIndex((m,k) => k%4===0 && m===3);
    let front = -Infinity;
    for (let k=draws[mouth+1], end=k+draws[mouth+2]; k<end; ++k) {
      const v = indices[k];
      if (Math.abs(local(v,0)-x) < 1.5) front = Math.max(front,local(v,8));
    }
    assert.ok(Number.isFinite(front) && local(pad,8) > front + .45, 'lower lip clearance at '+i);
  }
  if (i===151) assert.ok(frame[103]>4 && frame[103]<6.5, 'partial smile opens at the centre');
  if (wideSmiles.has(i))
    assert.ok(cornerWidth>67, 'frontal smile stays wide through occlusion at '+i);
  if (i===227 || i===251 || i===lastSmile) assert.ok(cornerWidth > 61, 'full smile retained at '+i);
  if (i===227) assert.ok(guide[132] > guide[134]+1, 'independent corner travel at the turn');
  if (i===0 || i===heldSmile) assert.ok(guide.slice(132).every(x=>Math.abs(x)<.001), 'small smile unchanged');
  recordedLids.push(guide[13]);
  recordedLip.push(frame[103]);
  recordedTorso.push(mesh[top+2]);
  relativeHeight.push(frame[49]-mesh[25587*6+1]);
  for(const [p,q] of join) seam=Math.max(seam,Math.hypot(mesh[p]-mesh[q],mesh[p+1]-mesh[q+1],mesh[p+2]-mesh[q+2]));
  if(i%30===0) assert.ok(mesh.every(Number.isFinite));
}
assert.ok(range(recordedLids)>.97 && range(recordedLip)>6);
console.log('Shirt depth, skull depth and relative shoulder travel (mm)',range(recordedTorso),range(chestDepth),range(relativeHeight));
assert.ok(range(recordedTorso)>230 && range(recordedTorso)<425 && range(relativeHeight)>18);
assert.ok(range(chestDepth)>300 && range(chestDepth)<440,'controlled lean');
const closest=chestDepth.indexOf(Math.max(...chestDepth));
assert.ok(closest>=meta.regions[1].offset && closest<meta.regions[1].offset+meta.regions[1].count, 'close lean in second take');
assert.ok(seam<.25,'no gaps at the new idle neck seam');
for (const {offset,count:n} of meta.regions) {
  for (const edge of [offset,offset+n]) {
    const t=edge/24, a=guide.slice(),b=guide.slice();
    tracked((duration+t-1e-5)%duration,a,input,false);
    tracked(t+1e-5,b,input,false);
    assert.ok(a.every((x,j)=>Math.abs(x-b[j])<.02),'continuous bridge at '+edge);
  }
}
tracked(0,guide,input,false);
const firstIdle=guide.slice();
tracked(duration,guide,input,false);
assert.deepEqual(guide,firstIdle);
avatar_update(0);
const headBefore=skull.slice(0,16), gazeBefore=frame[56];
input[2]=.23;
avatar_update(0);
assert.deepEqual(skull.slice(0,16),headBefore);
assert.ok(Math.abs(frame[56]-gazeBefore)>.12);
console.log('Six expression takes passed',count,'frames. Maximum seam in mm',seam);

// A mip view must fit its parent even at odd and minimal canvas sizes.
assert.deepEqual(lensPyramid(1919,1079,26.975),{w:959,h:539,levels:4});
assert.deepEqual(lensPyramid(320,160,4),{w:160,h:80,levels:2});
assert.deepEqual(lensPyramid(1,1,.025),{w:1,h:1,levels:1});

assert.deepEqual(lensPyramid(3240,5760,96),{w:1620,h:2880,levels:5});
// VP8 uses even coded dimensions. Fit both portrait and landscape gates
// without forcing the welcome camera into the room's 16:9 crop.
assert.deepEqual(webcamSize(1920,1080),{width:1280,height:720});
assert.deepEqual(webcamSize(540,960),{width:720,height:1280});
for (const [w,h] of [[393,852],[1280,840],[720,960],[1708,960],[991,991]]) {
  const {width,height} = webcamSize(w,h);
  assert.ok(width%2===0 && height%2===0 && width<=1280 && height<=1280);
  assert.ok(Math.abs(width/height-w/h)<.005);
}

// Resolve the iris in the posed camera, including both profile directions.
function lensPose(index, yaw) {
  input[2] = yaw;
  tracked(index/24,guide,input,false);
  avatar_update(1/24);
  return focusTarget(frame,skull);
}
const axial = (x,y,z) => frame[3]*x + frame[7]*y + frame[11]*z + frame[15];
for (const yaw of [0,Math.PI/2,-Math.PI/2]) {
  const focus = lensPose(0,yaw);
  const irises = [48,52].map(i=>axial(...[0,1,2].map(j=>frame[i+j]+10*frame[i+j+8])));
  assert.ok(Math.abs(focus-Math.min(...irises))<.001,'near iris at yaw '+yaw);
}
function blurBehind(distance,stop) {
  optics(frame,distance,stop,1);
  return frame[114]*(1-frame[113]/(distance+100));
}
const openFocus = lensPose(0,0), normalBlur = blurBehind(openFocus,2.8);
assert.ok(Math.abs(blurBehind(openFocus,1.4)/normalBlur-2)<.001);
const closeFocus = lensPose(closest,0);
assert.ok(blurBehind(closeFocus,2.8)>normalBlur*1.5,'focus falls off faster in the lean');
for (const hz of [30,60,120]) {
  const follow = autofocus();
  assert.ok(Math.abs(follow(openFocus,0)-openFocus)<.001);
  for (let i=1;i<=hz/3;i++) {
    const next = follow(closeFocus,1000*i/hz);
    if (i===1) assert.ok(next>openFocus-40,'no instantaneous pull');
    if (i===hz/3) assert.ok(next>closeFocus && next<closeFocus+20,'settled focus');
  }
}
// Leave shadow space in front of the fringe during the closest lean.
const fringeZ = [0,1,2].reduce((z,j)=>z+frame[18+4*j]*(skull[12+j]+80*skull[8+j]),frame[30]);
assert.ok(fringeZ>.04 && fringeZ<1,'fringe inside flash shadow volume');
lensPose(closest,Math.PI);
let nearestSkin = Infinity;
for(let i=0;i<6*26050;i+=6) nearestSkin = Math.min(nearestSkin,axial(mesh[i],mesh[i+1],mesh[i+2]));
assert.ok(nearestSkin>frame[112] && nearestSkin-frame[112]<2.1,'rear shoulders inside skin coverage range');

// In the three-quarter smile these landmarks run from the high cheek to
// the mouth. A reversal along the outline produces a second visible bump.
lensPose(245,-.58);
const outline = [13520,13510,13509,11193,11185,11158].map(v => {
  const [x,y,z] = mesh.subarray(v*6,v*6+3);
  return (frame[0]*x + frame[4]*y + frame[8]*z + frame[12])/axial(x,y,z);
});
assert.ok(outline.every((x,i) => !i || x > outline[i-1]), 'continuous smiling cheek contour');

const track = buffer(10);
const lidGaps = () => [headLocal(2655,4)-headLocal(3238,4), headLocal(17824,4)-headLocal(17677,4)];
const lightPose = () => [...frame.slice(16,32), ...frame.slice(36,40)];
const roomRGB = () => frame.slice(64,100).filter((_,i)=>i%4!==3);
input.set([720,960,0,0,1]);
avatar_update(0);
const studioLamp = lightPose(), studioRoom = roomRGB();

// The dialogue starts seated and still. Claudia leans into the camera
// between the two lines, raising her shoulders and holding her breath.
const lightTrack = await readFile(new URL('./warning-light.bin',import.meta.url));
assert.equal(lightTrack.subarray(0,4).toString('ascii'),'CL4\0');
const surfaceKeys = gunzipSync(lightTrack.subarray(4));
const lightStride = 2048*35*4;
assert.equal(surfaceKeys.length,(warningDuration*12+1)*lightStride,'12 Hz light keys plus end support');
assert.ok(mesh.length/6 <= lightStride/4,'one address per model vertex');
// A rapid change in an individual key can make highlights pulse even
// when the projected skull is completely steady. Test the stored stops
// and specular response at the bridge, tip, brow, lip, chin and collar.
let specPeak = 0;
for (const vertex of [12953,12411,23736,5120,12269,15816,12107,4580,25551,25084,57568,64590]) {
  for (let j=lightStride+4*vertex;j<surfaceKeys.length-lightStride;j+=lightStride) {
    for(let k=j;k<j+4;k++) {
      const curve = surfaceKeys[k-lightStride]-2*surfaceKeys[k]+surfaceKeys[k+lightStride];
      assert.ok(Math.abs(curve)<=7,'exposure spike on vertex '+vertex);
    }
  }
}
for(let j=3;j<surfaceKeys.length;j+=4) specPeak=Math.max(specPeak,surfaceKeys[j]);
assert.ok(specPeak>32 && specPeak<255,'surface highlights retain headroom');
assert.equal(warningRate,24);
assert.equal(warningDuration,6);
input.set([640,360,0,0,1]);
input[9] = 3;
// Even during a seek, the filter footprint must fit inside the single
// still. The divider stays positive across the whole viewport, so corner
// bounds also hold through linear interpolation of consecutive matrices.
assert.equal(roomProjection.length,warningDuration*warningRate*8);
const roomImage = await readFile(new URL('./warning-room.png',import.meta.url));
assert.deepEqual([roomImage.readUInt32BE(16),roomImage.readUInt32BE(20)],[640,360]);
for (let k=0;k<roomProjection.length;k+=8) {
  const [a,b,c,d,e,f,g,h] = roomProjection.subarray(k,k+8);
  for (const x of [0,1]) for (const y of [0,1]) {
    const z = g*x+h*y+1;
    const u = (a*x+b*y+c)*640/z, v = (d*x+e*y+f)*360/z;
    assert.ok(z>0 && u>=4 && u<=636 && v>=4 && v<=356,'room overscan at pose '+k/8);
  }
}
// Track the visible shoulder line after projection, including the
// camera roll that used to make the two sides bob in opposite directions.
const shoulderY = vertex => {
  const clip = row => [0,1,2].reduce((s,j)=>s+mesh[6*vertex+j]*frame[4*j+row],frame[12+row]);
  return 180*(1-clip(1)/clip(3));
};
const dialogue = [];
for (let n=0; n<warningDuration*warningRate; n++) {
  const focus = warning(n/warningRate,input,track,guide);
  if (n < 22) assert.equal(guide[39],0,'no jaw drop before the first syllable');
  for (const [lo,hi] of [[0,83],[122,129],[131,136]]) {
    for(let k=lo;k<hi;k++) assert.equal(guide[k],Math.fround(warningTrack[n][9+k]),'keep face channel '+k+' at '+n);
  }
  avatar_update(1/warningRate);
  assert.ok(frame.every(Number.isFinite) && guide.every(Number.isFinite) &&
    Number.isFinite(focus) && focus > 0,'finite dialogue pose and focus at '+n);
  dialogue.push({focus, distance:track[3], head:Array.from(skull.slice(0,12)), gap:headLocal(18638,4)-headLocal(8442,4),
    lids:Math.max(...lidGaps()), blink:frame[75], shoulder:mesh[top+1],
    left:shoulderY(25551), right:shoulderY(25084)});
}
assert.ok(dialogue[0].gap < .3 && dialogue[25].gap > 10 && dialogue[41].gap < .3,
  'closed resting mouth and first consonant release');
assert.ok(dialogue[24].lids > 2 && dialogue[25].lids < .5 && dialogue[26].blink > .9 &&
  dialogue[34].lids > 6, 'blink on the first line');
assert.ok(dialogue[0].distance - dialogue[72].distance > 120 &&
  Math.abs(dialogue[0].shoulder - dialogue[72].shoulder) > 2, 'lean and shoulder movement');
const closing = dialogue.slice(88);
const midline = closing.map(p => (p.left+p.right)*.5);
const incline = closing.map(p => p.left-p.right);
assert.ok(range(midline)>11 && range(midline)<20, 'keep the closing lean restrained');
assert.ok(midline[26]>midline.at(-1)+6, 'shoulders ease back after the lean');
assert.ok(incline.slice(1).every((s,i)=>Math.abs(s-incline[i])<.8), 'steady shoulder line through the last phrase');
assert.ok(dialogue[61].focus - dialogue[61].distance > 8, 'focus trails the lean');
assert.ok(dialogue[105].gap > 10 && dialogue[114].gap > 9 &&
  dialogue[141].gap > 1 && dialogue[141].gap < 6, 'second phrase and release');
// Bound the second difference of the skull orientation, independent of
// the moving camera. Measure over the whole six seconds, including turns.
let curvature = 0;
for (let i=1;i<dialogue.length-1;i++) {
  const {head} = dialogue[i];
  curvature += Math.hypot(...head.map((value,k) =>
    dialogue[i-1].head[k]-2*value+dialogue[i+1].head[k]));
}
assert.ok(curvature/(dialogue.length-2)<.0055,'stable Warning head motion');
assert.ok(dialogue[92].gap>10 && dialogue[95].gap<.65 &&
          dialogue[102].gap<.9 && dialogue[104].gap>10,
          'preserve short closures between syllables');
// The sequence carries the seated pose. Switching the same tracked
// joints to the other handheld rig must leave both shoulders in place.
for (const n of [0,63,105,143]) {
  warning(n/warningRate,input,track,guide);
  avatar_update(0);
  const shoulders = mesh.slice(24414*6,26050*6);
  guide[85] = 2;
  avatar_update(0);
  assert.deepEqual(mesh.subarray(24414*6,26050*6),shoulders,'shared shoulder rig at frame '+n);
}
// Inspect quarter frames as well as output samples. A single reversal
// in the skull, zoom or aim can hide inside a low clip-wide average.
// Project rigid facial landmarks so blinks and speech have no effect.
const points = [[0,0,0],[55,30,-35],[-55,30,-35],[0,-100,0],[0,-30,-70]];
function screenLandmarks() {
  return points.flatMap(([x,y,z]) => {
    const world = [0,1,2].map(j=>skull[j]*x+skull[j+4]*y+skull[j+8]*z+skull[j+12]);
    const clip = k => world.reduce((s,v,j)=>s+frame[4*j+k]*v,frame[12+k]);
    return [320*clip(0)/clip(3),180*clip(1)/clip(3)];
  });
}
let prev, prev2;
const steps = 4;
for(let i=0;i<=(dialogue.length-1)*steps;i++) {
  warning(i/(steps*warningRate),input,track,guide);
  avatar_update(1/(steps*warningRate));
  const pose = [...skull.slice(12,15),...screenLandmarks()];
  if (prev2) {
    // At 640 x 360, in mm/frame² and pixels/frame² respectively.
    const end = i>115*steps;
    for(let j=0;j<pose.length;j++) {
      const accel = steps**2*Math.abs(pose[j]-2*prev[j]+prev2[j]);
      const limit = j<3 ? (end ? .25 : .95) : (end ? .4 : 1.1);
      assert.ok(accel<limit,'head motion spike at '+(i-1)/steps+' on axis '+j+' got '+accel);
    }
  }
  prev2=prev;
  prev=pose;
}
const deskLamp=lightPose();
const warningPose = guide.slice(), warningCamera = track.slice();
warning(0,input,track,guide);
assert.equal(warning(warningDuration,input,track,guide),dialogue[143].focus);
assert.deepEqual(guide,warningPose,'hold last dialogue pose after a seek');
assert.deepEqual(track,warningCamera,'hold last dialogue camera after a seek');
track[3] = 0;
input.set([720,960,0,0,1]);
avatar_update(0);
assert.deepEqual(frame.slice(0,16),camera,'restore the studio projection after Warning');
assert.deepEqual(lightPose(),studioLamp,'restore the studio lamp after Warning');
assert.deepEqual(roomRGB(),studioRoom,'restore the studio room light after Warning');
console.log('Warning timing, blink, dialogue, lean, focus, seek and exit passed');

// Cold Light has six cuts and an independent 30 fps clock.
{
assert.equal(coldRate,30);
assert.equal(coldDuration,12.3);
assert.equal(coldTrack.length,369);
assert.equal(track.length,9);
assert.ok((await readFile(new URL('./cold-window.jpg',import.meta.url))).length>5000);
input.set([962,720,0,0,1]);
input[9]=3;
input[12]=0;
const bones=buffer(11);
const keyFrames=[];
const windowAt=(t,dist=0)=>{
  const w=new Float32Array(18);
  sampleWindow(t,w,dist);
  return w;
};
assert.deepEqual(windowAt(2,6600),windowAt(10,6600),'standing camera holds the window still');
assert.ok(windowAt(8.6)[7]-windowAt(10.75)[7]>300,'the pan crosses the upright');
for (let i=0;i<369;i++) {
  const focus=cold(i/coldRate,input,track,guide);
  avatar_update(1/coldRate);
  assert.ok(Math.abs(focus-track[3]-1)<.001,'focal plane is 1 mm behind the tracking target');
  assert.ok(guide.every(Number.isFinite) && bones.every(Number.isFinite));
  assert.ok(frame.slice(0,40).every(Number.isFinite));
  for (let k=0;k<3;k++) {
    assert.ok(Math.abs(frame[36+k]*frame[39]-track[5+k])<.001,'project from the emitter');
  }
  assert.ok(track[6]>0 && track[8]>0);
  const wall=windowAt(i/30);
  assert.ok(wall.every(Number.isFinite) && wall[3]>0 && wall[17]>145);
  for (let k=0;k<3;k++) {
    assert.ok(Math.abs(frame[32+k]-wall[k])<.002,'wall projection follows camera '+i);
    assert.ok(Math.abs(frame[3+4*k]-wall[12+k])<.00001,'wall projection axis '+i);
  }
  const direct=(i>=47 && i<100) || (i>=117 && i<209) ||
    (i>=258 && i<324) || i>=352;
  const away=(i>=100 && i<=111) || (i>=209 && i<258) || (i>=324 && i<=349);
  if (direct || away) assert.equal(guide[127],Number(direct),'eye contact timing at '+i);
  if (i===240 || i===257) {
    assert.ok(Math.atan2(skull[8],skull[10])>1.3,'stay in profile until the cut');
  }
  // Check the rendered axes in world space without duplicating the rig's
  // per-eye calibration. Test both eyes, including the first frame of a cut.
  for (const eye of [48,52]) {
    const to=[0,1,2].map(j=>frame[32+j]-frame[eye+j]);
    const cosine=to.reduce((s,x,j)=>s+x*frame[eye+8+j],0)/Math.hypot(...to);
    if (direct && frame[75]<.2 && frame[79]<.2) {
      assert.ok(cosine>Math.cos(.18),'eyes near the lens at '+i);
      const pitch=r=>Math.asin(r.reduce((sum,x,j)=>sum+x*skull[4+j],0)/Math.hypot(...r));
      const axis=frame.slice(eye+8,eye+11);
      assert.ok(Math.abs(pitch(axis)-pitch(to))<.085,'vertical lens alignment at '+i);
    }
    if (i>=324 && i<347) {
      assert.ok(frame[eye+9]<to[1]/Math.hypot(...to)-.4,'downward glance at '+i);
    }
  }
  // Check both rims on the frontal smile and on the cut into the turn.
  // Relaxation should open the eye from below, without a startled brow.
  if (i===170 || i===258) {
    const rims=()=>[2655,3238,17824,17677].map(v=>headLocal(v,4));
    const contact=rims();
    guide[127]=0;
    avatar_update(0);
    const rest=rims();
    for (const k of [0,2]) {
      const drop=rest[k+1]-contact[k+1];
      assert.ok(drop>.33 && drop<.8,'lower lid travel at '+i+' was '+drop);
      assert.ok(Math.abs(rest[k]-contact[k])<.2,'stable upper lid at '+i);
    }
    guide[127]=1;
    avatar_update(0);
  }
  if ([60,120,147,170,191,240,258,285,321,335,355].includes(i)) {
    const yaw=input[2], previous=frame.slice(), head=skull.slice(0,16);
    input[2]+=.04;
    avatar_update(0);
    assert.deepEqual(skull.slice(0,16),head,'independent eye motion at '+i);
    for (const k of [56,60]) {
      const travel=previous[k]-frame[k];
      assert.ok(direct ? travel>.02 && travel<.06 : Math.abs(travel)<.001,
        'only follow the orbit during eye contact at '+i);
    }
    input[2]=yaw;
    avatar_update(0);
  }
  keyFrames.push({camera:track.slice(),pose:guide.slice(),arms:bones.slice(),lids:lidGaps()});
}
for(const cut of [100,158,209,258,324]){
  for (const [offset,index] of [[-.62,cut-1],[-.38,cut]]) {
    cold((cut+offset)/30,input,track,guide);
    assert.deepEqual(windowAt((cut+offset)/30),windowAt(index/30),'no wall blend across cuts');
    assert.deepEqual(track,keyFrames[index].camera,'no light or camera blend across cuts');
    assert.deepEqual(guide,keyFrames[index].pose,'no skeletal blend across cuts');
  }
}
for(const i of [367,0,68,295,258,296,140,318,368]) {
  cold(i===368 ? coldDuration : i/30,input,track,guide);
  avatar_update(0);
  assert.deepEqual(track,keyFrames[i].camera);
  assert.deepEqual(bones,keyFrames[i].arms);
}
assert.ok(Math.abs(keyFrames[296].arms[17]-keyFrames[278].arms[17])>.12,'far arm swings out');
assert.ok(Math.abs(keyFrames[296].arms[33]-keyFrames[278].arms[33])>.035,'near arm follows');
assert.ok(keyFrames[181].lids[0]<keyFrames[170].lids[0],'blink through smile');
assert.ok(keyFrames[349].lids[0]<keyFrames[335].lids[0] &&
    keyFrames[335].lids[0]<keyFrames[355].lids[0],'lid squeeze and lift on the last cut');
track[3] = 0;
input.set([720,960,0,0,1]);
avatar_update(0);
assert.deepEqual(frame.slice(0,16),camera,'restore the studio projection after Cold Light');
assert.deepEqual(lightPose(),studioLamp,'restore the studio lamp after Cold Light');
assert.deepEqual(roomRGB(),studioRoom,'restore the studio room light after Cold Light');
console.log('Cold Light camera, backdrop projection, lens contact, lamp, blink, arm tracking, cuts, seeking and exit passed');
// A direct switch from the skylight to the desk restores the lamp and gaze.
warning(1,input,track,guide);
avatar_update(0);
assert.deepEqual(track.slice(5),new Float32Array(4));
assert.equal(guide[85],3);
assert.deepEqual(lightPose(),deskLamp);
}
