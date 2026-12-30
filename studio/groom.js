// Track the display cadence as well as mean FPS. A 120 Hz screen can
// miss regular presents even while the average is well above 60 FPS.
export function hairBudget(initial = 1) {
  let fraction = initial;
  const intervals = [], costs = [];
  let start, previous, spare = 0;
  let raisedAt = -Infinity, blockedScale = Infinity, retryAt = 0;
  return (now, cost) => {
    if (previous === undefined || now - previous > 500) {
      start = previous = now;
      intervals.length = costs.length = spare = 0;
      raisedAt = -Infinity;
      retryAt = 0;
      return fraction;
    }
    intervals.push(now - previous);
    previous = now;
    costs.push(cost);
    const elapsed = now - start;
    if (elapsed >= 800) {
      // A low percentile rejects both isolated short callbacks and dropped
      // frames. Only change resolution under sustained GPU pressure.
      intervals.sort((a,b) => a-b);
      const period = Math.min(1000/60, Math.max(1000/240, intervals[Math.floor(intervals.length*.2)]));
      const ms = elapsed / intervals.length;
      const late = intervals.filter(dt => dt > period*1.5).length;
      // A single cheap frame is a poor predictor of sustained headroom.
      // Account for the next layer's pixel count before reallocating it.
      costs.sort((a,b) => a-b);
      const light = costs[Math.floor(costs.length*.25)];
      const heavy = costs[Math.floor(costs.length*.75)];
      const next = Math.min(1, fraction + .125);
      const projected = heavy * (next/fraction)**2;
      if ((ms > period*1.11 || late > intervals.length*.07) && light > period*.78) {
        // A failed increase means this size is marginal. Leave lower
        // levels available while it cools down to avoid repeated rebuilds.
        if (now - raisedAt < 1800) {
          blockedScale = fraction;
          retryAt = now + 12000;
        }
        raisedAt = -Infinity;
        fraction = Math.max(.5, fraction - (ms > period*1.56 ? .25 : .125));
        spare = 0;
      } else if (next > fraction && (next < blockedScale || now >= retryAt)
                 && ms < period*1.065 && projected < period*.82) {
        if (++spare >= 2) {
          fraction = next;
          raisedAt = now;
          spare = 0;
        }
      } else spare = 0;
      start = now;
      intervals.length = costs.length = 0;
    }
    // Quantized sizes avoid reallocating the hair buffers on every frame.
    return fraction;
  };
}

import { bobDynamics } from './hair-dynamics.js';

const fullSamples = [39, 150], compactSamples = [11, 23];
const BOB2 = 0x32424f42, BOB3 = 0x33424f42;

// Keep every strand, its root, tip, midpoint, material and guide assignment.
// Only the number of longitudinal samples changes. Points are three packed u32s.
export function compactGroom(source) {
  const [magic, count, wisps, clip] = new Uint32Array(source, 0, 4);
  if (magic !== BOB2 || source.byteLength !== 16 + 12*(clip + count*fullSamples[0] + wisps*fullSamples[1]))
    throw Error('Invalid source groom');
  const src = new Uint32Array(source);
  const out = new Uint32Array(4 + 3*(clip + count*compactSamples[0] + wisps*compactSamples[1]));
  let offset = 4 + 3*clip, dest = offset;
  out.set(src.subarray(0, offset));
  out[0] = BOB3;
  for (const [group, strands] of [count, wisps].entries()) {
    const n = fullSamples[group], m = compactSamples[group];
    const offsets = Array.from({length:m}, (_,j) => 3*Math.round(j*(n-1)/(m-1)));
    for (let i=0; i<strands; i++,offset+=3*n) {
      for (let j=0; j<m; j++) {
        const k = offset + offsets[j];
        out[dest++] = src[k];
        out[dest++] = src[k+1];
        out[dest++] = src[k+2];
      }
    }
  }
  return out.buffer;
}

// The cut and guide assignments are immutable. Only the guide bends change.
export async function createGroom(device, { packet, pipeline, scene, shadowLayout, bind, pose, vertexStream, pairLayout, mobile }) {
  let blob = await packet.arrayBuffer();
  // Local Zig builds ship just the full groom. Pages precomputes the smaller file.
  if (mobile && new Uint32Array(blob,0,1)[0] === BOB2) blob = compactGroom(blob);
  const [magic, count, wisps, clip] = new Uint32Array(blob, 0, 4);
  const [shortPoints, longPoints] = mobile ? compactSamples : fullSamples;
  if (magic !== (mobile ? BOB3 : BOB2) || !count || !wisps || !clip || clip % 3 ||
      blob.byteLength !== 16 + (count * shortPoints + wisps * longPoints + clip) * 12) throw Error('Invalid studio cut');
  const data = device.createBuffer({ label: 'Bob, copper fringe and clip',
    size: blob.byteLength - 16, usage: GPUBufferUsage.STORAGE, mappedAtCreation: true });
  new Uint8Array(data.getMappedRange()).set(new Uint8Array(blob, 16));
  data.unmap();
  const hair = bobDynamics(blob, shortPoints, longPoints);
  const dynamics = device.createBuffer({label: 'Hanging bob guides and strand slots',
    size: hair.values.byteLength + hair.slots.byteLength, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST});
  device.queue.writeBuffer(dynamics,hair.values.byteLength,hair.slots);
  const layout = ['uniform', 'read-only-storage', 'read-only-storage'].map((type, binding) =>
    ({ binding, visibility: GPUShaderStage.VERTEX, buffer: { type } }));
  const group = bind(layout, { buffer: pose }, { buffer: data }, { buffer: dynamics });
  const shader = { file: 'groom', constants: { SHORT: count, CLIP: clip, SHORT_POINTS: shortPoints, LONG_POINTS: longPoints } };
  const full = { ...scene, ...shader, layouts: [...scene.layouts, layout] };
  const strips = { primitive: { topology: 'triangle-strip' } };
  const over = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' };
  const targets = scene.targets.map(({ format }) => ({ format, blend: { color: over, alpha: over }, writeMask: 7 }));
  const format = scene.targets[0].format;
  const layer = { ...full, entry: 'fs_layer', targets: [{format}] };
  const lensLayer = { ...layer, entry:'fs_layer_lens', targets:[{format},{format:'r16float'}] };
  function cut(descriptor, fine) {
    return Promise.all([
      pipeline(descriptor),
      pipeline({ ...descriptor, ...strips }),
      pipeline({ ...descriptor, ...strips, targets: fine, depthStencil: { ...scene.depthStencil, depthWriteEnabled: false },
        constants: { ...shader.constants, FINE: 1 } }),
    ]);
  }
  // Auto resolution redraws opaque depth in the scalp pass. Its
  // pipeline must match every colour target even with writes disabled.
  const occluder = targets => pipeline({ ...scene, file:'groom_depth', buffers:[vertexStream],
    targets:targets.map(t=>({...t,writeMask:0})) });
  const strengths = [0, .56, .94];
  const [native, scaled, focused, shadow, occlude, occludeLens, composites] = await Promise.all([
    cut(full, targets),
    cut(layer, [{format, blend: {color: over, alpha: over}}]),
    cut(lensLayer, lensLayer.targets.map(t => ({...t, blend:{color:over,alpha:over}}))),
    pipeline({ ...shader, ...strips, layouts: [shadowLayout, layout],
      constants: { ...shader.constants, SHADOW: 1 }, depthStencil: scene.depthStencil }),
    occluder(layer.targets), occluder(lensLayer.targets),
    Promise.all(strengths.map(strength => pipeline({
      file: 'sss', entry: 'fs_groom', layouts: [...scene.layouts, pairLayout],
      constants: { STUDIO: 1, GROOM_FILTER: strength },
      targets: [{ format, blend: { color: over, alpha: over } },
        { format, blend: { color: over, alpha: { ...over, srcFactor: 'zero' } } }] }))),
  ]);

  const section = document.createElement('section');
  section.id = 'groom';
  section.innerHTML = '<h2>Hair resolution</h2><div class="line"></div><small></small>';
  const buttons = section.querySelector('div'), info = section.querySelector('small');
  const initial = mobile ? .5 : 1;
  let budget = hairBudget(initial), scale = initial;
  for (const label of ['Auto','Native']) {
    const button = document.createElement('button');
    button.textContent = label;
    button.setAttribute('aria-pressed', label === 'Auto');
    button.onclick = () => {
      budget = label === 'Auto' ? hairBudget(initial) : null;
      scale = budget ? initial : 1;
      for (const b of buttons.children) b.setAttribute('aria-pressed', b === button);
    };
    buttons.append(button);
  }
  document.querySelector('#groom')?.remove();
  document.querySelector('#panel').append(section);

  let filter = 1;
  const smoothing = document.createElement('section');
  smoothing.id = 'groom-filter';
  smoothing.innerHTML = '<h2>Hair anti-aliasing</h2><div class="line" role="group" aria-label="Hair anti-aliasing"></div>';
  const choices = smoothing.lastElementChild;
  for (const [level, label] of ['Off', 'Low', 'High'].entries()) {
    const button = document.createElement('button');
    button.textContent = label;
    button.setAttribute('aria-pressed', level === filter);
    button.onclick = () => {
      filter = level;
      for (const b of choices.children) b.setAttribute('aria-pressed', b === button);
    };
    choices.append(button);
  }
  document.querySelector('#groom-filter')?.remove();
  section.after(smoothing);

  function stripsFor(pass, points, count, first) {
    // Bound the vertex workload of individual draws on the phone.
    const batch = mobile ? 2048 : count;
    for (let i=0; i<count; i+=batch) pass.draw(2*points, Math.min(batch,count-i), 0, first+i);
  }
  function strands(pass, [accessory, core, veil]) {
    pass.setPipeline(accessory);
    pass.setBindGroup(1, group);
    pass.draw(clip);
    pass.setPipeline(core);
    const solid = Math.ceil(count * .62);
    stripsFor(pass, shortPoints, solid, 1);
    pass.setPipeline(veil);
    stripsFor(pass, shortPoints, count - solid, 1 + solid);
    stripsFor(pass, longPoints, wisps, 1 + count);
  }

  // Only allocate a separate layer for resampling or filtering. At native
  // resolution with the filter off, strands go straight into the scene.
  const surfaces = [];
  let width, height, desc, inputs, sceneTargets, lensLayerActive, lensInputs;
  function resize(w,h,forLens) {
    if (w === width && h === height && forLens === lensLayerActive) return;
    lensLayerActive = forLens;
    width = w;
    height = h;
    for (const surface of surfaces) surface.destroy();
    surfaces.length = 0;
    desc = inputs = lensInputs = null;
    // After scene resolve the colour attachment can be cleared and reused.
    // Only opaque surfaces wrote scene depth, matching the occlusion pass.
    const shared = w === sceneTargets.width && h === sceneTargets.height;
    sceneTargets.depth.depthStoreOp = shared || forLens ? 'store' : 'discard';
    if (!w) return;
    function target(format, sampleCount, usage = 0) {
      const tex = device.createTexture({label:'Full groom',size:[w,h],sampleCount,format,
        usage:GPUTextureUsage.RENDER_ATTACHMENT | usage});
      surfaces.push(tex);
      return tex.createView();
    }
    const aa = scene.multisample.count;
    const scratch = format => target(format, aa, GPUTextureUsage.TRANSIENT_ATTACHMENT ?? 0);
    const attachment = (format, resolved, sharedView) => aa === 1
      ? { view:resolved, loadOp:'clear', storeOp:'store' }
      : { view:sharedView ?? scratch(format), resolveTarget:resolved, loadOp:'clear', storeOp:'discard' };
    const depth = shared ? sceneTargets.depth.view : scratch(scene.depthStencil.format);
    const resolved = target(format, 1, GPUTextureUsage.TEXTURE_BINDING);
    desc = {label:'Scalp hair',colorAttachments:[attachment(format, resolved, shared ? sceneTargets.color : null)],
      depthStencilAttachment:{view:depth,
        depthClearValue:1,depthLoadOp:shared ? 'load' : 'clear',depthStoreOp:'discard'}};
    if (forLens) {
      const radius = target('r16float',1,GPUTextureUsage.TEXTURE_BINDING);
      desc.colorAttachments.push(attachment('r16float', radius));
      lensInputs = {color:resolved,radius,pose};
    } else inputs = bind(pairLayout,resolved,resolved);
  }
  return {
    pose,
    setScene(w,h,color,depth) {
      sceneTargets = { width:w, height:h, color, depth };
      // A new canvas can reuse the same pixel size as the previous hair layer.
      width = undefined;
    },
    get lensInputs() { return lensInputs; },
    prepare(w,h,plate,head,forLens = false) {
      hair.advance(head);
      device.queue.writeBuffer(dynamics,0,hair.values);
      const factor = plate ? 1 : scale;
      const x = Math.ceil(w*factor), y = Math.ceil(h*factor);
      // Even at native resolution DOF needs the fine strands' opacity.
      const separate = !plate && (forLens || factor < 1 || filter !== 0);
      head[20] = plate ? 0 : strengths[filter];
      resize(separate ? x : 0, separate ? y : 0, forLens);
      if (!plate) {
        const text = x+' × '+y+' px · '+Math.round(100*scale)+'% render scale';
        if (info.textContent !== text) info.textContent = text;
      }
      return y/h;
    },
    timing(now, cost) {
      if (budget && !document.hidden) scale = budget(now,cost);
    },
    shadow(pass) {
      pass.setPipeline(shadow);
      pass.setBindGroup(1, group);
      stripsFor(pass, shortPoints, Math.ceil(count / 5), 1);
      stripsFor(pass, longPoints, Math.ceil(wisps / 5), 1 + count);
    },
    renderLayer(encoder, sceneBindings, vertices, indices, opaque) {
      if (!desc) return;
      const pass = encoder.beginRenderPass(desc);
      pass.setBindGroup(0, sceneBindings);
      if (desc.depthStencilAttachment.depthLoadOp === 'clear') {
        pass.setPipeline(lensInputs ? occludeLens : occlude);
        pass.setVertexBuffer(0,vertices);
        pass.setIndexBuffer(indices,'uint32');
        for (const part of opaque) pass.drawIndexed(part.count,1,part.first);
      }
      strands(pass,lensInputs ? focused : scaled);
      pass.end();
    },
    draw(pass) {
      if (!desc) strands(pass, native);
    },
    composite(encoder, resolvedTargets, sceneBindings) {
      if (!desc) return;
      const pass = encoder.beginRenderPass(resolvedTargets);
      pass.setPipeline(composites[filter]);
      pass.setBindGroup(0, sceneBindings);
      pass.setBindGroup(1, inputs);
      pass.draw(3);
      pass.end();
    },
  };
}
