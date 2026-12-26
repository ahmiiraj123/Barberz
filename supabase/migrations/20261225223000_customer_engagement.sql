-- Additive customer identity, expiry, coupons and consent-based campaign infrastructure.
begin;
create schema if not exists bz_growth_private;
revoke all on schema bz_growth_private from public,anon,authenticated;
create table if not exists bz_growth_private.verified_phones (
 user_id uuid primary key references auth.users(id) on delete cascade, phone text not null unique check(phone ~ '^447[0-9]{9}$'), verified_at timestamptz not null default now()
);
create table if not exists bz_growth_private.otp_daily (
 phone text not null, day date not null, sends int not null default 0, checks int not null default 0, primary key(phone,day)
);
create table if not exists bz_growth_private.otp_challenges (
 id uuid primary key default gen_random_uuid(), phone text not null, purpose text not null check(purpose in ('link','login')), user_id uuid, expires_at timestamptz not null default now()+interval '5 minutes', used_at timestamptz, created_at timestamptz not null default now()
);
create table if not exists bz_growth_private.marketing (
 user_id uuid primary key references auth.users(id) on delete cascade, email_opt boolean not null default false, whatsapp_opt boolean not null default false, email_address text, phone text, updated_at timestamptz not null default now()
);
alter table public.appointments add column if not exists expires_at timestamptz;
alter table public.appointments add column if not exists expired_at timestamptz;
alter table public.appointments add column if not exists coupon_code text;
alter table public.appointments add column if not exists coupon_discount_pence integer not null default 0 check(coupon_discount_pence>=0);
create table if not exists bz_growth_private.expiry_settings (
 shop_id uuid primary key references public.shops(id) on delete cascade, wait_minutes int not null default 180 check(wait_minutes between 30 and 1440), called_minutes int not null default 20 check(called_minutes between 5 and 120)
);
create table if not exists bz_growth_private.coupons (
 id uuid primary key default gen_random_uuid(),shop_id uuid not null references public.shops(id),code text not null check(code ~ '^[A-Z0-9_-]{3,24}$'),kind text not null check(kind in ('percent','fixed')),amount integer not null check(amount between 1 and 100000 and (kind='fixed' or amount<=100)),minimum_pence integer not null default 0 check(minimum_pence>=0),starts_at timestamptz not null default now(),ends_at timestamptz, max_uses integer check(max_uses>0),per_customer integer check(per_customer>0),enabled boolean not null default true,created_at timestamptz not null default now(),unique(shop_id,code),check(ends_at is null or ends_at>starts_at)
);
create table if not exists bz_growth_private.coupon_uses (
 booking_id uuid primary key references public.appointments(id),coupon_id uuid not null references bz_growth_private.coupons(id),user_id uuid references auth.users(id),created_at timestamptz not null default now()
);
create index if not exists bz_coupon_uses_coupon on bz_growth_private.coupon_uses(coupon_id,user_id);
create index if not exists bz_expiring_booking on public.appointments(expires_at) where status in ('waiting','called');
create table if not exists bz_growth_private.campaigns (
 id uuid primary key default gen_random_uuid(),shop_id uuid not null references public.shops(id),created_by uuid not null,subject text not null,body text not null,send_email boolean not null,send_whatsapp boolean not null,created_at timestamptz not null default now()
);
create table if not exists bz_growth_private.campaign_jobs (
 id uuid primary key default gen_random_uuid(),campaign_id uuid not null references bz_growth_private.campaigns(id),user_id uuid not null references auth.users(id) on delete cascade,channel text not null check(channel in ('email','whatsapp')),status text not null default 'queued' check(status in ('queued','sending','sent','failed','skipped','blocked')),attempted_at timestamptz,finished_at timestamptz,result text,unique(campaign_id,user_id,channel)
);
create table if not exists bz_growth_private.reply_requests (
 id uuid primary key default gen_random_uuid(),booking_id uuid not null references public.appointments(id),phone text not null,kind text not null check(kind in ('cancel','reschedule')),requested_time text,confirmation text not null,expires_at timestamptz not null default now()+interval '15 minutes',status text not null default 'pending' check(status in ('pending','confirmed','done','declined')),created_at timestamptz not null default now()
);
create table if not exists bz_growth_private.inbound_events (event_id text primary key,received_at timestamptz not null default now());
-- No browser access to internal identity, consent, jobs or coupon usage.
do $$ declare t text; begin for t in select tablename from pg_tables where schemaname='bz_growth_private' loop execute format('alter table bz_growth_private.%I enable row level security',t); end loop; end $$;
create or replace function bz_growth_private.phone(p text) returns text language sql immutable set search_path='' as $$
 select case when regexp_replace(coalesce(p,''),'[^0-9]','','g') ~ '^07[0-9]{9}$' then '44'||substr(regexp_replace(p,'[^0-9]','','g'),2)
 when regexp_replace(coalesce(p,''),'[^0-9]','','g') ~ '^00447[0-9]{9}$' then substr(regexp_replace(p,'[^0-9]','','g'),3)
 when regexp_replace(coalesce(p,''),'[^0-9]','','g') ~ '^447[0-9]{9}$' then regexp_replace(p,'[^0-9]','','g') else null end
$$;
create or replace function bz_growth_private.staff(p_user uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.shop_members m join public.shops s on s.id=m.shop_id where m.user_id=p_user and s.slug='barberz')
$$;
create or replace function bz_growth_private.manager(p_shop uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.shop_members m where m.shop_id=p_shop and m.user_id=auth.uid() and m.role in ('owner','admin'))
$$;
create or replace function public.bz_account_state() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid(); vp text; em boolean; wa boolean;
begin
 if u is null then return jsonb_build_object('staff',false,'verified_phone',null);end if;
 if bz_growth_private.staff(u) then return jsonb_build_object('staff',true,'verified_phone',null);end if;
 select phone into vp from bz_growth_private.verified_phones where user_id=u;
 select m.email_opt and m.email_address is not distinct from a.email,m.whatsapp_opt and m.phone is not distinct from vp into em,wa from bz_growth_private.marketing m join auth.users a on a.id=m.user_id where m.user_id=u;
 return jsonb_build_object('staff',false,'verified_phone',vp,'email_offers',coalesce(em,false),'whatsapp_offers',coalesce(wa,false));
end $$;
revoke all on function public.bz_account_state() from public,anon; grant execute on function public.bz_account_state() to authenticated;
-- No customer profile is created merely by a staff login. An explicit customer signup may provision one.
create or replace function public.create_customer_profile_for_auth_user() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.raw_user_meta_data->>'barberz_customer_signup'='yes' and not bz_growth_private.staff(new.id) then
  insert into public.customer_profiles(user_id,full_name,phone) values(new.id,coalesce(new.raw_user_meta_data->>'full_name',''),coalesce(new.raw_user_meta_data->>'phone','')) on conflict(user_id) do nothing;
 end if;return new;
end $$;
create or replace function public.ensure_customer_profile() returns public.customer_profiles language plpgsql security definer set search_path='' as $$
declare result public.customer_profiles;u uuid:=auth.uid();
begin
 if u is null or bz_growth_private.staff(u) then raise exception 'Customer sign-in required';end if;
 insert into public.customer_profiles(user_id,full_name,phone) values(u,coalesce(auth.jwt()->'user_metadata'->>'full_name',auth.jwt()->'user_metadata'->>'name',''),coalesce(auth.jwt()->'user_metadata'->>'phone','')) on conflict(user_id) do nothing;
 select * into result from public.customer_profiles where user_id=u;return result;
end $$;
create or replace function bz_growth_private.protect_customer() returns trigger language plpgsql security definer set search_path='' as $$
declare vp text;
begin
 if tg_op='INSERT' and bz_growth_private.staff(new.user_id) then raise exception 'Staff accounts cannot create customer profiles';end if;
 select phone into vp from bz_growth_private.verified_phones where user_id=new.user_id;
 if vp is not null then new.phone:='+'||vp;end if;return new;
end $$;
create trigger bz_growth_profile_guard before insert or update of phone on public.customer_profiles for each row execute function bz_growth_private.protect_customer();
-- Challenge operations are service-role only, atomic and shared across edge isolates.
create or replace function public.bz_account_otp_begin(p_phone text,p_purpose text,p_user uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Europe/London')::date; n int; c uuid;
begin
 if p_phone !~ '^447[0-9]{9}$' or p_phone ~ '^447700900[0-9]{3}$' or p_purpose not in ('link','login') or (p_purpose='link' and (p_user is null or bz_growth_private.staff(p_user))) or (p_purpose='login' and p_user is not null) then return null;end if;
 insert into bz_growth_private.otp_daily(phone,day) values(p_phone,d) on conflict do nothing;
 update bz_growth_private.otp_daily set sends=sends+1 where phone=p_phone and day=d and sends<2 returning sends into n;
 if not found then return null;end if;
 -- Invalidate old account-purpose challenges; an OTP belongs to one pending operation.
 update bz_growth_private.otp_challenges set used_at=now() where phone=p_phone and used_at is null;
 insert into bz_growth_private.otp_challenges(phone,purpose,user_id) values(p_phone,p_purpose,p_user) returning id into c;return c;
end $$;
create or replace function public.bz_account_otp_check(p_challenge uuid,p_phone text,p_purpose text,p_user uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Europe/London')::date;c bz_growth_private.otp_challenges;
begin
 select * into c from bz_growth_private.otp_challenges where id=p_challenge and phone=p_phone and purpose=p_purpose and user_id is not distinct from p_user and used_at is null and expires_at>now() for update;
 if not found then return false;end if;
 insert into bz_growth_private.otp_daily(phone,day) values(p_phone,d) on conflict do nothing;
 update bz_growth_private.otp_daily set checks=checks+1 where phone=p_phone and day=d and checks<2;return found;
end $$;
create or replace function public.bz_account_otp_finish(p_challenge uuid,p_phone text,p_purpose text,p_user uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid;c bz_growth_private.otp_challenges;
begin
 update bz_growth_private.otp_challenges set used_at=now() where id=p_challenge and phone=p_phone and purpose=p_purpose and user_id is not distinct from p_user and used_at is null and expires_at>now() returning * into c;
 if not found then return null;end if;
 if p_purpose='login' then
  select user_id into u from bz_growth_private.verified_phones where phone=p_phone;
  if u is null or bz_growth_private.staff(u) then return null;end if;return u;
 end if;
 if p_user is null or bz_growth_private.staff(p_user) then return null;end if;
 perform pg_advisory_xact_lock(hashtextextended('bz-phone:'||p_phone,0));
 if exists(select 1 from bz_growth_private.verified_phones where phone=p_phone and user_id<>p_user) then return null;end if;
 insert into bz_growth_private.verified_phones(user_id,phone) values(p_user,p_phone) on conflict(user_id) do update set phone=excluded.phone,verified_at=now();
 update public.customer_profiles set phone='+'||p_phone,updated_at=now() where user_id=p_user;
 update bz_growth_private.marketing set whatsapp_opt=false,updated_at=now() where user_id=p_user and phone is distinct from p_phone;
 return p_user;
end $$;
revoke all on function public.bz_account_otp_begin(text,text,uuid),public.bz_account_otp_check(uuid,text,text,uuid),public.bz_account_otp_finish(uuid,text,text,uuid) from public,anon,authenticated;
grant execute on function public.bz_account_otp_begin(text,text,uuid),public.bz_account_otp_check(uuid,text,text,uuid),public.bz_account_otp_finish(uuid,text,text,uuid) to service_role;
create or replace function public.bz_set_marketing(p_email boolean,p_whatsapp boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); vp text; em text;
begin
 if u is null or bz_growth_private.staff(u) then raise exception 'Customer sign-in required';end if;
 select email into em from auth.users where id=u and email_confirmed_at is not null;
 select phone into vp from bz_growth_private.verified_phones where user_id=u;
 if coalesce(p_email,false) and em is null then raise exception 'A confirmed email is required';end if;
 if coalesce(p_whatsapp,false) and vp is null then raise exception 'Verify your phone first';end if;
 insert into bz_growth_private.marketing(user_id,email_opt,whatsapp_opt,email_address,phone) values(u,coalesce(p_email,false),coalesce(p_whatsapp,false),em,vp) on conflict(user_id) do update set email_opt=excluded.email_opt,whatsapp_opt=excluded.whatsapp_opt,email_address=excluded.email_address,phone=excluded.phone,updated_at=now();
 return public.bz_account_state();
end $$;
revoke all on function public.bz_set_marketing(boolean,boolean) from public,anon; grant execute on function public.bz_set_marketing(boolean,boolean) to authenticated;
-- Booking phone status is always based on the linked identity, never a browser flag.
create or replace function bz_growth_private.booking_identity() returns trigger language plpgsql security definer set search_path='' as $$
declare v text;
begin
 if new.booked_by='customer' and new.customer_user_id is not null then
  if bz_growth_private.staff(new.customer_user_id) then raise exception 'Use the staff booking panel for staff accounts';end if;
  select phone into v from bz_growth_private.verified_phones where user_id=new.customer_user_id;
  if v is not null and v=bz_growth_private.phone(new.customer_phone) then new.phone_verified:=true;
  elsif tg_op='INSERT' then new.phone_verified:=false;
  elsif new.customer_phone is distinct from old.customer_phone then new.phone_verified:=false;end if;
 elsif tg_op='UPDATE' and new.customer_phone is distinct from old.customer_phone then new.phone_verified:=false;end if;
 return new;
end $$;
create trigger bz_growth_booking_identity before insert or update of customer_phone,customer_user_id on public.appointments for each row execute function bz_growth_private.booking_identity();
create or replace function public.bz_linked_booking_updates(p_booking uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare a public.appointments;v text;
begin
 select * into a from public.appointments where id=p_booking and customer_user_id=auth.uid() and status in ('waiting','called','serving');
 if not found then return false;end if;
 select phone into v from bz_growth_private.verified_phones where user_id=auth.uid();
 if v is null or not a.phone_verified or v is distinct from bz_growth_private.phone(a.customer_phone) then return false;end if;
 return public.bz_wa_record_consent(a.id,v,a.customer_phone,gen_random_uuid());
end $$;
revoke all on function public.bz_linked_booking_updates(uuid) from public,anon; grant execute on function public.bz_linked_booking_updates(uuid) to authenticated;
-- Queue-only system: expiration is a terminal no-show with a distinct timestamp.
create or replace function bz_growth_private.booking_expiry() returns trigger language plpgsql security definer set search_path='' as $$
declare delay_minutes int;
begin
 if new.status not in ('waiting','called') then new.expires_at:=null;return new;end if;
 if tg_op='UPDATE' and new.status=old.status and new.service_ids is not distinct from old.service_ids and new.chair_id is not distinct from old.chair_id and old.expires_at is not null then return new;end if;
 select case when new.status='called' then called_minutes else wait_minutes end into delay_minutes from bz_growth_private.expiry_settings where shop_id=new.shop_id;
 new.expires_at:=now()+make_interval(mins=>coalesce(delay_minutes,case when new.status='called' then 20 else 180 end));
 return new;
end $$;
create trigger bz_growth_booking_expiry before insert or update of status,service_ids,chair_id on public.appointments for each row execute function bz_growth_private.booking_expiry();
create or replace function bz_growth_private.expire_bookings() returns integer language plpgsql security definer set search_path='' as $$
declare n integer;
begin
 with due as (select id from public.appointments where status in ('waiting','called') and expires_at<=now() order by expires_at for update skip locked limit 200)
 update public.appointments a set status='no_show',expired_at=now(),completed_at=now() from due where a.id=due.id and a.status in ('waiting','called');
 get diagnostics n=row_count;return n;
end $$;
select cron.schedule('barberz-booking-expiry-v1','* * * * *','select bz_growth_private.expire_bookings()');
create or replace function public.bz_expiry_settings(p_shop uuid,p_wait int default null,p_called int default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare w int;c int;
begin
 if not bz_growth_private.manager(p_shop) then raise exception 'Not authorized' using errcode='42501';end if;
 if p_wait is not null and p_called is not null then
 insert into bz_growth_private.expiry_settings(shop_id,wait_minutes,called_minutes) values(p_shop,p_wait,p_called) on conflict(shop_id) do update set wait_minutes=excluded.wait_minutes,called_minutes=excluded.called_minutes;end if;
 select wait_minutes,called_minutes into w,c from bz_growth_private.expiry_settings where shop_id=p_shop;return jsonb_build_object('wait_minutes',coalesce(w,180),'called_minutes',coalesce(c,20));
end $$;
revoke all on function public.bz_expiry_settings(uuid,int,int) from public,anon;grant execute on function public.bz_expiry_settings(uuid,int,int) to authenticated;
-- Discount computation under a per-coupon row lock; cancelled/no-show uses release capacity.
create or replace function bz_growth_private.coupon_value(p_shop uuid,p_code text,p_services uuid[],p_user uuid,p_lock boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare c bz_growth_private.coupons;subtotal int; n int; uses int; personal int; disc int;
begin
 if p_lock then select * into c from bz_growth_private.coupons where shop_id=p_shop and code=upper(trim(p_code)) for update;
 else select * into c from bz_growth_private.coupons where shop_id=p_shop and code=upper(trim(p_code));end if;
 if not found or not c.enabled or now()<c.starts_at or (c.ends_at is not null and now()>=c.ends_at) then raise exception 'Coupon is invalid or expired';end if;
 select coalesce(sum(price_pence),0),count(*) into subtotal,n from public.services where shop_id=p_shop and active and id=any(p_services);
 if n=0 or n<>cardinality(p_services) then raise exception 'Choose valid services';end if;
 if subtotal<c.minimum_pence then raise exception 'Minimum spend has not been reached';end if;
 select count(*),count(*) filter(where u.user_id=p_user) into uses,personal from bz_growth_private.coupon_uses u join public.appointments a on a.id=u.booking_id where u.coupon_id=c.id and a.status not in ('cancelled','no_show');
 if c.max_uses is not null and uses>=c.max_uses then raise exception 'Coupon redemption limit reached';end if;
 if c.per_customer is not null then
 if p_user is null or not exists(select 1 from bz_growth_private.verified_phones where user_id=p_user) then raise exception 'Sign in and verify your phone to use this coupon';end if;
 if personal>=c.per_customer then raise exception 'Your coupon limit has been reached';end if;end if;
 disc:=least(subtotal,case when c.kind='percent' then round(subtotal*c.amount/100.0)::int else c.amount end);
 return jsonb_build_object('id',c.id,'code',c.code,'subtotal',subtotal,'discount',disc,'total',subtotal-disc);
end $$;
create or replace function public.bz_coupon_quote(p_shop uuid,p_code text,p_services uuid[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare j jsonb;
begin j:=bz_growth_private.coupon_value(p_shop,p_code,p_services,auth.uid(),false);return j-'id';end $$;
revoke all on function public.bz_coupon_quote(uuid,text,uuid[]) from public;grant execute on function public.bz_coupon_quote(uuid,text,uuid[]) to anon,authenticated;
create or replace function public.bz_book_with_coupon(p_shop uuid,p_name text,p_phone text,p_services uuid[],p_chair uuid,p_staff uuid,p_reward text,p_wait boolean,p_coupon text default null) returns table(appointment_id uuid,assigned_ticket integer,push_proof uuid) language plpgsql security definer set search_path='' as $$
declare j jsonb; booking record;
begin
 if auth.uid() is not null and bz_growth_private.staff(auth.uid()) then raise exception 'Use the staff booking panel';end if;
 if nullif(trim(coalesce(p_coupon,'')),'') is not null then
 if p_reward is not null then raise exception 'Choose a coupon or loyalty reward, not both';end if;
 j:=bz_growth_private.coupon_value(p_shop,p_coupon,p_services,auth.uid(),true);end if;
 select * into strict booking from public.bz_book_with_break_choice(p_shop,p_name,p_phone,p_services,p_chair,p_staff,p_reward,p_wait);
 if j is not null then
 insert into bz_growth_private.coupon_uses(booking_id,coupon_id,user_id) values(booking.appointment_id,(j->>'id')::uuid,auth.uid());
 update public.appointments set coupon_code=j->>'code',coupon_discount_pence=(j->>'discount')::int,total_price_pence=(j->>'total')::int where id=booking.appointment_id;
 end if;
 appointment_id:=booking.appointment_id;assigned_ticket:=booking.assigned_ticket;push_proof:=booking.push_proof;return next;
end $$;
revoke all on function public.bz_book_with_coupon(uuid,text,text,uuid[],uuid,uuid,text,boolean,text) from public;grant execute on function public.bz_book_with_coupon(uuid,text,text,uuid[],uuid,uuid,text,boolean,text) to anon,authenticated;
-- Preserve applied terms on edits. Discount cannot stack, and minimum spend still applies.
create or replace function bz_growth_private.coupon_edit() returns trigger language plpgsql security definer set search_path='' as $$
declare c bz_growth_private.coupons;subtotal int;disc int;
begin
 if old.coupon_code is null then return new;end if;
 if new.coupon_code is distinct from old.coupon_code then raise exception 'Applied coupon cannot be changed';end if;
 if new.service_ids is not distinct from old.service_ids and new.total_price_pence=old.total_price_pence then return new;end if;
 select x.* into c from bz_growth_private.coupon_uses u join bz_growth_private.coupons x on x.id=u.coupon_id where u.booking_id=old.id;
 if not found then raise exception 'Coupon details unavailable';end if;
 if new.loyalty_reward_type is not null then raise exception 'Coupon cannot be combined with loyalty';end if;
 select coalesce(sum(price_pence),0) into subtotal from public.services where shop_id=new.shop_id and id=any(new.service_ids);
 if subtotal<c.minimum_pence then raise exception 'The edited booking does not meet the coupon minimum spend';end if;
 disc:=least(subtotal,case when c.kind='percent' then round(subtotal*c.amount/100.0)::int else c.amount end);
 new.coupon_discount_pence:=disc;new.total_price_pence:=subtotal-disc;return new;
end $$;
create trigger bz_growth_coupon_edit before update of service_ids,total_price_pence,coupon_code on public.appointments for each row execute function bz_growth_private.coupon_edit();
create or replace function public.bz_admin_coupons(p_shop uuid,p_action text default 'list',p_data jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare id uuid;
begin
 if not bz_growth_private.manager(p_shop) then raise exception 'Not authorized' using errcode='42501';end if;
 if p_action='create' then
 insert into bz_growth_private.coupons(shop_id,code,kind,amount,minimum_pence,starts_at,ends_at,max_uses,per_customer) values(p_shop,upper(trim(p_data->>'code')),p_data->>'kind',(p_data->>'amount')::int,coalesce((p_data->>'minimum_pence')::int,0),coalesce((p_data->>'starts_at')::timestamptz,now()),(p_data->>'ends_at')::timestamptz,(p_data->>'max_uses')::int,(p_data->>'per_customer')::int);
 elsif p_action='toggle' then
 update bz_growth_private.coupons set enabled=(p_data->>'enabled')::boolean where shop_id=p_shop and coupons.id=(p_data->>'id')::uuid;
 elsif p_action<>'list' then raise exception 'Invalid action';end if;
 return coalesce((select jsonb_agg(to_jsonb(c)||jsonb_build_object('redemptions',(select count(*) from bz_growth_private.coupon_uses u join public.appointments a on a.id=u.booking_id where u.coupon_id=c.id and a.status not in ('cancelled','no_show'))) order by c.created_at desc) from bz_growth_private.coupons c where c.shop_id=p_shop),'[]'::jsonb);
end $$;
revoke all on function public.bz_admin_coupons(uuid,text,jsonb) from public,anon;grant execute on function public.bz_admin_coupons(uuid,text,jsonb) to authenticated;
commit;
