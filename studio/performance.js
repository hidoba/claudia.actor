// The studio idle and all three recordings share one transport. An audio
// element owns each recording's clock, even when the display drops frames.
import { beforeFrame, input, movement, studioAudio, roomAudio, coldAudio, view } from './avatar.js';
import { cameraParams, readSettings, saveSettings } from './settings.js';

const settings = readSettings();
let idlePaused = !settings.idle;
const PLAYBACK = 12, PLAYHEAD = 13, FPS = 24;
const sequences = [{
  id:'welcome', name:'Welcome to my page', line:'Let me bypass all your permissions',
  idle:true, duration:10, voice:voice(await studioAudio),
}];
if (roomAudio) {
  const [room,cold] = await Promise.all([import('./warning.js'),import('./cold.js')]);
  const roomShot = { ...room, time:0, warning:true };
  const coldShot = { ...cold, time:0, cold:true };
  sequences.push({
    id:'room', name:'My room', line:'I was trying to warn',
    idle:false, duration:room.duration, voice:voice(await roomAudio), shot:roomShot,
  }, {
    id:'cold', name:'Cold Light', line:'Under the skylight',
    idle:false, duration:cold.duration, voice:voice(await coldAudio), shot:coldShot,
  });
  enableOrbit([roomShot,coldShot]);
}

// Local media URLs keep seeks independent of server byte-range support.
function voice(blob) {
  if (!blob) return null;
  const audio = new Audio();
  audio.preload = 'auto';
  audio.src = URL.createObjectURL(blob.slice(0,blob.size,'audio/wav'));
  return audio;
}

const bar = document.createElement('div');
bar.id = 'performance';
bar.setAttribute('role','group');
bar.setAttribute('aria-label','Sequence playback');
bar.innerHTML = `
<style>
#performance{
  --peach:#ffdfb4;display:flex;align-items:center;gap:10px;position:fixed;left:50%;
  bottom:calc(16px + env(safe-area-inset-bottom));transform:translateX(-50%);
  box-sizing:border-box;width:min(624px,calc(100vw - 24px));padding:6px;border-radius:28px;
  color:#fffaf4;background:#191615ed;border:1px solid #fff3;box-shadow:0 3px 14px #0002;
  font:500 13px/1.3 system-ui;user-select:none
}
#performance button,#performance .picker{
  position:relative;display:flex;align-items:center;justify-content:center;flex:none;
  height:42px;border:0;border-radius:21px;cursor:pointer;background:transparent;
  color:inherit;font:inherit;box-sizing:border-box
}
#performance .picker{background:#ffffff10;text-align:left;gap:9px;padding:0 12px 0 15px}
#performance .names{display:grid;gap:1px;min-width:0;width:186px}
#performance .names span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
#performance .name{font-weight:650}
#performance .line{font-size:10.5px;color:#e4d7c9}
#performance select{
  position:absolute;inset:0;width:100%;height:100%;opacity:0;cursor:pointer;
  font:500 16px system-ui;color-scheme:dark
}
#performance svg{display:block;flex:none}
#performance button:hover,#performance .picker:hover{background:#ffffff1f}
#performance .picker.single{background:transparent;cursor:default}
#performance .play{gap:6px;width:92px;background:var(--peach);color:#281c13;font-weight:650}
#performance .play:hover{background:#ffead0}
#performance .return{width:42px;padding:0}
#performance .play:disabled{opacity:.65;cursor:default}
#performance input{margin:0;min-width:0;flex:1;cursor:pointer;accent-color:var(--peach);height:30px}
#performance output{font-variant-numeric:tabular-nums;white-space:nowrap;font-size:12px}
#performance output span+span{color:#c5bbb2}
#performance [role=status]{position:absolute;bottom:110%;left:0;background:#261b17ed;padding:8px;border-radius:10px}
#performance [role=status]:empty{display:none}
#performance :focus-visible,#performance .picker:focus-within{outline:2px solid var(--peach);outline-offset:1px}
html[data-dialogue] canvas{width:min(100vw,177.777778vh);height:min(100vh,56.25vw);margin:auto}
html[data-cold] canvas{width:min(100vw,133.611111vh);height:min(100vh,74.844075vw)}
#camera-views{position:fixed;top:calc(12px + env(safe-area-inset-top));left:50%;transform:translateX(-50%);display:flex;gap:6px;z-index:1}
#camera-views button{background:#171412e6;color:#ffdfb4;border:1px solid #fff2;padding:7px 13px;border-radius:20px;cursor:pointer;font:600 12px/1.3 system-ui;z-index:1}
html:not([data-dialogue]) #camera-views,html:not([data-cold]) #full-body{display:none}
@media(max-width:440px){#camera-views{flex-direction:column;align-items:center}}
#panel{z-index:2}
@media(pointer:coarse){#camera-views button{min-height:40px}}
@media(max-width:1250px){html[data-portrait=claudia] #performance{bottom:calc(88px + env(safe-area-inset-bottom))}}
@media(max-width:590px){
  #performance{display:grid;grid-template-columns:1fr auto 40px;gap:3px 8px;max-width:400px;border-radius:24px;padding-bottom:3px}
  #performance .picker{min-width:0;justify-content:space-between;padding:0 10px 0 12px}
  #performance .names{width:auto}
  #performance .play{grid-column:2/4;width:100%}
  #performance input{width:calc(100% - 10px);margin-left:10px}
  #performance .return{width:40px;height:40px}
  #performance output{font-size:11px}
}
@media(max-width:382px){
  #performance output span+span{display:none}
  #performance .line{font-size:10px}
}
@media(max-width:354px){
  #performance .picker{grid-column:1/3}
  #performance .play{grid-column:3}
  #performance .play span{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}
}
</style>
<label class="picker">
  <span class="names" aria-hidden="true"><span class="name"></span><span class="line"></span></span>
  <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m3 6 5 5 5-5"/></svg>
  <select aria-label="Sequence"></select>
</label>
<button type="button" class="play">
  <svg width="12" height="12" viewBox="0 0 12 12" fill="currentColor" aria-hidden="true"><path/></svg>
  <span></span>
</button>
<input type="range" min="0" step="0.001" value="0" aria-label="Sequence position">
<output aria-live="off"><span></span><span></span></output>
<button type="button" class="return">
  <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d="M3 4v6h6M3.5 10a8.6 8.6 0 1 1 2.2 8.1"/>
  </svg>
</button>
<span role="status"></span>`;
document.body.append(bar);
const picker = bar.querySelector('select');
if (sequences.length===1) {
  picker.disabled = true;
  picker.hidden = true;
  picker.previousElementSibling.remove();
  picker.parentElement.classList.add('single');
  picker.parentElement.firstElementChild.removeAttribute('aria-hidden');
}
const play = bar.querySelector('.play'), playLabel = play.querySelector('span');
const seek = bar.querySelector('input'), revert = bar.querySelector('.return');
const [elapsed,total] = bar.querySelectorAll('output span');
const status = bar.querySelector('[role=status]');
const idleControls = document.createElement('section');
idleControls.innerHTML = '<h2>Idle animation</h2><button class="wide" type="button">Pause idle</button>';
document.querySelector('#panel').append(idleControls);
const idleButton = idleControls.querySelector('button');
const stamp = t => Math.floor(t/60) + ':' + String(Math.floor(t)%60).padStart(2,'0');
let current, state, transition, entry, lastTick, lastPose, request = 0;

function showTime(pos) {
  seek.value = pos;
  const label = stamp(pos);
  if (elapsed.textContent !== label) {
    elapsed.textContent = label;
    seek.setAttribute('aria-valuetext',label+' of '+stamp(current.duration));
  }
}
function setState(next) {
  state = next;
  bar.dataset.state = next;
  const playing = next==='playing';
  const action = playing ? 'Pause' : next==='ended' ? 'Replay' : next==='paused' && +seek.value>0 ? 'Resume' : 'Play';
  playLabel.textContent = action;
  play.title = action+' · '+current.line;
  play.querySelector('path').setAttribute('d',playing?'M1 1h3.5v10H1zM7.5 1H11v10H7.5z':'M2 0.6L11 6 2 11.4Z');
  idleControls.hidden = next!=='idle';
  idleButton.textContent = idlePaused ? 'Resume idle' : 'Pause idle';
  movement.paused = next==='paused' || next==='ended' || (next==='idle' && idlePaused);
  movement.sample = true;
  lastTick = undefined;
}

// Smooth small bursts in audio.currentTime without accumulating drift.
function poseTime(now, pos) {
  const audio = current.voice;
  if (!audio || audio.paused || audio.seeking || audio.readyState<3 || !pos) {
    lastTick = undefined;
    return pos;
  }
  const dt = (now-lastTick)/1000;
  let next = pos;
  if (dt>0 && dt<.08) {
    const predicted = lastPose + dt*audio.playbackRate;
    const error = pos-predicted;
    if (Math.abs(error)<.032) next = Math.min(pos+.012,predicted+error*(1-Math.exp(-12*dt)));
    next = Math.max(lastPose,next);
  }
  lastTick = now;
  lastPose = next;
  return next;
}

function position(pos, now) {
  if (current.shot) current.shot.time = pos;
  else {
    const t = entry ? Math.min(1,pos/.3) : 1;
    input[PLAYBACK] = t*t*(3-2*t);
    input[PLAYHEAD] = Math.min(239,poseTime(now,pos)*FPS);
  }
  showTime(pos);
}
function stopAudio() {
  request++;
  if (!current?.voice) return;
  current.voice.pause();
  current.voice.currentTime = 0;
}
function reset(smooth) {
  stopAudio();
  status.textContent = '';
  lastTick = transition = undefined;
  entry = false;
  showTime(0);
  if (current.idle && smooth && input[PLAYBACK]>0) {
    transition = {start:performance.now(), amount:input[PLAYBACK]};
    setState('returning');
    return;
  }
  movement.seekId++;
  input[PLAYBACK] = input[PLAYHEAD] = 0;
  if (current.shot) {
    current.shot.time = 0;
    current.shot.resetView();
  }
  setState(current.idle ? 'idle' : 'paused');
}

function start() {
  const {voice} = current;
  if (!voice || voice.error) return;
  if (state==='ended' || voice.currentTime>=current.duration) {
    movement.seekId++;
    voice.currentTime = 0;
  }
  entry = state==='idle' || state==='returning' || (entry && voice.currentTime<.3);
  transition = undefined;
  status.textContent = '';
  setState('playing');
  const id = ++request;
  voice.play().catch(error => {
    if (id!==request) return;
    setState('paused');
    status.textContent = error.name==='NotAllowedError' ? 'Press Play to start with sound.' : 'The recording could not play.';
  });
}
function selectSequence(sequence, initial = {}) {
  if (current!==sequence) stopAudio();
  current = sequence;
  picker.value = current.id;
  const {name,line,shot,idle,duration,voice} = current;
  document.documentElement.toggleAttribute('data-dialogue',!!shot);
  document.documentElement.toggleAttribute('data-cold',!!shot?.cold);
  movement.macro = shot ?? null;
  bar.querySelector('.name').textContent = name;
  bar.querySelector('.line').textContent = line;
  picker.title = name+' · '+line;
  revert.setAttribute('aria-label',revert.title = idle ? 'Return to idle' : 'Revert to beginning');
  seek.max = duration;
  total.textContent = ' / '+stamp(duration);
  elapsed.textContent = '';
  reset(false);
  if (shot && (initial.yaw || initial.pitch || initial.zoom)) shot.setView(initial);
  play.disabled = seek.disabled = !voice || !!voice.error;
  if (play.disabled) {
    status.textContent = 'Could not load this recording.';
    return;
  }
  // A time by itself links to a still pose. An explicit autoplay request
  // starts there, subject to the browser's audio policy.
  if (initial.time != null) seekTo(Math.min(duration,initial.time));
  if (initial.autoplay ?? (!idle && initial.time == null)) start();
}
for (const sequence of sequences) {
  picker.add(new Option(sequence.name,sequence.id));
  const audio = sequence.voice;
  if (!audio) continue;
  audio.onended = () => {
    if (current!==sequence || !audio.ended || state!=='playing') return;
    if (current.idle) {
      reset(true);
      saveSettings({time:null,autoplay:null});
    }
    else {
      position(current.duration);
      setState('ended');
    }
  };
  audio.onerror = () => {
    if (current!==sequence) return;
    reset(false);
    play.disabled = seek.disabled = true;
    status.textContent = 'Could not load this recording.';
  };
}
// A copied link opens the selected performance. Leave the LAN path, any
// rendering options and the fragment intact, without reloading the GPU.
picker.onchange = () => {
  const selected = sequences[picker.selectedIndex];
  selectSequence(selected);
  saveSettings({sequence:selected.id, time:null, autoplay:null,
    ...cameraParams(selected.shot ? undefined : view)});
};
play.onclick = () => {
  if (state!=='playing') {
    start();
    const time = current.voice.currentTime;
    saveSettings({time:time ? +time.toFixed(3) : null, autoplay:(current.idle || time) ? true : null});
    return;
  }
  request++;
  current.voice.pause();
  setState('paused');
  position(current.voice.currentTime);
  saveSettings({time:seek.valueAsNumber,autoplay:null});
};
idleButton.onclick = () => {
  idlePaused = !idlePaused;
  setState('idle');
  saveSettings({idle:!idlePaused, time:null, autoplay:null});
};
revert.onclick = () => {
  reset(true);
  saveSettings({time:null, autoplay:current.idle ? null : false,
    ...cameraParams(current.shot ? undefined : view)});
};
function seekTo(pos) {
  movement.seekId++;
  const ended = pos>=current.duration;
  transition = undefined;
  entry = false;
  if (ended) {
    request++;
    current.voice.pause();
  }
  current.voice.currentTime = pos;
  setState(ended ? 'ended' : state==='playing' ? 'playing' : 'paused');
  position(pos);
}
seek.oninput = () => seekTo(seek.valueAsNumber);
seek.onchange = () => saveSettings({time:seek.valueAsNumber,autoplay:state==='playing' ? true : null});
beforeFrame.add(now => {
  if (state==='playing') {
    position(Math.min(current.duration,current.voice.currentTime),now);
  } else if (transition) {
    const t = Math.max(0,Math.min(1,(now-transition.start)/850));
    input[PLAYBACK] = transition.amount * (1-t*t*t*(10+t*(-15+6*t)));
    if (t===1) {
      transition = undefined;
      input[PLAYHEAD] = 0;
      setState('idle');
    }
  }
});
selectSequence(sequences.find(sequence => sequence.id===settings.sequence) ?? sequences[0],settings);

// Keep the viewer's orbit separate from both the captured camera track and
// the studio portrait. The core can reframe a paused pose without resampling it.
function enableOrbit(shots) {
  const canvas = document.querySelector('canvas');
  const home = document.createElement('button');
  home.id = 'reset-view';
  home.type = 'button';
  home.textContent = 'Reset view';
  home.title = 'Return to the recorded camera angle';
  home.hidden = true;
  const views=document.createElement('div'), wide=document.createElement('button');
  views.id='camera-views';
  wide.type='button';
  wide.id='full-body';
  views.append(wide,home);
  document.body.append(views);
  let yaw = 0, pitch = 0, zoom=1, drag;
  function refreshView(){
    wide.textContent=zoom < .24 ? 'Recorded shot' : 'Full body';
    home.hidden = !yaw && !pitch && (zoom===1 || zoom===.16);
  }
  function orbit(focus, controls, track) {
    if (!yaw && !pitch && zoom===1) return focus;
    const pull = Math.max(0,(1/zoom-1)/5.25);
    track[3]=zoom>1 ? track[3]/zoom : track[3]*(1-pull)+6600*pull;
    // Once fully out, inspect both arms from a steady waist-centred orbit.
    controls[2]*=1-pull;
    controls[3]*=1-pull;
    track[4]*=1-pull;
    controls[2] += yaw;
    controls[3] += pitch;
    // Let the lens follow the nearer eye or the back of the bob as we turn.
    return undefined;
  }
  for (const shot of shots) {
    const sample = shot.sample;
    shot.sample = (time, controls, track, guide) =>
      orbit(sample(time,controls,track,guide),controls,track);
    shot.setView = angles => {
      yaw = angles.yaw * Math.PI/180;
      pitch = angles.pitch * Math.PI/180;
      zoom = shot.cold ? Math.min(1.7,angles.zoom??1) : 1;
      refreshView();
    };
    shot.resetView = () => {
      drag = undefined;
      shot.setView({yaw:0,pitch:0});
    };
  }
  function resetView() {
    if (!movement.macro) return;
    movement.macro.resetView();
    saveSettings(cameraParams());
  }
  wide.onclick = () => {
    if (zoom < .24) return resetView();
    zoom=.16;
    refreshView();
    saveSettings(cameraParams({yaw,pitch,zoom}));
  };
  canvas.addEventListener('wheel', event => {
    if (!movement.macro?.cold) return;
    zoom = Math.min(1.7,Math.max(.16,zoom*Math.exp(-event.deltaY*(event.ctrlKey ? .01 : .002))));
    refreshView();
    saveSettings(cameraParams({yaw,pitch,zoom}));
  },{passive:true});
  home.onclick = resetView;
  canvas.addEventListener('dblclick', resetView);
  canvas.addEventListener('pointerdown', event => {
    if (!movement.macro || !event.isPrimary || event.button !== 0) return;
    canvas.setPointerCapture(event.pointerId);
    drag = event;
  });
  canvas.addEventListener('pointermove', event => {
    if (!movement.macro || drag?.pointerId !== event.pointerId) return;
    const gain = Math.PI / Math.min(640, canvas.clientWidth);
    yaw = (yaw + (event.clientX - drag.clientX) * gain) % (2 * Math.PI);
    pitch = Math.max(-.6, Math.min(.6, pitch + (event.clientY - drag.clientY) * gain));
    drag = event;
    refreshView();
  });
  for (const type of ['pointerup','pointercancel','lostpointercapture']) {
    canvas.addEventListener(type, event => {
      if (event.pointerId !== drag?.pointerId) return;
      drag = undefined;
      if (movement.macro) saveSettings(cameraParams({yaw,pitch,zoom}));
    });
  }
}
