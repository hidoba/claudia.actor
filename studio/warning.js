// Dialogue study, 640 x 360 reference gate. The shot has its own lens,
// articulated pose, gaze, eyelids and speech controls at every frame.
import {warningTrack} from './warning-track.js';
import {autofocus} from './lens.js';
export const fps = 24;
export const duration = warningTrack.length/fps;
// Fit lens, aim, distance and the entire rigid chain together. The
// facial controls remain on their measured clock, including short
// consonant closures, gaze changes and blinks. All joint quaternions
// in this track share a hemisphere and the rig normalizes each sample.
const rigid = [0,1,2,3,4,5,6,7,8,9+129,9+130];
for (const joint of [86,93,100,107,114,118]) {
  for (let k=0;k<4;k++) rigid.push(9+joint+k);
}

// Regularization radius in source frames. Give the first nod, lean
// and quick turn more freedom. Raise damping as the speaker settles.
const radiusKeys = [[0,2.35],[16,1.8],[24,1.25],[28,1.27],[37,2.1],
  [48,1.8],[57,1.42],[65,2],[75,2.6],[82,2.5],[89,1.6],[93,1.52],
  [100,2.8],[108,3.05],[115,2.55],[123,3.2],[136,3.6],[143,3.4]];
function radius(frame) {
  for (let i=1;i<radiusKeys.length;i++) {
    const [a,x] = radiusKeys[i-1], [b,y] = radiusKeys[i];
    if (frame<=b) return x+(y-x)*Math.max(0,(frame-a)/(b-a));
  }
  return radiusKeys.at(-1)[1];
}

function fitMotion(source) {
  const n = source.length;
  const rows = source.map(p=>Float64Array.from(p));
  // Least squares with second- and third-difference penalties. Reflect
  // near each endpoint so that a held pose does not kick the head.
  const matrix = source.map(()=>new Float64Array(n));
  const reflect = i => i<0 ? -i : i>=n ? 2*(n-1)-i : i;
  function penalty(first,coeff,weight) {
    for(let i=0;i<coeff.length;i++) for(let j=0;j<coeff.length;j++)
      matrix[reflect(first+i)][reflect(first+j)] += weight*coeff[i]*coeff[j];
  }
  for (let i=0;i<n;i++) {
    matrix[i][i] += 1;
    penalty(i-1,[1,-2,1],radius(i)**4);
  }
  for (let i=0;i<=n;i++) penalty(i-2,[-1,3,-3,1],radius(i-.5)**6);

  // The positive definite system has only three neighbours on either
  // side. Solve it once at load time, with the same weights on every axis.
  for (let i=0;i<n;i++) {
    for (let j=i+1;j<Math.min(n,i+4);j++) {
      const ratio = matrix[j][i]/matrix[i][i];
      for (let l=i+1;l<Math.min(n,i+4);l++) matrix[j][l]-=ratio*matrix[i][l];
      for (const k of rigid) rows[j][k]-=ratio*rows[i][k];
    }
  }
  for (let i=n-1;i>=0;i--) {
    for (let j=i+1;j<Math.min(n,i+4);j++) {
      for (const k of rigid) rows[i][k]-=matrix[i][j]*rows[j][k];
    }
    for (const k of rigid) rows[i][k]/=matrix[i][i];
  }
  // Clamped cubic spline. Matching velocity and acceleration at each
  // knot prevents a change of speed inside a multi-sample exposure.
  const slope = source.map(p=>new Float64Array(p.length));
  const upper = new Float64Array(n);
  for (let i=1;i<n-1;i++) {
    upper[i] = 1/(4-upper[i-1]);
    for (const k of rigid) slope[i][k]=upper[i]*(3*(rows[i+1][k]-rows[i-1][k])-slope[i-1][k]);
  }
  for (let i=n-2;i>0;i--) for (const k of rigid) slope[i][k]-=upper[i]*slope[i+1][k];
  return {rows,slope};
}
const {rows,slope} = fitMotion(warningTrack);
const motor = autofocus(47);
const focus = rows.map((frame,i)=>motor(frame[8],1000*i/fps));
export const apertureScale = () => 5.2;
export function sample(time,input,track,guide) {
  const pos = Math.min(Math.max(0,time*fps),warningTrack.length-1);
  const i = Math.floor(pos), j = Math.min(i+1,warningTrack.length-1), t = pos-i;
  const a = rows[i], b = rows[j];
  const f = t*t*(3-2*t), left = t*(1-t)*(1-t), right = t*t*(t-1);
  const get = k => a[k]+f*(b[k]-a[k])+left*slope[i][k]+right*slope[j][k];
  // The seated shot includes the crown. Ease out its framing correction
  // as the brow lifts and the head tips forward on the first syllable.
  const seated = Math.max(0,Math.min(1,(29-pos)/9));
  const zoom = 1-.014*seated*seated*(3-2*seated);
  input.set([get(0),get(1),get(2)*zoom/1170],2);
  input[12] = 0;
  for(let k=0;k<5;k++) track[k] = get(3+k);
  track.fill(0,5); // Clear the overhead key on return from Cold Light.
  track[0] /= 1.027*zoom;
  track[1] /= zoom;
  for(let k=0;k<136;k++) guide[k] = a[9+k]+t*(b[9+k]-a[9+k]);
  for(const k of rigid) if(k>=9) guide[k-9] = get(k);
  return focus[i]+t*(focus[j]-focus[i]);
}
