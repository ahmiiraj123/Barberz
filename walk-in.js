(()=>{
"use strict";
const $=id=>document.getElementById(id);
const root="https://rbaavcndlqzlykjpvgut.supabase.co", anon="sb_publishable_SeUI225CxxQmNl_rxq0U6g_zv2kg3df";
if(!window.supabase){$("badge").textContent="Connection unavailable";$("description").textContent="Reload this page or ask a member of staff to check you in.";return}
const db=window.supabase.createClient(root,anon);
const sessionKey="bz-walkin-key-v1", doneKey="bz-walkin-submitted-v1", intentKey="bz-walkin-link-v1";
const valid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const active=["waiting","called","serving"];
let key=null,record=null,viewer=null,otherBooking=null,mode="login",ready=false,failure=false,busy=false,linkBusy=false,revision=0,offered="";
function get(k){try{return localStorage.getItem(k)}catch{return null}}
function set(k,v){try{if(v===null)localStorage.removeItem(k);else localStorage.setItem(k,v)}catch{}}
function useKey(){
 const saved=get(sessionKey);
 if(valid.test(saved||""))key=saved;
 else if(!key){key=crypto.randomUUID();set(sessionKey,key)}
 return key;
}
function close(id){if($(id).open)$(id).close()}
function ticket(n){return "B"+String(Number(n)).padStart(3,"0")}
function prepared(){return "W-"+useKey().slice(0,4).toUpperCase()}
function reveal(id,on){$(id).hidden=!on}
function paint(){
 const expected=get(doneKey)===key;
 $("badge").classList.toggle("done",Boolean(record&&active.includes(record.status)));
 reveal("details",ready&&!failure&&!record&&!otherBooking&&!expected);
 reveal("retry",failure);
 reveal("activeLink",Boolean(otherBooking||record));
 reveal("newVisit",Boolean(record&&!active.includes(record.status)));
 const reward=Boolean(record&&!["cancelled","no_show"].includes(record.status));
 reveal("loyalty",reward);reveal("accountActions",reward&&!record?.linked);
 if(ready&&!failure){
  $("ticketLabel").textContent=record||otherBooking?"Your booking number":"Check-in reference";
  $("number").textContent=record?ticket(record.ticket_number):otherBooking?ticket(otherBooking.ticket_number):expected?"—":prepared();
 }else if(!record){$("badge").textContent=failure?"Could not check your ticket":"Checking your ticket…";}
 if(otherBooking){
  $("badge").textContent="Already booked";
  $("description").textContent="You already have a booking. Use your existing ticket rather than joining the queue again.";
 }else if(record){
  const labels={waiting:"In the queue",called:"Your turn",serving:"In service",completed:"Visit complete",cancelled:"Cancelled",no_show:"Missed booking"};
  $("badge").textContent=labels[record.status]||"Checked in";
  $("description").textContent=record.status==="called"&&record.chair_number?"Please come to Chair "+record.chair_number+".":active.includes(record.status)?"Keep this number handy. A barber will confirm your service.":"This ticket is no longer in the queue.";
 }else if(ready&&!failure){
  $("badge").textContent=expected?"Sign in to reopen":"Not in queue yet";
  $("description").textContent=expected?"A check-in was already submitted here. Sign in to the account you used, or open Barberz to find your ticket.":"Add your name and phone to join. Your final booking number is issued after check-in.";
  if(expected){reveal("loyalty",true);reveal("accountActions",true);reveal("activeLink",true);}
 }
 if(reward||expected){
  $("loyaltyTitle").textContent=record?.linked?"Booking linked to your account":"Earn a point for this visit";
  $("rewardCopy").textContent=record?.linked?"Your loyalty point is awarded once the visit is complete.":"Sign in or create an account to link your ticket. A completed visit earns one point.";
  $("signIn").textContent=viewer?"Link my booking":"Sign in";
  $("makeAccount").hidden=Boolean(viewer);
 }
}
function openDetails(){if(ready&&!failure&&!record&&!otherBooking&&get(doneKey)!==key&&!$("detailsDialog").open)$("detailsDialog").showModal()}
function refreshHomePointers(mark){
 if(!record)return;
 if(record.linked){if(active.includes(record.status))set("bz-owned-active-reminder-v1",record.appointment_id);}
 else if(mark&&active.includes(record.status))window.BZActiveGuest?.remember({appointment_id:record.appointment_id,assigned_ticket:record.ticket_number,push_proof:key});
}
function notify(fresh){
 if(!record||!active.includes(record.status)){reveal("bzPushControls",false);close("bzPushDialog");return}
 if(record.linked&&!viewer)return;
 const data={appointment_id:record.appointment_id,assigned_ticket:record.ticket_number,push_proof:record.linked?null:key};
 if(fresh){
  offered=record.appointment_id+":"+record.linked;
  window.BZBookingPush?.offer(db,data,record.linked?viewer.id:null);
 }else if(offered!==record.appointment_id+":"+record.linked){
  offered=record.appointment_id+":"+record.linked;
  window.BZBookingPush?.restore(db,[{id:record.appointment_id,ticket_number:record.ticket_number,status:record.status}],viewer?.id||null);
 }
}
async function findOther(){
 const guest=await window.BZActiveGuest?.refresh(db);
 if(guest)return guest;
 if(viewer){
  const r=await db.from("appointments").select("id,ticket_number,status").eq("customer_user_id",viewer.id).in("status",active).order("created_at",{ascending:false}).limit(1);
  if(r.error)throw r.error;return r.data?.[0]||null;
 }
 return null;
}
async function load(initial=false){
 const run=++revision, requestKey=useKey();
 try{
  const s=await db.auth.getSession();if(s.error)throw s.error;
  if(run!==revision)return;
  viewer=s.data.session?.user||null;
  const r=await db.rpc("bz_walkin_status",{p_checkin_key:requestKey});
  if(r.error)throw r.error;if(run!==revision)return;
  record=r.data||null;
  otherBooking=record||get(doneKey)===key?null:await findOther();
  if(run!==revision)return;
  ready=true;failure=false;
  if(record){set(doneKey,key);refreshHomePointers(!record.linked);notify(false);}
  else{offered="";notify(false);}
  paint();
  if(record&&viewer&&!record.linked&&get(intentKey)===key)await linkBooking();
  else if(initial)openDetails();
 }catch(e){
  if(run!==revision)return;
  failure=true;ready=true;
  if(!record)$("description").textContent="Could not check your ticket. Try again before creating another.";
  paint();
 }
}
async function create(form){
 if(busy)return;
 busy=true;$("joinQueue").disabled=true;$("formError").textContent="";
 try{
  const n=$("name").value.trim(),p=$("phone").value.trim();
  if(!n||p.replace(/\D/g,"").length<7){$("formError").textContent="Enter your name and a valid mobile number.";return;}
  const action=async()=>{
   if(record||otherBooking)return;
   const current=useKey();
   const r=await db.rpc("bz_create_walkin_checkin",{p_checkin_key:current,p_name:n,p_phone:p});
   if(r.error){
    if(r.error.code==="PBA01"){$("formError").textContent="You already have an active booking. Open Barberz to find it.";reveal("activeLink",true);return}
    if(r.error.code==="42501"){$("formError").textContent="This ticket already exists. Sign in with the account used.";reveal("activeLink",true);return}
    $("formError").textContent=r.error.message||"Could not join the queue. Try again.";return;
   }
   if(!r.data?.appointment_id)throw Error("No ticket returned");
   revision++;record=r.data;set(doneKey,current);otherBooking=null;failure=false;
   refreshHomePointers(true);form.reset();close("detailsDialog");paint();notify(true);
  };
  if(navigator.locks?.request)await navigator.locks.request("barberz-create-customer-booking",action);else await action();
 }catch{$("formError").textContent="Could not confirm the check-in. Retry here to avoid creating a second ticket.";}
 finally{busy=false;$("joinQueue").disabled=false;}
}
async function linkBooking(){
 if(linkBusy||!viewer)return;
 if(record?.linked){set(intentKey,null);return;}
 linkBusy=true;$("linkMessage").textContent="Linking your booking…";
 try{
  const r=await db.rpc("bz_link_walkin_checkin",{p_checkin_key:useKey()});
  if(r.error||!r.data?.linked)throw r.error||Error("Booking could not be linked.");
  revision++;record=r.data;set(doneKey,key);set(intentKey,null);refreshHomePointers(false);
  close("accountDialog");paint();$("linkMessage").textContent="Booking linked.";notify(true);
 }catch(e){set(intentKey,null);$("linkMessage").textContent=e.message||"Booking could not be linked. Try again.";if($("accountDialog").open)$("accountMessage").textContent=$("linkMessage").textContent;}
 finally{linkBusy=false}
}
function showAccount(next){
 if(viewer){set(intentKey,key);void linkBooking();return}
 mode=next;$("accountMessage").textContent="";
 $("accountTitle").textContent=mode==="signup"?"Create a Barberz account":"Sign in to link your ticket";
 $("accountSubmit").textContent=mode==="signup"?"Create account":"Sign in and link";
 $("password").autocomplete=mode==="signup"?"new-password":"current-password";
 if(!$("accountDialog").open)$("accountDialog").showModal();
}
$("details").onclick=openDetails;
$("retry").onclick=()=>void load(true);
$("closeDetails").onclick=()=>close("detailsDialog");
$("checkIn").onsubmit=e=>{e.preventDefault();void create(e.currentTarget)};
$("newVisit").onclick=()=>{if(!record||active.includes(record.status))return;key=crypto.randomUUID();set(sessionKey,key);set(doneKey,null);set(intentKey,null);record=null;otherBooking=null;offered="";void load(true);};
$("signIn").onclick=()=>showAccount("login");
$("makeAccount").onclick=()=>showAccount("signup");
$("closeAccount").onclick=()=>close("accountDialog");
$("accountForm").onsubmit=async e=>{
 e.preventDefault();if($("accountSubmit").disabled)return;
 $("accountSubmit").disabled=true;$("accountMessage").textContent="";set(intentKey,useKey());
 try{
  const email=$("email").value.trim(),password=$("password").value;
  const r=mode==="signup"?await db.auth.signUp({email,password,options:{emailRedirectTo:new URL("walk-in.html",location.href).href}}):await db.auth.signInWithPassword({email,password});
  if(r.error)throw r.error;
  $("password").value="";
  if(!r.data.session){$("accountMessage").textContent="Check your email, then open the confirmation link on this device.";return}
  viewer=r.data.session.user;await linkBooking();
 }catch(e){set(intentKey,null);$("accountMessage").textContent=e.message||"Could not sign in.";}
 finally{$("accountSubmit").disabled=false}
};
db.auth.onAuthStateChange((type)=>{if(type==="SIGNED_IN"&&!$("accountSubmit").disabled)setTimeout(()=>void load(false),0)});
window.addEventListener("storage",e=>{if(e.key===sessionKey||e.key===doneKey)setTimeout(()=>void load(false),0)});
window.addEventListener("pageshow",e=>{if(e.persisted)void load(false)});
document.addEventListener("visibilitychange",()=>{if(!document.hidden&&record)void load(false)});
setInterval(()=>{if(record&&active.includes(record.status)&&!document.hidden&&!busy&&!linkBusy)void load(false)},12000);
if(navigator.standalone===true||matchMedia("(display-mode: standalone)").matches)$("screenTag").textContent="Barberz app";
void load(true);
})();
