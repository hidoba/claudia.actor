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
let noseHairs = 0, lipHairs = 0;
for (let i = 3; i < strands.length; i += 32) {
  const kind = strands[i];
  assert.ok([0, 1, 2].includes(kind));
  hairCounts[kind]++;
  if (kind === 0) {
    const root = strands[i + 8], tip = strands[i + 28];
    assert.ok(root >= 9 && root < 22 && tip < root, 'fine tapered vellus radius in micrometres');
    const [x,y,z] = [0,4,8].map(axis => [0,1,2].reduce((sum,k) =>
      sum+(strands[i+5+k]-pose[12+k])*pose[axis+k],0));
    if (y>-45 && y< -8 && z>13 && Math.abs(x)<15) noseHairs++;
    if (y>-58 && y< -47 && z>6 && Math.abs(x)<17) lipHairs++;
  }
}
assert.ok(hairCounts.every(n => n > 0), 'vellus, brows and lashes');
// The packed web groom keeps the bridge sparser than the upper lip.
assert.equal(hairCounts[0],27943,'use the web vellus once');
assert.deepEqual([noseHairs,lipHairs],[167,528],'retain the nose and upper lip groom after clearing the nostrils');
assert.equal(hairCounts[2],1841,'retain the studio lash groom');
const body = buffer(2);
let shoulders = 0;
for(let i=24414*4;i<body.length && body[i]<0;i+=4) {
  assert.ok(body[i]>=-1 && body[i+1]>=0 && body[i+1]<=1,'body UDIM coordinates');
  shoulders++;
}
assert.equal(shoulders,1636,'both shoulders have body UVs');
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
input.set([900,1200]);
input[8] = 1; // Explicit Portrait F reference camera, also in the performance build.
input[9] = 1;
step();
const camera = buffer(0);
for (const [offset,expected] of [[32,-1.17],[33,298.46596],[34,1973.18525]]) {
  assert.ok(Math.abs(camera[offset]-expected)<.001, 'Portrait F camera centre in mm');
}
assert.ok(Math.abs(camera[0]*450-5996)<.002, 'portrait focal length');
assert.ok(Math.abs(Math.hypot(camera[5],camera[9])*600-5996)<.002);
const project = ([x,y,z]) => {
  const q = [0,1,3].map(k=>x*camera[k]+y*camera[k+4]+z*camera[k+8]+camera[k+12]);
  return [450*(1+q[0]/q[2]),600*(1-q[1]/q[2])];
};
const at = project([0,0,0]);
assert.ok(Math.abs(at[0]-(450+5996*1.17/1995.29652))<.001);
assert.ok(Math.abs(at[1]-(600-5996*36.5206037/1995.29652))<.001);
for (const offset of [56,60]) assert.deepEqual([...camera.slice(offset,offset+3)],[0,0,1]);
const rest = vertices.slice();
const restHairs = strands.slice();
const fixed = pose.slice();
const flash = buffer(0).slice(36, 39);
for (let j = 0; j < 15; j++) {
  input[14] = 1 + j;
  input[15] = j % 2;
  step();
  assert.deepEqual(vertices, rest, 'no pose drift during exposure');
  const current = project([0,0,0]);
  const jitter = Math.hypot(current[0]-at[0],current[1]-at[1]);
  assert.ok(Math.abs(jitter - .73*Math.sqrt(j/15)) < .001);
  assert.equal(camera[95], 2 + j % 2);
}
input[14] = input[15] = 0;
input[2] = .7;
step();
assert.deepEqual(pose, fixed, 'orbit does not move the hair');
assert.deepEqual(buffer(0).slice(36,39), flash, 'studio flash is independent of the camera');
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
assert.ok(buffer(0)[103] > 10, 'open jaw');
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
const samples = [];
for (let i = 0; i < 36; i++) {
  avatar_update(1 / 60);
  assert.ok(pose.every(Number.isFinite));
  samples.push(pose.slice());
}
assert.ok(Math.abs(samples[0][16] - 1/60) < 1e-6, 'guide time step');
step();
assert.ok(vertices.some((v, i) => Math.abs(v - rest[i]) > 8), 'guide moves head');
// Compare the groom matrix to the actual posed left eye, independent of orbit.
for (let k = 0; k < 3; k++) {
  const eye = pose[k+12] - 31.33 * pose[k] - .26 * pose[k+4] - 14.60 * pose[k+8];
  assert.ok(Math.abs(eye - buffer(0)[48+k]) < .001, 'hair follows the skull');
}
// Actual central lid-margin vertices, in the unrotated skull frame.
// Test the rig's target-to-gaze path rather than forcing morph channels.
function lids(x,y,shut=0) {
  input[9]=3;
  guide.fill(0);
  guide[0]=1;
  guide.set([x,y,shut,shut],11);
  for (let i=0;i<42;i++) avatar_update(1/60);
  return [2638,3239,17824,17677].map(index=>[0,1].map(j=>
    [0,1,2].reduce((s,k)=>s+pose[4*j+k]*(vertices[index*6+k]-pose[12+k]),0)));
}
const centre=lids(0,.091), up=lids(0,.331), down=lids(0,-.149);
const left=lids(-.3,.091), right=lids(.3,.091);
const highBlink=lids(0,.33,1), lowBlink=lids(0,-.2,1);
for (const i of [0,2]) {
  const aperture = sample=>sample[i][1]-sample[i+1][1];
  assert.ok(aperture(up)>aperture(centre)+.45 && aperture(down)<aperture(centre)-.65,'gaze changes visible height');
  for(const k of [i,i+1]) {
    const shift=right[k][0]-left[k][0];
    assert.ok(shift>.18 && shift<1.15,'small lateral lid follow');
    assert.ok(Math.hypot(...highBlink[k].map((x,j)=>x-lowBlink[k][j]))<.025,'no gaze leakage through closed lids');
  }
}
guide.fill(0);
input[9] = 1;
step();
assert.deepEqual(vertices, rest);
assert.deepEqual(strands, restHairs);
assert.deepEqual(pose, fixed);
// CPU and GPU fibre paths must share all skin anchors and the same pose.
const rootWords = buffer(9,Uint32Array);
assert.equal(rootWords.length,36*(strands.length/32));
for (let i=0;i<rootWords.length;i+=36) {
  for (const k of [32,33,34]) assert.ok(rootWords[i+k]<count);
  assert.equal(rootWords[i+35],0);
}
instance.exports.avatar_gpu_fibres(1);
input[9]=3;
guide[0]=1;
guide[2]=.25;
avatar_update(1/60);
assert.ok(vertices.some((x,i)=>x!==rest[i]),'the head moved');
assert.deepEqual(strands,restHairs,'skip CPU fibre deformation');
instance.exports.avatar_gpu_fibres(0);
assert.ok(strands.some((x,i)=>x!==restHairs[i]),'CPU recovery restores fibres even while paused');
guide.fill(0);
input[9]=1;
avatar_update(1/60);
assert.deepEqual(strands,restHairs);
console.log('Claudia WebAssembly passed with', count, 'vertices and', indices.length / 3, 'triangles');

if (process.argv[3]) {
  const { hairBudget, startupDensity, sampleGroom, trimBobTips, ribbonIndex, cropBounds, bakeVolume, curveMasks, curveLod } = await import('./groom.js');
  const detail = curveLod(true);
  assert.equal(detail(1.4, false), true);
  assert.equal(detail(1.6, true), false, 'portraits always use full curves');
  assert.equal(detail(1.6, false), true, 'capture preserves the live detail threshold');
  assert.equal(detail(1.7, false), false);
  assert.equal(detail(1.6, false), false);
  assert.equal(curveLod(false)(1.2, false), false, 'fixed detail stays full');
  const strands = startupDensity();
  assert.equal(strands.percent, 100);
  assert.equal(startupDensity(25).percent, 100);
  assert.deepEqual(strands.levels, [30, 50, 75, 100]);
  for (const n of strands.levels) {
    assert.equal(startupDensity(n).percent, n);
    strands.select(n);
    strands.select(45);
    assert.equal(strands.percent, n);
  }
  // Match the FPS counter's completed frames, independent of GPU latency.
  const automatic = startupDensity();
  let end = 0;
  function runFrames(choice, count, fps, autoScale = true) {
    for (let i=0; i<count; i++) choice.sample(end += 1000/fps,autoScale);
    return [choice.percent, choice.scaleLimit];
  }
  assert.deepEqual(runFrames(automatic,180,15), [100,1], '15 FPS keeps every strand');
  end += 600;
  assert.deepEqual(runFrames(automatic,180,60), [100,1], 'one slow frame cannot lower density');
  automatic.reset();
  end += 30000;
  assert.deepEqual(runFrames(automatic,40,10), [100,1], 'warm up after a hidden tab');
  assert.deepEqual(runFrames(automatic,1,10), [75,1]);
  assert.deepEqual(runFrames(automatic,24,10), [50,1]);
  assert.deepEqual(runFrames(automatic,60,25), [50,1], 'stop reducing after recovery');
  assert.deepEqual(runFrames(automatic,24,10), [30,1]);
  assert.deepEqual(runFrames(automatic,60,10,false), [30,1], 'Native stays native');
  assert.deepEqual(runFrames(automatic,24,10), [30,.4]);
  assert.deepEqual(runFrames(automatic,72,10), [30,.3], 'Auto bottoms out at 30%');
  automatic.select(100);
  assert.deepEqual(runFrames(automatic,120,10), [100,1], 'respect a manual choice');
  assert.deepEqual(runFrames(startupDensity(75),120,10), [75,1], 'respect a URL choice');
  assert.deepEqual(runFrames(startupDensity(30),120,10), [30,.3], '30% still allows Auto scaling');
  assert.equal(hairBudget(.5)(0,0), .5, 'phone starts at half resolution before timing data arrives');
  const budget = hairBudget();
  let time = 0, resolution;
  function simulate(ms, cost, frames) {
    for (let i=0; i<frames; ++i) {
      resolution = budget(time += ms, cost);
      assert.ok(resolution >= .5 && resolution <= 1);
    }
    return resolution;
  }
  assert.equal(simulate(1000/30, 7, 120), 1, 'a capped display alone preserves full hair');
  assert.equal(simulate(1000/30, 30, 150), .5, 'sustained GPU pressure reduces the scalp buffer resolution');
  assert.equal(simulate(2500, 7, 1), .5, 'a hidden tab resets the measurement');
  assert.equal(simulate(1000/60, 8, 540), 1, 'headroom restores the full groom');

  for (let i=0; i<10; i++) {
    simulate(1000/120, 9.5, 9);
    simulate(1000/60, 9.5, 1);
  }
  assert.ok(resolution<1, 'a skipped refresh every tenth frame on a busy 120 Hz display reduces hair resolution');
  assert.equal(simulate(1000/120, 5, 360), 1, 'restore full resolution on fast displays');

  // A single cheap completion each window must neither hide sustained
  // pressure nor trigger repeated allocation of a larger hair layer.
  const mixed = hairBudget();
  let level = 1, switches = 0, clock = 0;
  for (let i=0; i<600; i++) {
    const busy = level===1;
    clock += 1000/(busy ? 48 : 60);
    const next = mixed(clock, i%25===0 ? 6 : busy ? 20 : 11);
    if (level!==next) switches++;
    level = next;
  }
  assert.equal(level,.875);
  assert.equal(switches,1,'hold the stable level through isolated cheap frames');
  // If an attempted upgrade overloads the GPU, stay at the working
  // resolution for the next several measurement windows.
  const borderline = hairBudget();
  level=1;
  switches=clock=0;
  for (let i=0; i<600; i++) {
    clock += 1000/(level===1 ? 48 : 60);
    const next = borderline(clock, level===1 ? 20 : 9);
    if (level!==next) switches++;
    level=next;
  }
  assert.equal(switches,3,'one failed increase followed by a cooldown');
  assert.equal(level,.875);
  for (let i=0; i<600; i++) level=borderline(clock+=1000/60,8);
  assert.equal(level,1,'recover after sustained headroom');

  const data = await readFile(process.argv[3]);
  const { bobDynamics } = await import('./hair-dynamics.js');
  const full = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
  const mobile = await readFile(process.argv[4]);
  const phone = mobile.buffer.slice(mobile.byteOffset, mobile.byteOffset + mobile.byteLength);
  const dynamics = bobDynamics(full,19,41);
  const small = bobDynamics(phone,13,29);
  assert.deepEqual(small.slots, dynamics.slots, 'same guide for every strand');
  for (const pose of samples) small.advance(pose);
  const lag = Math.max(...samples.map(s => dynamics.advance(s)));
  assert.deepEqual(small.values, dynamics.values, 'same roots, midpoints, tips and guide motion');
  assert.ok(lag > .0001 && lag < .0316, 'ends follow the guide with bounded lag ' + lag);
  for (const a of [-.40,.40]) {
    const p = new Float32Array(24);
    p.set([Math.cos(a),Math.sin(a),0,0,-Math.sin(a),Math.cos(a),0,0,0,0,1,0,0,0,0,1,1/60]);
    let settled;
    for (let k=0;k<120;k++) settled=dynamics.advance(p);
    assert.ok(settled>.014 && settled<.0316, 'long locks hang when tilted ' + settled);
    assert.ok(Math.abs(dynamics.advance(p)-settled) < 1e-5, 'stationary head settles');
  }
  assert.ok(dynamics.values.every(Number.isFinite));
  assert.ok(dynamics.slots.every(i=>i<252), 'guide IDs fit in the low byte');
  assert.equal(dynamics.values.length,252*16);
  // Compare the guide-weighted estimate with a direct average over strands.
  const moving = fixed.slice();
  moving[16]=-1;
  small.advance(moving);
  moving[16]=1/60;
  assert.equal(small.speed,0,'reset clears motion filtering');
  moving[12]+=2;
  small.advance(moving);
  let speed=0;
  const occupied=new Set();
  for(const id of small.slots.subarray(1)) {
    occupied.add(id);
    speed+=small.values[id*16+7];
  }
  assert.ok(speed>0);
  assert.equal(small.speed,Math.min(1,2*speed/(small.slots.length-1)));
  for(let i=0;i<small.values.length;i+=16) {
    if(!occupied.has(i/16)) assert.equal(small.values[i+7],0,'empty guides stay at rest');
  }
  // The same guide storage and physical response persist for the full
  // shot. A seek clears motion even at the offline recording rate.
  for (const hz of [60,216]) {
    const bob = bobDynamics(full,19,41);
    const head = fixed.slice(), guides = bob.values;
    let swing = 0;
    for(let i=0;i<6*hz;i++) {
      head[16]=i ? 1/hz : -1;
      head[12]=fixed[12]+2*Math.sin(2*Math.PI*4*i/hz);
      bob.advance(head);
      assert.equal(bob.values,guides);
      if (i>=5*hz) swing=Math.max(swing,bob.speed);
    }
    assert.ok(swing>0,'the bob still responds through the last second at '+hz+' Hz');
    head[16]=-1;
    bob.advance(head);
    assert.equal(bob.speed,0,'seek clears the swing');
  }

  // A posed body must be able to deflect the falling tips independently
  // of the camera. The two paths differ only in the contact input.
  const contact=bobDynamics(full,19,41), free=bobDynamics(full,19,41);
  const p=fixed.slice();
  p[16]=1/60;
  const raised=rest.slice();
  for(const id of [1142,21424,482,68]) raised[id*6+1]+=65;
  for(let i=0;i<36;i++) {
    assert.ok(contact.advance(p,raised)<.032,'contact stays within the maximum swing');
    free.advance(p);
  }
  assert.ok(contact.values.every(Number.isFinite),'finite motion after collision');
  assert.ok(contact.values.some((x,i)=>i%16===5 && Math.abs(x-free.values[i])>.0001),
    'the raised shoulder displaces the tips');
  for(let i=3;i<contact.values.length;i+=4)assert.ok(contact.values[i]>=0 && contact.values[i]<=1);

  const [,n,wisps,clip] = new Uint32Array(full,0,4);
  assert.deepEqual([n,wisps,clip], [91461,7725,1344]);
  assert.ok(mobile.subarray(16,16+12*clip).equals(data.subarray(16,16+12*clip)), 'same clip and pin');
  function checkCut(blob, magic, controls, points, hair) {
    assert.deepEqual([...new Uint32Array(blob,0,4)], [magic,n,wisps,clip]);
    assert.equal(blob.byteLength,16+12*clip+8*(n*controls[0]+wisps*controls[1]));
    const out = new ArrayBuffer(12*(clip+n*points[0]+wisps*points[1]));
    sampleGroom(blob, out, controls, points, hair.slots);
    trimBobTips(out, blob, points, hair.slots);
    assert.ok(Buffer.from(out,0,12*clip).equals(data.subarray(16,16+12*clip)));
    const axis = new Int8Array(out), bytes = new Uint8Array(out);
    const kinds = new Set();
    for (let i=0; i<clip; i++) kinds.add(bytes[i*12+7] & 3);
    let at = clip*12;
    for (let i=1; i<=n+wisps; i++) {
      kinds.add((hair.slots[i] >> 8) & 3);
      assert.equal(bytes[at+7] | bytes[at+11]<<8, 0, 'anchored root');
      for (let j=0; j<points[+(i>n)]; j++,at+=12) {
        const x=axis[at+8], y=axis[at+9], z=axis[at+10];
        assert.ok(Math.abs(Math.sqrt(x*x+y*y+z*z)-127)<1, 'unit tangent');
      }
      assert.equal(bytes[at-5] | bytes[at-1]<<8, 65535, 'complete tip');
    }
    assert.equal(at, out.byteLength);
    assert.deepEqual(kinds, new Set([0,1,2,3]), 'black hair, copper, star and pin');
    const before=bytes.slice();
    bakeVolume(blob,out,controls);
    assert.deepEqual(bytes.subarray(0,clip*12),before.subarray(0,clip*12));
    let min=63,max=0;
    for(let i=clip*12;i<bytes.length;i+=12) {
      const packed=(bytes[i+7]|bytes[i+11]<<8);
      const old=(before[i+7]|before[i+11]<<8)/65535;
      assert.ok(Math.abs((packed>>6)/1023-old)<.00049,'bend error is below half a step');
      min=Math.min(min,packed&63);
      max=Math.max(max,packed&63);
    }
    assert.ok(min<10 && max>45,'both shaded and exposed knots');
    if(points[0]===55) {
      const masks=curveMasks(out,clip,n);
      assert.equal(masks.length,n);
      for(const mask of masks) {
        let last=-1;
        for(let k=0;k<43;k++) {
          const block=Math.min(12,Math.floor(k/3));
          const skip=(mask>>2*block)&3;
          const point=k+block+Number(block<12 && k-3*block>=skip);
          assert.ok(point>last && point<=last+2);
          if(k>=36)assert.equal(point,k+12,'all tip samples retained');
          last=point;
        }
      }
    }
    const pool=Math.ceil(n*(points[0]===55 ? .76 : .68));
    const slots=hair.slots.slice(), order=ribbonIndex(out,slots,clip,n,points,pool);
    for(let i=1;i<slots.length;i++){
      assert.equal(slots[i]&0xffffff,hair.slots[i]);
      assert.ok((slots[i]>>>16)&255,'every curve has a length');
      assert.ok(slots[i]>>>24,'every curve has a culling bound');
    }
    const frame=buffer(0).slice(), head=pose.slice();
    cropBounds(frame,head,.031,.3);
    assert.ok(head[18]>=62 && head[22]>0 && head[23]>0);
    for (const fraction of [1,.75,.5,.3,1]) {
      const active=Math.round(pool*fraction);
      const ids=order(frame,head,active);
      assert.equal(ids.length,active);
      assert.equal(new Set(ids).size,active);
      assert.ok(ids.every(id=>id>0 && id<=active),'sort stays inside the selected prefix');
      assert.equal(order(frame,head,active),null,'no repeated order upload');
    }
    frame[11]*=-1;
    assert.ok(order(frame,head,pool),'orbit updates the order');
    console.log('Studio cut passed with', n+wisps, 'curves and', out.byteLength, 'ribbon bytes');
  }
  checkCut(full, 0x36424f42, [19,41], [55,81], dynamics);
  checkCut(phone, 0x37424f42, [13,29], [15,23], small);
  for (let i=1;i<small.slots.length;i++) {
    assert.equal(small.slots[i]&65535, dynamics.slots[i]&65535, 'same strand materials and motion guides');
    // Fewer points cut the corners of a curl, by 2% or so.
    const a=small.slots[i]>>>16, b=dynamics.slots[i]>>>16;
    assert.ok(Math.abs(a-b)<=1+.06*b, `same strand length ${a} ${b}`);
  }
}
