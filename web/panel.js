// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// The controls beside him. A press writes into the core's input (see ENGINE.md) or moves the camera.
import { beforeFrame, input, setAdaptive, turnTo, view } from './avatar.js';

const MOOD = 11; // index into the input
const MOODS = [['Smile', 1], ['Grin', 2], ['Surprised', 3], ['Sad', 4], ['Angry', 5], ['Kiss', 6], ['Wink', 7, 700], ['Nod', 8, 1400], ['Shake', 9, 1400]];
const VIEWS = [['Front', 0], ['Left', -90], ['Right', 90], ['Back', 180], ['Close-up', 0, 2], ['Turn', NaN]];
if (document.documentElement.dataset.portrait === 'claudia') {
  VIEWS.push(['Cheek L', -31, 2.85], ['Skin', 0, 3.55], ['Cheek R', 31, 2.85]);
}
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
for (const [name, mood, duration] of MOODS) add(moods, name, button => {
  if (input[MOOD] === mood) return feel();
  feel(button, mood);
  if (duration) ending = setTimeout(feel, duration);
});

let turning;
function show(button) {
  cancelAnimationFrame(turning);
  turning = undefined;
  press(views, button);
}
for (const [name, degrees, zoom = 1] of VIEWS) add(views, name, button => {
  if (!Number.isNaN(degrees)) {
    show(button);
    // Keep the entire lean in view when inspecting the recorded take in profile.
    const profile = input[12] && Math.abs(degrees) === 90;
    return turnTo(degrees * Math.PI / 180, 0, profile ? .52 : zoom);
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

panel.open = innerWidth >= 760 && document.documentElement.dataset.portrait !== 'claudia';
panel.hidden = !input;
if (input && document.documentElement.dataset.portrait === 'claudia') {
  const section = document.createElement('section');
  section.innerHTML = '<h2>Render resolution</h2><div class="line"></div><small></small>';
  const group = section.querySelector('.line'), info = section.querySelector('small');
  for (const name of ['Native', 'Auto']) add(group, name, button => {
    setAdaptive(name === 'Auto');
    press(group, button);
  });
  press(group, group.firstElementChild);
  const canvas = document.querySelector('canvas');
  beforeFrame.add(() => {
    if (!panel.open) return;
    const percent = Math.round(100 * canvas.width / (canvas.clientWidth * devicePixelRatio));
    const text = `${canvas.width} × ${canvas.height} pixels · ${percent}%`;
    if (info.textContent !== text) info.textContent = text;
  });
  panel.querySelector('summary').after(section);
  if (document.documentElement.hasAttribute('data-performance')) import('./performance.js');
}
