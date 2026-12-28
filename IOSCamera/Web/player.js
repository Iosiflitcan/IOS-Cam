/* Low-buffer fragmented AVC playback for LAN cameras. */
window.LanPlayer = function(video, base, token, onState) {
 const abort=new AbortController(); let media=null, timer=null, closed=false, angle=0;
 const headers={Authorization:'Bearer '+token};
 const sleep=ms=>new Promise(r=>setTimeout(r,ms));
 function rotate(value) {
  angle=value;
  const swap=angle===90||angle===270;
  const w=video.parentElement.clientWidth,h=video.parentElement.clientHeight;
  video.style.width=(swap?h:w)+'px';
  video.style.height=(swap?w:h)+'px';
  video.style.transform='translate(-50%,-50%) rotate('+angle+'deg)';
 }
 const resize=new ResizeObserver(()=>rotate(angle));resize.observe(video.parentElement);rotate(0);
 async function orientation(){
  try { const r=await fetch(base+'/api/status',{headers,signal:abort.signal,cache:'no-store'});
   if(r.ok){const s=await r.json();rotate(s.rotation||0)} } catch(e){}
 }
 function updated(sb,operation) {
  return new Promise((resolve,reject)=>{
   const done=()=>{sb.removeEventListener('error',bad);resolve()};
   const bad=()=>{sb.removeEventListener('updateend',done);reject(Error('Decodare video eșuată'))};
   sb.addEventListener('updateend',done,{once:true});sb.addEventListener('error',bad,{once:true});
   try{operation()}catch(e){sb.removeEventListener('updateend',done);sb.removeEventListener('error',bad);reject(e)}
  });
 }
 async function run(){
  if(!window.MediaSource)throw Error('Browserul nu acceptă Media Source Extensions.');
  const res=await fetch(base+'/api/h264',{headers,signal:abort.signal,cache:'no-store'});
  if(!res.ok)throw Error(res.status===401?'Token invalid':res.status===429?'Prea multe încercări':res.status===503?'Pornește Camera IP pe telefon':'HTTP '+res.status);
  const mime=res.headers.get('Content-Type')||'';
  if(!MediaSource.isTypeSupported(mime))throw Error('H.264 indisponibil în acest browser.');
  media=new MediaSource();const objectURL=URL.createObjectURL(media);video.src=objectURL;
  await new Promise((resolve,reject)=>{
   media.addEventListener('sourceopen',resolve,{once:true});
   abort.signal.addEventListener('abort',()=>reject(Error('Oprit')),{once:true});
  });
  URL.revokeObjectURL(objectURL);
  const sb=media.addSourceBuffer(mime);
  video.muted=true;video.playsInline=true;video.play().catch(()=>{});
  await orientation();timer=setInterval(orientation,2000);
  const reader=res.body.getReader();onState('Conectat',true);
  while(!closed) {
   const {value,done}=await reader.read();if(done)throw Error('Flux oprit');
   await updated(sb,()=>sb.appendBuffer(value));
   if(video.buffered.length){
    const start=video.buffered.start(0),end=video.buffered.end(video.buffered.length-1);
    if(video.currentTime<start||end-video.currentTime>0.6)video.currentTime=Math.max(start,end-0.12);
    if(end-start>10 && !sb.updating) await updated(sb,()=>sb.remove(start,end-5));
    if(video.paused)video.play().catch(()=>{});
   }
  }
 }
 run().catch(e=>{if(!closed)onState(e.message==='Failed to fetch'?'Verifică IP-ul și conexiunea Wi-Fi.':e.message,false)});
 return {close(){closed=true;abort.abort();clearInterval(timer);resize.disconnect();video.pause();video.removeAttribute('src');video.load()}};
};

