(()=>{
"use strict";
const seen="bz-permission-setup-dismissed-v1";
async function geoPermission(){try{return (await navigator.permissions.query({name:"geolocation"})).state}catch{return "unknown"}}
function boot(){
 const push=window.BZBookingPush,presence=window.BZPresence;
 const header=document.querySelector("header");if(!header||!presence||!push)return;
 const btn=document.createElement("button");btn.type="button";btn.textContent="Permissions";btn.className="button btn btn-light";btn.style.cssText="padding:.4rem .65rem;min-height:40px;font-size:.82rem;white-space:nowrap";
 const target=header.querySelector(".top-actions,.bz-update-actions")||header;target.append(btn);
 const d=document.createElement("dialog");d.setAttribute("aria-labelledby","bzPermTitle");
 d.style.cssText="max-width:min(94vw,420px);max-height:88dvh;overflow:auto;border:1px solid #c9d4ce;border-radius:14px;padding:1rem;color:#18261f;background:white";
 d.innerHTML='<h2 id="bzPermTitle" style="margin:.2em 0">Booking permissions</h2><p>Both options are optional. You can book without them.</p><section><h3>Booking notifications</h3><p>Get an alert when it is your turn.</p><button type="button" data-perm-push>Enable notifications</button><small data-perm-push-status role="status" style="display:block"></small></section><section><h3>Arrival status</h3><p>For this and future bookings on this device: while Barberz is open, staff see whether you’re near the shop, or your approximate distance if outside. Your exact location isn’t shared.</p><button type="button" data-perm-loc>Enable location</button><small data-perm-loc-status role="status" style="display:block"></small></section><form method="dialog"><button style="margin-top:1rem">Done</button></form>';
 document.body.append(d);
 const pn=d.querySelector("[data-perm-push]"),ln=d.querySelector("[data-perm-loc]"),ps=d.querySelector("[data-perm-push-status]"),ls=d.querySelector("[data-perm-loc-status]");
 for(const b of d.querySelectorAll("button"))b.style.cssText+=";min-height:44px;padding:.4em .65em;";
 async function paint(){
  const n=push.info(),g=await geoPermission();
  pn.hidden=n.needsInstall||!n.available||n.permission==="denied"||(n.permission==="granted"&&n.enabled);
  ps.textContent=n.needsInstall?"On iPhone or iPad, use Share → Add to Home Screen, then open Barberz from its icon.":!n.available?"Notifications aren’t supported here.":n.permission==="denied"?"Notifications are blocked. Change them in your browser settings.":n.permission==="granted"&&n.enabled?"Enabled for future bookings on this device.":"";
  ln.hidden=!navigator.geolocation||g==="denied";
  ln.textContent=presence.consent()?"Stop sharing arrival status":"Enable location";
  ls.textContent=!navigator.geolocation?"Location isn’t available on this device.":g==="denied"?"Location is blocked. Change it in your browser settings.":presence.consent()?"Enabled for active bookings while Barberz is open.":"";
  return {askPush:n.available&&!n.needsInstall&&n.permission==="default"&&!n.enabled,askGeo:!!navigator.geolocation&&g!=="denied"&&!presence.consent()};
 }
 function open(){if(!document.querySelector("dialog[open]")&&!document.getElementById("customerAuthForm")){d.showModal();void paint();}}
 btn.onclick=open;
 pn.onclick=async()=>{pn.disabled=true;try{await push.enableDevice();await paint()}catch(e){ps.textContent=e.message||"Could not enable notifications."}finally{pn.disabled=false}};
 ln.onclick=async()=>{ln.disabled=true;try{if(presence.consent())presence.stopLocation();else await presence.enableLocation();await paint()}catch(e){ls.textContent=e.message||"Could not enable location."}finally{ln.disabled=false}};
 d.addEventListener("close",()=>{try{localStorage.setItem(seen,"1")}catch{}});
 let dismissed=false;try{dismissed=localStorage.getItem(seen)==="1"}catch{}
 if(!dismissed)void paint().then(s=>{if(s.askPush||s.askGeo)open();});
}
if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",boot,{once:true});else boot();
})();