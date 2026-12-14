create or replace function bz_push_private.edit_customer_booking_core(p_id uuid, selected_services uuid[], preferred_chair uuid)
returns table(appointment_id uuid,assigned_ticket integer)
language plpgsql security definer set search_path to '' as $$
declare a public.appointments%rowtype; total_pence integer; total_minutes integer; summaries text; chosen_barber text; saved_discount integer:=0;
begin
  if selected_services is null or cardinality(selected_services)=0 then raise exception 'Choose at least one service'; end if;

  select ap.* into a from public.appointments ap where ap.id=p_id for update;
  if not found or a.status not in ('waiting','called') then raise exception 'This booking can no longer be edited';end if;
  if preferred_chair is not null then
    select barber_name into chosen_barber from public.chairs where id=preferred_chair and shop_id=a.shop_id;
    if not found then raise exception 'Selected barber is unavailable'; end if;
  else
    preferred_chair := null;
    chosen_barber := '';
  end if;
  select sum(price_pence),sum(duration_minutes),string_agg(name,', ' order by name)
  into total_pence,total_minutes,summaries from public.services
  where shop_id=a.shop_id and active=true and id=any(selected_services);
  if total_pence is null or (select count(*) from public.services where shop_id=a.shop_id and active=true and id=any(selected_services))<>cardinality(selected_services) then
    raise exception 'One or more selected services are unavailable';
  end if;
  if a.loyalty_reward_type='discount' then
    saved_discount:=pg_catalog.round(total_pence*coalesce(a.loyalty_discount_percent,0)/100.0);
  elsif a.loyalty_reward_type='free_haircut' then
    select coalesce(max(price_pence),0) into saved_discount from public.services where shop_id=a.shop_id and active and id=any(selected_services) and (pg_catalog.lower(name) like '%haircut%' or pg_catalog.lower(name) like '%hair cut%' or pg_catalog.lower(name) like '%fade%');
    if saved_discount=0 then raise exception 'Keep a haircut or fade to use your booked reward.';end if;
  end if;
  update public.appointments set chair_id=preferred_chair,barber_name=coalesce(chosen_barber,''),service_ids=selected_services,
    service_summary=summaries,total_price_pence=greatest(0,total_pence-saved_discount),loyalty_discount_pence=saved_discount,estimated_duration_minutes=greatest(total_minutes,5),
    status=case when preferred_chair is null or exists(select 1 from public.chairs c where c.id=preferred_chair and c.status='unavailable') or exists(select 1 from public.appointments x where x.chair_id=preferred_chair and x.id<>a.id and x.status in ('waiting','called','serving')) then 'waiting' else 'called' end,
    called_at=case when preferred_chair is null or exists(select 1 from public.chairs c where c.id=preferred_chair and c.status='unavailable') or exists(select 1 from public.appointments x where x.chair_id=preferred_chair and x.id<>a.id and x.status in ('waiting','called','serving')) then null else now() end
  where id=a.id returning id,ticket_number into appointment_id,assigned_ticket;
  return next;
end;
$$;
revoke all on function bz_push_private.edit_customer_booking_core(uuid,uuid[],uuid) from public,anon,authenticated;

create or replace function bz_push_private.lock_managed_booking(p_booking_id uuid,p_guest_proof uuid)
returns uuid language plpgsql security definer set search_path to '' as $$
declare checked_id uuid;
begin
 select a.id into checked_id from public.appointments a join public.shops s on s.id=a.shop_id
 where s.slug='barberz' and a.id=p_booking_id and a.status in ('waiting','called')
 and ((a.customer_user_id is not null and a.customer_user_id=auth.uid())
 or (a.customer_user_id is null and p_guest_proof is not null and exists(
  select 1 from bz_push_private.proofs p where p.booking_id=a.id and p.expires_at>now()
  and p.token_hash=pg_catalog.sha256(pg_catalog.convert_to(p_guest_proof::text,'UTF8'))
 ))) for update of a;
 if checked_id is null then raise exception using errcode='PBA02', message='This booking could not be verified or can no longer be changed.';end if;
 return checked_id;
end;
$$;
revoke all on function bz_push_private.lock_managed_booking(uuid,uuid) from public,anon,authenticated;

create or replace function public.bz_edit_active_booking(p_booking_id uuid,p_guest_proof uuid,p_services uuid[],p_chair uuid)
returns table(appointment_id uuid,assigned_ticket integer)
language plpgsql security definer set search_path to '' as $$
declare checked_id uuid;
begin
 checked_id:=bz_push_private.lock_managed_booking(p_booking_id,p_guest_proof);
 return query select * from bz_push_private.edit_customer_booking_core(checked_id,p_services,p_chair);
end;
$$;
revoke all on function public.bz_edit_active_booking(uuid,uuid,uuid[],uuid) from public;
grant execute on function public.bz_edit_active_booking(uuid,uuid,uuid[],uuid) to anon,authenticated;

create or replace function public.bz_cancel_active_booking(p_booking_id uuid,p_guest_proof uuid)
returns boolean language plpgsql security definer set search_path to '' as $$
declare checked_id uuid;
begin
 checked_id:=bz_push_private.lock_managed_booking(p_booking_id,p_guest_proof);
 update public.appointments set status='cancelled' where id=checked_id;
 return true;
end;
$$;
revoke all on function public.bz_cancel_active_booking(uuid,uuid) from public;
grant execute on function public.bz_cancel_active_booking(uuid,uuid) to anon,authenticated;

create or replace function public.update_public_booking(target_ticket integer, target_phone text, selected_services uuid[], preferred_chair uuid default null)
returns table(appointment_id uuid,assigned_ticket integer)
language plpgsql security definer set search_path to '' as $$
declare checked_id uuid; v_phone text:=bz_push_private.booking_phone_key(coalesce(target_phone,''));
begin
 select a.id into checked_id from public.appointments a join public.shops s on s.id=a.shop_id
 where s.slug='barberz' and a.ticket_number=target_ticket
 and length(v_phone)>=7 and bz_push_private.booking_phone_key(a.customer_phone)=v_phone for update of a;
 if checked_id is null then raise exception 'Booking not found. Check your ticket number and phone number.';end if;
 return query select * from bz_push_private.edit_customer_booking_core(checked_id,selected_services,preferred_chair);
end;
$$;
CREATE OR REPLACE FUNCTION public.cancel_public_booking(target_ticket integer, target_phone text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare n integer;
begin
  update public.appointments a set status='cancelled'
  from public.shops s
  where s.id=a.shop_id and s.slug='barberz' and a.ticket_number=target_ticket
    and bz_push_private.booking_phone_key(coalesce(a.customer_phone,''))=bz_push_private.booking_phone_key(coalesce(target_phone,''))
    and length(bz_push_private.booking_phone_key(coalesce(target_phone,'')))>=7
    and a.status in ('waiting','called');
  get diagnostics n = row_count;
  if n=0 then raise exception 'Booking not found or can no longer be cancelled'; end if;
  return true;
end; $function$;
CREATE OR REPLACE FUNCTION public.customer_booking_details(target_ticket integer, target_phone text)
 RETURNS TABLE(appointment_id uuid, ticket_number integer, customer_name text, customer_phone text, chair_id uuid, barber_name text, service_ids uuid[], service_summary text, total_price_pence integer, estimated_duration_minutes integer, status text, created_at timestamp with time zone, called_at timestamp with time zone, started_at timestamp with time zone, completed_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  return query
  select a.id,a.ticket_number,a.customer_name,a.customer_phone,a.chair_id,a.barber_name,a.service_ids,a.service_summary,a.total_price_pence,a.estimated_duration_minutes,a.status,a.created_at,a.called_at,a.started_at,a.completed_at
  from public.appointments a join public.shops s on s.id=a.shop_id
  where s.slug='barberz' and a.ticket_number=target_ticket
    and bz_push_private.booking_phone_key(coalesce(a.customer_phone,'')) = bz_push_private.booking_phone_key(coalesce(target_phone,''))
    and length(bz_push_private.booking_phone_key(coalesce(target_phone,''))) >= 7;
end; $function$;
