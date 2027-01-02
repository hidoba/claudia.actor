// Build a clean Pages artifact. Never publish local previews or reference frames.
import assert from 'node:assert/strict';
import { readFile, writeFile, copyFile, mkdir, stat, rm } from 'node:fs/promises';
import { join } from 'node:path';

const src = 'zig-out/claudia-hair';
const out = 'zig-out/pages';
const page = await readFile(join(src, 'index.html'), 'utf8');
const version = page.match(/<base href="([a-f0-9]+-[0-9]+)\/">/)?.[1];
assert(version && page.includes('data-groom data-performance data-room'), 'Expected the Claudia performance build');
const release = join(out, version);
const input = join(src, version);
const limit = 25 * 1024 * 1024;
await rm(out, { recursive: true, force: true });
await mkdir(release, { recursive: true });

let downloadBytes = 0;
async function asset(file) {
  const source = join(input, file);
  const info = await stat(source);
  assert(info.isFile() && info.size > 0 && info.size <= limit, file);
  if (!file.endsWith('.js')) downloadBytes += info.size;
  await copyFile(source, join(release, file));
}

for (const name of ['avatar.wasm', 'idle.bin', 'performance.wav',
  'arms.js', 'swing.bin', 'body.js', 'body.bin', 'warning.js', 'warning-track.js', 'warning.wav', 'warning-room.png', 'warning-light.bin',
  'cold.js', 'cold-track.js', 'cold-window.jpg', 'cold.wav',
  'avatar.js', 'worker.js', 'panel.js', 'settings.js', 'compile.js', 'groom.js', 'hair-dynamics.js',
  'packets.js', 'idle.js', 'performance.js', 'stream.js', 'lens.js', 'motion.js', 'portrait.js']) await asset(name);
// Fail the build on a missing runtime dependency. Don't copy any extra
// texture experiments or diagnostic outputs from a local build directory.
const shaders = [
  'common', 'lighting', 'shadow', 'background', 'skin', 'eye', 'mouth', 'clothes',
  'body', 'hair', 'sss', 'post', 'groom', 'groom_depth', 'groom_light', 'fibres', 'velocity', 'shutter', 'lens',
];
const textures = ['skin-albedo', 'enamel', 'eye', 'body'];
for (const name of ['skin-detail', 'skin-micro', 'dental', 'lips']) {
  for (const plane of 'xyzw') textures.push(`${name}-${plane}`);
}
await mkdir(join(release, 'shaders'));
await mkdir(join(release, 'textures'));
for (const name of shaders) await asset(`shaders/${name}.wgsl`);
for (const name of textures) await asset(`textures/${name}.avif`);

// The two control streams each fit in one asset. Count only the selected preset.
const commonBytes = downloadBytes;
await asset('groom.bin');
const desktopBytes = downloadBytes;
downloadBytes = commonBytes;
await asset('groom-mobile.bin');
const mobileBytes = downloadBytes;
assert(page.includes(`data-download-bytes="${desktopBytes}"`), 'Desktop download total');
assert(page.includes(`data-mobile-bytes="${mobileBytes}"`), 'Mobile download total');

const title = 'Claudia · Interactive WebGPU portrait';
const description = 'Orbit Claudia in 3D, explore her expressions and play three recorded performances. Rendered live in your browser.';
const image = 'https://claudia.actor/claudia-social.jpg';
const alt = 'Claudia tilts her head toward the camera. An orange star holds back her short black hair.';
const meta = `<title>${title}</title>
<link rel="canonical" href="https://claudia.actor/">
<link rel="icon" href="/favicon.ico" sizes="16x16 32x32 48x48">
<link rel="icon" type="image/svg+xml" href="/favicon.svg" sizes="any">
<link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
<meta name="description" content="${description}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Claudia">
<meta property="og:url" content="https://claudia.actor/">
<meta property="og:title" content="${title}">
<meta property="og:description" content="${description}">
<meta property="og:image" content="${image}">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="${alt}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:creator" content="@grankovsky">
<meta name="twitter:title" content="${title}">
<meta name="twitter:description" content="${description}">
<meta name="twitter:image" content="${image}">
<meta name="twitter:image:alt" content="${alt}">`;
const html = page
  .replace('<title>super-real</title>', meta);
assert(html.includes('href="https://github.com/hidoba/claudia.actor"'));
await writeFile(join(out, 'index.html'), html);
// Preserve the old preview URL for sites that still have its metadata cached.
for (const name of ['claudia.jpg', 'claudia-social.jpg']) await copyFile(join('docs', name), join(out, name));
for (const name of ['favicon.svg', 'favicon.ico', 'apple-touch-icon.png']) {
  await copyFile(join('deploy/icons', name), join(out, name));
}
for (const name of ['NOTICE', 'LICENSE', 'core/gnm.bin.license', 'core/voice.bin.license']) {
  await copyFile(name, join(out, name.split('/').at(-1)));
}
await writeFile(join(out, '_headers'), `/
  Cache-Control: no-cache
/${version}/*
  Cache-Control: public, max-age=31536000, immutable
/*
  X-Content-Type-Options: nosniff
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=()
`);
await writeFile(join(out, '404.html'), '<title>Claudia</title><a href="/">Return to Claudia</a>\n');
console.log(`Prepared ${version} with ${desktopBytes} desktop bytes and ${mobileBytes} mobile bytes`);
