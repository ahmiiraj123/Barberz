
create table if not exists barberz_private.staff_shift_plans(
 staff_id uuid primary key references public.staff_profiles(id) on delete cascade,
 weekly jsonb,
 pause_until timestamptz
);
create table if not exists barberz_private.staff_shift_exceptions(
 staff_id uuid not null references public.staff_profiles(id) on delete cascade,
 day date not null,
 hours jsonb,
 primary key(staff_id,day)
);
alter table barberz_private.staff_shift_plans enable row level security;
alter table barberz_private.staff_shift_exceptions enable row level security;
revoke all on barberz_private.staff_shift_plans,barberz_private.staff_shift_exceptions from public,anon,authenticated;

create or replace function barberz_private.valid_shift_hours(h jsonb)
returns boolean language plpgsql immutable set search_path='' as $$
declare a integer; b integer; c integer; d integer;
begin
 if h is null or jsonb_typeof(h)<>'array' or jsonb_array_length(h)<>4 then return false; end if;
 if (h->>0) is null or (h->>1) is null then return false;end if;
 if (h->>0)!~'^[0-9]{1,4}$' or (h->>1)!~'^[0-9]{1,4}$' then return false;end if;
 a:=(h->>0)::int;b:=(h->>1)::int;
 if a<0 or b>1440 or b<=a then return false;end if;
 if (h->>2) is null and (h->>3) is null then return true;end if;
 if (h->>2) is null or (h->>3) is null or (h->>2)!~'^[0-9]{1,4}$' or (h->>3)!~'^[0-9]{1,4}$' then return false;end if;
 c:=(h->>2)::int;d:=(h->>3)::int;
 return a<=c and c<d and d<=b and (c>a or d<b);
end $$;

create or replace function barberz_private.barber_shift_state(staff uuid, check_at timestamptz)
returns text language plpgsql stable security definer set search_path='' as $$
declare loc timestamp:=check_at at time zone 'Europe/London'; roster jsonb; cut jsonb; pause timestamptz; mins integer;
begin
 if staff is null then return 'available';end if;
 select p.weekly,p.pause_until into roster,pause from barberz_private.staff_shift_plans p where p.staff_id=staff;
 if pause>check_at then return 'on_break';end if;
 select e.hours into cut from barberz_private.staff_shift_exceptions e where e.staff_id=staff and e.day=loc::date;
 if not found then
  if roster is null then return 'available';end if;
  cut:=roster->(extract(isodow from loc)::integer::text);
 end if;
 if cut is null then return 'off_shift';end if;
 mins:=extract(hour from loc)::integer*60+extract(minute from loc)::integer;
 if mins<(cut->>0)::integer or mins>=(cut->>1)::integer then return 'off_shift';end if;
 if (cut->>2) is not null and mins>=(cut->>2)::integer and mins<(cut->>3)::integer then return 'on_break';end if;
 return 'available';
end $$;

create or replace function barberz_private.shift_manager(p_staff uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists(select 1 from public.staff_profiles b
 join public.shop_members m on m.shop_id=b.shop_id and m.user_id=auth.uid() and m.role in ('owner','admin')
 where b.id=p_staff and b.is_active and b.archived_at is null)
$$;

create or replace function public.bz_get_staff_shifts(p_staff uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare today date:=(now() at time zone 'Europe/London')::date; plan barberz_private.staff_shift_plans%rowtype;
begin
 if not barberz_private.shift_manager(p_staff) then raise exception using errcode='42501',message='Owner or admin access required.';end if;
 select * into plan from barberz_private.staff_shift_plans p where p.staff_id=p_staff;
 return jsonb_build_object('weekly',plan.weekly,'pause_until',plan.pause_until,'state',barberz_private.barber_shift_state(p_staff,now()),'today',today,
 'exceptions',coalesce((select jsonb_agg(jsonb_build_object('day',e.day,'hours',e.hours) order by e.day)
 from barberz_private.staff_shift_exceptions e where e.staff_id=p_staff and e.day between today and today+366),'[]'::jsonb));
end $$;

create or replace function public.bz_set_staff_shifts(p_staff uuid,p_op text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d date; k text; h jsonb; minutes integer; today date:=(now() at time zone 'Europe/London')::date;
begin
 if not barberz_private.shift_manager(p_staff) then raise exception using errcode='42501',message='Owner or admin access required.';end if;
 if p_op='weekly' then
  if p_data='null'::jsonb then p_data:=null;end if;
  if p_data is not null then
   if jsonb_typeof(p_data)<>'object' then raise exception 'Enter weekly hours as a schedule.';end if;
   for k,h in select key,value from jsonb_each(p_data) loop
    if k!~'^[1-7]$' or not barberz_private.valid_shift_hours(h) then raise exception 'Check the shift and break times.';end if;
   end loop;
  end if;
  insert into barberz_private.staff_shift_plans(staff_id,weekly) values(p_staff,p_data)
  on conflict(staff_id) do update set weekly=excluded.weekly;
 elsif p_op in ('override','remove_override') then
  if coalesce(p_data->>'day','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Choose a valid date.';end if;
  d:=(p_data->>'day')::date;
  if d<today or d>today+366 then raise exception 'Choose a date within the next year.';end if;
  if p_op='remove_override' then
   delete from barberz_private.staff_shift_exceptions e where e.staff_id=p_staff and e.day=d;
  else
   h:=nullif(p_data->'hours','null'::jsonb);
   if h is not null and not barberz_private.valid_shift_hours(h) then raise exception 'Check the shift and break times.';end if;
   insert into barberz_private.staff_shift_exceptions(staff_id,day,hours) values(p_staff,d,h)
   on conflict(staff_id,day) do update set hours=excluded.hours;
  end if;
 elsif p_op in ('pause','resume') then
  if p_op='pause' then
   if coalesce(p_data->>'minutes','') not in ('15','30','60') then raise exception 'Choose 15, 30 or 60 minutes.';end if;
   minutes:=(p_data->>'minutes')::integer;
  end if;
  insert into barberz_private.staff_shift_plans(staff_id,pause_until) values(p_staff,now()+make_interval(mins=>minutes))
  on conflict(staff_id) do update set pause_until=excluded.pause_until;
 else raise exception 'Unknown schedule action.';
 end if;
 return public.bz_get_staff_shifts(p_staff);
end $$;
revoke all on function barberz_private.valid_shift_hours(jsonb),barberz_private.barber_shift_state(uuid,timestamptz),barberz_private.shift_manager(uuid) from public,anon,authenticated;
revoke all on function public.bz_get_staff_shifts(uuid),public.bz_set_staff_shifts(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.bz_get_staff_shifts(uuid),public.bz_set_staff_shifts(uuid,text,jsonb) to authenticated;

create or replace function public.bz_public_chair_shift(p_chair uuid)
returns text language sql stable security definer set search_path='' as $$
 select barberz_private.barber_shift_state(c.staff_id,now()) from public.chairs c join public.shops s on s.id=c.shop_id and s.slug='barberz' where c.id=p_chair
$$;
revoke all on function public.bz_public_chair_shift(uuid) from public,anon,authenticated;
grant execute on function public.bz_public_chair_shift(uuid) to anon,authenticated;

create or replace function barberz_private.guard_booking_staff_shift()
returns trigger language plpgsql security definer set search_path='' as $$
declare target uuid; check_shift boolean;
begin
 if tg_op='INSERT' then check_shift:=new.status in ('waiting','called');
 else check_shift:=(old.status='waiting' and new.status in ('called','serving'))
    or (old.chair_id is distinct from new.chair_id and new.status='waiting' and old.requested_staff_id is distinct from new.requested_staff_id);
 end if;
 if check_shift and new.chair_id is not null then
  select c.staff_id into target from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id;
  if barberz_private.barber_shift_state(target,now())<>'available' then
   raise exception using errcode='23514',message='This barber is on a break or off shift. Choose another barber or try later.';
  end if;
 end if;
 return new;
end $$;
revoke all on function barberz_private.guard_booking_staff_shift() from public,anon,authenticated;
drop trigger if exists bz_guard_booking_staff_shift on public.appointments;
create trigger bz_guard_booking_staff_shift before insert or update of status,chair_id on public.appointments for each row execute function barberz_private.guard_booking_staff_shift();

CREATE OR REPLACE FUNCTION public.barberz_storefront_bootstrap()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object(
 'shop',jsonb_build_object('id',s.id,'name',s.name,'bookings_open',s.bookings_open),
 'chairs',coalesce((select jsonb_agg(to_jsonb(c) order by c.chair_number) from
  (select x.id,x.chair_number,x.barber_name,case when x.status<>'busy' and public.bz_public_chair_shift(x.id)<>'available' then 'unavailable' else x.status end as status,public.bz_public_chair_shift(x.id) as shift_state from public.chairs x where x.shop_id=s.id) c),'[]'::jsonb),
 'services',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at) from
  (select v.id,v.name,v.price_pence,v.duration_minutes,v.created_at from public.services v where v.shop_id=s.id and v.active) x),'[]'::jsonb),
 'loyalty',(select to_jsonb(l) from (select v.enabled,v.reward_type,v.points_required,v.discount_percent from public.loyalty_settings v where v.shop_id=s.id) l),
 'queue',coalesce((select jsonb_agg(to_jsonb(q) order by q.ticket_number) from public.public_queue q where q.shop_id=s.id),'[]'::jsonb))
 from public.shops s where s.slug='barberz';
$function$;

CREATE OR REPLACE FUNCTION public.bz_customer_barber_choices()
 RETURNS TABLE(staff_id uuid, display_name text, chair_id uuid)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select b.id,b.full_name,pick.id
 from public.staff_profiles b
 join public.shops s on s.id=b.shop_id and s.slug='barberz'
 left join lateral (
   select c.id from public.chairs c
   where c.shop_id=b.shop_id and c.staff_id=b.id and c.status<>'unavailable' and barberz_private.barber_shift_state(b.id,now())='available'
   order by c.chair_number limit 1
 ) pick on true
 where auth.uid() is not null and b.is_active and b.archived_at is null
 order by b.full_name,b.id
$function$;
