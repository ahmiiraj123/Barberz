// Phone login and permanent linking reuse the existing private OpenWA gateway.
// No phone, OTP, token or upstream error is logged or returned to third parties.
const ROOT=Deno.env.get("SUPABASE_URL")||"";
const SERVICE=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||"";
const ANON=Deno.env.get("SUPABASE_ANON_KEY")||"";
const KEY=Deno.env.get("OPENWA_API_KEY_BARBERZ")||"";
const BASE=(Deno.env.get("OPENWA_URL")||"").replace(/\/+$/,"");
const ORIGIN="https://ahmiiraj123.github.io";
const cors={"Access-Control-Allow-Origin":ORIGIN,"Access-Control-Allow-Headers":"authorization,apikey,content-type,x-client-info","Access-Control-Allow-Methods":"POST,OPTIONS","Vary":"Origin","Cache-Control":"no-store"};
const reply=(value:unknown,status=200)=>Response.json(value,{status,headers:cors});
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
function normalize(raw:unknown){if(typeof raw!=="string"||raw.length>32||!/^[-+0-9 ()]+$/.test(raw))return "";let p=raw.replace(/\D/g,"");if(/^07\d{9}$/.test(p))p="44"+p.slice(1);else if(/^00447\d{9}$/.test(p))p=p.slice(2);return /^447\d{9}$/.test(p)&&!/^447700900\d{3}$/.test(p)?p:""}
function baseOK(){try{const u=new URL(BASE);return u.protocol==="https:"&&u.hostname==="openwa-otp-672l.onrender.com"&&!u.port&&!u.username&&!u.password&&!u.search&&!u.hash&&u.pathname==="/"}catch{return false}}
async function api(path:string,method:string,body?:unknown,token=SERVICE,key=SERVICE){
 const r=await fetch(ROOT+path,{method,headers:{apikey:key,Authorization:"Bearer "+token,"Content-Type":"application/json"},...(body===undefined?{}:{body:JSON.stringify(body)}),redirect:"error",signal:AbortSignal.timeout(9000)});
 if(!r.ok)throw Error("request_failed");return await r.json()
}
const rpc=(n:string,args:unknown)=>api("/rest/v1/rpc/"+n,"POST",args);
async function gateway(action:string,body:unknown){
 const r=await fetch(BASE+"/api/v1/apps/barberz/"+action,{method:"POST",headers:{"x-api-key":KEY,"Content-Type":"application/json"},body:JSON.stringify(body),redirect:"error",signal:AbortSignal.timeout(10000)});
 const j=await r.json().catch(()=>({}));return {ok:r.ok&&j.ok===true&&j.app==="barberz",verified:j.verified===true,status:r.status};
}
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 if(req.method!=="POST"||(req.headers.get("origin")&&req.headers.get("origin")!==ORIGIN))return reply({ok:false,code:"invalid_request"},400);
 try{
  if(!ROOT||!SERVICE||!ANON||!KEY||!baseOK())return reply({ok:false,code:"unavailable"},503);
  const raw=await req.text();if(raw.length>1600)return reply({ok:false,code:"invalid_request"},400);
  const b=JSON.parse(raw);const action=b?.action,purpose=b?.purpose,phone=normalize(b?.phone);
  if(!["send","verify"].includes(action)||!["link","login"].includes(purpose)||!phone)return reply({ok:false,code:"invalid_phone"},400);
  let user:string|null=null;
  if(purpose==="link"){
   const token=req.headers.get("authorization")?.replace(/^Bearer /i,"");if(!token)return reply({ok:false,code:"sign_in"},401);
   const a=await api("/auth/v1/user","GET",undefined,token,ANON);if(!uuid.test(a.id))return reply({ok:false,code:"sign_in"},401);user=a.id;
  }
  if(action==="send"){
   const challenge=await rpc("bz_account_otp_begin",{p_phone:phone,p_purpose:purpose,p_user:user});
   if(!challenge)return reply({ok:false,code:"daily_limit"},429);
   const sent=await gateway("send-otp",{phone});
   if(!sent.ok)return reply({ok:false,code:sent.status===429?"cooldown":"unavailable"},sent.status===429?429:503);
   return reply({ok:true,challenge,expiresIn:300});
  }
  if(!uuid.test(String(b.challenge))||typeof b.otp!=="string"||!/^\d{6}$/.test(b.otp))return reply({ok:false,code:"invalid_code"},400);
  const args={p_challenge:b.challenge,p_phone:phone,p_purpose:purpose,p_user:user};
  if(await rpc("bz_account_otp_check",args)!==true)return reply({ok:false,code:"expired_or_daily_limit"},429);
  const verified=await gateway("verify-otp",{phone,otp:b.otp});
  if(!verified.ok||!verified.verified)return reply({ok:false,code:verified.status>=500?"unavailable":"wrong_code"},400);
  const owner=await rpc("bz_account_otp_finish",args);
  if(!uuid.test(String(owner)))return reply({ok:false,code:"not_linked_or_taken"},400);
  if(purpose==="link")return reply({ok:true,phone:"+"+phone});
  // Exchange the phone proof for a regular Supabase session of the exact existing user.
  // No password or new phone-only account is created; prevent any staff account from using this path.
  const a=await api("/auth/v1/admin/users/"+owner,"GET");
  if(!a.email||!a.email_confirmed_at||a.id!==owner)return reply({ok:false,code:"account_unavailable"},400);
  const generated=await api("/auth/v1/admin/generate_link","POST",{type:"magiclink",email:a.email});
  const hash=generated.hashed_token||generated.properties?.hashed_token;
  if(typeof hash!=="string"||hash.length<32)return reply({ok:false,code:"unavailable"},503);
  const session=await api("/auth/v1/verify","POST",{type:"magiclink",token_hash:hash},ANON,ANON);
  if(session.user?.id!==owner||typeof session.access_token!=="string"||typeof session.refresh_token!=="string")return reply({ok:false,code:"unavailable"},503);
  return reply({ok:true,access_token:session.access_token,refresh_token:session.refresh_token});
 }catch{return reply({ok:false,code:"unavailable"},503)}
});
