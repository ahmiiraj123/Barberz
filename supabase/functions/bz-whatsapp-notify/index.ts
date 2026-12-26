// Private outbox worker. No recipient, key or message details are returned or logged.
const root=Deno.env.get('SUPABASE_URL')||'';
const service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')||'';
const expected=Deno.env.get('BARBERZ_WA_JOB_TOKEN')||'';
const key=Deno.env.get('BARBERZ_NOTIFICATIONS_KEY')||'';
const base=(Deno.env.get('OPENWA_URL')||'').replace(/\/+$/,'');
function validBase(){try{const u=new URL(base);return u.protocol==='https:'&&u.hostname==='openwa-otp-672l.onrender.com'&&!u.port&&!u.username&&!u.password&&u.pathname==='/'&&!u.search&&!u.hash;}catch{return false;}}
function equal(a:string,b:string){if(a.length!==b.length)return false;let d=0;for(let i=0;i<a.length;i++)d|=a.charCodeAt(i)^b.charCodeAt(i);return d===0}
const answer=(status:number,value:unknown)=>Response.json(value,{status,headers:{'Cache-Control':'no-store'}});
async function rpc(name:string,args:Record<string,unknown>){const r=await fetch(root+'/rest/v1/rpc/'+name,{method:'POST',redirect:'error',signal:AbortSignal.timeout(5000),headers:{apikey:service,Authorization:'Bearer '+service,'Content-Type':'application/json'},body:JSON.stringify(args)});if(!r.ok)throw Error('rpc unavailable');return r.json();}
Deno.serve(async(req:Request)=>{
 if(req.method!=='POST')return answer(405,{ok:false});
 const token=req.headers.get('x-bz-wa-job-token')||'';
 if(expected.length<32||!equal(token,expected))return answer(401,{ok:false});
 // Run campaign delivery from the existing authenticated cron only when jobs exist.
 const campaignWork=(async()=>{try{if(await rpc('bz_campaign_pending',{})){await fetch(root+'/functions/v1/bz-engagement',{method:'POST',headers:{'Content-Type':'application/json','x-barberz-job-token':expected},body:JSON.stringify({action:'work'}),signal:AbortSignal.timeout(90000),redirect:'error'});}}catch{/* independent queue */}})();
 const runtime=(globalThis as any).EdgeRuntime;if(runtime?.waitUntil)runtime.waitUntil(campaignWork);else await campaignWork;
 if(Deno.env.get('BARBERZ_WA_NOTIFICATIONS_ENABLED')!=='true'||key.length<32||!root||!service||!validBase())return answer(503,{ok:false,code:'disabled'});
 let tracking=false;
 try{const r=await fetch(base+'/health',{signal:AbortSignal.timeout(7000),redirect:'error'});const j=await r.json();if(!r.ok||j.ok!==true||j.service!=='openwa-otp'||j.whatsappReady!==true)return answer(503,{ok:false,code:'sender_unavailable'});tracking=j.barberzTrackingVersion===1;}catch{return answer(503,{ok:false,code:'sender_unavailable'});}
 let jobs:{eventId:string,event:string,phone:string,ticket:number,trackingToken?:string}[];
 try{jobs=await rpc(tracking?'bz_wa_claim_with_tracking':'bz_wa_claim',{p_limit:3});if(!Array.isArray(jobs))return answer(503,{ok:false});}catch{return answer(503,{ok:false});}
 let accepted=0;
 for(const job of jobs){let result='uncertain';try{const r=await fetch(base+'/api/v1/apps/barberz/booking-event',{method:'POST',redirect:'error',headers:{'Content-Type':'application/json','x-barberz-notification-key':key},body:JSON.stringify(job),signal:AbortSignal.timeout(9000)});const j=await r.json();if(r.ok&&j.ok===true){result='accepted';accepted++;}else if([400,401,403,404,429,503].includes(r.status))result='rejected';}catch{/* ambiguous: never retry automatically */}try{await rpc('bz_wa_finish',{p_id:job.eventId,p_result:result});}catch{/* claim persists; do not re-send */}}
 return answer(200,{ok:true,claimed:jobs.length,accepted});
});

