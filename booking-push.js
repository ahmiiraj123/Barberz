(()=>{
"use strict";
const pref="bz-push-pref",dataKey="bz-push-bookings";
const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const ios=/iPhone|iPad|iPod/.test(navigator.userAgent)||(navigator.platform==="MacIntel"&&navigator.maxTouchPoints>1);
const installed=navigator.standalone===true||matchMedia("(display-mode: standalone)").matches;
const available="Notification" in window&&"serviceWorker" in navigator&&"PushManager" in window;
function get(k){try{return localStorage.getItem(k)}catch{return null}}
function put(k,v){try{localStorage.setItem(k,v)}catch{}}
function rows(){try{return (JSON.parse(get(dataKey)||"[]")).filter(x=>x.at>Date.now()-7*86400000&&uuid.test(x.id))}catch{return []}}
function remember(ctx){
 put(dataKey,JSON.stringify([ctx,...rows().filter(x=>x.id!==ctx.id)].slice(0,10)));
}
function publicKey(s){if(!/^[a-z0-9_-]{87}$/i.test(s||""))throw Error("Notifications are not available yet.");return Uint8Array.from(atob(s.replace(/-/g,"+").replace(/_/g,"/")+"="),c=>c.charCodeAt(0))}
async function ready(reg){
 if(reg.active)return reg;
 let timer;
 try{return await Promise.race([navigator.serviceWorker.ready,new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error("Notifications did not start. Try again.")),8000)})]);}finally{clearTimeout(timer)}
}
async function device(db,manual){
 if(manual&&Notification.permission==="default"){
  if(await Notification.requestPermission()!=="granted")throw Error("Permission was not granted. You can change it in your browser settings.");
 }
 if(Notification.permission!=="granted")throw Error("Allow notifications in your browser settings.");
 const scope=new URL("./",location.href).href;
 const reg=manual?await ready(await navigator.serviceWorker.register("booking-push-sw.js",{scope:"./"})):await navigator.serviceWorker.getRegistration(scope);
 const existing=await reg?.pushManager.getSubscription();
 if(existing||!manual)return existing;
 const key=await db.rpc("bz_push_public_key");
 if(key.error)throw Error("Could not start notifications. Try again.");
 return reg.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:publicKey(key.data)});
}
const keyArgs=sub=>{const keys=sub.toJSON().keys||{};return {p_endpoint:sub.endpoint,p_p256dh:keys.p256dh,p_auth:keys.auth}};
async function subscribe(db,ctx,manual){
 const sub=await device(db,manual);
 if(!sub)return false;
 const r=await db.rpc("bz_push_watch",{p_booking_id:ctx.id,p_proof:ctx.proof||null,...keyArgs(sub)});
 if(r.error||r.data!==true)throw Error("Could not enable updates for this booking.");
 ctx.on=true;remember(ctx);return true;
}
function control(db,ctx,open=false){
 if(!ctx||!uuid.test(ctx.id))return;
 const box=document.getElementById("bzPushControls"),button=document.getElementById("bzPushButton"),notice=document.getElementById("bzPushNotice"),dialog=document.getElementById("bzPushDialog"),accept=document.getElementById("bzPushAccept"),detail=document.getElementById("bzPushDetail");
 if(!box||!button||!notice||!dialog||!accept)return;
 const ticket="B"+String(ctx.ticket).padStart(3,"0");let busy=false;
 const iosHelp="On iPhone or iPad, use Share → Add to Home Screen and open Barberz from there. For guest bookings, do this before you book.";
 const say=value=>{notice.textContent=value;if(dialog.open)detail.textContent=value};
 function sync(){
  button.textContent=(ctx.on?"Turn off updates for ":"Enable updates for ")+ticket;
  button.disabled=accept.disabled=busy||!available||(ios&&!installed);
  accept.hidden=!available||(ios&&!installed);
 }
 async function toggle(){
  if(busy)return;
  busy=true;sync();
  try{
   if(ctx.on){
    const reg=await navigator.serviceWorker.getRegistration(new URL("./",location.href).href);
    const sub=await reg?.pushManager.getSubscription();
    if(sub){
     const r=await db.rpc("bz_push_unwatch",{p_booking_id:ctx.id,p_proof:ctx.proof||null,p_endpoint:sub.endpoint});
     if(r.error||r.data!==true)throw Error("Could not turn off updates.");
    }
    ctx.on=false;remember(ctx);put(pref,"off");say("Updates are off for this booking and won’t start automatically for future bookings.");
   }else{
    await subscribe(db,ctx,true);put(pref,"on");if(dialog.open)dialog.close();say("Updates are on for this booking and future bookings made on this device.");
   }
  }catch(e){say(e.message||"Could not change notifications.");}
  finally{busy=false;sync()}
 }
 box.hidden=false;accept.onclick=button.onclick=()=>void toggle();
 if(ios&&!installed)say(iosHelp);else if(!available)say("This browser doesn't support background notifications.");
 else if(Notification.permission==="denied"){ctx.on=false;say("Notifications are blocked in your browser settings.");}
 else say(ctx.on?"Updates are on for this booking.":"");
 sync();
 const prompt=()=>{if(open&&!ctx.on&&dialog.showModal&&!dialog.open&&(available||(ios&&!installed))){detail.textContent=notice.textContent;dialog.showModal()}};
 if(open&&available&&!(ios&&!installed)&&Notification.permission==="granted"&&get(pref)==="on"){
  busy=true;sync();
  void subscribe(db,ctx,false).then(ok=>say(ok?"Updates are on for this booking.":"Tap Enable notifications to reconnect this device.")).catch(e=>say(e.message)).finally(()=>{busy=false;sync();prompt()});
 } else if(get(pref)!=="off"&&(!available||Notification.permission!=="denied")) prompt();
}
let recent=null,activeKey=null;
function offer(db,booking,user){
 if(!booking||!uuid.test(booking.appointment_id)||(!booking.push_proof&&!user))return;
 recent={id:booking.appointment_id,proof:booking.push_proof||null,user:user||null,ticket:booking.assigned_ticket,at:Date.now()};
 remember(recent);activeKey=recent.id;control(db,recent,true);
}
function restore(db,bookings,user){
 const active=Array.isArray(bookings)?bookings.find(b=>uuid.test(b.id||"")&&["waiting","called","serving"].includes(b.status)):null;
 const saved=rows().find(b=>b.id===active?.id)||(active?{id:active.id,user,ticket:active.ticket_number,at:Date.now()}:null);
 const target=recent&&(recent.user===user||!recent.user)?recent:saved||rows().find(b=>!b.user||b.user===user);
 const box=document.getElementById("bzPushControls");
 if(target&&(!target.user||target.user===user)){
  if(activeKey!==target.id){activeKey=target.id;control(db,target,false)}
 }else if(box){activeKey=null;box.hidden=true;document.getElementById("bzPushDialog")?.close();}
}
let guestHintDismissed=false;
function showGuestSetupHint(form,signedIn){
 const hint=form?.querySelector(".bz-ios-guest-hint");
 if(!hint)return;
 hint.hidden=Boolean(signedIn)||!ios||installed||guestHintDismissed;
 if(hint.hidden)return;
 const clip=hint.querySelector("video"), guide=hint.querySelector("[data-bz-guide]");
 const dismiss=hint.querySelector("[data-bz-dismiss]");
 guide.onclick=()=>{
  const open=clip.hidden;
  clip.hidden=!open;
  guide.setAttribute("aria-expanded",String(open));
  guide.textContent=open?"Hide guide":"Watch 8-sec guide";
  if(open){
   if(!clip.getAttribute("src"))clip.src="iphone-setup-guide-v1.mp4";
   clip.currentTime=0;
   clip.play().catch(()=>{});
  }else clip.pause();
 };
 dismiss.onclick=()=>{
  guestHintDismissed=true;
  clip.pause();
  hint.hidden=true;
  form.querySelector('input[name="name"]')?.focus();
 };
}
window.BZBookingPush=Object.freeze({offer,restore,showGuestSetupHint});
})();
