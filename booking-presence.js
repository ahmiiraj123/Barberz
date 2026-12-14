(()=>{
"use strict";
const earth=6371000,toRad=x=>x*Math.PI/180;
function classify(c,p){
 const dLat=toRad(p.latitude-c.lat),dLng=toRad(p.longitude-c.lng);
 const a=Math.sin(dLat/2)**2+Math.cos(toRad(c.lat))*Math.cos(toRad(p.latitude))*Math.sin(dLng/2)**2;
 const d=2*earth*Math.asin(Math.sqrt(Math.min(1,Math.max(0,a)))),error=p.accuracy;
 if(!Number.isFinite(error)||error<0||error>75)return {status:"unknown",distance:null};
 if(d+error<=c.radius)return {status:"inside",distance:null};
 if(d-error>c.radius)return {status:"outside",distance:Math.round(d/100)*100};
 return {status:"unknown",distance:null};
}
const uuid=/^[0-9a-f-]{36}$/i;
let customerState=null,staffState=null;
const consentKey="bz-arrival-consent-v1";
let memoryConsent=false;
function consent(){try{return localStorage.getItem(consentKey)==="on"||memoryConsent}catch{return memoryConsent}}
function decided(){try{return localStorage.getItem(consentKey)!==null||memoryConsent}catch{return memoryConsent}}
function setConsent(on){memoryConsent=on;try{localStorage.setItem(consentKey,on?"on":"off")}catch{}}
function start(s){
 if(!s||s.enabled||!s.config||!navigator.geolocation)return;
 s.enabled=true;s.message="Checking your location…";showCustomer(s);sample(s);
 s.timer=setInterval(()=>sample(s),45000);
}
function enableLocation(){
 if(!navigator.geolocation)return Promise.reject(Error("Location is not available on this device."));
 return new Promise((resolve,reject)=>navigator.geolocation.getCurrentPosition(()=>{
  setConsent(true);start(customerState);resolve();
 },err=>reject(Error(err.code===1?"Location access is off. You can change it in your browser settings.":"Could not read your location. Try again.")),{enableHighAccuracy:false,maximumAge:30000,timeout:10000}));
}
function stopLocation(){setConsent(false);if(customerState)stop(customerState,true);}
window.addEventListener("storage",e=>{if(e.key===consentKey){memoryConsent=e.newValue==="on";if(memoryConsent)start(customerState);else if(customerState)stop(customerState,false);}});
function showCustomer(s){
 if(!s.host||!s.host.isConnected)return;
 let box=s.host.querySelector("[data-presence-control]");
 if(!s.config||decided()){box?.remove();return}
 if(!box){box=document.createElement("aside");box.dataset.presenceControl="";box.style.cssText="margin:12px 0;padding:12px;border:1px solid #b3bfb8;border-radius:10px";box.innerHTML='<strong>Arrival status</strong><p style="margin:.4em 0">Optional: share whether you are at the shop while this booking is open. If you’re outside the shop radius, staff see an approximate distance but not your exact location.</p><button type="button" class="btn btn-light"></button><small role="status" style="display:block;margin-top:.45em"></small>';s.host.append(box);}
 box.querySelector("button").textContent=s.enabled?"Stop sharing":"Share arrival status";box.querySelector("button").disabled=Boolean(s.clearing);
 box.querySelector("small").textContent=s.message;
 box.querySelector("button").onclick=()=>{
  if(s.enabled){stopLocation();return}
  if(!navigator.geolocation){s.message="Location is not available on this device.";showCustomer(s);return}
  void enableLocation().catch(err=>{s.message=err.message||"Location permission was not granted.";showCustomer(s);});
 };
}
function stop(s,clear){
 s.enabled=false;s.version++;s.message=clear?"Location sharing stopped.":"";
 clearInterval(s.timer);
 if(clear){const last=s.pending;s.clearing=Promise.resolve(last).catch(()=>{}).then(()=>s.db.rpc("bz_presence_send_v2",{b:s.id,proof:s.proof,reported:"clear"})).catch(()=>{}).finally(()=>{s.clearing=null;showCustomer(s)});}
 showCustomer(s);
}
function sample(s){
 if(s!==customerState||!s.enabled||document.hidden||s.locating||s.pending)return;
 s.locating=true;const version=s.version;
 function finish(){s.locating=false;return s===customerState&&s.enabled&&s.version===version&&!document.hidden}
 function publish({status:reported,distance}){
  if(!finish())return;
  s.pending=Promise.resolve(s.db.rpc("bz_presence_send_v2",{b:s.id,proof:s.proof,reported,approx_metres:distance})).then(r=>{
   if(s.version!==version)return;
   s.message=r.error||r.data!==true?"Status could not be updated.":reported==="inside"?"Shared: at the shop":reported==="outside"?"Shared: away from the shop":"Location was not accurate enough to check.";
  }).catch(()=>{if(s.version===version)s.message="Status could not be updated.";}).finally(()=>{s.pending=null;showCustomer(s)});
 }
 navigator.geolocation.getCurrentPosition(p=>publish(classify(s.config,p.coords)),err=>{
  if(err.code===1){if(finish()){setConsent(false);stop(s,true);s.message="Location permission is off. You can still use your booking.";showCustomer(s);}return;}
  publish({status:"unknown",distance:null});
 },{enableHighAccuracy:true,maximumAge:10000,timeout:10000});
}
function customer(db,host,id,proof){
 if(!host||!uuid.test(id||"")){
  if(customerState){stop(customerState,false);customerState.host?.querySelector("[data-presence-control]")?.remove();customerState=null}
  return;
 }
 if(customerState?.id===id&&customerState?.proof===proof){customerState.host=host;showCustomer(customerState);return}
 if(customerState){stop(customerState,false);customerState.host?.querySelector("[data-presence-control]")?.remove();}
 const s=customerState={db,host,id,proof:proof||null,config:null,message:"",version:0,enabled:false};
 Promise.resolve(db.rpc("bz_presence_config",{b:id,proof:s.proof})).then(r=>{if(s===customerState&&!r.error){s.config=r.data;showCustomer(s);if(consent())start(s)}}).catch(()=>{});
}
document.addEventListener("visibilitychange",()=>{if(!document.hidden&&customerState)sample(customerState)});
function paintStaff(s){
 for(const cell of document.querySelectorAll("[data-bz-presence]")){
  const r=s.rows.get(cell.dataset.bzPresence),fresh=r&&Date.now()-Date.parse(r.checked_at)<150000;
  cell.textContent=fresh&&r.status==="inside"?"Within shop radius":fresh&&r.status==="outside"?"Outside shop radius"+(r.approx_metres==null?"":r.approx_metres===0?" · <100 m":r.approx_metres<1000?" · ~"+r.approx_metres+" m":" · ~"+(r.approx_metres/1000).toFixed(1)+" km"):"Not verified";
  cell.title=fresh?"Customer device reported this status.":"No recent location shared.";
 }
}
function staff(db,sid){
 if(!sid){if(staffState){clearInterval(staffState.timer);staffState=null;}return}
 if(staffState?.id===sid){paintStaff(staffState);return}
 if(staffState)clearInterval(staffState.timer);
 const s=staffState={id:sid,rows:new Map(),busy:false};
 const refresh=async()=>{
  paintStaff(s);if(document.hidden||s.busy)return;s.busy=true;
  try{const r=await db.rpc("bz_presence_staff_v2",{sid});if(s===staffState&&!r.error){s.rows=new Map((r.data||[]).map(x=>[x.booking_id,x]));paintStaff(s)}}catch{}finally{s.busy=false;}
 };
 s.timer=setInterval(refresh,12000);void refresh();
}
function settings(db,sid,host){
 if(!host||host.querySelector("#bookingPresenceSettings"))return;
 const box=document.createElement("section");box.id="bookingPresenceSettings";box.className="panel";
 box.innerHTML='<h2>Booking arrival status</h2><p>Set the shop pin before enabling. Customers choose whether to share a status. Exact customer locations are not sent or stored.</p><form><label>Shop latitude <input name="lat" type="number" step="any" min="-90" max="90" required></label> <label>Shop longitude <input name="lng" type="number" step="any" min="-180" max="180" required></label> <label>Radius in metres <input name="radius" type="number" min="25" max="150" value="45" required></label><p><label><input type="checkbox" name="active"> Enable customer arrival status</label></p><button class="btn btn-light" type="button">Use my location at the shop</button> <button class="btn btn-dark" type="submit">Save shop pin</button><p role="status"></p></form>';
 host.prepend(box);
 const form=box.querySelector("form"),msg=box.querySelector("[role=status]"),lat=form.elements.lat,lng=form.elements.lng,radius=form.elements.radius,enabled=form.elements.active,loc=form.querySelector('[type="button"]'),save=form.querySelector('[type="submit"]');
 loc.disabled=save.disabled=true;
 Promise.resolve(db.rpc("bz_presence_shop_config",{sid})).then(r=>{if(r.error)throw r.error;if(r.data){lat.value=r.data.lat;lng.value=r.data.lng;radius.value=r.data.radius;enabled.checked=r.data.enabled;}loc.disabled=save.disabled=false}).catch(()=>{msg.textContent="Could not load the current shop pin. Refresh to try again."});
 loc.onclick=()=>{if(!navigator.geolocation){msg.textContent="Location is unavailable. Enter the shop coordinates.";return}loc.disabled=true;navigator.geolocation.getCurrentPosition(({coords})=>{loc.disabled=false;if(coords.accuracy>45){msg.textContent="The reading is too imprecise. Try nearer a window or enter the shop coordinates.";return}lat.value=coords.latitude.toFixed(6);lng.value=coords.longitude.toFixed(6);msg.textContent="Pin captured. Save it only if you’re at the shop."},()=>{loc.disabled=false;msg.textContent="Could not get your location. Enter the coordinates or try again.";},{enableHighAccuracy:true,timeout:12000,maximumAge:0});};
 form.onsubmit=async e=>{e.preventDefault();save.disabled=true;try{const r=await db.rpc("bz_presence_setup",{sid,latitude:Number(lat.value),longitude:Number(lng.value),radius_m:Number(radius.value),enable_sharing:enabled.checked});if(r.error||r.data!==true)throw Error();msg.textContent=enabled.checked?"Shop pin saved. Arrival sharing is enabled.":"Shop pin saved. Arrival sharing is off.";}catch{msg.textContent="Could not save the shop pin.";}finally{save.disabled=false;}};
}
window.BZPresence={customer,staff,settings,consent,enableLocation,stopLocation};
})();