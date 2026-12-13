alter table public.staff_profiles add column is_active boolean not null default true, add column archived_at timestamptz;
alter table public.staff_profiles add constraint staff_archive_must_be_inactive check(archived_at is null or not is_active);

create function public.guard_barber_profile_state() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if (not new.is_active or new.archived_at is not null) and exists(
  select 1 from public.chairs c where c.shop_id=new.shop_id and c.staff_id=new.id
 ) then raise exception 'Unassign the barber from their chair before making them inactive or deleting them.' using errcode='23514'; end if;
 return new;
end;
$$;
revoke all on function public.guard_barber_profile_state() from PUBLIC,anon,authenticated;
create trigger guard_barber_profile_state before update of is_active,archived_at on public.staff_profiles
for each row execute function public.guard_barber_profile_state();
create or replace function public.guard_staff_chair_assignment() returns trigger
language plpgsql security definer set search_path='' as $$
declare is_changed boolean; linked_name text;
begin
 if tg_op='INSERT' then is_changed := new.staff_id is not null;
 else is_changed := new.staff_id is distinct from old.staff_id; end if;

 if is_changed then
   if auth.uid() is not null and not exists (
    select 1 from public.shop_members m where m.shop_id=new.shop_id and m.user_id=auth.uid() and m.role in ('owner','admin')
   ) then raise exception 'Only a shop owner or admin can assign staff.' using errcode='42501'; end if;
   if tg_op='UPDATE' and exists (
    select 1 from public.appointments a where a.shop_id=new.shop_id and a.chair_id=new.id and a.status='serving'
   ) then raise exception 'Complete the active booking before changing staff.' using errcode='23514'; end if;
 end if;
 if new.staff_id is not null then
   select p.full_name into linked_name from public.staff_profiles p where p.shop_id=new.shop_id and p.id=new.staff_id and p.is_active and p.archived_at is null;
   if not found then raise exception 'Choose an active barber from this shop.' using errcode='23503'; end if;
   new.barber_name:=linked_name;
 elsif is_changed then
   new.barber_name:='';
 end if;
 return new;
end;
$$;

create function public.admin_set_barber_state(target_shop uuid,target_staff uuid,next_state text)
returns boolean language plpgsql security definer set search_path='' as $$
declare found_id uuid;
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if next_state is null or next_state not in ('active','inactive','deleted') then raise exception 'Unknown barber state' using errcode='22023'; end if;
 update public.staff_profiles p set is_active=(next_state='active'),archived_at=case when next_state='deleted' then now() else null end
 where p.shop_id=target_shop and p.id=target_staff and p.archived_at is null returning p.id into found_id;
 if found_id is null then raise exception 'Barber not found' using errcode='22023'; end if;
 return true;
end;
$$;
revoke all on function public.admin_set_barber_state(uuid,uuid,text) from PUBLIC,anon,authenticated;
grant execute on function public.admin_set_barber_state(uuid,uuid,text) to authenticated;

alter table public.appointments add column served_staff_id uuid references public.staff_profiles(id) on delete set null;
create function public.snapshot_served_barber() returns trigger
language plpgsql security definer set search_path='' as $$
declare staff uuid; label text;
begin
 if tg_op='UPDATE' and old.status in ('serving','completed') then
  new.served_staff_id:=old.served_staff_id;new.barber_name:=old.barber_name;return new;
 end if;
 if new.status in ('serving','completed') then
  select c.staff_id,c.barber_name into staff,label from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id;
  new.served_staff_id:=staff;new.barber_name:=coalesce(nullif(btrim(label),''),new.barber_name,'');
 else new.served_staff_id:=null; end if;
 return new;
end;
$$;
revoke all on function public.snapshot_served_barber() from PUBLIC,anon,authenticated;
create trigger snapshot_served_barber before insert or update on public.appointments
for each row execute function public.snapshot_served_barber();
create index if not exists appointments_shop_report_date_idx on public.appointments(shop_id,(coalesce(completed_at,started_at,created_at)));

create function public.admin_barberz_stats(target_shop uuid,from_date date,to_date date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare data jsonb;
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if from_date is null or to_date is null or to_date-from_date not between 0 and 365 then
  raise exception 'Choose a date range of up to 366 days' using errcode='22023';
 end if;
 with period as (
  select a.*,coalesce(a.completed_at,a.started_at,a.created_at) as report_time
  from public.appointments a where a.shop_id=target_shop
   and coalesce(a.completed_at,a.started_at,a.created_at)>=(from_date::timestamp at time zone 'Europe/London')
   and coalesce(a.completed_at,a.started_at,a.created_at)<((to_date+1)::timestamp at time zone 'Europe/London')
 ), finished as (
  select p.*,coalesce(nullif(btrim(p.barber_name),''),'Unassigned') as historic_barber
  from period p where p.status='completed'
 ), barber_totals as (
  select f.served_staff_id,
   case when f.served_staff_id is not null then coalesce(max(b.full_name),max(f.historic_barber)) else max(f.historic_barber) end as barber_name,
   count(*) as served,coalesce(sum(f.total_price_pence),0) as revenue_pence,
   round(coalesce(avg(f.total_price_pence),0))::bigint as average_pence
  from finished f left join public.staff_profiles b on b.id=f.served_staff_id and b.shop_id=target_shop
  group by f.served_staff_id,case when f.served_staff_id is null then f.historic_barber else '' end
 ), service_totals as (
  select coalesce(nullif(btrim(f.service_summary),''),'Unspecified service') as service,
  count(*) as served,coalesce(sum(f.total_price_pence),0) as revenue_pence
  from finished f group by 1
 ), day_totals as (
  select (f.report_time at time zone 'Europe/London')::date as day,count(*) as served,coalesce(sum(f.total_price_pence),0) as revenue_pence
  from finished f group by 1
 )
 select jsonb_build_object('from_date',from_date,'to_date',to_date,
  'overall',(select jsonb_build_object('bookings',count(*),'served',count(*) filter(where status='completed'),
   'cancelled',count(*) filter(where status='cancelled'),'no_show',count(*) filter(where status='no_show'),
   'active',count(*) filter(where status in ('waiting','called','serving')),
   'unique_registered',count(distinct customer_user_id) filter(where status='completed'),
   'revenue_pence',coalesce(sum(total_price_pence) filter(where status='completed'),0),
   'average_pence',round(coalesce(avg(total_price_pence) filter(where status='completed'),0))::bigint) from period),
  'barbers',(select coalesce(jsonb_agg(to_jsonb(t) order by t.served desc,t.barber_name),'[]'::jsonb) from barber_totals t),
  'services',(select coalesce(jsonb_agg(to_jsonb(t) order by t.served desc,t.service),'[]'::jsonb) from service_totals t),
  'days',(select coalesce(jsonb_agg(to_jsonb(t) order by t.day),'[]'::jsonb) from day_totals t)
 ) into data;return data;
end;
$$;
revoke all on function public.admin_barberz_stats(uuid,date,date) from PUBLIC,anon,authenticated;
grant execute on function public.admin_barberz_stats(uuid,date,date) to authenticated;
