// Unit test the actual widget with a tiny DOM shim: no browser, backend or network.
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import vm from "node:vm";
import {test} from "node:test";
const source=readFileSync(new URL("../whatsapp-otp.js",import.meta.url),"utf8");
class Element {
  constructor(){this.children={};this.listeners={};this.dataset={};this.hidden=false;this.disabled=false;this.value="";this.textContent="";this.isConnected=true;}
  set innerHTML(_){for(const key of [".bz-otp-send",".bz-otp-verify",".bz-otp-code",".bz-otp-message",".bz-otp-retry"])this.children[key]=new Element();this.children[".bz-otp-code"].children.input=new Element()}
  querySelector(key){return this.children[key]}
  setAttribute(){}
  closest(){return this}
  insertAdjacentElement(_,node){this.panel=node}
  addEventListener(event,fn){this.listeners[event]=fn}
  focus(){}
  scrollIntoView(){}
  change(value){this.value=value;this.listeners.input?.()}
}
function setup(initiallyAvailable){
 let available=initiallyAvailable, sendResult={ok:true,expiresIn:300,retryAfter:60}, verifyResult={ok:false,code:"wrong_code",attemptsLeft:3}, calls=[], tick, now=Date.now();
 const window={};
 const context={window,document:{createElement:()=>new Element()},AbortController,Date:{now:()=>now},setTimeout,clearTimeout,setInterval:fn=>{tick=fn;return 1},clearInterval:()=>{},fetch:async(_url,init)=>{
  const body=JSON.parse(init.body);calls.push(body);
  const data=body.action==="status"?(available?{ok:true,available:true}:{ok:false,code:"unavailable"}):body.action==="send"?sendResult:verifyResult;
  return {json:async()=>data};
 }};
 vm.runInNewContext(source,context);
 const input=new Element(),widget=window.BZWhatsAppOTP.mount(input,{url:"https://mock.invalid",key:"mock-publishable",db:{}});
 const panel=input.panel, send=panel.querySelector(".bz-otp-send"), verify=panel.querySelector(".bz-otp-verify"), retry=panel.querySelector(".bz-otp-retry"), message=panel.querySelector(".bz-otp-message"), row=panel.querySelector(".bz-otp-code"), code=row.querySelector("input");
 return {widget,input,send,verify,retry,message,row,code,calls,window,advance:ms=>{now+=ms;tick()},setAvailable:v=>available=v,setSend:v=>sendResult=v,setVerify:v=>verifyResult=v};
}
test("fallback, retry, successful verification, wrong/expired code and resend countdown",async()=>{
 const t=setup(false);await t.widget.ready;
 assert.match(t.message.textContent,/Verification unavailable/);assert.equal(t.widget.gate(),true);assert.equal(t.send.hidden,true);assert.equal(t.retry.hidden,false);
 t.setAvailable(true);t.retry.onclick();await new Promise(resolve=>setImmediate(resolve));assert.equal(t.send.disabled,false);
 t.input.change("0123456789");assert.equal(t.widget.gate(),false);assert.match(t.message.textContent,/valid UK/);
 t.input.change("07700 900123");assert.equal(t.window.BZWhatsAppOTP.normalize(t.input.value),"447700900123");assert.equal(t.widget.gate(),false);
 // This reserved fictional number is ONLY sent to the mocked fetch, never a live gateway.
 await t.send.onclick();assert.equal(t.calls.at(-1).phone,"447700900123");assert.equal(t.row.hidden,false);assert.equal(t.send.textContent,"Resend in 60s");assert.equal(t.send.disabled,true);
 t.advance(60000);assert.equal(t.send.textContent,"Resend code");assert.equal(t.send.disabled,false);
 t.code.change("123");await t.verify.onclick();assert.match(t.message.textContent,/6-digit/);
 t.code.change("123456");await t.verify.onclick();assert.match(t.message.textContent,/Incorrect code.*3 attempts left/);
 t.setVerify({ok:false,code:"expired"});t.code.change("123456");await t.verify.onclick();assert.match(t.message.textContent,/expired/);
 await t.send.onclick();t.setVerify({ok:false,code:"too_many_attempts",retryAfter:300});t.code.change("123456");await t.verify.onclick();assert.match(t.message.textContent,/Too many attempts/);assert.equal(t.send.textContent,"Resend in 300s");
 t.advance(300000);await t.send.onclick();t.setVerify({ok:true,verified:true,receipt:"mock-receipt"});t.code.change("123456");await t.verify.onclick();assert.match(t.message.textContent,/Phone verified/);assert.equal(t.widget.gate(),true);assert.equal(t.widget.receipt(),"mock-receipt");
 t.input.change("07700 900124");assert.equal(t.widget.receipt(),null);assert.equal(t.widget.gate(),false);
 t.setSend({ok:false,code:"unavailable"});await t.send.onclick();assert.match(t.message.textContent,/Verification unavailable/);assert.equal(t.widget.gate(),true);
});
