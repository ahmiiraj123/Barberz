/* Shared by Admin and Chair Control. Nothing changes until payment choice is saved. */
export function completeWithPayment({db,shop,booking,ticket,totalPence}){
 if(!shop||!booking||document.getElementById('completePaymentDialog'))return Promise.resolve(null);
 return new Promise(resolve=>{
  const dialog=document.createElement('dialog'),heading=document.createElement('h2'),detail=document.createElement('p'),actions=document.createElement('div'),status=document.createElement('p');
  dialog.id='completePaymentDialog';dialog.setAttribute('aria-labelledby','completePaymentHeading');
  dialog.style.cssText='width:min(92vw,460px);box-sizing:border-box;padding:22px;border:1px solid #cfdbcd;border-radius:16px;background:white;color:#1e2d21;box-shadow:0 14px 72px #13271970';
  heading.id='completePaymentHeading';heading.style.cssText='margin:0 0 8px;font-size:22px';heading.textContent='Complete '+ticket;
  const amount=Number.isFinite(totalPence)?' Booking total: '+new Intl.NumberFormat('en-GB',{style:'currency',currency:'GBP'}).format(totalPence/100)+'.':'';
  detail.textContent='Was this booking paid? This only records the payment status; it does not charge the customer.'+amount;
  actions.style.cssText='display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-top:18px';
  const paid=choice('Paid','paid'),unpaid=choice('Unpaid','unpaid'),cancel=choice('Cancel','');
  paid.style.cssText+=';background:#334b2f;color:white';
  cancel.style.cssText+=';grid-column:1/-1';actions.append(paid,unpaid,cancel);
  status.setAttribute('role','status');status.setAttribute('aria-live','polite');status.style.cssText='margin:10px 0 0;min-height:1.2em';
  dialog.append(heading,detail,actions,status);document.body.append(dialog);
  let busy=false,result=null;
  function choice(label,value){
   const button=document.createElement('button');
   button.type='button';button.textContent=label;button.dataset.completionChoice=value;
   button.style.cssText='border:1px solid #b7c6b4;border-radius:9px;min-height:44px;padding:7px 10px;background:#f6f8f5;color:#1e2d21;font:inherit;font-weight:700;cursor:pointer';
   return button;
  }
  async function submit(payment){
   if(busy)return;
   busy=true;dialog.setAttribute('aria-busy','true');for(const b of [paid,unpaid,cancel])b.disabled=true;
   status.textContent='Saving completion…';
   try{
    const {data,error}=await db.rpc('complete_barberz_booking_with_payment',{target_shop:shop,target_booking:booking,chosen_payment:payment});
    if(error||data?.status!=='completed'||data.payment_status!==payment)throw error||new Error('Completion could not be confirmed.');
    result=data;dialog.close();
   }catch(e){
    const stale=e?.code==='40001';
    status.textContent=stale?'This ticket changed. Close this prompt and refresh the queue.':'Could not confirm completion. Check the queue or try again.';
    if(stale){busy=false;dialog.setAttribute('aria-busy','false');cancel.disabled=false;cancel.focus();return;}
    for(const b of [paid,unpaid,cancel])b.disabled=false;
   }
   finally{busy=false;dialog.setAttribute('aria-busy','false');}
  }
  paid.onclick=()=>void submit('paid');
  unpaid.onclick=()=>void submit('unpaid');
  cancel.onclick=()=>{if(!busy)dialog.close();};
  dialog.addEventListener('cancel',e=>{if(busy)e.preventDefault();});
  dialog.addEventListener('close',()=>{dialog.remove();resolve(result);},{once:true});
  try{dialog.showModal();cancel.focus();}catch{dialog.remove();resolve(null);}
 });
}
