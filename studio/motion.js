// An optional velocity pass and a short, symmetric shutter on moving poses.
// It reuses the already posed buffers and does not advance the animation.
export async function createMotion({device, pipeline, bind, buffer, shaderLayout, screen, canvasFormat, attribute,
    frame, vertices, indices, parts, input, uniforms, cutPose, vertexKind, enabled, poseBytes}) {
  const format = 'rg16float';
  const cameraLayout = [{binding:0,visibility:GPUShaderStage.VERTEX,buffer:{type:'uniform'}}];
  const layout = [...screen.layouts[1], {binding:2,visibility:GPUShaderStage.FRAGMENT,texture:{}},
    {binding:3,visibility:GPUShaderStage.FRAGMENT,buffer:{type:'uniform'}}];
  const [field, shutter] = await Promise.all([
    pipeline({file:'velocity',layouts:[shaderLayout,cameraLayout],entry:'fs',targets:[{format}],
      buffers:[0,1].map(i=>({arrayStride:24,attributes:[attribute(i,0,'float32x3')]})),
      depthStencil:{format:'depth24plus',depthWriteEnabled:true,depthCompare:'less'}}),
    pipeline({file:'shutter',layouts:[screen.layouts[0],layout],entry:'fs_motion',targets:[{format:canvasFormat}]}),
  ]);
  const previous = buffer(vertexKind,GPUBufferUsage.VERTEX);
  const params = new Float32Array(8);
  const motion = device.createBuffer({size:32,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
  const group = bind(shaderLayout,{buffer:frame});
  const camera = device.createBuffer({size:64,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
  const cameraGroup = bind(cameraLayout,{buffer:camera});
  let fieldPass, screenInputs, lastTime, lastMode, lastSize;
  const oldCut = new Float32Array(16);
  const oldView = new Float32Array(16);
  function projected(pose,offset,view=uniforms) {
    const x=pose[12]+offset*pose[0]-75*pose[8], y=pose[13]+offset*pose[1]-75*pose[9],
          z=pose[14]+offset*pose[2]-75*pose[10];
    const q = k=>x*view[k]+y*view[k+4]+z*view[k+8]+view[k+12];
    return [(1+q(0)/q(3))*.5*input[0],(1-q(1)/q(3))*.5*input[1]];
  }
  return {
    layout, shutter:motion,
    get inputs() { return screenInputs; },
    resize(width,height,targets,color,skin) {
      function attachment(format,usage=0) {
        const tex=device.createTexture({size:[Math.ceil(width/2),Math.ceil(height/2)],format,
          usage:GPUTextureUsage.RENDER_ATTACHMENT|usage});
        targets.push(tex);
        return tex.createView();
      }
      const view=attachment(format,GPUTextureUsage.TEXTURE_BINDING);
      fieldPass = {colorAttachments:[{view,loadOp:'clear',storeOp:'store'}],
        depthStencilAttachment:{view:attachment('depth24plus'),depthLoadOp:'clear',depthClearValue:1,depthStoreOp:'discard'}};
      screenInputs=bind(layout,color,skin,view,{buffer:motion});
      lastTime=undefined;
    },
    prepare(encoder, plate, drawScreen, directed, supersample = 1, webcam = false, cut = false) {
      // Separate pose clocks at cuts, independently of the shutter settings.
      const mode = directed ? uniforms[95] : input[12] === 1 ? 'take' : input[9];
      // camera.w is the pose clock. CPU encoding time can jitter even
      // when the motion samples are evenly spaced.
      const time=uniforms[35];
      const dt=time-lastTime;
      const active=enabled() && !plate && mode!==1 && mode!==2;
      const size=poseBytes();
      const valid=active && !cut && size===lastSize && lastMode===mode && dt>.001 && dt<.074;
      // Remember the held view too. Resuming after an orbit must not smear
      // the entire camera displacement across the first frame of speech.
      const changed = size!==lastSize || lastMode!==mode || time!==lastTime ||
        (directed && (uniforms[3]!==oldView[3] || uniforms[7]!==oldView[7] || uniforms[11]!==oldView[11]));
      lastMode=mode;
      lastSize=size;
      lastTime=active ? time : undefined;
      if (!active) return;
      if (valid) {
        const [x,y]=projected(cutPose,0), [xx,yy]=projected(cutPose,80);
        const view=directed ? oldView : uniforms.subarray(0,16);
        device.queue.writeBuffer(camera,0,view);
        const [u,v]=projected(oldCut,0,view), [uu,vv]=projected(oldCut,80,view);
        const a=xx-x, b=yy-y, c=a-uu+u, d=b-vv+v;
        const length=Math.max(a*a+b*b,1);
        // Approximate a 144-degree shutter at the take's frame rate. Suppress unstable
        // projected roll when looking along the head's local X axis.
        const gain=Math.min(1,length/(.045*input[1])**2)/length;
        // A shorter exposure on the fast chin-to-cheek pass keeps the
        // hair silhouettes readable without changing the lens focus.
        const close = directed && uniforms[95] === -1 ? Math.max(0,Math.min(1,(time-1.42)/.55,(6.26-time)/.36)) : 0;
        const limit = webcam ? Math.min(24*supersample,.018*input[1]) :
          Math.min(18*supersample,.011*input[1])*(1-.86*close);
        const duration = webcam ? 1/30 : mode === -4 ? .85/30 : 1/(uniforms[95] === -2 ? 75 : 60);
        params.set([x,y,x-u,y-v,(a*c+b*d)*gain,(a*d-b*c)*gain,Math.min(3,duration/dt),limit]);
        device.queue.writeBuffer(motion,0,params);
        const pass=encoder.beginRenderPass(fieldPass);
        pass.setBindGroup(0,group);
        pass.setBindGroup(1,cameraGroup);
        pass.setPipeline(field);
        pass.setIndexBuffer(indices,'uint32');
        pass.setVertexBuffer(0,vertices);
        pass.setVertexBuffer(1,previous);
        for(const part of parts)pass.drawIndexed(part.count,1,part.first);
        pass.end();
      }
      if (changed) {
        oldView.set(uniforms.subarray(0,16));
        oldCut.set(cutPose.subarray(0,16));
        encoder.copyBufferToBuffer(vertices,0,previous,0,size);
      }
      if (valid) return drawScreen(shutter,screenInputs);
    },
  };
}
