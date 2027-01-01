// The tracked studio sequence shares one clock. Legacy listening has five.
const smooth = x => {
  const t = Math.max(0, Math.min(1, x));
  return t * t * (3 - 2*t);
};
// Sample precomputed cubic coefficients, including the wrap.
function sampleLoop({count,duration,offset,width,index}, samples, time, guide) {
  const t = (time%duration)*count/duration;
  const n = Math.floor(t), f = t-n;
  const a = 4*(index+n*width);
  for (let k=0; k<width; k++) {
    const j = a+4*k;
    guide[offset+k] = samples[j] + f*(samples[j+1]+f*(samples[j+2]+f*samples[j+3]));
  }
}

export function idleSampler(bytes) {
  const size = new DataView(bytes).getUint32(0,true);
  const {version,clips,glances,regions} = JSON.parse(new TextDecoder().decode(new Uint8Array(bytes,4,size-4)));
  const samples = new Float32Array(bytes,size);
  const tracked = version===6 || version===5 || version===4 || version===3;
  const width = version===6 ? 136 : version===5 ? 132 : version===4 ? 131 : tracked ? 129 : 85;
  if ((!tracked && version!==2) || !glances?.length || clips.length!==(tracked ? 1 : 5) || clips.some(({index,count,width:span,duration,offset}) =>
      4*(index+span*count)>samples.length || count<2 || !(duration>0) || offset+span>width))
    throw Error('Invalid idle curves');

  let turn = 0, previous, next = .8, until = 0, cursorX = 0, cursorY = 0;
  const sample = (time,guide,input,free = true) => {
    if (guide.length < width) throw Error("Idle guide is too small");
    guide.fill(0);
    for (const clip of clips) sampleLoop(clip,samples,time,guide);

    const dt = previous === undefined ? 0 : Math.min(.1, Math.max(0,time-previous));
    previous = time;
    // Head and torso use only the recording and breathing. Camera
    // orientation limits cursor glances, even after an orbit ends.
    const yaw = input ? -Math.atan2(Math.sin(input[2]),Math.cos(input[2])) : 0;
    const pitch = input ? input[3] : 0;
    const reach = 1 - smooth((Math.hypot(yaw, pitch * 1.65) - .59) / .42);
    const pointer = !tracked && free && input?.[7] && reach > .65;
    if (!pointer) until = 0;
    if (pointer && time >= next && Math.hypot(input[5],input[6]) > .12) {
      const [duration,interval] = glances[turn++ % glances.length];
      until = time + duration;
      next = time + interval;
    }
    const glance = pointer && time < until;
    const ease = 1-Math.exp(-18*dt);
    cursorX += ((glance ? input[5]*.215 : 0)-cursorX)*ease;
    cursorY += ((glance ? input[6]*.145 : 0)-cursorY)*ease;
    // The rig places these offsets on the current lens plane every frame.
    guide[11] += cursorX;
    guide[12] += cursorY;
    guide[0]=1;
  };
  // Sample a trimmed expression by original frame, without advancing
  // the live idle clock or the pointer response.
  sample.source = (id,frame,guide) => {
    const region = regions?.find(r => r.source===id);
    if (!region) throw Error('Missing expression take '+id);
    const k = region.offset+Math.max(0,Math.min(region.count-1,frame-region.start));
    sampleLoop(clips[0],samples,k*clips[0].duration/clips[0].count,guide);
  };
  return sample;
}
