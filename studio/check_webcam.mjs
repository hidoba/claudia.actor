// Exercise the preview lifecycle with deliberately delayed codec output.
// Chromium smoke tests cover the actual VP8 pixels and the GPU shutter.
import assert from 'node:assert/strict';
import {callPreview} from './stream.js';

const subject = {width:1280,height:720,after(canvas) { assert.equal(canvas,display); }};
const panel = new EventTarget();
const painted = [], sent = [], decoded = [];
const display = {
  style:{},setAttribute() {},remove() { this.removed = true; },
  getContext() { return {drawImage:frame=>painted.push(frame.timestamp)}; },
};
let encoder, decoder;
class Codec {
  constructor({output}) { this.output = output; this.state = 'unconfigured'; }
  configure(config) {
    assert.equal(config.codec,'vp8');
    this.state = 'configured';
  }
  close() {
    assert.notEqual(this.state,'closed');
    this.state = 'closed';
  }
}
class VideoFrame {
  constructor(canvas,{timestamp}) {
    assert.equal(canvas,subject);
    this.timestamp = timestamp;
  }
  close() { this.closed = true; }
}
const host = {
  document:{querySelector:()=>panel,createElement:()=>display},
  VideoFrame,
  VideoEncoder:class extends Codec {
    constructor(opts) { super(opts); encoder = this; }
    encode(frame,{keyFrame}) { sent.push({frame,keyFrame}); }
  },
  VideoDecoder:class extends Codec {
    constructor(opts) { super(opts); decoder = this; }
    decode(packet) { decoded.push(packet.timestamp); }
  },
};
const stream = callPreview(subject,assert.fail,host);
const view = new Float32Array(116);
function present(time,seekId=0,held=false) {
  view[35] = time/1000;
  stream.present(time,view,held,seekId);
}
function release(index) {
  const frame = new VideoFrame(subject,sent[index].frame);
  decoder.output(frame);
  assert.ok(frame.closed,'release even discarded output');
}
present(0);
assert.ok(sent[0].keyFrame);
encoder.output(sent[0].frame);
release(0);
assert.equal(display.hidden,false);
present(200);
assert.equal(display.hidden,false,'a slow frame keeps the decoded surface visible');
assert.equal(sent[1].keyFrame,false);
encoder.output(sent[1].frame);
present(400);
present(410,1); // A small explicit seek, with both queues in flight.
assert.ok(display.hidden && sent[3].keyFrame);
encoder.output(sent[2].frame);
release(1);
assert.ok(display.hidden);
encoder.output(sent[3].frame);
release(3);
assert.deepEqual(decoded,[0,1,3].map(i=>sent[i].frame.timestamp));
assert.deepEqual(painted,[0,3].map(i=>sent[i].frame.timestamp));
present(1200,1,true);
assert.equal(sent.length,4,'a settled pause needs no more packets');
view[3] = 1;
present(1300,1,true);
assert.equal(sent.length,5,'an orbit updates a paused pose');
assert.ok(sent.every(({frame})=>frame.closed));
stream.close();
release(4);
assert.ok(display.removed && painted.length===2);
assert.equal(encoder.state,'closed');
assert.equal(decoder.state,'closed');

let notice;
const fallback = callPreview(subject,message=>notice=message,{...host,VideoEncoder:undefined});
assert.match(notice,/VP8 unavailable/);
fallback.present(0,view,false,0);
fallback.close();
console.log('Webcam timing, seek, orbit, codec cleanup and fallback passed');
