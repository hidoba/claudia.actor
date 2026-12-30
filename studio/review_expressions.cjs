// Capture the real WebGPU output at exact 24 Hz source times, in a private loopback tab.
const {chromium}=require('playwright');
const fs=require('node:fs'),path=require('node:path'),http=require('node:http');
const [site,out,selection='all',angle='0']=process.argv.slice(2);
const root=path.resolve(site);
const types={wav:'audio/wav',wasm:'application/wasm',wgsl:'text/plain',html:'text/html',js:'application/javascript',avif:'image/avif'};
const server=http.createServer((req,res)=>{
 let fn=path.resolve(root,'.'+new URL(req.url,'http://127.0.0.1').pathname);
 if(fn===root)fn+='/index.html';
 if(!fn.startsWith(root+'/')||!fs.statSync(fn,{throwIfNoEntry:false})?.isFile()){res.writeHead(404);res.end();return}
 res.setHeader('content-type',types[fn.split('.').pop()]||'application/octet-stream');
 if(fn.endsWith('/avatar.js')){
   const js=fs.readFileSync(fn,'utf8').replace('idleSampler(idleTime, guide, input, !pointers.size);',
    'idleSampler((window.poseIndex||0)/24, guide, input, false);')
    .replace('core.avatar_update(elapsed / 1000);','core.avatar_update(window.capture ? 1/24 : 0);')
    .replace('  draw();','  draw(); if(window.capture){ const save=window.capture;window.capture=null;save(window.readPortrait(canvas)); }');
   return res.end(js);
 }
 fs.createReadStream(fn).pipe(res);
});
(async()=>{
 await new Promise(r=>server.listen(0,'127.0.0.1',r));
 const br=await chromium.launch({executablePath:process.env.CHROMIUM,headless:true,ignoreDefaultArgs:['--enable-unsafe-swiftshader'],args:['--enable-unsafe-webgpu','--enable-features=Vulkan','--use-angle=vulkan','--enable-gpu','--disable-software-rasterizer','--disable-vulkan-surface','--ignore-gpu-blocklist','--disable-dev-shm-usage']});
 try{
 const p=await br.newPage({viewport:{width:Number(angle)?1060:720,height:960}});
 p.on('console',m=>{if(m.type()!=='debug') console.log(m.text().slice(0,320))});
 const failures=[];p.on('pageerror',e=>{failures.push(e.message);console.log(e)});
 await p.addInitScript(()=>{
  const request=GPU.prototype.requestAdapter;GPU.prototype.requestAdapter=async function(opts){const ad=await request.call(this,opts);console.log('device',ad?.info.vendor,ad?.info.architecture);if(!ad||ad.info.vendor!=='nvidia')throw Error('NVIDIA adapter required');return ad};});
 await p.goto('http://127.0.0.1:'+server.address().port+'/');
 await p.waitForSelector('canvas.ready',{timeout:26000});
 fs.mkdirSync(out,{recursive:true});
 await p.evaluate(async yaw=>{
   window.a=await import(new URL('avatar.js',document.baseURI));
   a.motionBlur(false);
   // The full bend crosses the original portrait gate in profile.
   // Use a single wider, off-centre gate for the entire profile take.
   if(yaw) a.turnTo(yaw*Math.PI/180,0,.424);
   const gate=document.createElement("canvas");
   gate.width=720;gate.height=960;
   const ctx=gate.getContext('2d',{alpha:false});
   window.readPortrait=src=>{
     if(!yaw) return src.toDataURL("image/jpeg",.98);
     ctx.drawImage(src,yaw>0?340:0,0,720,960,0,0,720,960);
     return gate.toDataURL("image/jpeg",.98);
   };
 },Number(angle));
 const ids=selection==='all'?Array.from({length:2152},(_,i)=>i):selection.split(',').map(Number);
 for(const i of ids) {
   const jpeg=await p.evaluate(n=>new Promise(done=>{window.poseIndex=n;window.capture=done}),i);
   if(jpeg.length<6000)throw Error('Empty frame '+i);
   fs.writeFileSync(path.join(out,i+'.jpg'),Buffer.from(jpeg.split(',')[1],'base64'));
   if(i%240===0) console.log('frame',i);
 }
 if(failures.length)throw Error(failures.join(','));
 console.log('Rendered',ids.length);
 }finally{await br.close()}
})().catch(err=>{console.error(err);process.exitCode=1}).finally(()=>server.close());
