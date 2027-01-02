import {createArms} from './arms.js';

// The fitted mesh extends the existing portrait streams. Triangles across
// each join refer directly to the live vertices on the other side.
export async function decodeBody(blob) {
  const stream = blob.stream().pipeThrough(new DecompressionStream('gzip'));
  const bytes = new Uint8Array(await new Response(stream).arrayBuffer());
  const [magic,base,count,length,...ranges] = new Uint32Array(bytes.buffer,0,13);
  const start = 52+16*count;
  if (magic !== 0x32594442 || start+4*length !== bytes.length ||
      ranges.some(n => n%3) || ranges.reduce((a,b)=>a+b,0) !== length) throw Error('Invalid body packet');
  const data = new Uint8Array(count*16);
  for (let k=0; k<16; k++) {
    for (let i=0; i<count; i++) data[16*i+k] = bytes[52+k*count+i];
  }
  const short = new Int16Array(data.buffer);
  const statics = new Float32Array(count*4);
  for (let i=0; i<count; i++) {
    const kind = data[16*i+14], j = 4*i;
    const unit = kind === 0 ? 16384 : 16;
    statics[j] = short[8*i+5]/unit - (kind === 0 ? 1 : 0);
    statics[j+1] = short[8*i+6]/unit;
    statics[j+2] = kind < 3 ? 1 : kind;
    statics[j+3] = kind === 0 ? 17 : kind < 3 ? kind-1+data[16*i+15] : short[8*i+1]/160+162.3;
  }
  const indices = new Uint32Array(length);
  let index = 0;
  for (let i=0; i<length; i++) {
    const j = start+i;
    index += bytes[j] | bytes[j+length]<<8 | bytes[j+2*length]<<16 | bytes[j+3*length]<<24;
    if (index < 0 || index >= base+count) throw Error('Invalid body index');
    indices[i] = index;
  }
  return {base,count,ranges,data,statics,indices};
}

export async function loadBody(device,load) {
  const [swing,mesh,code] = await Promise.all([
    load('swing.bin').then(b=>b.arrayBuffer()).then(createArms),
    load('body.bin').then(decodeBody),load('shaders/body.wgsl').then(b=>b.text()),
  ]);
  const {base,count,ranges,data,statics,indices} = mesh;
  const pipeline = await device.createComputePipelineAsync({
    label:'Standing figure',layout:'auto',
    compute:{module:device.createShaderModule({code}),entryPoint:'standing',constants:{BASE:base}},
  });
  const rest = device.createBuffer({size:data.byteLength,usage:GPUBufferUsage.STORAGE|GPUBufferUsage.COPY_DST});
  const pose = device.createBuffer({size:9*64,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
  const {queue} = device;
  queue.writeBuffer(rest,0,data);
  return {
    base, count, indexBytes:indices.byteLength,
    connect(vertices,attributes,elements,offset,rig,materials,opaque,shadows,shadowPipeline) {
      queue.writeBuffer(attributes,base*16,statics);
      queue.writeBuffer(elements,offset,indices);
      const group = device.createBindGroup({layout:pipeline.getBindGroupLayout(0),
        entries:[rest,vertices,pose].map((buffer,binding)=>({binding,resource:{buffer}}))});
      const parts = [];
      let first = offset/4;
      for (const [material,n] of [[0,ranges[0]],[5,ranges[1]+ranges[2]],
        [4,indices.length-ranges[0]-ranges[1]-ranges[2]]]) {
        parts.push({pipeline:materials[material],first,count:n});
        first += n;
      }
      const depth = parts.map(p=>({...p,pipeline:shadowPipeline}));
      let active = false;
      return (encoder,visible,refresh,idleTime,playhead,amount,shotTime,cold) => {
        if (active !== visible) {
          if (visible) {
            opaque.push(...parts);
            shadows.push(...depth);
          } else {
            opaque.length -= parts.length;
            shadows.length -= parts.length;
          }
          active = visible;
          refresh = true;
        }
        if (!active || !refresh) return;
        queue.writeBuffer(pose,0,swing(rig,idleTime,playhead,amount,shotTime,cold));
        const pass = encoder.beginComputePass();
        pass.setPipeline(pipeline);
        pass.setBindGroup(0,group);
        pass.dispatchWorkgroups(Math.ceil(count/128));
        pass.end();
      };
    },
  };
}
