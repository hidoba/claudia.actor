// The audio clock drives the renderer. Seeking and dropped display frames
// cannot accumulate drift between the GNM performance and the recording.
import { beforeFrame, input, movement, studioAudio } from './avatar.js';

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
#performance .movement{background:#ffffff17;min-width:72px}
#performance .movement svg{vertical-align:-1px;margin-right:4px}
#performance .return{padding:5px;width:34px}
#performance .return svg{display:block;margin:auto}
#performance button:hover{filter:brightness(.91);background-color:#fff2}
#performance button:first-of-type:hover{background:#ffdfb4}
#performance input{accent-color:#ffdfb4;width:clamp(75px,26vw,320px);min-width:48px;cursor:pointer}
#performance output{font-variant-numeric:tabular-nums;white-space:nowrap}
#performance [role=status]{position:absolute;bottom:110%;left:0;white-space:normal;background:#261b17ed;padding:8px;border-radius:10px;min-width:175px}
#performance [role=status]:empty{display:none}
#performance :focus-visible{outline:2px solid #ffdfb4;outline-offset:1px}
@media(max-width:980px){#performance{bottom:calc(42px + env(safe-area-inset-bottom));gap:4px}#performance button{padding:4px 6px}#performance button:first-of-type{min-width:80px}}
@media(pointer:coarse){#performance button{min-height:40px}}
@media(max-width:420px){#performance{font-size:12px}#performance input{width:24vw}}
#panel{z-index:2}
</style>
<button type="button" disabled>Play v10</button>
<button type="button" class="movement" aria-label="Pause movement" title="Pause movement">
  <svg width="11" height="11" viewBox="0 0 12 12" fill="currentColor" aria-hidden="true"><path d="M1 1h3.5v10H1zM7.5 1H11v10H7.5z"/></svg><span>Pause</span>
</button>
<input type="range" min="0" max="10" step="0.001" value="0" aria-label="Studio playhead" disabled>
<output>0:00</output>
<button type="button" class="return" aria-label="Return to live portrait" title="Return to live portrait" hidden>
  <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d="M3 4v6h6M3.5 10a8.6 8.6 0 1 1 2.2 8.1"/>
  </svg>
</button>
<span role="status"></span>`;
document.body.append(bar);
const [play, idle, live] = bar.querySelectorAll('button');
const seek = bar.querySelector('input'), time = bar.querySelector('output'), status = bar.querySelector('[role=status]');
let active = false, returning = false, returnStart, heldFrame, heldAmount;
// The media clock can advance in bursts. Interpolate from display timestamps
// between audio observations and correct the phase gently. Seeking, pausing
// and real stalls bypass prediction so the recording remains authoritative.
let lastTick, lastPose, entry, pausedAt;
function pauseMovement(paused) {
  if (paused === movement.paused) return;
  const now = performance.now();
  if (paused) pausedAt = now;
  else {
    // Preserve the phase of either transition across a pause.
    if (entry !== undefined) entry += now - pausedAt;
    if (returning) returnStart += now - pausedAt;
  }
  lastTick = undefined;
  movement.paused = paused;
  const action = paused ? 'Resume' : 'Pause';
  idle.querySelector('span').textContent = action;
  idle.querySelector('path').setAttribute('d', paused ? 'M2 0L12 6 2 12Z' : 'M1 1h3.5v10H1zM7.5 1H11v10H7.5z');
  idle.setAttribute('aria-label', idle.title = action + ' movement');
}
idle.onclick = () => pauseMovement(!movement.paused);
function poseTime(now, pos) {
  if (!active || audio.paused || audio.seeking || audio.readyState < 3 || !pos) {
    lastTick = undefined;
    return pos;
  }
  const elapsed = (now - lastTick) / 1000;
  let next = pos;
  if (elapsed > 0 && elapsed < .08) {
    const predicted = lastPose + elapsed * audio.playbackRate;
    const error = pos - predicted;
    if (Math.abs(error) < .032) {
      next = Math.min(pos + .012, predicted + error * (1 - Math.exp(-12 * elapsed)));
    }
    // A media device can hold its first time stamp while priming. Never
    // replay a pose backwards during that interval.
    next = Math.max(lastPose, next);
  }
  lastTick = now;
  lastPose = next;
  return next;
}
function show(now = performance.now()) {
  let amount = Number(active);
  if (entry !== undefined) {
    const t = Math.max(0, Math.min(1, (now - entry) / 300));
    amount = t*t*(3-2*t);
    if (t === 1) entry = undefined;
  }
  if (returning) {
    const t = Math.max(0, Math.min(1, (now - returnStart) / 850));
    amount = heldAmount * (1 - t*t*t*(10 + t*(-15 + 6*t)));
    if (t === 1) {
      returning = false;
      if (!audio.ended) audio.currentTime = 0;
    }
  }
  const pos = active || returning || audio.ended ? audio.currentTime : 0;
  input[PLAYBACK] = amount;
  input[PLAYHEAD] = returning ? heldFrame : Math.min(239, poseTime(now, pos) * FPS);
  seek.value = pos;
  const stamp = Math.floor(pos / 60) + ':' + String(Math.floor(pos) % 60).padStart(2,'0');
  if (stamp !== time.textContent) time.textContent = stamp;
  const label = audio.ended || pos >= END ? 'Replay' : !active ? 'Play v10' : audio.paused ? 'Resume' : 'Pause';
  if (label !== play.textContent) play.textContent = label;
  idle.hidden = active;
  live.hidden = !active;
}
function reset() {
  if (!active) return;
  pauseMovement(false);
  entry = lastTick = undefined;
  heldAmount = input[PLAYBACK];
  heldFrame = input[PLAYHEAD];
  returnStart = performance.now();
  audio.pause();
  active = false;
  returning = true;
  status.textContent = '';
  show(returnStart);
}
function begin() {
  if (active) return;
  if (returning || audio.ended) audio.currentTime = 0;
  returning = false;
  active = true;
  status.textContent = '';
}
play.onclick = async () => {
  if (active && !audio.paused) {
    audio.pause();
    pauseMovement(true);
    play.textContent = 'Resume';
    return;
  }
  pauseMovement(false);
  if (!active && !returning) entry = performance.now();
  begin();
  if (audio.ended || audio.currentTime >= END) audio.currentTime = 0;
  try { await audio.play(); }
  catch (error) { if (error.name !== 'AbortError') { reset(); status.textContent = 'Could not play the recording.'; } }
  if (!movement.paused) show();
};
live.onclick = reset;
seek.oninput = () => {
  const pos = seek.valueAsNumber;
  begin();
  entry = lastTick = undefined;
  audio.currentTime = pos;
  pauseMovement(audio.paused);
  movement.sample = true;
  show();
};
audio.onended = reset;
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
studioAudio.then(blob => {
  if (!blob) return failed();
  audio.src = URL.createObjectURL(blob.slice(0, blob.size, 'audio/wav'));
}).catch(failed);
beforeFrame.add(now => { if (!movement.paused && (active || returning)) show(now); });
