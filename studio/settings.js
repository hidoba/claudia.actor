// Only deliberate choices belong in a shared link. In particular, an
// omitted strand count adapts to the device, while strands=100 locks it.
export const stops = [1.2,1.4,1.6,1.8,2,2.2,2.5,2.8,3.2,3.5,4,4.5,5,5.6,6.3,7.1,8,9,10,11,13,14,16];
export const densities = [30,50,75,100];
export const filters = ['off','low','high'];
const defaults = {
  sequence:'welcome', webcam:false, motionBlur:true, dof:true, aperture:4,
  hairResolution:'auto', hairAA:'low', idle:true, controls:false, fps:true,
  yaw:0, pitch:0, zoom:1, panY:0,
};
const aliases = {
  webcam:['simulateWebcam','simulate-webcam'], motionBlur:['blur','shutter','motion-blur'],
  dof:['depthOfField','depth-of-field'], hairResolution:['hairRes','hair-resolution'],
  hairAA:['aa','hair-aa','hairAntiAliasing'], time:['t'], autoplay:['play'], panY:['pan'],
};
const maxPitch = .6 * 180/Math.PI;

export function readSettings(search = globalThis.location?.search) {
  const query = new URLSearchParams(search);
  const settings = { ...defaults };
  function value(key) {
    for (const name of [key, ...(aliases[key] ?? [])]) {
      if (query.has(name)) return query.get(name).trim().toLowerCase();
    }
  }
  for (const key of ['webcam','motionBlur','dof','idle','autoplay','controls','fps']) {
    const raw = value(key);
    if (['on','true','1'].includes(raw)) settings[key] = true;
    if (['off','false','0'].includes(raw)) settings[key] = false;
  }
  if (value('idle') === 'paused') settings.idle = false;
  if (value('sequence') === 'room' || (!query.has('sequence') && query.get('mode') === 'warning')) settings.sequence = 'room';
  if (value('sequence') === 'cold') settings.sequence = 'cold';
  if (value('hairResolution') === 'native') settings.hairResolution = 'native';
  if (filters.includes(value('hairAA'))) settings.hairAA = value('hairAA');
  const strands = Number(value('strands'));
  if (densities.includes(strands)) settings.strands = strands;
  const stop = Number(value('aperture')?.replace(/^f\//,''));
  if (stops.includes(stop)) settings.aperture = stop;
  // The chosen recording provides the upper bound on the playhead.
  for (const [key,min,max] of [['time',0,Infinity],['zoom',.16,4],['panY',-.45,.45],['pitch',-maxPitch,maxPitch],['yaw',-360,360]]) {
    const raw = value(key);
    if (raw && Number.isFinite(Number(raw))) settings[key] = Math.min(max,Math.max(min,Number(raw)));
  }
  return settings;
}

export function settingsURL(href, changes) {
  const url = new URL(href);
  const params = url.searchParams;
  for (const [key,value] of Object.entries(changes)) {
    if (key === 'sequence' && params.get('mode') === 'warning') params.delete('mode');
    for (const name of aliases[key] ?? []) params.delete(name);
    if (value == null || value === defaults[key]) params.delete(key);
    else params.set(key,typeof value === 'boolean' ? (value ? 'on' : 'off') : value);
  }
  return url;
}

export function saveSettings(changes) {
  if (!['https:','http:'].includes(location.protocol)) return;
  const url = settingsURL(location.href,changes);
  if (url.href === location.href) return;
  // Embedded players may be allowed to play but unable to edit history.
  try { history.replaceState(history.state,'',url); }
  catch (error) { if (error.name !== 'SecurityError') throw error; }
}

// Links use degrees. The renderer and pointer controls work in radians.
export function cameraParams({yaw=0,pitch=0,zoom=1,panY=0} = {}) {
  const angle = x => Number((x % (2*Math.PI) * 180/Math.PI).toFixed(3));
  return { yaw:angle(yaw), pitch:angle(pitch), zoom:+zoom.toFixed(5), panY:+panY.toFixed(5) };
}
