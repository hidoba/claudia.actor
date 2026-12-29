// The cut stays on the GPU. Only a head matrix and two tip offsets change per frame.
export async function createGroom(device, { packet, pipeline, scene, shadowLayout, bind, pose }) {
  const blob = await packet.arrayBuffer();
  const [magic, count, steps, clip] = new Uint32Array(blob, 0, 4);
  if (magic !== 0x31424f42 || !count || steps < 2 || !clip || clip % 3 ||
      blob.byteLength !== 16 + (count * steps + clip) * 12) throw Error('Invalid studio cut');
  const data = device.createBuffer({ label: 'Bob, copper fringe and clip',
    size: blob.byteLength - 16, usage: GPUBufferUsage.STORAGE, mappedAtCreation: true });
  new Uint8Array(data.getMappedRange()).set(new Uint8Array(blob, 16));
  data.unmap();
  const layout = ['uniform', 'read-only-storage'].map((type, binding) =>
    ({ binding, visibility: GPUShaderStage.VERTEX, buffer: { type } }));
  const group = bind(layout, { buffer: pose }, { buffer: data });
  const shader = { file: 'groom', constants: { STEPS: steps, CLIP: clip } };
  const full = { ...scene, ...shader, layouts: [...scene.layouts, layout] };
  const strips = { primitive: { topology: 'triangle-strip' } };
  const over = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' };
  const targets = scene.targets.map(({ format }) => ({ format, blend: { color: over, alpha: over }, writeMask: 7 }));
  const [strands, veil, accessory, shadow] = await Promise.all([
    pipeline({ ...full, ...strips }),
    pipeline({ ...full, ...strips, targets, depthStencil: { ...scene.depthStencil, depthWriteEnabled: false },
      constants: { ...shader.constants, FINE: 1 } }),
    pipeline(full),
    pipeline({ ...shader, ...strips, layouts: [shadowLayout, layout],
      constants: { ...shader.constants, SHADOW: 1 }, depthStencil: scene.depthStencil }),
  ]);

  const section = document.createElement('section');
  section.id = 'groom';
  section.innerHTML = '<h2>Hair</h2><div class="grid"></div>';
  const buttons = section.querySelector('div');
  let visible = count;
  for (const [label, amount] of [['Full', count], ['Light', Math.ceil(count / 2)], ['Off', 0]]) {
    const button = document.createElement('button');
    button.textContent = label;
    button.setAttribute('aria-pressed', amount === visible);
    button.onclick = () => {
      visible = amount;
      for (const b of buttons.children) b.setAttribute('aria-pressed', b === button);
    };
    buttons.append(button);
  }
  document.querySelector('#groom')?.remove();
  document.querySelector('#views').parentElement.after(section);
  return {
    pose,
    get visible() { return visible > 0; },
    shadow(pass) {
      if (!visible) return;
      pass.setPipeline(shadow);
      pass.setBindGroup(1, group);
      pass.draw(steps * 2, Math.ceil(count / 6), 0, 1);
    },
    draw(pass) {
      if (!visible) return;
      pass.setPipeline(accessory);
      pass.setBindGroup(1, group);
      pass.draw(clip);
      pass.setPipeline(strands);
      const core = Math.ceil(visible * .62);
      pass.draw(steps * 2, core, 0, 1);
      pass.setPipeline(veil);
      pass.draw(steps * 2, visible - core, 0, 1 + core);
    },
  };
}
