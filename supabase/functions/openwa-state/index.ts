// Only authenticated server-to-server requests can exchange ciphertext.
const root=Deno.env.get('SUPABASE_URL')||'',service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')||'',secret=Deno.env.get('OPENWA_STATE_ACCESS_KEY')||'';
const answer=(status:number,value:unknown)=>Response.json(value,{status,headers:{'Cache-Control':'no-store'}});
function equal(a:string,b:string){if(a.length!==b.length)return false;let d=0;for(let i=0;i<a.length;i++)d|=a.charCodeAt(i)^b.charCodeAt(i);return d===0;}
async function rpc(name:string,args:Record<string,unknown>){const r=await fetch(root+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:service,Authorization:'Bearer '+service,'Content-Type':'application/json'},body:JSON.stringify(args),signal:AbortSignal.timeout(12000),redirect:'error'});if(!r.ok)throw Error();return r.json();}
Deno.serve(async req=>{
 if(req.method!=='POST')return answer(405,{ok:false});
 if(secret.length<32||!equal(req.headers.get('x-openwa-state-key')||'',secret))return answer(401,{ok:false});
 try{const text=await req.text();if(text.length>4050000)return answer(413,{ok:false});const body=JSON.parse(text);
 if(body.action==='claim'&&Object.keys(body).length===1)return answer(200,{ok:true,...await rpc('bz_wa_gateway_claim',{})});
 if(body.action==='put'&&Object.keys(body).sort().join(',')==='action,ciphertext,generation'&&typeof body.generation==='string'&&/^[0-9a-f-]{36}$/i.test(body.generation)&&typeof body.ciphertext==='string'&&body.ciphertext.length>=40&&body.ciphertext.length<=4000000&&/^[A-Za-z0-9_\-.]+$/.test(body.ciphertext)){const ok=await rpc('bz_wa_gateway_put',{p_generation:body.generation,p_ciphertext:body.ciphertext});return answer(ok?200:409,{ok:ok===true});}
 return answer(400,{ok:false});}catch{return answer(503,{ok:false});}
});