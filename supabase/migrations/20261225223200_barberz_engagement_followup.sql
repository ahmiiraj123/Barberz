begin;
create or replace function public.bz_account_otp_begin(p_phone text,p_purpose text,p_user uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Europe/London')::date; n int; c uuid;
begin
 if p_phone !~ '^447[0-9]{9}$' or p_phone ~ '^447700900[0-9]{3}$' or p_purpose not in ('link','login') or (p_purpose='link' and (p_user is null or bz_growth_private.staff(p_user))) or (p_purpose='login' and p_user is not null) then return null;end if;
 if p_purpose='login' and not exists(select 1 from bz_growth_private.verified_phones v join auth.users a on a.id=v.user_id where v.phone=p_phone and a.email_confirmed_at is not null and not bz_growth_private.staff(v.user_id)) then return null;end if;
 insert into bz_growth_private.otp_daily(phone,day) values(p_phone,d) on conflict do nothing;
 update bz_growth_private.otp_daily set sends=sends+1 where phone=p_phone and day=d and sends<2 returning sends into n;
 if not found then return null;end if;
 -- Invalidate old account-purpose challenges; an OTP belongs to one pending operation.
 update bz_growth_private.otp_challenges set used_at=now() where phone=p_phone and used_at is null;
 insert into bz_growth_private.otp_challenges(phone,purpose,user_id) values(p_phone,p_purpose,p_user) returning id into c;return c;
end $$;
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
 msg:=regexp_replace(msg,'^(please[[:space:]]+)?(cancel|reschedule)[[:space:]]+(my[[:space:]]+)?(booking[[:space:]]+)?','\2 ','i');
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

-- Give active legacy queue tickets a fresh grace window, not an immediate retroactive expiry.
update public.appointments a set expires_at=now()+make_interval(mins=>coalesce((select case when a.status='called' then called_minutes else wait_minutes end from bz_growth_private.expiry_settings where shop_id=a.shop_id),case when a.status='called' then 20 else 180 end)) where a.status in ('waiting','called') and a.expires_at is null;
create or replace function public.bz_walkin_with_coupon(p_checkin uuid,p_name text,p_phone text,p_services uuid[],p_chair uuid,p_staff uuid,p_wait boolean,p_coupon text default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare r jsonb;j jsonb; b uuid;sid uuid;
begin
 if auth.uid() is not null and bz_growth_private.staff(auth.uid()) then raise exception 'Use the staff booking panel';end if;
 perform pg_advisory_xact_lock(hashtextextended('bz walkin:'||p_checkin::text,0));
 r:=public.bz_walkin_status(p_checkin);
 if r is not null and r->>'appointment_id' is not null and exists(select 1 from public.appointments a where a.id=(r->>'appointment_id')::uuid and cardinality(a.service_ids)>0) then return r;end if;
 select id into sid from public.shops where slug='barberz';
 if nullif(trim(coalesce(p_coupon,'')),'') is not null then j:=bz_growth_private.coupon_value(sid,p_coupon,p_services,auth.uid(),true);end if;
 r:=public.bz_walkin_with_break_choice(p_checkin,p_name,p_phone,p_services,p_chair,p_staff,p_wait);b:=(r->>'appointment_id')::uuid;
 if j is not null then
 insert into bz_growth_private.coupon_uses(booking_id,coupon_id,user_id) values(b,(j->>'id')::uuid,auth.uid());
 update public.appointments set coupon_code=j->>'code',coupon_discount_pence=(j->>'discount')::int,total_price_pence=(j->>'total')::int where id=b;
 end if;
 return public.bz_walkin_status(p_checkin);
end $$;
revoke all on function public.bz_walkin_with_coupon(uuid,text,text,uuid[],uuid,uuid,boolean,text) from public;grant execute on function public.bz_walkin_with_coupon(uuid,text,text,uuid[],uuid,uuid,boolean,text) to anon,authenticated;
commit;
