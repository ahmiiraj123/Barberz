// Private campaign worker and dedicated inbound Barberz WhatsApp webhook.
const ROOT=Deno.env.get("SUPABASE_URL")||"",SERVICE=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||"";
const TOKEN=Deno.env.get("BARBERZ_WA_JOB_TOKEN")||"", WAKEY=Deno.env.get("BARBERZ_NOTIFICATIONS_KEY")||"";
const BASE=(Deno.env.get("OPENWA_URL")||"").replace(/\/+$/,"");
const EMAILKEY=Deno.env.get("RESEND_API_KEY")||"",FROM=Deno.env.get("BARBERZ_OFFER_FROM")||"";
const origin="https://ahmiiraj123.github.io", cors={"Access-Control-Allow-Origin":origin,"Access-Control-Allow-Headers":"authorization,apikey,content-type,x-client-info","Access-Control-Allow-Methods":"POST,OPTIONS","Cache-Control":"no-store"};
const answer=(status:number,value:unknown)=>Response.json(value,{status,headers:cors});
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
function equal(a:string,b:string){if(!a||!b||a.length!==b.length)return false;let x=0;for(let i=0;i<a.length;i++)x|=a.charCodeAt(i)^b.charCodeAt(i);return x===0}
function baseOK(){try{const u=new URL(BASE);return u.protocol==="https:"&&u.hostname==="openwa-otp-672l.onrender.com"&&u.pathname==="/"&&!u.username&&!u.password&&!u.port&&!u.search&&!u.hash}catch{return false}}
async function rpc(name:string,body:unknown){const r=await fetch(ROOT+"/rest/v1/rpc/"+name,{method:"POST",headers:{apikey:SERVICE,authorization:"Bearer "+SERVICE,"content-type":"application/json"},body:JSON.stringify(body),redirect:"error",signal:AbortSignal.timeout(7000)});if(!r.ok)throw Error("rpc");return r.json()}
async function work(){
 const emailReady=Boolean(EMAILKEY&&FROM);let waReady=false;
 if(WAKEY&&baseOK()&&Deno.env.get("BARBERZ_WA_NOTIFICATIONS_ENABLED")==="true"){try{const h=await fetch(BASE+"/health",{signal:AbortSignal.timeout(12000),redirect:"error"});waReady=h.ok&&(await h.json()).barberzEngagementVersion===1}catch{}}
 const jobs=await rpc("bz_campaign_claim",{p_email_ready:emailReady,p_whatsapp_ready:waReady,p_limit:4});let sent=0;
 for(const j of jobs||[]){let ok=false;
  try{
   if(j.channel==="email"&&emailReady){
    const unsubscribe=origin+"/Barberz/unsubscribe.html#"+j.unsubscribe;
    const r=await fetch("https://api.resend.com/emails",{method:"POST",headers:{Authorization:"Bearer "+EMAILKEY,"Content-Type":"application/json","Idempotency-Key":j.id},body:JSON.stringify({from:FROM,to:[j.address],subject:"Barberz — "+j.subject,text:j.body+"\n\nManage offers: "+unsubscribe,headers:{"List-Unsubscribe":"<"+ROOT+"/functions/v1/bz-engagement?unsubscribe="+j.unsubscribe+">","List-Unsubscribe-Post":"List-Unsubscribe=One-Click"}}),signal:AbortSignal.timeout(10000),redirect:"error"});
    ok=r.ok;
   }else if(j.channel==="whatsapp"&&waReady){
    const r=await fetch(BASE+"/api/v1/apps/barberz/offer-event",{method:"POST",headers:{"x-barberz-notification-key":WAKEY,"Content-Type":"application/json"},body:JSON.stringify({eventId:j.id,phone:j.address,subject:j.subject,body:j.body}),signal:AbortSignal.timeout(15000),redirect:"error"});ok=r.ok&&(await r.json()).ok===true;
   }
  }catch{/* ambiguous delivery is never automatically repeated */}
  if(ok)sent++;
  await rpc("bz_campaign_finish",{p_id:j.id,p_sent:ok,p_result:ok?"provider accepted":"provider rejected or delivery unknown"}).catch(()=>{});
 }
 return {ok:true,claimed:jobs?.length||0,sent};
}
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 const u=new URL(req.url);
 try{
  if(req.method==="POST"&&uuid.test(u.searchParams.get("unsubscribe")||"")){
    const result=await rpc("bz_campaign_unsubscribe",{p_token:u.searchParams.get("unsubscribe")});return answer(200,{ok:result===true});
  }
  if(req.method!=="POST")return answer(405,{ok:false});
  const text=await req.text();if(text.length>2200)return answer(400,{ok:false});const b=JSON.parse(text||"{}");
  if(b.action==="unsubscribe"&&uuid.test(String(b.token)))return answer(200,{ok:await rpc("bz_campaign_unsubscribe",{p_token:b.token})===true});
  if(b.action==="work"&&equal(req.headers.get("x-barberz-job-token")||"",TOKEN))return answer(200,await work());
  if(b.action==="inbound"&&equal(req.headers.get("x-barberz-notification-key")||"",WAKEY)){
   if(typeof b.eventId!=="string"||typeof b.phone!=="string"||typeof b.text!=="string")return answer(400,{ok:false});
   const response=await rpc("bz_inbound_reply",{p_event:b.eventId,p_phone:b.phone,p_text:b.text});return answer(200,{ok:true,reply:typeof response==="string"?response:null});
  }
  return answer(403,{ok:false});
 }catch{return answer(503,{ok:false})}
});
