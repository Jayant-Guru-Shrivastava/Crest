import http from 'node:http';
import {createReadStream,statSync,writeFileSync,appendFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
const file=fileURLToPath(new URL('./clip.mp4',import.meta.url));
const log=fileURLToPath(new URL('./events.jsonl',import.meta.url));
const server=http.createServer((req,res)=>{
  const u=new URL(req.url,'http://127.0.0.1');
  if(u.pathname==='/clip.mp4'){
    const size=statSync(file).size; const match=/^bytes=(\d+)-(\d*)$/.exec(req.headers.range||'');
    const start=Number(match?.[1]||0),end=Math.min(match?.[2]?Number(match[2]):size-1,size-1);
    if(start>end || start>=size){res.writeHead(416,{'Content-Range':'bytes */'+size}).end();return}
    const h={'Content-Type':'video/mp4','Accept-Ranges':'bytes','Content-Length':end-start+1};
    if(match)h['Content-Range']='bytes '+start+'-'+end+'/'+size;
    res.writeHead(match?206:200,h);if(req.method==='HEAD')res.end(); else createReadStream(file,{start,end}).pipe(res);return;
  }
  if(u.pathname==='/event'){
    if(req.method==='POST'){let body='';req.on('data',c=>{if(body.length<4096)body+=c});req.on('end',()=>{try{const v=JSON.parse(body);appendFileSync(log,JSON.stringify({...v,at:Date.now()})+'\n')}catch{}res.writeHead(204).end()})}else res.writeHead(405).end();return
  }
  if(u.pathname==='/blank'){res.end('<title>Reading tab</title><h1>Reading tab</h1>');return}
  if(u.pathname==='/embed'){res.setHeader('Content-Type','text/html');res.end('<title>Embedded video</title><iframe width="720" height="460" allow="autoplay; picture-in-picture" src="http://localhost:'+server.address().port+'/video?shadow=1"></iframe>');return}
  const controls=u.searchParams.has('bare')?'':'controls';
  res.setHeader('Content-Type','text/html');res.end(`<!doctype html><meta charset="utf-8"><title>PiP test video</title><style>body{background:#161819;color:#fff;font:16px system-ui;margin:1.5rem}video{width:min(640px,90vw);display:block}button{font:inherit;margin:.5rem .5rem 0 0;padding:.4rem}</style><main id="player"></main><button id="float">Float video</button><button id="pause">Play / pause</button><output id="time"></output><script>
  const root = ${u.searchParams.has('shadow')?'player.attachShadow({mode:"open"})':'player'};const video=document.createElement('video');video.id='study';video.autoplay=true;video.loop=true;video.muted=true;video.playsInline=true;video.controls=${!!controls};video.src='/clip.mp4';root.append(video);
  const decoy=document.createElement('video');decoy.id='decoy';decoy.preload='metadata';decoy.muted=true;decoy.src=video.src;decoy.hidden=true;document.body.append(decoy);
  window.testVideo=video;window.decoy=decoy;
  const report=(event)=>fetch('/event',{method:'POST',body:JSON.stringify({event,observed:Math.round(performance.timeOrigin+performance.now()),time:video.currentTime,other:decoy.currentTime,paused:video.paused,visible:document.visibilityState,pip:!!document.pictureInPictureElement,agent:navigator.userAgent.slice(-65)})}).catch(()=>{});
  for(const type of ['playing','pause','seeked','enterpictureinpicture','leavepictureinpicture','webkitpresentationmodechanged'])video.addEventListener(type,()=>report(type));
  video.addEventListener('timeupdate',()=>{time.textContent=video.currentTime.toFixed(1)+' s'});
  document.addEventListener('visibilitychange',()=>report('visibility'));
  document.querySelector('#float').onclick=()=>video.requestPictureInPicture();document.querySelector('#pause').onclick=()=>video.paused?video.play():video.pause();
  </script>`);
});server.listen(0,'127.0.0.1',()=>{const port=String(server.address().port);writeFileSync(new URL('./port',import.meta.url),port);console.log('PiP fixture on loopback port '+port)});
