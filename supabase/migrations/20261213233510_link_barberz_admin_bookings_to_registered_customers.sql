-- Admin bookings explicitly link a registered account or stay unregistered.
create schema if not exists barberz_private;
revoke all on schema barberz_private from public, anon, authenticated;
grant usage on schema barberz_private to authenticated;

alter table public.appointments
  add column customer_claim_blocked boolean not null default false,
  add constraint appointments_unregistered_customer_link_check
    check (not customer_claim_blocked or customer_user_id is null);

create function barberz_private.resolve_registered_booking_customer(target_shop uuid, target_user uuid)
returns table(full_name text, phone text)
language plpgsql stable security definer set search_path = ''
as $fn$
begin
  if not public.is_shop_member(target_shop) then
    raise exception 'Staff access is required.' using errcode='42501';
  end if;
  return query select coalesce(nullif(btrim(p.full_name),''),'Registered customer'),coalesce(p.phone,'')
    from public.customer_profiles p join auth.users u on u.id=p.user_id
    where p.user_id=target_user and u.deleted_at is null and not coalesce(u.is_anonymous,false)
      and public.barberz_customer_in_shop(target_shop,target_user);
end;
$fn$;
revoke all on function barberz_private.resolve_registered_booking_customer(uuid,uuid) from public,anon,authenticated;
grant execute on function barberz_private.resolve_registered_booking_customer(uuid,uuid) to authenticated;

create function public.create_admin_booking(
 target_shop uuid, booking_kind text, target_customer uuid, customer text, phone text,
 selected_services uuid[], preferred_chair uuid default null
)
returns table(appointment_id uuid, assigned_ticket integer)
language plpgsql security invoker set search_path = ''
as $fn$
declare resolved_name text; resolved_phone text; chosen_barber text;
 total_pence integer; total_minutes integer; summaries text; service_count integer;
 new_status text := 'waiting';
begin
 if not public.is_shop_member(target_shop) then raise exception 'Staff access is required.' using errcode='42501'; end if;
 if not exists(select 1 from public.shops s where s.id=target_shop and s.bookings_open) then raise exception 'Bookings are currently closed.'; end if;
 if booking_kind='registered' then
   if target_customer is null then raise exception 'Enter the registered customer User ID.'; end if;
   select p.full_name,p.phone into resolved_name,resolved_phone from barberz_private.resolve_registered_booking_customer(target_shop,target_customer) p;
   if not found then raise exception 'No registered customer matches that User ID for this shop.'; end if;
 elsif booking_kind='unregistered' then
   if target_customer is not null then raise exception 'Unregistered bookings cannot link to a User ID.'; end if;
   resolved_name:=nullif(btrim(customer),'');
   resolved_phone:=coalesce(btrim(phone),'');
   if resolved_name is null then raise exception 'Enter the customer name.'; end if;
 else
   raise exception 'Choose Registered or Unregistered.';
 end if;
 if selected_services is null or cardinality(selected_services)=0 then raise exception 'Choose at least one service.'; end if;
 select sum(s.price_pence),sum(s.duration_minutes),string_agg(s.name,', ' order by s.name),count(*)
 into total_pence,total_minutes,summaries,service_count
 from public.services s where s.shop_id=target_shop and s.active and s.id=any(selected_services);
 if total_pence is null or service_count<>cardinality(selected_services) then raise exception 'One or more selected services are unavailable.'; end if;
 if preferred_chair is not null then
   select c.barber_name into chosen_barber from public.chairs c where c.id=preferred_chair and c.shop_id=target_shop;
   if not found then raise exception 'Selected barber is unavailable.'; end if;
   if exists (select 1 from public.chairs c where c.id=preferred_chair and c.status<>'unavailable')
      and not exists(select 1 from public.appointments a where a.shop_id=target_shop and a.chair_id=preferred_chair and a.status in('waiting','called','serving'))
   then new_status:='called'; end if;
 end if;
 insert into public.appointments as a(shop_id,ticket_number,customer_name,customer_phone,customer_user_id,chair_id,barber_name,service_ids,service_summary,total_price_pence,estimated_duration_minutes,status,booked_by,customer_claim_blocked)
 values(target_shop,1,resolved_name,resolved_phone,target_customer,preferred_chair,coalesce(chosen_barber,''),selected_services,summaries,total_pence,greatest(total_minutes,5),new_status,'admin',booking_kind='unregistered')
 returning a.id,a.ticket_number into appointment_id,assigned_ticket;
 return next;
end;
$fn$;
revoke all on function public.create_admin_booking(uuid,text,uuid,text,text,uuid[],uuid) from public,anon,authenticated;
grant execute on function public.create_admin_booking(uuid,text,uuid,text,text,uuid[],uuid) to authenticated;

CREATE OR REPLACE FUNCTION public.claim_customer_booking(target_ticket integer, target_phone text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  found_id uuid;
  found_user uuid;
  found_phone text;
  found_status text;
begin
  if auth.uid() is null then raise exception 'Sign in to add a past booking'; end if;
  select a.id, a.customer_user_id, a.customer_phone, a.status
    into found_id, found_user, found_phone, found_status
  from public.appointments a
  join public.shops s on s.id=a.shop_id
  where s.slug='barberz' and a.ticket_number=target_ticket and not a.customer_claim_blocked
  for update of a;
  if not found then raise exception 'No booking matched that ticket number'; end if;
  if regexp_replace(coalesce(found_phone,''),'[^0-9]','','g') <>
     regexp_replace(coalesce(target_phone,''),'[^0-9]','','g')
     or length(regexp_replace(coalesce(target_phone,''),'[^0-9]','','g')) < 7 then
    raise exception 'Ticket number and phone number did not match';
  end if;
  if found_user is not null and found_user <> auth.uid() then
    raise exception 'This booking is already linked to another account';
  end if;
  update public.appointments set customer_user_id=auth.uid()
  where id=found_id and (customer_user_id is null or customer_user_id=auth.uid());
  if found_status='completed' then
    insert into public.loyalty_ledger(appointment_id,customer_user_id,points)
    values(found_id,auth.uid(),1)
    on conflict(appointment_id) do nothing;
    if found then
      update public.customer_profiles set loyalty_points=loyalty_points+1,updated_at=now()
      where user_id=auth.uid();
    end if;
  end if;
  return true;
end;
$function$
;
