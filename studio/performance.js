// The audio clock drives the renderer. Seeking and dropped display frames
// cannot accumulate drift between the GNM performance and the recording.
import { beforeFrame, conversation, input, stopMicrophone, turnTo, view } from './avatar.js';

const PLAYBACK = 12, PLAYHEAD = 13, FPS = 24, END = 10;
const audio = new Audio();
audio.preload = 'auto';
const bar = document.createElement('div');
bar.id = 'performance';
bar.setAttribute('role','group');
bar.setAttribute('aria-label','Studio v10 performance');
bar.innerHTML = `
<style>
#performance{display:flex;align-items:center;gap:8px;position:fixed;bottom:calc(16px + env(safe-area-inset-bottom));left:50%;transform:translateX(-50%);background:#171412e6;color:#fffcf8;border:1px solid #fff2;border-radius:22px;padding:6px;max-width:calc(100vw - 32px);font:500 13px/1.3 system-ui}
#performance button{font:inherit;background:transparent;color:inherit;padding:5px 9px;border:none;cursor:pointer;border-radius:16px;min-height:32px;white-space:nowrap}
#performance button:first-of-type{background:#ffdfb4;color:#211912;font-weight:650;min-width:94px}
#performance button:hover{filter:brightness(.91);background-color:#fff2}
#performance button:first-of-type:hover{background:#ffdfb4}
#performance input{accent-color:#ffdfb4;width:clamp(75px,26vw,320px);min-width:48px;cursor:pointer}
#performance output{font-variant-numeric:tabular-nums;white-space:nowrap}
#performance [role=status]{position:absolute;bottom:110%;left:0;white-space:normal;background:#261b17ed;padding:8px;border-radius:10px;min-width:175px}
#performance [role=status]:empty{display:none}
#performance :focus-visible{outline:2px solid #ffdfb4;outline-offset:1px}
@media(max-width:980px){#performance{bottom:calc(42px + env(safe-area-inset-bottom));gap:4px}#performance button{padding:4px 6px}#performance button:first-of-type{min-width:80px}}
@media(max-width:420px){#performance{font-size:12px}#performance input{width:24vw}}
#panel{z-index:2}
</style>
<button type="button" disabled>Play v10</button>
<input type="range" min="0" max="10" step="0.001" value="0" aria-label="Studio playhead" disabled>
<output>0:00</output>
<button type="button" aria-label="Mute recording">Mute</button>
<button type="button" aria-label="Return to live portrait" hidden>Live</button>
<span role="status"></span>`;
document.body.append(bar);
const [play, mute, live] = bar.querySelectorAll('button');
const seek = bar.querySelector('input'), time = bar.querySelector('output'), status = bar.querySelector('[role=status]');
const controls = ['#moods','#mic','#follow','#talk'].map(id => document.querySelector(id));
let active = false;
function show() {
  const pos = active ? audio.currentTime : 0;
  input[PLAYBACK] = Number(active);
  input[PLAYHEAD] = Math.min(239, pos * FPS);
  seek.value = pos;
  const stamp = '0:' + String(Math.floor(pos)).padStart(2,'0');
  if (stamp !== time.textContent) time.textContent = stamp;
  const label = !active ? 'Play v10' : audio.ended || pos >= END ? 'Replay' : audio.paused ? 'Resume' : 'Pause';
  if (label !== play.textContent) play.textContent = label;
  live.hidden = !active;
}
function reset() {
  audio.pause();
  active = false;
  audio.currentTime = 0;
  for (const control of controls) control.inert = false;
  status.textContent = '';
  show();
}
function begin() {
  if (active) return true;
  if (conversation.active || document.querySelector('#follow button[aria-pressed=true]')) {
    status.textContent = 'Stop face tracking or chat before starting playback.';
    show();
    return false;
  }
  stopMicrophone?.();
  for (const control of controls) control.inert = true;
  document.querySelector('#views button').click();
  turnTo(0,0,1);
  Object.assign(view,{yaw:0,pitch:0,zoom:1});
  active = true;
  status.textContent = '';
  return true;
}
play.onclick = async () => {
  if (!begin()) return;
  if (!audio.paused) audio.pause();
  else {
    if (audio.ended || audio.currentTime >= END) audio.currentTime = 0;
    try { await audio.play(); }
    catch (error) { if (error.name !== 'AbortError') { reset(); status.textContent = 'Could not play the recording.'; } }
  }
  show();
};
live.onclick = reset;
seek.oninput = () => {
  const pos = seek.valueAsNumber;
  if (begin()) { audio.currentTime = pos; show(); }
};
mute.onclick = () => {
  audio.muted = !audio.muted;
  mute.textContent = audio.muted ? 'Sound' : 'Mute';
  mute.setAttribute('aria-label',audio.muted ? 'Unmute recording' : 'Mute recording');
};
audio.onended = show;
function ready() {
  if (Math.abs(audio.duration - END) < .001) {
    play.disabled = seek.disabled = false;
    show();
  } else status.textContent = 'The recording and motion lengths differ.';
}
audio.onloadedmetadata = ready;
function failed() {
  if (active) reset();
  play.disabled = seek.disabled = true;
  status.textContent = 'Could not load the studio audio.';
}
audio.onerror = failed;
// Some private preview servers omit byte ranges. Give the media element
// a seekable local blob even on those connections.
fetch(new URL('./performance.wav', import.meta.url)).then(async response => {
  if (!response.ok) throw Error(response.statusText);
  audio.src = URL.createObjectURL(new Blob([await response.arrayBuffer()], {type:'audio/wav'}));
}).catch(failed);
beforeFrame.add(() => { if (active) show(); });
