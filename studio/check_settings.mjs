import assert from 'node:assert/strict';
import { cameraParams, readSettings, settingsURL, stops } from './settings.js';

const base = 'https://claudia.actor/demo?other=kept#view';
const defaults = readSettings('');
assert.equal(defaults.sequence,'welcome');
assert.equal(readSettings('?sequence=bad').sequence,'welcome');
assert.equal(readSettings('?sequence=COLD&mode=warning').sequence,'cold');
assert.equal(defaults.strands, undefined);
assert.equal(defaults.webcam, false);
assert.equal(defaults.motionBlur, true);
assert.equal(defaults.dof, true);
assert.equal(defaults.aperture, 4);
assert.equal(defaults.hairAA, 'low');
assert.equal(defaults.hairResolution, 'auto');
assert.deepEqual(readSettings('?aperture=0&time=&yaw=NaN&zoom=Infinity&hairAA=bad&webcam=maybe&strands=1'),defaults);
assert.equal(readSettings('?strands=100').strands,100);
assert.equal(readSettings('?time=0').time,0);
assert.equal(readSettings('?time=-1').time,0);
assert.equal(readSettings('?zoom=99').zoom,4);
assert.equal(readSettings('?zoom=.18').zoom,.18);
assert.equal(readSettings('?zoom=0').zoom,.16);
assert.equal(readSettings('?panY=-8').panY,-.45);
for (const aperture of stops) assert.equal(readSettings('?aperture='+aperture).aperture,aperture);

const camera = cameraParams({yaw:Math.PI/2,pitch:-Math.PI/6,zoom:1.75,panY:.12});
assert.deepEqual(camera,{yaw:90,pitch:-30,zoom:1.75,panY:.12});
const choices = {sequence:'room', time:2.375, autoplay:false, webcam:true, motionBlur:false,
  dof:false, aperture:2.8, hairAA:'high', hairResolution:'native', strands:30, controls:true,
  fps:false, idle:false, ...camera};
const cold = {...choices,sequence:'cold',time:8.6,zoom:.16};
assert.deepEqual(readSettings(settingsURL(base,cold).search),cold);
const url = settingsURL(base,choices);
assert.deepEqual(readSettings(url.search),choices);
assert.equal(settingsURL(url,{...defaults,time:null,autoplay:null,strands:null}).href,base);
const legacy = new URL('https://claudia.actor/?mode=warning&simulateWebcam=1&blur=false&aa=HIGH&t=0');
assert.deepEqual(readSettings(legacy.search),{...defaults,sequence:'room',webcam:true,motionBlur:false,hairAA:'high',time:0});
assert.equal(settingsURL(legacy,{...defaults,time:null}).search,'');
console.log('Player settings, shared links, camera bounds and defaults passed');
