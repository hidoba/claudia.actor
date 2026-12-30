// Expression grids centre each crop separately by feature and camera distance.
// The angle is always the source roll. The body and movie keep fixed gates.
const fs=require('node:fs'),path=require('node:path');
const {spawn}=require('node:child_process'), sharp=require('sharp');
const [frames,out,...movies]=process.argv.slice(2);
const pairs=JSON.parse(fs.readFileSync(path.join(frames,'crops.json')));
const selected=[
  [60,129,319],[172,299],[26,39,231,344],
  [47,71,167,191],[243,291,339],[79,120,127,151,175,199,271,319]
];
const parts=[
  {name:'Eyes', w:244,h:80,span:134,cols:3},
  {name:'Lips', w:212,h:96,span:96,cols:3},
  {name:'Shoulders', w:210,h:186,span:310,cols:2}
];
const pad=(n,k=3)=>String(n).padStart(k,'0');
function sample(source,render,p,part) {
  const {w,h,span}=part;
  const body=part.name==='Shoulders', lips=part.name==='Lips';
  const [,,frame,x,y,u,v,size,c,s]=p;
  const [rx,ry,ru,rv,rs]=p.slice(10);
  const bytes=Buffer.alloc(w*h*6);
  for (let side=0;side<2;side++) {
    const input=side?render:source, stride=side?720:640, mag=side?2.26:1;
    const cx=body?320.5:side?(lips?ru:rx):(lips?u:x);
    const cy=body?222:side?(lips?rv:ry):(lips?v:y);
    const scale=span/w*(body?1:side?rs:size),dx=scale*(body?1:c),dy=scale*(body?0:s);
    const px=side?360+(cx-320.5)*mag:cx,py=side?383+(cy-169.5)*mag:cy;
    for(let j=0;j<h;j++) {
      let x=px+mag*(dx*(.5-w/2)-dy*(j+.5-h/2)),y=py+mag*(dy*(.5-w/2)+dx*(j+.5-h/2));
      for(let i=0;i<w;i++,x+=dx*mag,y+=dy*mag) {
        const a=Math.floor(x),b=Math.floor(y),fx=x-a,fy=y-b;
        if(a<0||a>=stride-1||b<0||b>=(side?959:359))continue;
        let k=3*(b*stride+a),t=3*(j*2*w+w*side+i);
        for(let l=0;l<3;l++,k++,t++){
          const below=k+stride*3;
          bytes[t]=Math.round((1-fy)*((1-fx)*input[k]+fx*input[k+3])+fy*((1-fx)*input[below]+fx*input[below+3]));
        }
      }
    }
  }
  return bytes;
}
async function sheet(items,part,file,overview){
  const {w,h,name,cols}=part, header=64, margin=12, lab=39, cell=lab+w*2+10;
  const width=cols*cell+2*margin-10, height=header+Math.ceil(items.length/cols)*(h+3)+margin-3;
  const rgb=Buffer.alloc(width*height*3,23);
  let title='<svg xmlns="http://www.w3.org/2000/svg" width="'+width+'" height="'+height+'">';
  function text(x,y,t,size,color,bold=false,centre=false){
    title+='<text x="'+x+'" y="'+y+'" font-size="'+size+'" fill="'+color+'" font-family="DejaVu Sans" font-weight="'+(bold?'700':'400')+'" text-anchor="'+(centre?'middle':'start')+'">'+t+'</text>';
  }
  text(margin,26,'Claudia   /   '+name,19,'#ffffff',true);
  text(278,25,name==='Shoulders'?'FIXED CAMERA':name==='Transitions'?'FRONT AND PROFILE':'CENTRED CROPS',11,'#8bd3c6');
  text(width-231,25,name==='Transitions'?'BRIDGE   /   LOOP FRAME    ·    24 FPS':'CLIP    /    SOURCE FRAME     ·     24 FPS',11,'#bfc4cf');
  for(let i=0;i<cols;i++){
    text(margin+cell*i+lab+w/2,51,name==='Transitions'?'FRONT':'REFERENCE',11,'#e1e3e7',true,true);
    text(margin+cell*i+lab+w*1.5,51,name==='Transitions'?'PROFILE':'WEBGPU',11,'#87decc',true,true);
  }
  for(const [i,{meta,images}] of items.entries()){
    const x=margin+(i%cols)*cell,y=header+Math.floor(i/cols)*(h+3);
    const data=images[name];
    text(x,y+h/2-5,(name==='Transitions'?'B':'C')+(meta[0]+1),11,'#8bd3c6',true);
    text(x,y+h/2+11,pad(meta[1]),13,'#e9ecf1');
    const sec=Math.floor(meta[2]/24);
    text(x,y+h/2+27,Math.floor(sec/60)+':'+pad(sec%60,2),10,'#bfc4cf');
    for(let j=0;j<h;j++)data.copy(rgb,3*((y+j)*width+x+lab),j*w*6,(j+1)*w*6);
  }
  title+='</svg>';
  const chart=sharp(rgb,{raw:{width,height,channels:3}}).composite([{input:Buffer.from(title)}]);
  await (overview?chart.png():chart.jpeg({quality:94,chromaSubsampling:'4:4:4'})).toFile(file);
}
async function go(){
  if((movies.length!==6&&movies.length!==0)||pairs.length!==2040)throw Error('Missing reference or render rows');
  for(const p of parts)fs.mkdirSync(path.join(out,p.name),{recursive:true});
  const summary=[];
  // Bridges have no source frames. Show both real cameras at each sample.
  if(fs.existsSync(frames+'-side/2151.jpg')){
    const name='Transitions',w=172,h=214;
    fs.mkdirSync(path.join(out,name),{recursive:true});
    const ranges=[[360,380],[716,736],[1072,1088],[1424,1444],[1780,1800],[2136,2152]];
    for(const [b,[begin,end]] of ranges.entries()){
      const items=[];
      for(let f=begin;f<end;f++){
        const pair=Buffer.alloc(6*w*h);
        for (const [k,folder] of [frames,frames+'-side'].entries()) {
          const pic=await sharp(path.join(folder,f+'.jpg')).resize(w,h).removeAlpha().raw().toBuffer();
          for(let j=0;j<h;j++) pic.copy(pair,3*w*(j*2+k),j*w*3,(j+1)*w*3);
        }
        items.push({meta:[b,f,f],images:{Transitions:pair}});
      }
      await sheet(items,{name,w,h,cols:4},path.join(out,name,'B'+(b+1)+'.jpg'),false);
    }
  }
  if(!movies.length)return;
  let index=0;
  for(let c=0;c<6;c++) {
    const cap=spawn('ffmpeg',['-v','error','-threads','2','-i',movies[c],'-pix_fmt','rgb24','-f','rawvideo','-'],{stdio:['ignore','pipe','inherit']});
    const src=Buffer.alloc(640*360*3);
    let used=0,n=-1,rows=[];
    for await(const buf of cap.stdout){
      for(let j=0;j<buf.length;) {
        const len=Math.min(src.length-used,buf.length-j);
        buf.copy(src,used,j,j+len);j+=len;used+=len;
        if(used!==src.length)continue;
        used=0;n++;
        if(c>0&&n<24)continue;
        const meta=pairs[index++];
        if(meta[0]!==c||meta[1]!==n)throw Error('Out of order');
        const web=await sharp(path.join(frames,meta[2]+'.jpg')).removeAlpha().raw().toBuffer();
        if(web.length!==720*960*3)throw Error('Incorrect gate');
        const row={meta,images:{}};
        for(const part of parts)row.images[part.name]=sample(src,web,meta,part);
        if(selected[c].includes(n))summary.push(row);
        rows.push(row);
        if(rows.length%24===0){
          for(const part of parts){
            const sub=rows;
            await sheet(sub,part,path.join(out,part.name,'C'+(c+1)+'_'+pad(n-23)+'-'+pad(n)+'.jpg'),false);
          }
          rows=[];
        }
      }
    }
    if(n!==359||rows.length)throw Error('Short clip');
    console.log('C'+(c+1)+' complete',index);
  }
  for(const part of parts){
    const sub=part.name==='Shoulders'?summary.filter((_,i)=>[0,2,4,7,9,10,12,14,18,19,21,23].includes(i)):summary;
    await sheet(sub,part,path.join(out,part.name+'.png'),true);
  }
}
go().catch(err=>{console.error(err);process.exitCode=1;});
