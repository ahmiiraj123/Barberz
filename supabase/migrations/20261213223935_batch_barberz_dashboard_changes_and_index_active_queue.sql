-- Save a dashboard gesture atomically and touch only rows the gesture changed.
create function public.apply_barberz_dashboard_delta(target_shop uuid,changes jsonb) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare
 item jsonb; patch jsonb; expected jsonb; key text; affected uuid;
 c public.chairs%rowtype; s public.services%rowtype; ns public.services%rowtype;
 b public.appointments%rowtype; nb public.appointments%rowtype; be public.appointments%rowtype;
 touched integer := 0;
begin
 if auth.uid() is null or not public.is_shop_member(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if jsonb_typeof(changes) is distinct from 'object'
  or jsonb_array_length(coalesce(changes->'chairs','[]'))>50
  or jsonb_array_length(coalesce(changes->'services','[]'))>50
  or jsonb_array_length(coalesce(changes->'appointments','[]'))>100
 then raise exception 'Invalid dashboard change set' using errcode='22023'; end if;
 for item in select value from jsonb_array_elements(coalesce(changes->'chairs','[]')) order by value->>'id' loop
  select * into c from public.chairs t where t.shop_id=target_shop and t.id=(item->>'id')::uuid for update;
  if not found or c.status is distinct from item->>'expected_status' then
   raise exception 'Chair changed on another device. Please try again.' using errcode='40001'; end if;
  update public.chairs t set status=item->>'status' where t.id=c.id and t.shop_id=target_shop;
  touched:=touched+1;
 end loop;
 for item in select value from jsonb_array_elements(coalesce(changes->'services','[]')) order by value->>'id' loop
  patch:=item->'patch';
  select * into s from public.services t where t.shop_id=target_shop and t.id=(item->>'id')::uuid for update;
  if coalesce((item->>'create')::boolean,false) then
   if found then raise exception 'This service already exists.' using errcode='40001'; end if;
   ns:=jsonb_populate_record(null::public.services,patch);
   insert into public.services(id,shop_id,name,price_pence,duration_minutes,active) values((item->>'id')::uuid,target_shop,ns.name,ns.price_pence,ns.duration_minutes,true);
  else
   if not found then raise exception 'Service changed on another device.' using errcode='40001'; end if;
   if item?'expected' and not (to_jsonb(s) @> (item->'expected')) then raise exception 'Service changed on another device.' using errcode='40001'; end if;
   ns:=jsonb_populate_record(s,patch);
   update public.services t set name=ns.name,price_pence=ns.price_pence,duration_minutes=ns.duration_minutes,active=ns.active where t.id=s.id and t.shop_id=target_shop;
  end if;
  touched:=touched+1;
 end loop;
 for item in select value from jsonb_array_elements(coalesce(changes->'appointments','[]')) order by value->>'id' loop
  patch:=item->'patch';expected:=item->'expected';
  select * into b from public.appointments t where t.shop_id=target_shop and t.id=(item->>'id')::uuid for update;
  if not found or jsonb_typeof(expected) is distinct from 'object' or not expected?'status' or not expected?'chair_id' then
   raise exception 'Booking changed. Please try again.' using errcode='40001'; end if;
  be:=jsonb_populate_record(b,expected);
  for key in select jsonb_object_keys(expected) loop
   if to_jsonb(b)->key is distinct from to_jsonb(be)->key then
    raise exception 'Booking changed on another device. Please try again.' using errcode='40001'; end if;
  end loop;
  nb:=jsonb_populate_record(b,patch);
  if b.status in ('completed','cancelled','no_show') and nb.status is distinct from b.status then
   raise exception 'This booking is already closed.' using errcode='40001'; end if;
  if nb.chair_id is not null and not exists(select 1 from public.chairs t where t.id=nb.chair_id and t.shop_id=target_shop) then
   raise exception 'Choose a chair from this shop.' using errcode='22023'; end if;
  update public.appointments t set customer_name=nb.customer_name,customer_phone=nb.customer_phone,
   chair_id=nb.chair_id,barber_name=nb.barber_name,service_ids=nb.service_ids,service_summary=nb.service_summary,
   total_price_pence=nb.total_price_pence,estimated_duration_minutes=nb.estimated_duration_minutes,status=nb.status,
   called_at=nb.called_at,started_at=nb.started_at,completed_at=nb.completed_at
   where t.id=b.id and t.shop_id=target_shop;
  touched:=touched+1;
 end loop;
 if changes?'bookings_open' then
  update public.shops s set bookings_open=(changes->>'bookings_open')::boolean
   where s.id=target_shop and s.bookings_open is not distinct from (changes->>'expected_bookings_open')::boolean returning s.id into affected;
  if affected is null then raise exception 'Booking availability changed on another device.' using errcode='40001'; end if;
  touched:=touched+1;
 end if;
 return jsonb_build_object('updated',touched);
end;
$$;
revoke all on function public.apply_barberz_dashboard_delta(uuid,jsonb) from PUBLIC,anon,authenticated;
grant execute on function public.apply_barberz_dashboard_delta(uuid,jsonb) to authenticated;

-- The shop-floor query reads only these statuses and orders by ticket number.
create index if not exists appointments_active_ticket_idx on public.appointments(shop_id,ticket_number)
 where status in ('waiting','called','serving');
