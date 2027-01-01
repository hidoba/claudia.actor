// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// The controls beside him. A press writes into the core's input (see ENGINE.md) or moves the camera.
import { afterFrame, beforeFrame, input, lensSettings, motionBlur, simulateWebcam, turnTo, view } from './avatar.js';
import { readSettings, saveSettings, stops } from './settings.js';

const MOOD = 11; // index into the input
const studio = document.documentElement.dataset.portrait === 'claudia';
const settings = readSettings();
const MOODS = [['Smile', 1], ['Grin', 2], ['Surprised', 3], ['Sad', 4], ['Angry', 5], ['Kiss', 6], ['Wink', 7, 700], ['Nod', 8, 1400], ['Shake', 9, 1400]];
const VIEWS = [['Front', 0], ['Left', -90], ['Right', 90], ['Back', 180], ['Close-up', 0, 2], ['Turn', NaN]];
const TURN = 0.6; // radians per second

const panel = document.querySelector('#panel'), moods = document.querySelector('#moods'), views = document.querySelector('#views');
const press = (group, chosen) => { for (const button of group.children) button.setAttribute('aria-pressed', button === chosen); };
const add = (group, name, onclick) => {
  const button = Object.assign(document.createElement('button'), { textContent: name, onclick: () => onclick(button) });
  group.append(button);
};

// An expression stays until it is pressed again. Gestures end by themselves.
let ending;
function feel(button, mood = 0) {
  clearTimeout(ending);
  input[MOOD] = mood;
  press(moods, button);
}
if (!studio) for (const [name, mood, duration] of MOODS) add(moods, name, button => {
  if (input[MOOD] === mood) return feel();
  feel(button, mood);
  if (duration) ending = setTimeout(feel, duration);
});

if (studio && document.documentElement.hasAttribute('data-performance') &&
    document.documentElement.hasAttribute('data-lens') && !new URLSearchParams(location.search).has('capture')) {
  const section = document.createElement('section');
  section.innerHTML = '<h2>Simulate webcam</h2><div class="line" id="webcam" role="group" aria-label="Simulate webcam"></div>';
  const buttons = section.lastElementChild;
  const status = document.createElement('small');
  status.setAttribute('role','status');
  const report = text => { status.textContent = text; section.append(status); };
  let choice;
  async function selectWebcam(button) {
    if (choice===button) return;
    choice = button;
    press(buttons,choice);
    status.remove();
    if (button===buttons.firstElementChild) return simulateWebcam(null);
    try {
      const {callPreview} = await import('./stream.js');
      if (choice===button) simulateWebcam(callPreview(document.querySelector('canvas'),report));
    } catch (error) {
      if (choice!==button) return;
      choice = buttons.firstElementChild;
      press(buttons,choice);
      saveSettings({webcam:false});
      report('Could not load webcam simulation.');
      console.warn(error);
    }
  }
  for (const label of ['Off','On']) add(buttons,label,button => {
    saveSettings({webcam:label==='On'});
    selectWebcam(button);
  });
  panel.append(section);
  selectWebcam(buttons.children[+settings.webcam]);
}

if (studio && document.documentElement.hasAttribute('data-motion')) {
  const section = document.createElement('section');
  section.innerHTML = '<h2>Motion blur</h2><div class="line" id="shutter"></div>';
  panel.append(section);
  const buttons = section.lastElementChild;
  for (const label of ['Off','On']) add(buttons, label, button => {
    motionBlur(label === 'On');
    press(buttons, button);
    saveSettings({motionBlur:label==='On'});
  });
  press(buttons, buttons.children[+settings.motionBlur]);
}

if (studio && document.documentElement.hasAttribute('data-lens')) {
  const section = document.createElement('section');
  section.innerHTML = `<h2>Depth of field</h2>
    <div class="line" id="dof" role="group" aria-label="Depth of field"></div>
    <label class="line" for="aperture" style="margin:8px 2px 0">Aperture
      <output for="aperture" style="text-align:right;color:#ffdfb4"></output></label>
    <input id="aperture" class="wide" type="range" min="0" step="1" style="accent-color:#ffc36b;cursor:pointer">`;
  const group = section.querySelector('#dof');
  const stop = section.querySelector('input'), value = section.querySelector('output');
  const modes = ['off','poisson'];
  function update() {
    press(group, group.children[modes.indexOf(lensSettings.mode)]);
    value.textContent = 'f/' + lensSettings.aperture;
    stop.setAttribute('aria-valuetext',value.textContent);
  }
  for (const [i,label] of ['Off','On'].entries()) add(group,label,() => {
    lensSettings.mode = modes[i];
    update();
    saveSettings({dof:i===1});
  });
  stop.max = stops.length-1;
  stop.value = stops.indexOf(lensSettings.aperture);
  stop.oninput = () => {
    lensSettings.aperture = stops[stop.valueAsNumber];
    lensSettings.mode = 'poisson';
    update();
    saveSettings({dof:true,aperture:lensSettings.aperture});
  };
  update();
  panel.append(section);
}

if (!studio) {
  let turning;
  function show(button) {
    cancelAnimationFrame(turning);
    turning = undefined;
    press(views, button);
  }
  for (const [name, degrees, zoom = 1] of VIEWS) add(views, name, button => {
    if (!Number.isNaN(degrees)) {
      show(button);
      return turnTo(degrees * Math.PI / 180, 0, zoom);
    }
    const stop = turning;
    show(stop ? undefined : button);
    if (stop) return turnTo(view.yaw, view.pitch, 1);
    const from = view.yaw;
    let start;
    const step = now => {
      start ??= now;
      turnTo(from + (now - start) / 1000 * TURN, 0, 1);
      turning = requestAnimationFrame(step);
    };
    turning = requestAnimationFrame(step);
  });
  document.querySelector('canvas').addEventListener('pointerdown', () => show()); // his head is in the user's hands now
}

function addFrameRate() {
  const counter = document.createElement('span');
  counter.id = 'fps';
  counter.style.cssText = `position:fixed;top:calc(12px + env(safe-area-inset-top));left:calc(12px + env(safe-area-inset-left));
    padding:6px 10px;border-radius:12px;background:#171412e0;font:600 12px/1.5 system-ui;font-variant-numeric:tabular-nums;
    z-index:3;pointer-events:none;user-select:none`;
  panel.before(counter);
  let since, count;
  function reset() {
    since = undefined;
    count = 0;
    counter.textContent = '– FPS';
  }
  reset();
  document.addEventListener('visibilitychange', reset);
  // Count completed render work, even with the controls closed.
  afterFrame.add(now => {
    if (document.hidden) return;
    if (since === undefined) { since = now; return; }
    count++;
    const elapsed = now - since;
    if (elapsed < 500) return;
    const text = Math.round(count * 1000 / elapsed) + ' FPS';
    if (counter.textContent !== text) counter.textContent = text;
    count = 0;
    since = now;
  });
}

panel.open = studio ? settings.controls : innerWidth >= 760;
panel.hidden = !input;
if (input && studio) {
  const section = document.createElement('section');
  section.innerHTML = '<h2>Native resolution</h2><small></small>';
  const info = section.querySelector('small');
  const canvas = document.querySelector('canvas');
  beforeFrame.add(() => {
    if (!panel.open) return;
    const percent = Math.round(100 * canvas.width / (canvas.clientWidth * devicePixelRatio));
    const text = `${canvas.width} × ${canvas.height} pixels · ${percent}%`;
    if (info.textContent !== text) info.textContent = text;
  });
  panel.querySelector('summary').after(section);
  if (settings.fps) addFrameRate();
  panel.ontoggle = () => saveSettings({controls:panel.open});
  if (document.documentElement.hasAttribute('data-performance') && !new URLSearchParams(location.search).has('capture')) {
    import('./performance.js').catch(error => {
      console.error(error);
      document.querySelector('#loading')?.fail(error);
    });
  }
}
