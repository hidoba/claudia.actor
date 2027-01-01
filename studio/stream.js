// A local VP8 round trip of the rendered portrait. The audio clock and
// pointer input stay on the original player. No capture devices are used.
const fps = 30;
const interval = 1000/fps;

// Fit a 720p pixel budget to either orientation, without stretching the image.
// Use the CSS gate so adaptive render resolution never restarts the codec.
export function webcamSize(w,h) {
  const scale = Math.min(1280/Math.max(w,h),Math.sqrt(1280*720/(w*h)));
  const even = n => Math.max(2,2*Math.round(n*scale/2));
  return {width:even(w),height:even(h)};
}

export function callPreview(source,report,host=globalThis) {
  const {document,performance,VideoEncoder,VideoDecoder,VideoFrame,OffscreenCanvas} = host;
  let encoder, decoder, display, output, scaled, input, closed = false;
  let lastSeek, next = 0, serial = 0, discardBefore = 0;
  let width, height, refreshUntil = 0, keyFrame = true;
  const lastView = new Float32Array(16);
  const panel = document.querySelector('#panel');
  const refresh = () => { refreshUntil = performance.now()+550; };
  function close() {
    closed = true;
    panel.removeEventListener('input',refresh);
    panel.removeEventListener('click',refresh);
    if (encoder && encoder.state!=='closed') encoder.close();
    if (decoder && decoder.state!=='closed') decoder.close();
    display?.remove();
    input = output = scaled = display = null;
  }
  function fail(error) {
    if (closed) return;
    close();
    report('VP8 unavailable in this browser. Camera effects are still on.');
    if (error) console.warn('Webcam compression unavailable',error);
  }
  function receive(frame) {
    try {
      if (closed || frame.timestamp<discardBefore) return;
      output.drawImage(frame,0,0);
      display.hidden = false;
    } catch (error) { fail(error); }
    finally { frame.close(); }
  }
  function configure(size) {
    const {width:w,height:h} = size;
    display.width = w;
    display.height = h;
    input = scaled = null;
    decoder.configure({codec:'vp8',optimizeForLatency:true,hardwareAcceleration:'prefer-software'});
    encoder.configure({codec:'vp8',...size,framerate:fps,
      bitrate:Math.max(180000,Math.round(720000*w*h/(1280*720))),
      bitrateMode:'constant',latencyMode:'realtime',hardwareAcceleration:'prefer-software'});
  }
  function present(now,frame,hold,seekId) {
    if (closed) return;
    try {
      // Only a transport discontinuity or a new image size invalidates
      // the previous picture. A late render is still part of the shot.
      let cut = seekId!==lastSeek;
      lastSeek = seekId;
      if (source.width!==width || source.height!==height) {
        width = source.width;
        height = source.height;
        const size = webcamSize(source.clientWidth || width,source.clientHeight || height);
        if (encoder.state==='unconfigured' || size.width!==display.width || size.height!==display.height) {
          configure(size);
          cut = true;
        }
      }
      if (cut) {
        // A delayed packet from another pose or camera gate must never
        // cover the new shot. Discard it on both sides of the decoder.
        discardBefore = serial;
        display.hidden = true;
        keyFrame = true;
        next = 0;
      }
      if (!hold || cut || lastView.some((v,i)=>v!==frame[i])) {
        lastView.set(frame.subarray(0,16));
        refreshUntil = now+550;
      }
      if (now<next || (hold && now>refreshUntil)) return;
      if (encoder.encodeQueueSize>1 || decoder.decodeQueueSize>1) return;
      // Preserve cadence at non-integer multiples of 30 Hz, without bursts
      // when a slow device or background tab misses several exposures.
      next = Math.max(next+interval,now+interval*.5);
      // Take the WebGPU output directly whenever it fits the stream.
      // Only a different encoder gate needs a separate scaling pass.
      let image = source;
      if (width!==display.width || height!==display.height) {
        if (!scaled) {
          scaled = new OffscreenCanvas(display.width,display.height);
          input = scaled.getContext('2d',{alpha:false});
          input.imageSmoothingQuality = 'high';
        }
        input.drawImage(source,0,0,scaled.width,scaled.height);
        image = scaled;
      }
      const sample = new VideoFrame(image,{timestamp:serial,duration:Math.round(1000*interval)});
      serial += Math.round(1000*interval);
      try { encoder.encode(sample,{keyFrame}); }
      finally { sample.close(); }
      keyFrame = false;
    } catch (error) { fail(error); }
  }
  if (!VideoEncoder || !VideoDecoder || !VideoFrame) {
    fail();
    return {present,close};
  }
  try {
    decoder = new VideoDecoder({output:receive,error:fail});
    encoder = new VideoEncoder({output:packet=>{
      if (closed || packet.timestamp<discardBefore) return;
      try { decoder.decode(packet); } catch (error) { fail(error); }
    },error:fail});
    display = document.createElement('canvas');
    display.className = 'call-preview ready';
    display.style.pointerEvents = 'none';
    display.setAttribute('aria-hidden','true');
    display.hidden = true;
    output = display.getContext('2d',{alpha:false});
    source.after(display);
    panel.addEventListener('input',refresh);
    panel.addEventListener('click',refresh);
  } catch (error) { fail(error); }
  return {present,close};
}
