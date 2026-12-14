(()=>{
"use strict";
const button=document.querySelector("[data-bz-update]"), status=document.querySelector("[data-bz-update-status]");
if(!button||typeof fetch!=="function")return;
const base=new URL(".",document.currentScript.src);
const watch=["index.html","profile.html","walk-in.html","booking-push-sw.js","booking-bills.css?v=20261214-bill-preview","booking-bills.js?v=20261214-bill-preview","barberz-branding.css?v=20261214","barberz-branding.js?v=20261214-icon","page-loading.css?v=1","page-loading.js?v=1","barberz.webmanifest","booking-push.js?v=compact-alerts","active-customer-booking.js?v=verified-edit-1","customer-refresh.css?v=1","customer-header.css?v=2","customer-storefront.css?v=3","customer-studio.css?v=1","customer-app.js?v=qr-active-visit-1","booking-push.js?v=install-from-enable","active-customer-booking.js?v=1","profile-refresh.css?v=1","customer-app.js?v=profile-refresh-1","walk-in.css?v=1","walk-in.js?v=3","app-update.js?v=manual-refresh-2","app-update.css?v=manual-refresh-2"];
const storeKey="bz-deployed-validators-v1";
const interval=180000,focusGap=60000;
let lastCheck=0,running=false,wanted=false,applying=false,changed=new Set();
function read(){try{const s=JSON.parse(sessionStorage.getItem(storeKey));return s&&typeof s==="object"?s:{}}catch{return {}}}
let baseline=read();
function store(){try{sessionStorage.setItem(storeKey,JSON.stringify(baseline))}catch{}}
async function timed(url,options,ms){
 const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),ms);
 try{return await fetch(url,{...options,signal:controller.signal})}finally{clearTimeout(timer)}
}
function headersKey(r){return r.headers.get("etag")||r.headers.get("last-modified")||""}
async function batches(files,fn){const work=[...files];await Promise.all(Array.from({length:Math.min(5,work.length)},async()=>{while(work.length)await fn(work.shift())}));}
async function check(){
 if(running||applying||wanted||document.hidden||navigator.onLine===false)return;
 running=true;lastCheck=Date.now();
 const probe=String(Math.floor(lastCheck/30000));
 try{
  await batches(watch,async file=>{
   try{
    const u=new URL(file,base);u.searchParams.set("_bz_probe",probe);
    const r=await timed(u,{method:"HEAD",cache:"no-store"},6500);
    const value=headersKey(r);
    if(!r.ok||!value)return;
    if(!baseline[file])baseline[file]=value;
    else if(baseline[file]!==value)changed.add(file);
   }catch{}
  });
  store();
  if(changed.size&&!wanted){wanted=true;button.setAttribute("data-update-available","");status.textContent="A Barberz app update is available.";}
 }finally{running=false}
}
const customerPages=["index.html","profile.html","walk-in.html"];
async function primeCustomerRelease(){
 const assets=new Set();
 await batches(customerPages,async file=>{
  const page=new URL(file,base);
  const r=await timed(page,{cache:"reload"},7500);
  if(!r.ok||r.redirected||!r.headers.get("content-type")?.includes("text/html"))throw Error("Page update failed");
  const inert=document.createElement("template");inert.innerHTML=await r.text();
  for(const el of inert.content.querySelectorAll('script[src],link[rel="stylesheet"][href],link[rel="manifest"][href]')){
   const u=new URL(el.getAttribute("src")||el.getAttribute("href"),page);
   if(u.origin===base.origin&&u.pathname.startsWith(base.pathname)&&/\.(?:js|css|webmanifest)$/i.test(u.pathname)){
    u.hash="";assets.add(u.href);
   }
  }
 });
 await batches([...assets],async url=>{
  const r=await timed(url,{cache:"reload"},7500);
  if(!r.ok)throw Error("App file update failed");
  await r.arrayBuffer();
 });
}
button.addEventListener("click",async()=>{
 if(applying)return;
 if(navigator.onLine===false){button.textContent="Retry update";status.textContent="Connect to the internet to update Barberz.";return}
 applying=true;button.disabled=true;button.textContent="Updating…";status.textContent="Loading the latest Barberz update.";
 try{
  await primeCustomerRelease();
  try{sessionStorage.removeItem(storeKey)}catch{}
  const url=new URL(location.href);
  url.searchParams.set("_bz_update",Date.now().toString(36));
  location.replace(url.href);
 }catch{
  applying=false;button.disabled=false;button.textContent="Retry update";
  status.textContent="Could not load the update. Try again.";
 }
});
function recheck(){if(Date.now()-lastCheck>focusGap)void check();}
document.addEventListener("visibilitychange",recheck);
window.addEventListener("focus",recheck);
window.addEventListener("online",()=>void check());
window.addEventListener("pageshow",e=>{if(e.persisted)recheck()});
setInterval(check,interval);
void check();
})();
