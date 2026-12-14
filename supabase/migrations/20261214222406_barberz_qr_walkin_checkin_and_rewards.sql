create schema if not exists bz_walkin_private;
revoke all on schema bz_walkin_private from public,anon,authenticated;

create table if not exists bz_walkin_private.checkins(
 request_hash bytea primary key,
 booking_id uuid not null unique references public.appointments(id) on delete cascade,
 created_at timestamptz not null default now()
);
alter table bz_walkin_private.checkins enable row level security;
revoke all on bz_walkin_private.checkins from public,anon,authenticated;

create or replace function public.bz_walkin_status(p_checkin_key uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
 select pg_catalog.jsonb_build_object(
  'appointment_id',a.id,'ticket_number',a.ticket_number,'status',a.status,
  'chair_number',c.chair_number,'linked',a.customer_user_id is not null
 )
 from bz_walkin_private.checkins w
 join public.appointments a on a.id=w.booking_id
 left join public.chairs c on c.id=a.chair_id and c.shop_id=a.shop_id
 where w.request_hash=pg_catalog.sha256(pg_catalog.convert_to(p_checkin_key::text,'UTF8'))
 and ((a.customer_user_id is not null and a.customer_user_id=auth.uid()) or
 (a.customer_user_id is null and not a.customer_claim_blocked and exists(
  select 1 from bz_push_private.proofs p where p.booking_id=a.id
  and p.expires_at>now() and p.token_hash=w.request_hash
 )))
$$;

create or replace function public.bz_create_walkin_checkin(p_checkin_key uuid,p_name text,p_phone text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
 s uuid; b uuid; u uuid:=auth.uid(); existing jsonb; k bytea;
 n text:=pg_catalog.btrim(coalesce(p_name,''));
 ph text:=pg_catalog.btrim(coalesce(p_phone,''));
begin
 if p_checkin_key is null then raise exception using errcode='22023',message='Reload this page to restart check-in.';end if;
 k:=pg_catalog.sha256(pg_catalog.convert_to(p_checkin_key::text,'UTF8'));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz walkin:'||p_checkin_key::text,0));
 existing:=public.bz_walkin_status(p_checkin_key);
 if existing is not null then return existing;end if;
 if exists(select 1 from bz_walkin_private.checkins w where w.request_hash=k) then
  raise exception using errcode='42501',message='This ticket already exists. Sign in with the account that owns it.';
 end if;
 if pg_catalog.char_length(n)<1 or pg_catalog.char_length(n)>90 or n ~ '[[:cntrl:]]'
 or pg_catalog.char_length(ph)>24 or ph !~ '^[0-9+() .-]+$'
 or pg_catalog.length(bz_push_private.booking_phone_key(ph)) not between 7 and 15 then
  raise exception using errcode='22023',message='Enter your name and a valid mobile number.';
 end if;
 select id into s from public.shops where slug='barberz' and bookings_open;
 if s is null then raise exception using errcode='PBA03',message='Walk-in check-in is closed right now. Ask a member of staff.';end if;
 insert into public.appointments(shop_id,ticket_number,customer_name,customer_phone,customer_user_id,service_ids,service_summary,total_price_pence,estimated_duration_minutes,status,booked_by)
 values(s,1,n,ph,u,'{}'::uuid[],'Walk-in · Service to confirm',0,20,'waiting','customer')
 returning id into b;
 insert into bz_walkin_private.checkins(request_hash,booking_id) values(k,b);
 if u is null then
  insert into bz_push_private.proofs(booking_id,token_hash,expires_at) values(b,k,now()+interval '7 days');
 else
  insert into public.customer_profiles(user_id,full_name,phone)
  values(u,n,ph) on conflict(user_id) do nothing;
 end if;
 return public.bz_walkin_status(p_checkin_key);
end;
$$;

create or replace function public.bz_link_walkin_checkin(p_checkin_key uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
 u uuid:=auth.uid(); a public.appointments%rowtype; k bytea;
begin
 if u is null or p_checkin_key is null then raise exception using errcode='42501',message='Sign in to link this booking.';end if;
 k:=pg_catalog.sha256(pg_catalog.convert_to(p_checkin_key::text,'UTF8'));
 select p.* into a from bz_walkin_private.checkins w join public.appointments p on p.id=w.booking_id where w.request_hash=k;
 if not found then raise exception using errcode='42501',message='This check-in could not be verified.';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz active user:'||a.shop_id::text||':'||u::text,0));
 select p.* into a from public.appointments p where p.id=a.id for update;
 if not found then raise exception using errcode='42501',message='This check-in could not be verified.';end if;
 if a.customer_user_id=u then return public.bz_walkin_status(p_checkin_key);end if;
 if a.customer_user_id is not null or a.customer_claim_blocked or a.status not in ('waiting','called','serving','completed') or not exists(
  select 1 from bz_push_private.proofs p where p.booking_id=a.id and p.token_hash=k and p.expires_at>now()
 ) then raise exception using errcode='42501',message='This booking cannot be linked.';end if;
 if a.status in ('waiting','called','serving') and exists(
  select 1 from public.appointments p where p.shop_id=a.shop_id and p.customer_user_id=u and p.id<>a.id and p.status in ('waiting','called','serving')
 ) then raise exception using errcode='PBA01',message='That account already has an active booking.';end if;
 insert into public.customer_profiles(user_id,full_name,phone) values(u,a.customer_name,a.customer_phone) on conflict(user_id) do nothing;
 perform public.claim_customer_booking(a.ticket_number,a.customer_phone);
 return public.bz_walkin_status(p_checkin_key);
end;
$$;

create or replace function bz_walkin_private.require_walkin_service()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
 if new.status in ('serving','completed') and coalesce(pg_catalog.cardinality(new.service_ids),0)=0 and
    exists(select 1 from bz_walkin_private.checkins w where w.booking_id=new.id)
 then raise exception using errcode='PBA04',message='Edit this walk-in booking and add a service before starting or completing it.';end if;
 return new;
end;
$$;
revoke all on function bz_walkin_private.require_walkin_service() from public,anon,authenticated;
drop trigger if exists bz_walkin_service_before_start on public.appointments;
create trigger bz_walkin_service_before_start before update of status,service_ids on public.appointments for each row execute function bz_walkin_private.require_walkin_service();

revoke all on function public.bz_walkin_status(uuid),public.bz_create_walkin_checkin(uuid,text,text) from public;
grant execute on function public.bz_walkin_status(uuid),public.bz_create_walkin_checkin(uuid,text,text) to anon,authenticated;
revoke all on function public.bz_link_walkin_checkin(uuid) from public,anon;
grant execute on function public.bz_link_walkin_checkin(uuid) to authenticated;
