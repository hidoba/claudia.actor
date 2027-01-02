import {coldTrack as rows, windowTrack} from './cold-track.js';
export const fps=30, duration=rows.length/fps;
export const edits=[100,158,209,258,324];
export const crossedEdit=(from,to)=>edits.some(frame=>from*fps<frame-.5 && to*fps>=frame-.5);
export const apertureScale=()=>1.14;
function framePosition(time) {
  let pos=Math.min(rows.length-1,Math.max(0,time*fps));
  if (edits.includes(Math.ceil(pos))) pos=Math.round(pos);
  return pos;
}

// Recorded view basis and registration of one still image. At a cut
// select the same side of the edit for the actor, lens and background.
// Full-body mode has a stationary inspection camera. Anchor its wall
// to the stage and let the orbit move the viewing ray across it.
const standingWall=[0,0,1200,2600, 1220,0,0,774, 0,-1220,0,0, 0,0,-1,205, 0,169];
export function sampleWindow(time,output,distance=0) {
  const pos=framePosition(time), i=Math.floor(pos), t=pos-i;
  const a=windowTrack[i], b=windowTrack[Math.min(i+1,rows.length-1)];
  const u=Math.min(1,Math.max(0,(distance-1500)/3500));
  const wide=u*u*(3-2*u);
  for (let k=0;k<a.length;k++) {
    const value=a[k]+t*(b[k]-a[k]);
    output[k]=value*(1-wide)+standingWall[k]*wide;
  }
}

export function sample(time,input,track,guide) {
  const pos=framePosition(time);
  const i=Math.floor(pos), j=Math.min(i+1,rows.length-1),t=pos-i;
  const a=rows[i], b=rows[j];
  const prev=rows[i>0 && !edits.includes(i) ? i-1:i];
  const next=rows[j<rows.length-1 && !edits.includes(j+1) ? j+1:j];
  const interp=k=>a[k]+t*(b[k]-a[k])+.5*t*(1-t)*((1-t)*(2*a[k]-prev[k]-b[k])+t*(a[k]+next[k]-2*b[k])*(-1));
  input.set([interp(0),interp(1),interp(2)/2340],2);
  input[12]=0;
  for(let k=0;k<5;k++)track[k]=interp(3+k);
  for(let k=0;k<136;k++)guide[k]=interp(9+k);
  const ease=(a,b)=>{const u=Math.max(0,Math.min(1,(pos-a)/(b-a)));return u*u*(3-2*u)};
  // Eye contact belongs to the performance, independently of head pose.
  // Stay in profile through frame 257. On the final cut she looks down,
  // squeezes her lids and then raises her eyes as they reopen.
  const contact=pos<100 ? ease(41,47) : pos<209 ? ease(111,116) :
    pos<258 ? 0 : pos<324 ? 1 : ease(349.8,351.7);
  guide[85]=4; // Directed gaze and skylight in the studio rig.
  guide[127]=contact;
  if (pos>=324 && pos<349) {
    // The down-look shape already lowers the upper lid. Compensate for
    // its overlap with the measured lid closure until the short squeeze.
    const overlap=.26*(1-ease(346,349));
    guide[13]-=overlap;
    guide[14]-=overlap;
  }
  // In the shade the pupil stays dilated across edits.
  guide[84]=.76;
  // Position in stage millimetres. The opening tilt crosses the pool of
  // overhead light. Ease between measured offsets relative to the actor.
  // Power is specified at the 620 mm reference distance.
  function source(x,y,z,power) {
    return [x,y,z,power*(y/620)**2];
  }
  const pull=ease(0,16), front=ease(20,47), settle=ease(46,66);
  const tilt=ease(221,241), turn=ease(111,127);
  const crossing=ease(272,297), recover=ease(302,323);
  const key=pos<100 ? source(-12-60*settle,715+180*pull+1305*settle,
      -328-379*pull+530*front+48*settle,2.38+1.66*pull+.18*front-1.79*settle) :
    pos<158 ? source(204+56*turn,958+109*turn,-224+28*turn,2.82-.21*turn) :
    pos<209 ? source(150,1290,-77,2.43) :
    pos<258 ? source(86+109*tilt,760+178*tilt,-438+206*tilt,4.52-1.73*tilt) :
    pos<324 ? source(121-124*crossing+34*recover,910,5-44*crossing+16*recover,2.38) : source(157,1460,-9,2.39);
  track.set(key,5);
  return interp(8);
}
