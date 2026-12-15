import webpush from "npm:web-push@3.6.7";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") || "";
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const SITE = "https://ahmiiraj123.github.io/Barberz/";
const stage: Record<string,string> = {
  queue_delay:"Your wait is taking longer than expected. Open Barberz to check the live queue.",
  queue_approaching:"Your turn is getting close. Please wait for the chair call before coming up.",
  called:"It’s your turn. Please come to the shop or check in with the team.",
  serving:"Your appointment has started.",
  completed:"Your appointment is complete.",
  cancelled:"Your appointment has been cancelled.",
  no_show:"Your appointment was marked as missed."
};
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const providerHost = /^(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.push\.apple\.com|[a-z0-9.-]+\.notify\.windows\.com)$/;

export function allowedEndpoint(raw: string) {
  try {
    const u = new URL(raw);
    return u.protocol === "https:" && !u.port && !u.username && !u.password && !u.hash &&
      providerHost.test(u.hostname) && u.pathname !== "/";
  } catch { return false; }
}

type Job = {
  id:string; lease:string; status:string; endpoint:string; p256dh:string; auth:string;
  booking_id:string|null; ticket_number:number|null; chair_number?:number|null;
};
export function payloadFor(job: Job) {
  if (job.status === "test") return {
    title:"Barberz",body:"Test notification. No customer booking was changed.",
    tag:"bz-push-test",url:new URL("settings.html",SITE).href
  };
  if(!job.booking_id||!uuid.test(job.booking_id)||!Object.hasOwn(stage,job.status))return null;
  const label=Number.isSafeInteger(job.ticket_number)?"Barberz · B"+String(job.ticket_number).padStart(3,"0"):"Barberz";
  const body=job.status==="called"&&Number.isSafeInteger(job.chair_number)&&Number(job.chair_number)>0? `It’s your turn. Your barber is calling you to Chair ${job.chair_number}.`:stage[job.status];
  return {title:label,body,tag:"bz-"+job.booking_id,url:new URL("index.html",SITE).href};
}

async function rpc(name:string,args:Record<string,unknown>) {
  const response=await fetch(SUPABASE_URL+"/rest/v1/rpc/"+name,{
    method:"POST",headers:{apikey:SERVICE_KEY,Authorization:"Bearer "+SERVICE_KEY,"content-type":"application/json"},
    body:JSON.stringify(args),signal:AbortSignal.timeout(8000),redirect:"error"
  });
  if(!response.ok) throw new Error("rpc_"+response.status);
  const body=await response.text();
  return body?JSON.parse(body):null;
}
type State = "ok"|"drop"|"gone"|"retry";
async function deliver(job:Job, pub:string, priv:string):Promise<State> {
  const payload=payloadFor(job);
  if(!payload||!allowedEndpoint(job.endpoint))return "drop";
  let request;
  try {
    request=webpush.generateRequestDetails({endpoint:job.endpoint,keys:{p256dh:job.p256dh,auth:job.auth}},JSON.stringify(payload),{
      TTL:job.status==="test" || job.status.startsWith("queue_") ? 180 : 900,urgency:job.status==="called"?"high":"normal",contentEncoding:"aes128gcm",
      vapidDetails:{subject:"https://ahmiiraj123.github.io/Barberz/",publicKey:pub,privateKey:priv}
    });
  } catch { return "drop"; }
  try {
    const headers=new Headers(request.headers);
    headers.delete("Content-Length");
    const response=await fetch(job.endpoint,{method:"POST",headers,body:request.body as unknown as BodyInit,
      redirect:"error",signal:AbortSignal.timeout(5500)});
    await response.body?.cancel().catch(()=>{});
    if(response.ok)return "ok";
    if(response.status===404||response.status===410)return "gone";
    return response.status>=500||[401,403,408,429].includes(response.status)?"retry":"drop";
  } catch { return "retry"; }
}

function answer(status:number,value:unknown) {
  return Response.json(value,{status,headers:{"cache-control":"no-store"}});
}
Deno.serve(async request=>{
  if(request.method!=="POST")return answer(405,{error:"method"});
  const k=request.headers.get("x-bz-job-token");
  if(!k||!/^[a-f0-9]{64}$/.test(k))return answer(401,{error:"unauthorized"});
  if(!SUPABASE_URL||!SERVICE_KEY)return answer(503,{error:"unavailable"});
  let claimed;
  try{ claimed=await rpc("bz_push_claim",{p_job_token:k,p_limit:12}); }
  catch(e){return answer(/^rpc_(401|403)$/.test(String((e as Error).message))?401:503,{error:"not available"});}
  const jobs:Job[]=Array.isArray(claimed?.jobs)?claimed.jobs:[];
  const results=await Promise.all(jobs.map(async job=>{
    const result=await deliver(job,claimed.public_key,claimed.private_key);
    try{await rpc("bz_push_finish",{p_id:job.id,p_lease:job.lease,p_result:result});}
    catch{return "unconfirmed";}
    return result;
  }));
  return answer(200,{claimed:jobs.length,accepted:results.filter(x=>x==="ok").length});
});
