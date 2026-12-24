// Node 22+ test of the Deno handler with *all* outbound fetches mocked.
import assert from "node:assert/strict";
import { test } from "node:test";
const env = new Map();
let handler, upstream=0, mode="success", paired=true, access=true, rowPhone="07000000001", writes=0;
const id="12345678-1234-4123-8123-123456789abc";
const guest="12345678-1234-4123-8123-123456789abd";
globalThis.Deno={env:{get:k=>env.get(k)},serve:h=>{handler=h}};
const json=(value,status=200)=>new Response(JSON.stringify(value),{status});
globalThis.fetch=async (url,init={})=>{
  const u=new URL(url);
  if(u.hostname==="mock-gateway.invalid"){
    if(u.pathname==="/health")return json({ok:true,service:"openwa-otp",whatsappReady:paired});
    upstream++;
    assert.equal(init.headers["x-api-key"],"mock-key");
    const body=JSON.parse(init.body);
    assert.match(body.phone,/^447\d{9}$/);
    if(u.pathname.endsWith("/send-otp"))return json({ok:true,app:"barberz",expiresIn:300});
    if(mode==="wrong")return json({ok:false,verified:false,error:"Invalid OTP.",attemptsLeft:3},400);
    if(mode==="expired")return json({ok:false,verified:false,error:"OTP expired. Request a new one."},400);
    if(mode==="attempts")return json({ok:false,verified:false,error:"Too many invalid attempts."},429);
    if(mode==="offline")throw Error("Mock network problem");
    if(mode==="false")return json({ok:true,app:"barberz",verified:false});
    return json({ok:true,app:"barberz",verified:true});
  }
  if(u.hostname==="mock-supabase.invalid"){
    if(u.pathname.endsWith("/rpc/bz_get_active_booking"))return json(access?[{appointment_id:id}]:[]);
    if(u.pathname.endsWith("/appointments")&&init.method==="GET")return json([{id,customer_phone:rowPhone,phone_verified:false}]);
    if(u.pathname.endsWith("/appointments")&&init.method==="PATCH"){
      assert.equal(u.searchParams.get("id"),"eq."+id);
      assert.equal(u.searchParams.get("customer_phone"),"eq."+rowPhone);
      assert.deepEqual(JSON.parse(init.body),{phone_verified:true});writes++;
      return json([{id,phone_verified:true}]);
    }
  }
  throw Error("Unmocked fetch forbidden");
};
await import("../supabase/functions/whatsapp-otp/index.ts");
const call=async body=>(await (await handler(new Request("https://mock-supabase.invalid",{
  method:"POST",headers:{"Content-Type":"application/json",origin:"https://ahmiiraj123.github.io","x-forwarded-for":"192.0.2.1"},
  body:JSON.stringify(body)}))).json());
test("missing secrets, configured health, rate limiting, OTP errors and scoped booking record",async()=>{
  assert.equal((await call({action:"status"})).code,"unavailable");
  assert.equal(upstream,0);
  env.set("OPENWA_URL","https://mock-gateway.invalid");
  env.set("OPENWA_API_KEY_BARBERZ","mock-key");
  env.set("SUPABASE_URL","https://mock-supabase.invalid");
  env.set("SUPABASE_ANON_KEY","mock-anon");
  env.set("SUPABASE_SERVICE_ROLE_KEY","mock-service");
  assert.equal((await call({action:"status"})).available,true);
  assert.equal((await call({action:"send",phone:"01234567890"})).code,"invalid_phone");
  assert.equal((await call({action:"send",phone:"07700 900123"})).code,"fictional_phone");
  assert.equal(upstream,0);
  const phone="07000000001"; // synthetic; all network calls mocked
  assert.equal((await call({action:"send",phone})).ok,true);
  assert.equal((await call({action:"send",phone:"+44 7000 000001"})).code,"cooldown");
  assert.equal(upstream,1);
  assert.equal((await call({action:"verify",phone,otp:"123"})).code,"invalid_otp");
  mode="wrong";assert.equal((await call({action:"verify",phone,otp:"123456"})).code,"wrong_code");
  mode="expired";assert.equal((await call({action:"verify",phone,otp:"123456"})).code,"expired");
  mode="attempts";assert.equal((await call({action:"verify",phone,otp:"123456"})).code,"too_many_attempts");
  mode="false";assert.equal((await call({action:"verify",phone,otp:"123456"})).code,"unavailable");
  mode="success";const verified=await call({action:"verify",phone,otp:"123456"});
  assert.equal(verified.verified,true);assert.equal(typeof verified.receipt,"string");
  assert.equal((await call({action:"verify",phone,otp:"123456"})).code,"too_many_attempts");
  const data={action:"record",receipt:verified.receipt,bookingId:id,guestProof:guest};
  assert.equal((await call({...data,receipt:verified.receipt+"x"})).code,"invalid_receipt");
  access=false;assert.equal((await call(data)).code,"booking_access");access=true;
  rowPhone="07000000002";assert.equal((await call(data)).code,"phone_mismatch");rowPhone=phone;
  assert.equal((await call(data)).verified,true);assert.equal(writes,1);
  assert.equal((await call({...data,bookingId:guest})).code,"invalid_receipt");assert.equal(writes,1);
  mode="offline";assert.equal((await call({action:"verify",phone:"07000000003",otp:"123456"})).code,"unavailable");
});
