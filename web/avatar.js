// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Browser host: feeds the WASM core, uploads what it animates and runs the passes in ENGINE.md.
import { compile } from './compile.js';

const canvas = document.querySelector('canvas');
const button = document.querySelector('#mic');

const SAMPLES = 4;
const HDR = 'rgba16float';
const FRAME = 0, VERTICES = 1, STATICS = 2, INDICES = 3, DRAWS = 4, STRANDS = 5, INPUT = 6, GUIDE = 7, GROOM = 8; // avatar_buffer kinds
const STRAND_BYTES = 128;
const TEAR = 2;
const MATERIALS = [['skin', 'fs'], ['eye', 'fs'], ['eye', 'fs_tear'], ['mouth', 'fs'], // indexed by types.Material
  ['clothes', 'fs_leather'], ['clothes', 'fs_shirt'], ['clothes', 'fs_metal']];
const LIT = ['background', 'skin', 'eye', 'mouth', 'clothes', 'hair']; // files that also use lighting.wgsl
const SHADERS = ['shadow', ...LIT, 'sss', 'post'];
const withGroom = document.documentElement.hasAttribute('data-groom');
if (withGroom) SHADERS.push('groom');
const studio = document.documentElement.dataset.portrait === 'claudia';
const TEXTURES = studio ? [[4, 'skin-albedo', '-srgb'], [5, 'skin-detail', ''], [8, 'enamel', '-srgb'],
  [9, 'skin-micro', ''], [10, 'eye', '-srgb']] : [[4, 'skin-albedo', '-srgb'], [5, 'skin-detail', ''], [6, 'background', '-srgb'], // by binding
  [8, 'clothes-albedo', '-srgb'], [9, 'clothes-detail', ''], [10, 'eye', '-srgb']];

// Fills a mip level from the one above, or level 0 of a detail map from its four gray images.
const FILL_SHADER = `
@group(0) @binding(0) var a: texture_2d<f32>;
@group(0) @binding(1) var b: texture_2d<f32>;
@group(0) @binding(2) var c: texture_2d<f32>;
@group(0) @binding(3) var d: texture_2d<f32>;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  return vec4f(f32(i & 1u) * 4.0 - 1.0, f32(i >> 1u) * 4.0 - 1.0, 0.0, 1.0);
}
@fragment fn fs_mip(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let first = vec2i(p.xy) * 2;
  let last = min(first + 1, vec2i(textureDimensions(a)) - 1);
  return 0.25 * (textureLoad(a, first, 0) + textureLoad(a, vec2i(last.x, first.y), 0)
    + textureLoad(a, vec2i(first.x, last.y), 0) + textureLoad(a, last, 0));
}
@fragment fn fs_join(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let at = vec2i(p.xy);
  return vec4f(textureLoad(a, at, 0).r, textureLoad(b, at, 0).r, textureLoad(c, at, 0).r, textureLoad(d, at, 0).r);
}`;

let bytes = 0;
async function load(name) {
  const response = await fetch(name);
  if (!response.ok) throw Error(`${name}: HTTP ${response.status}`);
  const blob = await response.blob();
  bytes += blob.size;
  return blob;
}
const workers = [];
const inWorker = (job, input) => new Promise((resolve, reject) => {
  const worker = new Worker(new URL('worker.js', import.meta.url), { type: 'module' });
  workers.push(worker);
  worker.onmessage = ({ data: { result, error } }) => { if (error) reject(Error(`${job}: ${error}`)); else resolve(result); };
  worker.onerror = event => reject(Error(`${job}: ${event.message}`));
  worker.postMessage({ job, input });
});
async function decode(name) {
  const { bitmap, size } = await inWorker('image', new URL(name, import.meta.url).href);
  bytes += size;
  return bitmap;
}

// Creates everything that lives on the GPU. Returns draw(), which renders one frame at the canvas size.
async function createRenderer() {
  const images = TEXTURES.map(([, name, encoding]) => Promise.all((encoding ? [''] : ['-x', '-y', '-z', '-w'])
    .map(plane => decode(`textures/${name}${plane}.avif`))));
  const booting = core ?? boot();
  const cut = withGroom ? Promise.all([import('./groom.js'), load('groom.bin')]) : undefined;
  const text = async name => [name, await (await load(`shaders/${name}.wgsl`)).text()];
  const fetched = Promise.all(['common', 'lighting', ...SHADERS].map(text));

  const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' });
  if (!adapter) throw Error('no GPU is available');
  const device = await adapter.requestDevice();
  const { queue } = device;
  device.lost.then(start);

  const { VERTEX, FRAGMENT } = GPUShaderStage;
  const { TEXTURE_BINDING, RENDER_ATTACHMENT, COPY_DST } = GPUTextureUsage;
  const image = (binding, sampleType = 'float') => ({ binding, visibility: FRAGMENT, texture: { sampleType } });
  const sampler = (binding, type) => ({ binding, visibility: FRAGMENT, sampler: { type } });
  const uniform = { binding: 0, visibility: VERTEX | FRAGMENT, buffer: { type: 'uniform' } };
  const shadowLayout = [uniform];
  const sceneLayout = [uniform, sampler(1, 'filtering'), sampler(2, 'comparison'), image(3, 'depth'),
    { binding: 7, visibility: VERTEX, buffer: { type: 'read-only-storage' } }, ...TEXTURES.map(([binding]) => image(binding))];
  const pairLayout = [image(0), image(1)];
  const fillLayout = [image(0), image(1), image(2), image(3)];
  const bind = (entries, ...resources) => device.createBindGroup({ layout: device.createBindGroupLayout({ entries }),
    entries: resources.map((resource, binding) => ({ binding, resource })).filter(entry => entry.resource) });

  // Pipelines
  const sources = Object.fromEntries(await fetched);
  const pipeline = ({ file, ...rest }) => {
    const code = file === 'fill' ? FILL_SHADER : sources.common + (LIT.includes(file) ? sources.lighting : '') + sources[file];
    const constants = studio && ['skin', 'eye', 'hair', 'sss', 'post'].includes(file) ? { STUDIO: 1 } : undefined;
    const description = { label: `${file} ${rest.entry ?? 'vs'}`, code, constants, ...rest };
    inWorker('pipeline', description).catch(() => {}); // compile() reports the error
    return compile(device, description);
  };
  const attribute = (shaderLocation, offset, format) => ({ shaderLocation, offset, format });
  const vertexStream = { arrayStride: 24, attributes: [attribute(0, 0, 'float32x3'), attribute(1, 12, 'float32x3')] };
  const staticStream = { arrayStride: 16, attributes: [attribute(2, 0, 'float32x2'), attribute(3, 8, 'float32x2')] };
  const depthStencil = { format: 'depth32float', depthWriteEnabled: true, depthCompare: 'less' };
  const scene = { entry: 'fs', layouts: [sceneLayout], targets: [{ format: HDR }, { format: HDR }], depthStencil,
    multisample: { count: SAMPLES } };
  const over = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' };
  const blended = { format: HDR, blend: { color: over, alpha: over }, writeMask: 7 }; // rgb; alpha keeps what the skin stored there
  // Occlude the scattered skin light *after* diffusion at fine hair edges.
  // Scene alpha is the gain that fs_v applies when recombining the skin.
  const fibre = studio ? { format: HDR, blend: { color: over, alpha: { srcFactor: 'zero', dstFactor: 'one-minus-src-alpha' } } } : blended;
  const tear = { targets: [studio ? fibre : { format: HDR, blend: { color: over, alpha: over } }, blended],
    depthStencil: { ...depthStencil, depthWriteEnabled: false } };
  const screen = { layouts: [sceneLayout, pairLayout], targets: [{ format: HDR }] };
  const compiled = Promise.all([
    pipeline({ file: 'shadow', layouts: [shadowLayout], buffers: [vertexStream], depthStencil }),
    pipeline({ ...scene, file: 'background', depthStencil: { ...depthStencil, depthWriteEnabled: false, depthCompare: 'always' } }),
    pipeline({ ...scene, file: 'hair', primitive: { topology: 'triangle-strip' }, targets: [fibre, blended],
      depthStencil: { ...depthStencil, depthWriteEnabled: false } }),
    pipeline({ ...screen, file: 'sss', entry: 'fs_h' }),
    pipeline({ ...screen, file: 'sss', entry: 'fs_v' }),
    pipeline({ ...screen, file: 'post', entry: 'fs', targets: [{ format: 'bgra8unorm' }] }),
    ...MATERIALS.map(([file, entry], material) => pipeline({ ...scene, file, entry, buffers: [vertexStream, staticStream],
      ...material === TEAR && tear })),
  ]);

  // Textures, with mipmaps averaged on the GPU.
  const fill = (entry, encoding) => pipeline({ file: 'fill', entry, layouts: [fillLayout], targets: [{ format: 'rgba8unorm' + encoding }] });
  const [mipColor, mipDetail, join] = [fill('fs_mip', '-srgb'), fill('fs_mip', ''), fill('fs_join', '')];
  const textures = TEXTURES.map(async ([, name, encoding], i) => {
    const planes = await images[i];
    const size = [planes[0].width, planes[0].height];
    const mipLevelCount = 32 - Math.clz32(Math.max(...size));
    const texture = device.createTexture({ label: name, size, mipLevelCount, format: 'rgba8unorm' + encoding,
      usage: TEXTURE_BINDING | RENDER_ATTACHMENT | COPY_DST });
    const encoder = device.createCommandEncoder();
    const level = baseMipLevel => texture.createView({ baseMipLevel, mipLevelCount: 1 });
    const draw = (pipeline, to, from) => {
      const pass = encoder.beginRenderPass({ colorAttachments: [{ view: level(to), loadOp: 'clear', storeOp: 'store' }] });
      pass.setPipeline(pipeline);
      pass.setBindGroup(0, bind(fillLayout, ...from));
      pass.draw(3);
      pass.end();
    };
    const copy = (source, texture) => {
      queue.copyExternalImageToTexture({ source }, { texture }, size);
      source.close();
    };
    if (encoding) copy(planes[0], texture);
    else {
      const parts = planes.map(plane => {
        const part = device.createTexture({ size, format: 'r8unorm', usage: TEXTURE_BINDING | RENDER_ATTACHMENT | COPY_DST });
        copy(plane, part);
        return part;
      });
      draw(await join, 0, parts.map(part => part.createView()));
    }
    const mip = await (encoding ? mipColor : mipDetail);
    for (let i = 1; i < mipLevelCount; i++) draw(mip, i, Array(4).fill(level(i - 1)));
    queue.submit([encoder.finish()]);
    return texture.createView();
  });

  // Buffers. The core never moves its own, so WASM memory is uploaded as it is.
  core = await booting;
  const { memory, avatar_buffer, avatar_buffer_len } = core;
  const buffer = (kind, usage) => device.createBuffer({ size: avatar_buffer_len(kind), usage: usage | GPUBufferUsage.COPY_DST });
  const frame = buffer(FRAME, GPUBufferUsage.UNIFORM);
  const vertices = buffer(VERTICES, GPUBufferUsage.VERTEX);
  const statics = buffer(STATICS, GPUBufferUsage.VERTEX);
  const indices = buffer(INDICES, GPUBufferUsage.INDEX);
  const strands = buffer(STRANDS, GPUBufferUsage.STORAGE);
  const upload = (buffer, kind) => queue.writeBuffer(buffer, 0, memory.buffer, avatar_buffer(kind), avatar_buffer_len(kind));
  upload(statics, STATICS);
  upload(indices, INDICES);
  const strandCount = avatar_buffer_len(STRANDS) / STRAND_BYTES;

  const shadowMap = device.createTexture({ size: [2048, 2048], format: 'depth32float',
    usage: RENDER_ATTACHMENT | TEXTURE_BINDING }).createView();
  const anisotropic = device.createSampler({ addressModeU: 'repeat', addressModeV: studio ? 'repeat' : 'clamp-to-edge',
    magFilter: 'linear', minFilter: 'linear',
    mipmapFilter: 'linear', maxAnisotropy: 8 });
  const comparison = device.createSampler({ compare: 'less', magFilter: 'linear', minFilter: 'linear' });
  const groomReady = cut?.then(([{ createGroom }, packet]) =>
    createGroom(device, { packet, pipeline, scene, shadowLayout, bind, pose: buffer(GROOM, GPUBufferUsage.UNIFORM) }));
  const [views, [shadowPipeline, background, hair, blurAcross, blurDown, post, ...materials], groom] =
    await Promise.all([Promise.all(textures), compiled, groomReady]);
  for (const worker of workers.splice(0)) worker.terminate();
  const byBinding = [{ buffer: frame }, anisotropic, comparison, shadowMap];
  byBinding[7] = { buffer: strands };
  TEXTURES.forEach(([binding], i) => { byBinding[binding] = views[i]; });
  const shadowBindings = bind(shadowLayout, { buffer: frame });
  const sceneBindings = bind(sceneLayout, ...byBinding);

  // Passes
  const opaque = [], tears = [];
  const list = new Uint32Array(memory.buffer, avatar_buffer(DRAWS), avatar_buffer_len(DRAWS) / 4);
  for (let i = 0; i < list.length; i += 4) {
    if (!list[i + 2]) continue;
    (list[i] === TEAR ? tears : opaque).push({ pipeline: materials[list[i]], first: list[i + 1], count: list[i + 2] });
  }
  const shadows = opaque.map(part => ({ ...part, pipeline: shadowPipeline }));
  const drawParts = (pass, parts) => {
    for (let i = 0; i < parts.length; i++) {
      pass.setPipeline(parts[i].pipeline);
      pass.drawIndexed(parts[i].count, 1, parts[i].first);
    }
  };
  const drawShadow = pass => {
    pass.setBindGroup(0, shadowBindings);
    pass.setVertexBuffer(0, vertices);
    pass.setIndexBuffer(indices, 'uint32');
    drawParts(pass, shadows);
    groom?.shadow(pass);
  };
  const drawScene = pass => {
    pass.setBindGroup(0, sceneBindings);
    pass.setVertexBuffer(0, vertices);
    pass.setVertexBuffer(1, statics);
    pass.setIndexBuffer(indices, 'uint32');
    pass.setPipeline(background);
    pass.draw(3);
    drawParts(pass, opaque);
    // The studio lid shadow must stay behind the lashes. Blending it
    // over a hair would restore the scattered light under the strand.
    if (studio) drawParts(pass, tears);
    groom?.draw(pass);
    pass.setPipeline(hair);
    pass.draw(14, strandCount);
    if (!studio) drawParts(pass, tears);
  };
  const drawScreen = (pipeline, pair) => pass => {
    pass.setPipeline(pipeline);
    pass.setBindGroup(0, sceneBindings);
    pass.setBindGroup(1, pair);
    pass.draw(3);
  };

  const context = canvas.getContext('webgpu');
  context.configure({ device, format: 'bgra8unorm', alphaMode: 'opaque' });
  const depthAttachment = (view, depthStoreOp) => ({ view, depthStoreOp, depthLoadOp: 'clear', depthClearValue: 1 });
  let targets = [], passes, output, width, height;
  const resize = () => {
    ({ width, height } = canvas);
    for (const target of targets) target.destroy();
    targets = [];
    const target = (format, usage, sampleCount) => {
      const texture = device.createTexture({ size: [width, height], format, sampleCount, usage: RENDER_ATTACHMENT | usage });
      targets.push(texture);
      return texture.createView();
    };
    // Multisampled targets never leave tile memory where the browser supports that.
    const multisampled = format => target(format, GPUTextureUsage.TRANSIENT_ATTACHMENT ?? 0, SAMPLES);
    const resolved = () => target(HDR, TEXTURE_BINDING);
    const [color, skin, across] = [resolved(), resolved(), resolved()];
    const resolve = resolveTarget => ({ view: multisampled(HDR), resolveTarget, loadOp: 'clear', storeOp: 'discard' });
    const store = view => ({ view, loadOp: 'clear', storeOp: 'store' });
    output = store();
    passes = [
      [{ colorAttachments: [], depthStencilAttachment: depthAttachment(shadowMap, 'store') }, drawShadow],
      [{ colorAttachments: [resolve(color), resolve(skin)],
        depthStencilAttachment: depthAttachment(multisampled('depth32float'), 'discard') }, drawScene],
      [{ colorAttachments: [store(across)] }, drawScreen(blurAcross, bind(pairLayout, color, skin))],
      [{ colorAttachments: [store(skin)] }, drawScreen(blurDown, bind(pairLayout, color, across))],
      [{ colorAttachments: [output] }, drawScreen(post, bind(pairLayout, color, skin))],
    ];
  };

  const commands = [];
  // The spare w before frame.params is sh[8].w in common.wgsl. The
  // studio cut and its indirect shadow switch on and off together.
  const uniforms = groom && new Float32Array(memory.buffer, avatar_buffer(FRAME), avatar_buffer_len(FRAME) / 4);
  const draw = () => {
    if (canvas.width !== width || canvas.height !== height) resize();
    if (groom) uniforms[uniforms.length - 5] = Number(groom.visible);
    upload(frame, FRAME);
    upload(vertices, VERTICES);
    upload(strands, STRANDS);
    if (groom) upload(groom.pose, GROOM);
    output.view = context.getCurrentTexture().createView();
    const encoder = device.createCommandEncoder();
    for (let i = 0; i < passes.length; i++) {
      const pass = encoder.beginRenderPass(passes[i][0]);
      passes[i][1](pass);
      pass.end();
    }
    commands[0] = encoder.finish();
    queue.submit(commands);
  };
  draw.done = () => queue.onSubmittedWorkDone();
  return draw;
}

// The canvas has the full resolution of the display. Only when the GPU keeps missing the display's frame rate does it get smaller, and it
// grows back as soon as the next size is expected to fit.
const STEP = 0.85;
// Studio playback defaults to one render pixel per display pixel. The
// adaptive option still follows the upstream GPU budget when requested.
let adaptive = !studio;
export function setAdaptive(value) {
  adaptive = value;
  scale = 1;
  samples = 0;
  gpuTime = Infinity;
}
let pace = 1000 / 60, interval = pace, scale = 1, gpuTime = Infinity, samples = 0, submitted = 0, measuring = false, frames = 0;
function measured() {
  measuring = false;
  if (!adaptive) return;
  gpuTime = Math.min(gpuTime, performance.now() - submitted); // the minimum ignores main thread hiccups
  if (++samples < 10) return;
  const share = gpuTime / interval;
  if (share > 0.8 && pace > 1.15 * interval && scale > 0.6) scale *= STEP;
  else if (share < 0.6 * STEP * STEP && scale < 1) scale = Math.min(1, scale / STEP);
  samples = 0;
  gpuTime = Infinity;
}

// The view glides after its goal: closely while dragging, and slower after a throw, whose goal continues the last motion. Left alone,
// it returns to the front unless the viewer has zoomed in to look at something.
const FOLLOW = 20, GLIDE = 5, RETURN = 0.7; // per second
const pointers = new Map(); // that hold the head
const clampPitch = pitch => Math.min(0.6, Math.max(-0.6, pitch));
export const view = { yaw: 0, pitch: 0, zoom: 1 };
const goal = { yaw: 0, pitch: 0, zoom: 1 };
const speed = { yaw: 0, pitch: 0 }; // radians per second
let released = 0; // when the viewer let go. Infinity: he stays as he is
// Turns him the short way, and keeps him there until the viewer drags.
export function turnTo(yaw, pitch, zoom) {
  const turn = 2 * Math.PI;
  Object.assign(goal, { yaw: yaw - turn * Math.round((yaw - view.yaw) / turn), pitch, zoom });
  released = Infinity;
}
function steer(now, dt) {
  const held = pointers.size > 0;
  const rate = 1 - Math.exp(-dt * (held ? FOLLOW : GLIDE));
  if (!held && now - released > 2500 && goal.zoom < 1.2) {
    const back = Math.exp(-dt * RETURN);
    goal.yaw *= back;
    goal.pitch *= back;
  }
  const yaw = (goal.yaw - view.yaw) * rate, pitch = (goal.pitch - view.pitch) * rate;
  view.yaw += yaw;
  view.pitch += pitch;
  view.zoom += (goal.zoom - view.zoom) * (1 - Math.exp(-dt * FOLLOW));
  speed.yaw = yaw / dt;
  speed.pitch = pitch / dt;
}

// Set by talk.js: whether a conversation is open, and whether he looks the user in the eye because it is not his turn to speak.
export const conversation = { active: false, attentive: false };

let draw; // missing while there is no GPU device
let core;
export let input; // buffer kind 6
export let guide; // buffer kind 7: leads his head and face
export const beforeFrame = new Set(); // functions to call before each update with its time, such as one that writes the guide
let last = 0;
export function frame(now) {
  const elapsed = Math.max(1, now - last);
  last = now;
  if (elapsed < 250) pace += (elapsed - pace) * 0.05; // longer means loading or a hidden tab
  interval = Math.min(interval, pace); // slow frames must not relax the budget
  steer(now, elapsed / 1000);
  input[0] = Math.max(1, Math.round(canvas.clientWidth * devicePixelRatio * scale));
  input[1] = Math.max(1, Math.round(canvas.clientHeight * devicePixelRatio * scale));
  input[2] = view.yaw;
  input[3] = view.pitch;
  input[4] = view.zoom;
  if (conversation.attentive) {
    input[5] = input[6] = 0;
    input[7] = 1;
  }
  if (canvas.width !== input[0]) canvas.width = input[0];
  if (canvas.height !== input[1]) canvas.height = input[1];
  for (const prepare of beforeFrame) prepare(now);
  core.avatar_update(elapsed / 1000);
  const start = performance.now();
  draw();
  if (!adaptive || measuring || ++frames % 8) return;
  measuring = true;
  submitted = start;
  draw.done().then(measured);
}
// A busy GPU would let more and more frames wait, and he would move long after his voice. So none is added while three wait, unless they
// are fresh: then the GPU keeps up and only takes a while to answer.
const started = []; // when each unfinished frame was
export let drawing = 0; // milliseconds until a frame is finished, on average
function loop(now) {
  requestAnimationFrame(loop);
  if (!draw || started.length > 2 && performance.now() - started[0] > 90) return;
  const start = performance.now();
  frame(now);
  started.push(start);
  draw.done().finally(() => { drawing += (performance.now() - started.shift() - drawing) * 0.1; });
}

// Drag to orbit, wheel or pinch to zoom. The eyes follow the pointer.
const spread = () => {
  const [a, b] = pointers.values();
  return Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY);
};
const zoomBy = factor => { goal.zoom = Math.min(4, Math.max(studio ? .91 : .7, goal.zoom * factor)); };
canvas.onpointerdown = event => {
  canvas.setPointerCapture(event.pointerId);
  pointers.set(event.pointerId, event);
  view.yaw %= 2 * Math.PI; // so that the way back is never longer than a turn
  goal.yaw = view.yaw; // catches a gliding head
  goal.pitch = view.pitch;
};
canvas.onpointermove = event => {
  if (!input) return;
  input[5] = event.clientX / canvas.clientWidth * 2 - 1;
  input[6] = 1 - event.clientY / canvas.clientHeight * 2;
  input[7] = 1;
  const previous = pointers.get(event.pointerId);
  if (!previous) return;
  const before = pointers.size > 1 && spread();
  pointers.set(event.pointerId, event);
  if (before) return zoomBy(spread() / before);
  goal.yaw += (event.clientX - previous.clientX) * 0.005;
  goal.pitch = clampPitch(goal.pitch + (event.clientY - previous.clientY) * 0.005);
};
canvas.onpointerup = canvas.onpointercancel = event => {
  pointers.delete(event.pointerId);
  released = last;
  goal.yaw = view.yaw + speed.yaw / GLIDE;
  goal.pitch = clampPitch(view.pitch + speed.pitch / GLIDE);
  if (event.pointerType !== 'mouse') input[7] = 0;
};
canvas.onpointerleave = () => { if (input) input[7] = 0; };
canvas.addEventListener('wheel', event => {
  event.preventDefault();
  zoomBy(Math.exp(-event.deltaY * (event.ctrlKey ? 0.01 : 0.002))); // ctrl: trackpad pinch in Chrome
}, { passive: false });
let pinched = 1; // trackpad pinch in Safari; touch pinches arrive as pointers
addEventListener('gesturestart', event => { event.preventDefault(); pinched = 1; }, { passive: false });
addEventListener('gesturechange', event => {
  event.preventDefault();
  if (!pointers.size) zoomBy(event.scale / pinched);
  pinched = event.scale;
}, { passive: false });

// Sound for the lips: mic.js sends 16 kHz mono chunks from the audio thread, which wait in the input buffer for the next update.
export const hear = ({ data }) => {
  if (input[10] + data.length > input.length - 16) input[10] = 0; // nothing is drawing, keep the newest
  input.set(data, 16 + input[10]);
  input[10] += data.length;
};
export let stopMicrophone;
// Opens the microphone, or closes it when `button` had opened it. `lead` takes its sound to the lips and may return what ends that.
// Resolves to the error, if one stopped it.
export async function listen(button, lead) {
  const mine = button.getAttribute('aria-pressed') === 'true';
  stopMicrophone?.();
  if (mine) return;
  button.disabled = true;
  const audio = new AudioContext(); // must be created during the click
  let stream, leave;
  const stop = stopMicrophone = () => {
    stream?.getTracks().forEach(track => track.stop());
    leave?.();
    audio.close();
    stopMicrophone = undefined;
    button.setAttribute('aria-pressed', false);
  };
  try {
    stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    if (stopMicrophone === stop) leave = await lead(audio, audio.createMediaStreamSource(stream));
    if (stopMicrophone === stop) return button.setAttribute('aria-pressed', true);
    stream.getTracks().forEach(track => track.stop()); // no longer wanted
    leave?.();
  } catch (error) {
    if (stopMicrophone !== stop) return;
    stop();
    return error;
  } finally {
    button.disabled = false;
  }
}
button.onclick = async () => {
  const error = await listen(button, async (audio, sound) => {
    await audio.audioWorklet.addModule('mic.js');
    const node = new AudioWorkletNode(audio, 'mic');
    node.port.onmessage = hear;
    sound.connect(node).connect(audio.destination); // silent, but keeps the node running
  });
  if (error) button.title = `Microphone unavailable: ${error.message}`;
};

async function boot() {
  const module = await WebAssembly.compile(await (await load('avatar.wasm')).arrayBuffer());
  const [started, { exports }] = await Promise.all([inWorker('core', module), WebAssembly.instantiate(module)]);
  const { memory, avatar_buffer, avatar_buffer_len } = exports;
  memory.grow((started.byteLength - memory.buffer.byteLength) / 65536);
  new Uint8Array(memory.buffer).set(new Uint8Array(started));
  input = new Float32Array(memory.buffer, avatar_buffer(INPUT), avatar_buffer_len(INPUT) / 4);
  guide = new Float32Array(memory.buffer, avatar_buffer(GUIDE), avatar_buffer_len(GUIDE) / 4);
  return exports;
}

// Runs at startup and again whenever the GPU device is lost.
async function start() {
  draw = undefined;
  const notice = document.querySelector('p');
  try {
    if (!isSecureContext) throw Error('WebGPU needs a secure page. Open this one over https or from localhost');
    if (!navigator.gpu) throw Error('this browser has no WebGPU. Safari 26 and current versions of Chrome and Edge have it');
    draw = await createRenderer();
  } catch (error) {
    notice.textContent = `The avatar could not start: ${error.message}.`;
    console.error(error);
  }
  notice.hidden = !!draw;
  button.parentElement.hidden = !draw || !navigator.mediaDevices;
  if (!draw) return canvas.classList.remove('ready');
  frame(performance.now());
  await draw.done();
  canvas.classList.add('ready');
}
await start();
requestAnimationFrame(loop);
if (draw) {
  import('./talk.js');
  if (navigator.mediaDevices) import('./follow.js');
  console.info(`first frame after ${Math.round(performance.now())} ms, ${(bytes / 1e6).toFixed(1)} MB loaded`);
}

// During development, reload when zig build publishes a new version.
if (['localhost', '127.0.0.1'].includes(location.hostname)) {
  const version = document.querySelector('base').getAttribute('href');
  setInterval(async () => {
    const page = await fetch(location.href, { cache: 'no-store' }).then(response => response.text(), () => version);
    if (!page.includes(version) && !conversation.active) location.reload();
  }, 1000);
}
