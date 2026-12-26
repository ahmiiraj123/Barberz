begin;
-- Campaigns have an authoritative opt-in audience and delivery outbox.
create or replace function public.bz_admin_campaigns(p_shop uuid,p_action text default 'list',p_data jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare cid uuid; em int;wa int;subject text;body text; se boolean;sw boolean;
begin
 if not bz_growth_private.manager(p_shop) then raise exception 'Not authorized' using errcode='42501';end if;
 select count(*) filter(where m.email_opt and a.email_confirmed_at is not null and m.email_address=a.email),count(*) filter(where m.whatsapp_opt and m.phone=v.phone) into em,wa from bz_growth_private.marketing m join auth.users a on a.id=m.user_id left join bz_growth_private.verified_phones v on v.user_id=m.user_id where not bz_growth_private.staff(m.user_id);
 if p_action='send' then
  subject:=trim(coalesce(p_data->>'subject',''));body:=trim(coalesce(p_data->>'body',''));se:=coalesce((p_data->>'email')::boolean,false);sw:=coalesce((p_data->>'whatsapp')::boolean,false);
  if length(subject) not between 3 and 100 or length(body) not between 3 and 700 or not(se or sw) then raise exception 'Enter an offer title, message and at least one channel';end if;
  -- A retry with the same client request ID cannot create a second campaign.
  cid:=(p_data->>'request_id')::uuid;
  if cid is null then raise exception 'Request ID required';end if;
  insert into bz_growth_private.campaigns(id,shop_id,created_by,subject,body,send_email,send_whatsapp) values(cid,p_shop,auth.uid(),subject,body,se,sw) on conflict(id) do nothing;
  if found then
    insert into bz_growth_private.campaign_jobs(campaign_id,user_id,channel)
    select cid,m.user_id,'email' from bz_growth_private.marketing m join auth.users a on a.id=m.user_id where se and m.email_opt and a.email_confirmed_at is not null and m.email_address=a.email and not bz_growth_private.staff(m.user_id)
    union all select cid,m.user_id,'whatsapp' from bz_growth_private.marketing m join bz_growth_private.verified_phones v on v.user_id=m.user_id where sw and m.whatsapp_opt and m.phone=v.phone and not bz_growth_private.staff(m.user_id);
  end if;
 elsif p_action<>'list' then raise exception 'Invalid action';end if;
 return jsonb_build_object('email_audience',em,'whatsapp_audience',wa,'campaigns',coalesce((select jsonb_agg(r order by r.created_at desc) from (select c.id,c.subject,c.created_at,(select count(*) from bz_growth_private.campaign_jobs j where j.campaign_id=c.id) recipients,(select count(*) from bz_growth_private.campaign_jobs j where j.campaign_id=c.id and j.status='sent') sent,(select count(*) from bz_growth_private.campaign_jobs j where j.campaign_id=c.id and j.status in ('queued','sending')) pending,(select count(*) from bz_growth_private.campaign_jobs j where j.campaign_id=c.id and j.status in ('failed','skipped','blocked')) not_sent from bz_growth_private.campaigns c where c.shop_id=p_shop order by c.created_at desc limit 30) r),'[]'::jsonb));
end $$;
revoke all on function public.bz_admin_campaigns(uuid,text,jsonb) from public,anon;grant execute on function public.bz_admin_campaigns(uuid,text,jsonb) to authenticated;
alter table bz_growth_private.campaign_jobs add column if not exists unsubscribe_token uuid not null default gen_random_uuid();
create unique index if not exists bz_unsub_token on bz_growth_private.campaign_jobs(unsubscribe_token);
create or replace function public.bz_campaign_unsubscribe(p_token uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare j bz_growth_private.campaign_jobs;
begin
 select * into j from bz_growth_private.campaign_jobs where unsubscribe_token=p_token and channel='email';
 if not found then return false;end if;
 update bz_growth_private.marketing set email_opt=false,updated_at=now() where user_id=j.user_id;return true;
end $$;
revoke all on function public.bz_campaign_unsubscribe(uuid) from public,anon,authenticated;grant execute on function public.bz_campaign_unsubscribe(uuid) to service_role;
create or replace function public.bz_campaign_claim(p_email_ready boolean,p_whatsapp_ready boolean,p_limit integer default 5) returns jsonb language plpgsql security definer set search_path='' as $$
declare j record; payload jsonb:='[]'::jsonb; address text; allowed boolean;
begin
 -- Never retry a send with an unknown outcome automatically (prevents duplicates).
 update bz_growth_private.campaign_jobs set status='failed',result='delivery unknown',finished_at=now() where status='sending' and attempted_at<now()-interval '5 minutes';
 for j in select q.* from bz_growth_private.campaign_jobs q where q.status='queued' order by q.id for update skip locked limit least(greatest(p_limit,1),8) loop
  address:=null;allowed:=false;
  if j.channel='email' then
   select a.email into address from auth.users a join bz_growth_private.marketing m on m.user_id=a.id where a.id=j.user_id and a.email_confirmed_at is not null and m.email_opt and m.email_address=a.email and not bz_growth_private.staff(a.id);
   allowed:=p_email_ready;
  else
   select v.phone into address from bz_growth_private.verified_phones v join bz_growth_private.marketing m on m.user_id=v.user_id where v.user_id=j.user_id and m.whatsapp_opt and m.phone=v.phone and not bz_growth_private.staff(v.user_id);
   allowed:=p_whatsapp_ready;
  end if;
  if address is null or not coalesce(allowed,false) then
   update bz_growth_private.campaign_jobs set status=case when address is null then 'skipped' else 'blocked' end,result=case when address is null then 'no current consent' else 'delivery provider unavailable' end,finished_at=now() where id=j.id;
  else
   update bz_growth_private.campaign_jobs set status='sending',attempted_at=now() where id=j.id;
   payload:=payload||jsonb_build_array((select jsonb_build_object('id',j.id,'channel',j.channel,'address',address,'subject',c.subject,'body',c.body,'unsubscribe',j.unsubscribe_token) from bz_growth_private.campaigns c where c.id=j.campaign_id));
  end if;
 end loop;
 return payload;
end $$;
create or replace function public.bz_campaign_finish(p_id uuid,p_sent boolean,p_result text) returns boolean language plpgsql security definer set search_path='' as $$
begin
 update bz_growth_private.campaign_jobs set status=case when p_sent then 'sent' else 'failed' end,result=left(p_result,80),finished_at=now() where id=p_id and status='sending';return found;
end $$;
revoke all on function public.bz_campaign_claim(boolean,boolean,integer),public.bz_campaign_finish(uuid,boolean,text) from public,anon,authenticated;grant execute on function public.bz_campaign_claim(boolean,boolean,integer),public.bz_campaign_finish(uuid,boolean,text) to service_role;
-- Inbound: accept only explicit, confirmed intents. No arbitrary LLM decisions or unverified numbers.
create or replace function public.bz_inbound_reply(p_event text,p_phone text,p_text text) returns text language plpgsql security definer set search_path='' as $$
declare msg text:=trim(coalesce(p_text,''));m text[];a public.appointments;r bz_growth_private.reply_requests;code text;target_ticket int;
begin
 if p_event is null or length(p_event)>128 or p_phone !~ '^447[0-9]{9}$' or length(msg)>300 then return null;end if;
 insert into bz_growth_private.inbound_events(event_id) values(p_event) on conflict do nothing;if not found then return null;end if;
 if upper(msg) in ('STOP','UNSUBSCRIBE','STOP OFFERS') then
 update bz_growth_private.marketing set whatsapp_opt=false,updated_at=now() where phone=p_phone;return 'Barberz: WhatsApp offers stopped. Booking updates are separate.';
 end if;
 m:=regexp_match(msg,'^CONFIRM[[:space:]]+([A-Fa-f0-9]{8})$','i');
 if m is not null then
  select * into r from bz_growth_private.reply_requests where phone=p_phone and confirmation=upper(m[1]) and status='pending' and expires_at>now() for update;
  if not found then return 'Barberz: Confirmation expired or already used. Send a new request.';end if;
  select * into a from public.appointments where id=r.booking_id and status in ('waiting','called') and phone_verified and bz_growth_private.phone(customer_phone)=p_phone for update;
  if not found then update bz_growth_private.reply_requests set status='declined' where id=r.id;return 'Barberz: This booking can no longer be changed.';end if;
  if r.kind='cancel' then
    update public.appointments set status='cancelled',completed_at=now() where id=a.id;
    update bz_growth_private.reply_requests set status='done' where id=r.id;
    return 'Barberz: Booking B'||lpad(a.ticket_number::text,3,'0')||' cancelled.';
  else
    update bz_growth_private.reply_requests set status='confirmed' where id=r.id;
    return 'Barberz: Reschedule request received. Staff must confirm the new visit; your existing booking remains active until then.';
  end if;
 end if;
 m:=regexp_match(msg,'^(CANCEL|RESCHEDULE)[[:space:]]+B?([0-9]{1,8})(?:[[:space:]]+(.{1,120}))?$','i');
 if m is null then
  -- No reply to unrelated messages, and never expose bookings to unknown senders.
  if exists(select 1 from public.appointments b where b.status in ('waiting','called') and b.phone_verified and bz_growth_private.phone(b.customer_phone)=p_phone) then return 'Barberz: To manage a visit, reply CANCEL B123 or RESCHEDULE B123 followed by your preferred time, using your own booking number. Reply STOP to stop offers.';end if;
  return null;
 end if;
 target_ticket:=m[2]::int;
 select b.* into a from public.appointments b join public.shops s on s.id=b.shop_id where s.slug='barberz' and b.ticket_number=target_ticket and b.status in ('waiting','called') and b.phone_verified and bz_growth_private.phone(b.customer_phone)=p_phone;
 if not found then return 'Barberz: No changeable booking matches this number and verified phone.';end if;
 if upper(m[1])='RESCHEDULE' and nullif(trim(coalesce(m[3],'')),'') is null then return 'Barberz: Please send RESCHEDULE B'||lpad(target_ticket::text,3,'0')||' followed by your preferred visit time.';end if;
 update bz_growth_private.reply_requests set status='declined' where phone=p_phone and booking_id=a.id and status='pending';
 code:=upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
 insert into bz_growth_private.reply_requests(booking_id,phone,kind,requested_time,confirmation) values(a.id,p_phone,lower(m[1]),case when upper(m[1])='RESCHEDULE' then m[3] else null end,code);
 return 'Barberz: Confirm '||lower(m[1])||' for B'||lpad(target_ticket::text,3,'0')||' by replying CONFIRM '||code||' within 15 minutes. No change until confirmed.';
end $$;
revoke all on function public.bz_inbound_reply(text,text,text) from public,anon,authenticated;grant execute on function public.bz_inbound_reply(text,text,text) to service_role;
create or replace function public.bz_admin_reschedules(p_shop uuid,p_request uuid default null,p_resolution text default null) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not bz_growth_private.manager(p_shop) then raise exception 'Not authorized' using errcode='42501';end if;
 if p_request is not null and p_resolution in ('done','declined') then
 update bz_growth_private.reply_requests r set status=p_resolution from public.appointments a where a.id=r.booking_id and a.shop_id=p_shop and r.id=p_request and r.status='confirmed' and r.kind='reschedule';
 end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'ticket',a.ticket_number,'customer',a.customer_name,'requested_time',r.requested_time,'created_at',r.created_at,'status',r.status) order by r.created_at desc) from bz_growth_private.reply_requests r join public.appointments a on a.id=r.booking_id where a.shop_id=p_shop and r.kind='reschedule' and r.status='confirmed'),'[]'::jsonb);
end $$;
revoke all on function public.bz_admin_reschedules(uuid,uuid,text) from public,anon;grant execute on function public.bz_admin_reschedules(uuid,uuid,text) to authenticated;
commit;
