// Build a clean Pages artifact. Never publish local previews or reference frames.
import assert from 'node:assert/strict';
import { readFile, writeFile, copyFile, mkdir, stat, rm } from 'node:fs/promises';
import { join } from 'node:path';

const src = 'zig-out/claudia-hair';
const out = 'zig-out/pages';
const page = await readFile(join(src, 'index.html'), 'utf8');
const version = page.match(/<base href="([a-f0-9]+-[0-9]+)\/">/)?.[1];
assert(version && page.includes('data-groom data-performance'), 'Expected the Claudia performance build');
const release = join(out, version);
const input = join(src, version);
const limit = 25 * 1024 * 1024;
await rm(out, { recursive: true, force: true });
await mkdir(release, { recursive: true });

async function asset(file) {
  const source = join(input, file);
  const info = await stat(source);
  assert(info.isFile() && info.size > 0 && info.size <= limit, file);
  await copyFile(source, join(release, file));
}

for (const name of ['avatar.wasm', 'idle.bin', 'performance.wav',
  'avatar.js', 'worker.js', 'panel.js', 'compile.js', 'groom.js', 'hair-dynamics.js',
  'idle.js', 'performance.js', 'lens.js', 'motion.js', 'portrait.js']) await asset(name);
// Fail the build on a missing runtime dependency. Don't copy any extra
// texture experiments or diagnostic outputs from a local build directory.
const shaders = [
  'common', 'lighting', 'shadow', 'background', 'skin', 'eye', 'mouth', 'clothes',
  'hair', 'sss', 'post', 'groom', 'groom_depth', 'velocity', 'shutter', 'lens',
];
const textures = ['skin-albedo', 'enamel', 'eye', 'body'];
for (const name of ['skin-detail', 'skin-micro', 'dental']) {
  for (const plane of 'xyzw') textures.push(`${name}-${plane}`);
}
await mkdir(join(release, 'shaders'));
await mkdir(join(release, 'textures'));
for (const name of shaders) await asset(`shaders/${name}.wgsl`);
for (const name of textures) await asset(`textures/${name}.avif`);

// A Pages asset must fit in 25 MiB. Keep a single file in the local build.
const groom = await readFile(join(input, 'groom.bin'));
const chunk = 20 * 1024 * 1024;
const count = Math.ceil(groom.length / chunk);
assert(count > 0);
for (let i=0; i<count; i++) {
  const path = join(release, `groom-${i}.bin`);
  const data = groom.subarray(i*chunk, (i+1)*chunk);
  await writeFile(path, data);
  assert((await readFile(path)).equals(data), 'Corrupt groom part');
}

const meta = `<title>Claudia · Interactive WebGPU portrait</title>
<meta name="description" content="Orbit a real-time 3D portrait of Claudia, watch her expressions and play a recorded performance in your browser.">
<meta property="og:title" content="Claudia · Interactive WebGPU portrait">
<meta property="og:description" content="A real-time 3D character with tracked expressions, strand hair and studio lighting.">
<meta property="og:image" content="https://claudia.actor/claudia.jpg">
<meta property="og:image:alt" content="Claudia in a studio portrait rendered with WebGPU">
<meta property="og:image:width" content="1152">
<meta property="og:image:height" content="796">
<meta property="og:url" content="https://claudia.actor/">
<meta name="twitter:card" content="summary_large_image">`;
// Visitors should be able to open the exact source behind a given deployment,
// including while the next commit is still being built.
const repo = 'https://github.com/hidoba/claudia.actor';
const commit = process.env.CF_PAGES_COMMIT_SHA;
if (commit) assert.match(commit, /^[a-f0-9]{40}$/);
const html = page
  .replace('data-groom data-performance', `data-groom data-performance data-groom-parts="${count}"`)
  .replace('<title>super-real</title>', meta)
  .replace(repo, commit ? `${repo}/tree/${commit}` : repo);
if (commit) assert(html.includes(`${repo}/tree/${commit}`));
await writeFile(join(out, 'index.html'), html);
await copyFile('docs/claudia.jpg', join(out, 'claudia.jpg'));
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
console.log(`Prepared ${version} with ${count} hair files (${groom.length} bytes)`);
