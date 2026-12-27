// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Conversation: a language model in the browser answers what the user types or says, aloud, and the avatar's lips follow. This file
// fills the panel's last section. The model and its program load only after a click: llm.js runs them, and ear.js decides when the user speaks.
import { beforeFrame, conversation, hear, input, stopMicrophone } from './avatar.js';
import { createEar, createEchoTest } from './ear.js';
import { createLipsync } from './lipsync.js';

const RATE = 24000; // of the model's voice
const LEAD = 0.07; // seconds the lips get the sound before it is heard, so that they close in time for m, b, p
const ANDROID = /\bAndroid\b/i.test(navigator.userAgent);

const section = document.querySelector('#talk'), lipButton = document.querySelector('#mic');
section.insertAdjacentHTML('beforeend', `
<form id="chat" hidden>
  <div role="log" aria-label="Conversation"></div>
  <small role="status"></small>
  <div class="line"><input aria-label="Message" placeholder="Say something" maxlength="2000" autocomplete="off" enterkeyhint="send"><button>Send</button></div>
  <div class="line"><button type="button" aria-pressed="false">Talk</button><button type="button">Stop</button></div>
  <div class="line"><button type="button" aria-pressed="false" title="callable-lipsync, a speech model for the face. He answers a quarter of a second later.">Finer lips and nods (18 MB)</button></div>
</form>
<form id="model">
  <button class="wide"></button>
  <progress class="wide" hidden></progress>
  <small><span role="status"></span> From Hugging Face, stays in this browser. What you say never leaves this device.
    <a href="https://huggingface.co/LiquidAI/LFM3-Audio-2B-GGUF/blob/main/LICENSE" target="_blank" rel="noreferrer">LFM Open License</a></small>
</form>`);
const chat = section.querySelector('#chat'), [log, status] = chat.children, [, talk, halt, finer] = chat.querySelectorAll('button');
const line = chat.querySelector('input');
const model = section.querySelector('#model'), [start, progress, terms] = model.children, note = terms.firstChild;

let audio, voice; // the first node his voice goes through
let toEars, toLips, lag; // delays that keep the two LEAD apart, and the seconds from the start of a piece until it is heard
let ears; // the last node before the speakers
let lipsync; // while the user wants it: moves his face instead of core/voice.zig, and holds the sound back until it can
let worker, opening = false, loaded = false;
let stored = false; // whether the browser has the model already
let microphone; // while it is open: { stream, context }
let hearing = false; // the user is speaking
let id = 0, thinking = false; // the newest answer, and whether it is still being made
const answers = []; // their paragraphs in the log
let said = [], playing = new Set(), playAt = 0; // pieces of the newest answer { length, start }, and those yet to end
let waiting = false; // the model has made a piece and waits until it may go on
let problem = ''; // with the microphone
const echo = createEchoTest();

function show() {
  const speaking = playing.size > 0;
  const state = hearing ? 'Listening' : speaking ? 'Speaking' : thinking ? 'Thinking' : problem || (microphone ? 'Listening' : 'Type, or press Talk');
  if (status.textContent !== state) status.textContent = state;
  talk.setAttribute('aria-pressed', !!microphone);
  halt.disabled = !speaking && !thinking;
  lipButton.disabled = speaking || thinking || !!microphone;
  chat.hidden = !loaded;
  model.hidden = loaded;
  start.textContent = opening ? 'Cancel' : stored ? 'Start' : 'Download 1.23 GB';
  progress.hidden = !opening;
  conversation.active = opening || loaded;
  const attentive = hearing || !speaking && (thinking || !!microphone);
  if (conversation.attentive && !attentive) input[7] = 0; // his eyes are free again
  conversation.attentive = attentive;
}
function write(text, who = '') {
  const p = document.createElement('p');
  p.className = who;
  p.textContent = text;
  log.append(p);
  log.scrollTop = log.scrollHeight;
  return p;
}

// Model
function send(job, data) {
  if (!worker) {
    worker = new Worker(new URL('llm.js', import.meta.url), { type: 'module' });
    worker.onmessage = receive;
    worker.onerror = event => close(event.message || 'its program did not load');
  }
  worker.postMessage({ job, ...data });
}
// Frees everything the model holds.
function close(error) {
  stop();
  closeMicrophone();
  worker?.terminate();
  worker = undefined;
  const full = opening && /memory|limit|lost/i.test(error);
  opening = loaded = thinking = waiting = false;
  note.textContent = full ? 'This device does not have enough free memory for his language model. Closing other tabs and programs may help.'
    : error ? `This did not work: ${error}.` : '';
  show();
}
async function openSound() {
  await audio.audioWorklet.addModule('mic.js');
  const lips = new AudioWorkletNode(audio, 'mic');
  lips.port.onmessage = event => {
    echo.said(event.data);
    if (playing.size) hear(event); // the lips are free for other sound while he is silent
  };
  voice = new GainNode(audio);
  toLips = new DelayNode(audio);
  toEars = new DelayNode(audio);
  voice.connect(toLips).connect(new BiquadFilterNode(audio, { frequency: 7000 })) // mic.js resamples to 16 kHz, which has no room for more than 8
    .connect(lips).connect(audio.destination); // silent, but keeps the node running
  ears = new GainNode(audio);
  voice.connect(toEars).connect(ears).connect(audio.destination);
}
model.onsubmit = async event => {
  event.preventDefault();
  if (opening) return close();
  note.textContent = '';
  opening = true;
  progress.removeAttribute('value');
  log.replaceChildren();
  show();
  audio ??= new AudioContext({ sampleRate: RATE }); // sound needs a click
  audio.resume();
  try {
    if (!voice) await openSound();
    if (opening) send('open', { download: !stored });
  } catch (error) {
    close(error.message);
  }
};
function receive({ data }) {
  if (data.failure) return close(data.failure);
  if (data.look) stored = data.stored;
  if (data.missing) {
    stored = false;
    close();
    note.textContent = 'The browser has deleted it.';
  }
  if (data.stage) {
    note.textContent = `${data.stage} · ${Math.floor(data.progress * 100)}%.`;
    progress.value = data.progress;
  }
  if (data.ready) {
    opening = false;
    stored = true;
    loaded = true;
  }
  if (data.kept !== undefined && answers[data.id]) { // an interrupted answer: only what was heard
    answers[data.id].textContent = `${answers[data.id].textContent.slice(0, data.kept).trimEnd()} …`;
  } else if (data.id === id && thinking) {
    if (data.text) {
      answers[id] ??= write('');
      answers[id].textContent += data.text;
      log.scrollTop = log.scrollHeight;
    }
    if (data.pcm) play(data.pcm);
    if (data.done) thinking = false;
  }
  show();
}

// Answers
function ask(text) {
  stop();
  stopMicrophone?.(); // the one for the lips
  audio.resume();
  const latency = audio.outputLatency || 0; // of the speakers, long for wireless ones, and known only while sound runs
  const held = lipsync ? lipsync.delay : 0; // it allows for the latency by itself
  toEars.delayTime.value = Math.max(0, LEAD - latency);
  toLips.delayTime.value = Math.max(0, held + latency - LEAD);
  lag = lipsync ? held + latency : Math.max(LEAD, latency);
  said = [];
  thinking = true;
  send('answer', { id: ++id, text });
}
function play(pcm) {
  waiting = true;
  // The model likes to begin with up to a second of silence, which nobody needs to wait for.
  let from = 0;
  if (!said.some(piece => piece.start > -Infinity)) {
    const loud = pcm.findIndex(x => Math.abs(x) > 0.02);
    if (loud < 0) {
      said.push({ length: pcm.length, start: -Infinity });
      return more();
    }
    from = Math.max(0, loud / RATE - 0.05);
  }
  const buffer = new AudioBuffer({ length: pcm.length, sampleRate: RATE });
  buffer.copyToChannel(pcm, 0);
  const source = new AudioBufferSourceNode(audio, { buffer });
  source.connect(voice);
  const at = Math.max(playAt, audio.currentTime + 0.025);
  source.start(at, from);
  playAt = at + buffer.duration - from;
  said.push({ length: pcm.length, start: at - from + lag });
  playing.add(source);
  source.onended = () => {
    playing.delete(source);
    more();
    show();
  };
  more();
}
// Keeps about a second of speech ahead, without making the rest of a long answer that may be interrupted.
function more() {
  if (!waiting || playing.size > 2) return;
  waiting = false;
  send('more');
}
function stop() {
  if (!thinking && !playing.size) return;
  const now = audio.currentTime;
  send('stop', { samples: said.reduce((sum, { length, start }) => sum + Math.min(length, Math.max(0, Math.floor((now - start) * RATE))), 0) });
  for (const source of playing) {
    source.onended = null;
    source.stop();
  }
  playing.clear();
  if (lipsync) { // what it still holds back must not be heard
    lipsync.hush();
    ears.gain.cancelScheduledValues(now);
    ears.gain.setValueAtTime(0, now);
    ears.gain.setValueAtTime(1, now + lipsync.delay);
  }
  playAt = 0;
  thinking = waiting = false;
}
halt.onclick = () => {
  stop();
  show();
};
finer.onclick = async () => {
  stop();
  if (lipsync) {
    beforeFrame.delete(lipsync.show);
    voice.disconnect(lipsync.input);
    lipsync.stop();
    lipsync = undefined;
    voice.connect(toEars);
  } else {
    finer.disabled = true;
    problem = '';
    try {
      const made = await createLipsync(audio, { onprogress({ bytes, total }) { finer.textContent = `Loading ${Math.floor(bytes / total * 100)}%`; } });
      stop(); // he may have begun to speak meanwhile
      lipsync = made;
      voice.disconnect(toEars);
      voice.connect(lipsync.input);
      lipsync.output.connect(ears);
      beforeFrame.add(lipsync.show);
    } catch (error) {
      problem = `No finer lips: ${error.message}`;
    }
    finer.textContent = 'Finer lips and nods';
    finer.disabled = false;
  }
  finer.setAttribute('aria-pressed', !!lipsync);
  show();
};
chat.onsubmit = event => {
  event.preventDefault();
  const text = line.value.trim();
  if (!text) return;
  line.value = '';
  write(text, 'me');
  ask(text);
  show();
};

// Microphone
talk.onclick = async () => {
  problem = '';
  if (microphone) {
    if (hearing) stop();
    closeMicrophone();
    return show();
  }
  stopMicrophone?.();
  audio.resume();
  const mine = microphone = {};
  show();
  try {
    mine.stream = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true } });
    if (microphone === mine) {
      mine.context = new AudioContext({ sampleRate: 16000 });
      await mine.context.audioWorklet.addModule('mote/web/mic.js');
    }
    if (microphone !== mine) return release(mine);
    let spoken;
    const ear = createEar({
      isEcho: echo.isEcho,
      begin() {
        hearing = true;
        ask();
        spoken = write('…', 'me');
        show();
      },
      sound(pcm) { send('hear', { pcm }); },
      end(seconds) {
        hearing = false;
        spoken.textContent = `Spoken, ${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`;
        send('heard');
        show();
      },
    });
    const node = new AudioWorkletNode(mine.context, 'microphone');
    node.port.onmessage = ({ data }) => { if (microphone === mine) ear(data); };
    mine.context.createMediaStreamSource(mine.stream).connect(node).connect(mine.context.destination); // silent, as above
    mine.stream.getAudioTracks()[0].onended = () => { if (microphone === mine) talk.onclick(); };
    await mine.context.resume();
  } catch (error) {
    if (microphone !== mine) return release(mine);
    closeMicrophone();
    problem = `No microphone: ${error.message}`;
    show();
  }
};
function release({ stream, context }) {
  stream?.getTracks().forEach(track => track.stop());
  if (context?.state !== 'closed') context?.close();
}
function closeMicrophone() {
  if (microphone) release(microphone);
  microphone = undefined;
  hearing = false;
}
if (ANDROID) {
  terms.prepend('On Android this may freeze or crash the phone. ');
  document.addEventListener('visibilitychange', () => { if (document.hidden && loaded) close(); });
}
show();
section.hidden = false;
// An empty storage has no model. Otherwise mote has to look.
const storage = await navigator.storage?.getDirectory?.().catch(() => {});
if (storage) for await (const _ of storage.keys()) {
  send('look');
  break;
}
