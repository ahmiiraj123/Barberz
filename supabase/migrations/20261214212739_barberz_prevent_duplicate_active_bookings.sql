create or replace function bz_push_private.booking_phone_key(input text)
returns text language sql immutable strict set search_path to '' as $$
 select case
   when d ~ '^00447[0-9]{9}$' then '0'||substr(d,5)
   when d ~ '^447[0-9]{9}$' then '0'||substr(d,3)
   else d end
 from (select regexp_replace(input,'[^0-9]','','g') as d) s
$$;

create index if not exists appointments_bz_active_phone_idx
 on public.appointments (shop_id, bz_push_private.booking_phone_key(customer_phone))
 where status in ('waiting','called','serving');

create or replace function bz_push_private.guard_duplicate_customer_booking()
returns trigger language plpgsql security definer set search_path to '' as $$
declare
 uid uuid:=new.customer_user_id;
 phone text:=bz_push_private.booking_phone_key(coalesce(new.customer_phone,''));
begin
 if new.booked_by is distinct from 'customer' or new.status not in ('waiting','called','serving') then return new; end if;
 if uid is null and length(phone)<7 then
  raise exception using errcode='22023', message='Enter the phone number you will use to manage your booking.';
 end if;
 if uid is not null then
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz active user:'||new.shop_id::text||':'||uid::text,0));
 end if;
 if length(phone)>=7 then
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz active phone:'||new.shop_id::text||':'||phone,0));
 end if;
 if (uid is not null and exists(
  select 1 from public.appointments a where a.shop_id=new.shop_id and a.customer_user_id=uid and a.status in ('waiting','called','serving')
 )) or (length(phone)>=7 and exists(
  select 1 from public.appointments a where a.shop_id=new.shop_id and bz_push_private.booking_phone_key(a.customer_phone)=phone and a.status in ('waiting','called','serving')
 )) then
  raise exception using errcode='PBA01', message='You already have an active booking.';
 end if;
 return new;
end;
$$;
revoke all on function bz_push_private.guard_duplicate_customer_booking() from public, anon, authenticated;
drop trigger if exists aa_bz_guard_duplicate_customer on public.appointments;
create trigger aa_bz_guard_duplicate_customer before insert on public.appointments for each row execute function bz_push_private.guard_duplicate_customer_booking();

create or replace function public.bz_get_active_booking(p_booking_id uuid,p_guest_proof uuid default null)
returns table (appointment_id uuid,ticket_number integer,chair_id uuid,service_ids uuid[],service_summary text,total_price_pence integer,status text,created_at timestamptz,called_at timestamptz,started_at timestamptz)
language sql stable security definer set search_path to '' as $$
 select a.id,a.ticket_number,a.chair_id,a.service_ids,a.service_summary,a.total_price_pence,a.status,a.created_at,a.called_at,a.started_at
 from public.appointments a
 where a.id=p_booking_id and a.status in ('waiting','called','serving')
 and ((a.customer_user_id is not null and a.customer_user_id=auth.uid())
 or (a.customer_user_id is null and p_guest_proof is not null and exists(
  select 1 from bz_push_private.proofs p where p.booking_id=a.id and p.expires_at>now()
  and p.token_hash=pg_catalog.sha256(pg_catalog.convert_to(p_guest_proof::text,'UTF8'))
 )))
$$;
revoke all on function public.bz_get_active_booking(uuid,uuid) from public;
grant execute on function public.bz_get_active_booking(uuid,uuid) to anon,authenticated;
