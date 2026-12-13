(() => {
'use strict';
const SAMPLE_RATE=16000;
const assetRoot=new URL('.',document.currentScript.src);
const voices=new Map(),callBuffers=new WeakMap();
function voiceKey(voice){return voice==='male'?'male':'female'}
function clipSamples(value){
 const raw=atob(value),out=new Float32Array(raw.length/2);
 for(let i=0;i<out.length;i++){const j=i*2,v=raw.charCodeAt(j)|(raw.charCodeAt(j+1)<<8);out[i]=(v<<16>>16)/32768}
 return out;
}
// Clarify the quieter consonants in the male sample bank without shifting pitch or changing duration.
function peaking(samples,hz,q,db){
 const w=2*Math.PI*hz/SAMPLE_RATE,a=10**(db/40),alpha=Math.sin(w)/(2*q),cos=-2*Math.cos(w),a0=1+alpha/a;
 const b0=(1+alpha*a)/a0,b1=cos/a0,b2=(1-alpha*a)/a0,a1=cos/a0,a2=(1-alpha/a)/a0;
 let x1=0,x2=0,y1=0,y2=0;
 for(let i=0;i<samples.length;i++){
  const x=samples[i],y=b0*x+b1*x1+b2*x2-a1*y1-a2*y2;
  samples[i]=y;x2=x1;x1=x;y2=y1;y1=y;
 }
}
function clarifyMale(samples){
 peaking(samples,360,0.8,-2.5);
 peaking(samples,2550,0.83,4.8);
 let energy=0;
 for(const x of samples)energy+=x*x;
 if(!energy)return samples;
 const rms=Math.sqrt(energy/samples.length),gain=Math.min(1.45,Math.max(0.8,0.184/rms));
 for(let i=0;i<samples.length;i++){
  const x=samples[i]*gain,abs=Math.abs(x);
  // Gentle peak knee leaves headroom, while keeping quiet speech linear.
  samples[i]=abs<=0.72?x:Math.sign(x)*(0.72+0.19*(1-Math.exp(-(abs-0.72)/0.19)));
 }
 return samples;
}
function load(voice){
 const key=voiceKey(voice);
 if(!voices.has(key)){
  const path=new URL('ticket-voice-'+key+'.json?v=20261213-voices',assetRoot);
  const work=fetch(path).then(r=>{if(!r.ok)throw Error('Announcement voice unavailable');return r.json()}).then(data=>{
   const clips={};
   for(const name of ['prefix','middle','suffix','0','1','2','3','4','5','6','7','8','9']){
    if(typeof data[name]!=='string')throw Error('Invalid announcement clip');
    const samples=clipSamples(data[name]);clips[name]=key==='male'?clarifyMale(samples):samples;
   }
   return clips;
  }).catch(e=>{voices.delete(key);throw e});
  voices.set(key,work);
 }
 return voices.get(key);
}
function joinClips(set,ticketNumber,chairNumber){
 const ticket=String(ticketNumber).padStart(3,'0'),chair=String(chairNumber);
 if(!/^\d+$/.test(ticket)||!/^\d+$/.test(chair))throw Error('Invalid announcement number');
 const parts=[['prefix',75],...ticket.split('').map((digit,i,all)=>[digit,i===all.length-1?200:80]),['middle',75],...chair.split('').map((digit,i,all)=>[digit,i===all.length-1?210:85]),['suffix',0]];
 const size=parts.reduce((n,[key,ms])=>n+set[key].length+ms*16,0);
 const merged=new Float32Array(size);let offset=0;
 for(const [key,ms] of parts){merged.set(set[key],offset);offset+=set[key].length+ms*16;}
 return merged;
}
// Waveform-aligned overlap/add changes duration while playing each frame at its original pitch.
function stretch(input,rate){
 if(rate===1)return input;
 const windowSize=640,hop=320,search=144,step=4,out=new Float32Array(Math.round(input.length/rate));
 out.set(input.subarray(0,Math.min(windowSize,out.length)));
 for(let dst=hop;dst<out.length;dst+=hop){
  const nominal=Math.min(Math.max(0,input.length-1),Math.round(dst*rate));
  const overlap=Math.min(hop,out.length-dst);
  const start=Math.max(0,nominal-search),end=Math.min(input.length-overlap,nominal+search);
  let ref=0,best=-Infinity,src=nominal;
  for(let i=0;i<overlap;i+=step)ref+=out[dst+i]*out[dst+i];
  if(ref>1e-6){
   for(let candidate=start;candidate<=end;candidate+=step){
    let power=0,correlation=0;
    for(let i=0;i<overlap;i+=step){const a=out[dst+i],b=input[candidate+i];power+=b*b;correlation+=a*b;}
    if(power<1e-6)continue;
    const score=correlation/Math.sqrt(ref*power)-0.045*Math.abs(candidate-nominal)/search;
    if(score>best){best=score;src=candidate}
   }
  }
  for(let i=0;i<Math.min(windowSize,out.length-dst);i++){
   const sample=input[src+i]||0;
   if(i<overlap){const w=i/hop;out[dst+i]=out[dst+i]*(1-w)+sample*w}
   else out[dst+i]=sample;
  }
 }
 return out;
}
function rateOf(percent){const n=Number(percent);return Number.isFinite(n)?Math.min(150,Math.max(75,n))/100:1;}
async function buffer(ctx,ticket,chair,voice,percent){
 const key=voiceKey(voice),rate=rateOf(percent),id=[key,ticket,chair,rate].join(':');
 let cache=callBuffers.get(ctx);if(!cache){cache=new Map();callBuffers.set(ctx,cache)}
 if(cache.has(id))return cache.get(id);
 const pcm=stretch(joinClips(await load(key),ticket,chair),rate);
 const output=ctx.createBuffer(1,pcm.length,SAMPLE_RATE);
 output.getChannelData(0).set(pcm);
 if(cache.size>=8)cache.delete(cache.keys().next().value);
 cache.set(id,output);
 return output;
}
function source(ctx,buffer){const node=ctx.createBufferSource();node.buffer=buffer;return node}
window.BarberzAnnouncements=Object.freeze({load,buffer,source});
})();
