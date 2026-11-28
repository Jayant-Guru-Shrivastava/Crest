import http from 'node:http';
import {appendFileSync, createReadStream, statSync, writeFileSync} from 'node:fs';

const file = name => new URL(name, import.meta.url);
const html = `<!doctype html><html lang="en"><meta charset="utf-8">
<title>Streaming preview</title>
<style>body{background:#1d2021;color:white;font:18px system-ui;margin:24px}main{width:min(640px,94vw)}video{width:100%;display:block}button{margin:.5em .5em 0 0;padding:.4em 1em;font:inherit}</style>
<main aria-label="Featured trailer"><video id="trailer" muted autoplay playsinline loop></video>
<button id="pause" aria-controls="trailer">Pause preview</button>
<button id="audio" aria-controls="trailer">Unmute preview</button></main>
<video id="decoy" preload="metadata" src="/video-fragments.mp4" hidden></video>
<script>
  const video=document.querySelector('#trailer');
  const decoy=document.querySelector('#decoy');
  video.disableRemotePlayback=true;
  async function report(event,detail=''){
    await fetch('/event',{method:'POST',body:JSON.stringify({event,detail,time:video.currentTime,other:decoy.currentTime,paused:video.paused,visible:document.visibilityState,pip:document.pictureInPictureElement===video||video.webkitPresentationMode==='picture-in-picture'})}).catch(()=>{});
  }
  for(const event of ['playing','pause','seeked','enterpictureinpicture','leavepictureinpicture','webkitpresentationmodechanged'])video.addEventListener(event,()=>report(event));
  document.addEventListener('visibilitychange',()=>report('visibility'));
  document.querySelector('#pause').onclick=()=>video.paused?video.play():video.pause();
  document.querySelector('#audio').onclick=()=>{video.muted=!video.muted};
  async function start(){
    const Source=window.MediaSource??window.ManagedMediaSource;
    const source=new Source();
    window.fixtureSource=source;
    const opened=new Promise(resolve=>source.addEventListener('sourceopen',resolve,{once:true}));
    video.src=URL.createObjectURL(source);
    await opened;
    const tracks=[['video/mp4; codecs="avc1.42C01E"','/video-fragments.mp4'],['audio/mp4; codecs="mp4a.40.2"','/audio-fragments.mp4']];
    await Promise.all(tracks.map(async ([type,path])=>{
      if(!Source.isTypeSupported(type))throw Error('unsupported '+type);
      const buffer=source.addSourceBuffer(type);
      const bytes=await fetch(path).then(response=>response.arrayBuffer());
      const update=new Promise((resolve,reject)=>{buffer.addEventListener('updateend',resolve,{once:true});buffer.addEventListener('error',()=>reject(Error(type)),{once:true})});
      buffer.appendBuffer(bytes);
      await update;
    }));
    source.endOfStream();
    video.dataset.streamingPlayer=source.constructor.name;
    await report('media-source-ready','Separate H.264 and AAC SourceBuffers; '+source.sourceBuffers.length+' tracks; muted='+video.muted);
    await video.play();
  }
  start().catch(error=>{video.dataset.setupError=String(error);report('setup-error',String(error))});
</script></html>`;

const files = new Map([['/video-fragments.mp4','video/mp4'],['/audio-fragments.mp4','audio/mp4']]);
const server=http.createServer((req,res)=>{
  const path=new URL(req.url,'http://127.0.0.1').pathname;
  if(files.has(path)){
    const target=file('.'+path);
    res.writeHead(200,{'Content-Type':files.get(path),'Content-Length':statSync(target).size});
    if(req.method==='HEAD')res.end();else createReadStream(target).pipe(res);
  }else if(path==='/event' && req.method==='POST'){
    let body='';req.on('data',chunk=>{if(body.length<4096)body+=chunk});
    req.on('end',()=>{try{appendFileSync(file('./events.jsonl'),JSON.stringify({...JSON.parse(body),at:Date.now()})+'\n')}catch{}res.writeHead(204).end()});
  }else if(path==='/blank'){
    res.writeHead(200,{'Content-Type':'text/html'}).end('<title>Reading</title><h1>Reading tab</h1>');
  }else if(path==='/video'){
    res.writeHead(200,{'Content-Type':'text/html; charset=utf-8'}).end(html);
  }else{
    res.writeHead(404).end();
  }
});
server.listen(0,'127.0.0.1',()=>writeFileSync(file('./port'),String(server.address().port)));
