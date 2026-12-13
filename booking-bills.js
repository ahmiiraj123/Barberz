(() => {
'use strict';
const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const money=new Intl.NumberFormat('en-GB',{style:'currency',currency:'GBP'});
const london=new Intl.DateTimeFormat('en-GB',{dateStyle:'medium',timeStyle:'short',timeZone:'Europe/London'});
const statusNames={completed:'Completed',cancelled:'Cancelled',noshow:'No-show',no_show:'No-show',waiting:'Waiting',called:'Called',serving:'Serving'};
const closed=b=>['completed','cancelled','no_show','noshow'].includes(b?.status);
const key=b=>String(b.ticket_number??b.number??'');
const payment=v=>v==='paid'?'Paid':v==='unpaid'?'Unpaid':'Not recorded';
function badge(v){return '<span class="bb-pay bb-pay-'+(v==='paid'||v==='unpaid'?v:'unknown')+'">'+payment(v)+'</span>';}
function select(b){
 const v=b.payment_status;
 return '<select class="bb-payment-select" aria-label="Payment status for B'+esc(key(b).padStart(3,'0'))+'" data-bb-payment="'+esc(key(b))+'">'+
 (v!=='paid'&&v!=='unpaid'?'<option value="" disabled selected>Not recorded</option>':'')+
 '<option value="unpaid" '+(v==='unpaid'?'selected':'')+'>Unpaid</option><option value="paid" '+(v==='paid'?'selected':'')+'>Paid</option></select>';
}
function button(b){return '<button type="button" class="bb-print" data-bb-print="'+esc(key(b))+'">Print Bill</button>';}
function print(b,shopName){
 const tab=window.open('','_blank','width=680,height=760');
 if(!tab)throw Error('Allow pop-ups to open the printable bill.');
 const ticket='B'+key(b).padStart(3,'0');
 const pence=b.total_price_pence??(Number.isFinite(b.totalPrice)?Math.round(b.totalPrice*100):null);
 const total=pence===null?'Not recorded':money.format(Number(pence)/100);
 const date=new Date(b.history_at||b.completed_at||b.completedAt||b.created_at||b.createdAt||'');
 const dateLabel=Number.isNaN(date.getTime())?'Not recorded':london.format(date);
 const row=(k,v)=>'<div><dt>'+esc(k)+'</dt><dd>'+esc(v)+'</dd></div>';
 const banner=b.status==='cancelled'||['noshow','no_show'].includes(b.status)?'<p class="fine">The booking was not completed. The booking total is not proof of a charge.</p>':'';
 tab.opener=null;
 tab.document.open();
 tab.document.write('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Bill '+esc(ticket)+'</title><style>body{font:16px/1.45 system-ui;color:#191d16;margin:28px auto;padding:0 18px;max-width:540px}header{border-bottom:2px solid #252c1e;padding-bottom:12px}h1{margin:0}p{margin:6px 0}dl{margin:12px 0 18px}dl div{display:grid;grid-template-columns:1fr 1.4fr;gap:12px;padding:8px 0;border-bottom:1px solid #e2e5dd}dd{margin:0;text-align:right;overflow-wrap:anywhere}dt{color:#525b4d}.total{font-size:1.25em;font-weight:750}.fine{font-size:13px;color:#525b4d}button{font:inherit;padding:8px 12px;border:1px solid #a5ad9b;background:white;border-radius:8px;cursor:pointer;margin-top:14px}@media print{button{display:none}body{margin:10mm auto;padding:0}}</style></head><body><header><h1>'+esc(shopName||'Barberz')+'</h1><p>Booking bill · '+esc(ticket)+'</p></header><dl>'+
 row('Date',dateLabel)+(b.customer_name||b.name?row('Customer',b.customer_name||b.name):'')+row('Barber',b.barber_name||b.barber||'Any barber')+row('Services',b.service_summary||b.serviceSummary||'Barber visit')+
 row('Booking status',statusNames[b.status]||'Not recorded')+row('Payment status',payment(b.payment_status))+'</dl><p class="total">Booking total: '+esc(total)+'</p>'+banner+(b.payment_status!=='paid'?'<p class="fine">This bill is not confirmation of payment.</p>':'')+'<button type="button" onclick="window.print()">Print Bill</button></body></html>');
 tab.document.close();
 tab.focus();
 setTimeout(()=>{if(!tab.closed)tab.print();},150);
}
function bind(container,options){
 if(!container)return;
 const report=e=>options.notice?.(e);
 container.addEventListener('click',e=>{
  const control=e.target.closest('[data-bb-print]');
  if(!control)return;
  const record=options.get(control.dataset.bbPrint);
  if(record){try{print(record,options.shop?.());}catch(err){report(err.message);}}
 });
 if(!options.save)return;
 container.addEventListener('change',async e=>{
  const control=e.target.closest('[data-bb-payment]');
  if(!control)return;
  const record=options.get(control.dataset.bbPayment);
  if(!record||!closed(record))return;
  const previous=record.payment_status||null,next=control.value;
  if(next===previous)return;
  control.disabled=true;
  try{const status=await options.save(record,next,previous);record.payment_status=status;report('Payment status saved: '+payment(status)+'.');options.changed?.();}
  catch(err){control.value=previous||'';report(err.message||'Could not save payment status.');}
  finally{control.disabled=false;}
 });
}
async function record(db,shop,b,next,previous){
 const {data,error}=await db.rpc('record_barberz_booking_payment',{target_shop:shop,target_ticket:Number(key(b)),expected_status:previous,new_status:next});
 if(error)throw error;
 if(data!==next)throw Error('The payment update could not be confirmed.');
 return data;
}
window.BarberzBills=Object.freeze({closed,key,payment,badge,select,button,print,bind,record});
})();
