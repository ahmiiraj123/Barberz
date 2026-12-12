-- Barberz database schema. Applied to project rbaavcndlqzlykjpvgut.
-- Run on a fresh Supabase project only. Uses Supabase Auth and Postgres RLS.
create extension if not exists pgcrypto;

create table if not exists public.shops (
  id uuid primary key default gen_random_uuid(),
  name text not null default 'Barberz Studio',
  slug text unique not null default 'barberz',
  bookings_open boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.shop_members (
  shop_id uuid not null references public.shops(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'admin' check (role in ('owner','admin','barber')),
  created_at timestamptz not null default now(),
  primary key (shop_id,user_id)
);
create table if not exists public.chairs (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  chair_number integer not null check (chair_number > 0),
  barber_name text not null default '',
  status text not null default 'idle' check (status in ('idle','busy','unavailable')),
  created_at timestamptz not null default now(),
  unique (shop_id,chair_number)
);
create table if not exists public.services (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  name text not null,
  description text not null default '',
  price_pence integer not null default 0 check (price_pence >= 0),
  duration_minutes integer not null default 20 check (duration_minutes > 0),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.shop_ticket_counters (
  shop_id uuid primary key references public.shops(id) on delete cascade,
  next_ticket integer not null default 1 check (next_ticket > 0)
);
create table if not exists public.appointments (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  ticket_number integer not null,
  customer_name text not null,
  customer_phone text not null default '',
  chair_id uuid references public.chairs(id) on delete set null,
  barber_name text not null default '',
  service_ids uuid[] not null default '{}',
  service_summary text not null default '',
  total_price_pence integer not null default 0 check (total_price_pence >= 0),
  estimated_duration_minutes integer not null default 20 check (estimated_duration_minutes > 0),
  status text not null default 'waiting' check (status in ('waiting','called','serving','completed','cancelled','no_show')),
  booked_by text not null default 'customer' check (booked_by in ('customer','admin')),
  created_at timestamptz not null default now(),
  called_at timestamptz,
  started_at timestamptz,
  completed_at timestamptz,
  unique (shop_id,ticket_number)
);
create index if not exists appointments_queue_idx on public.appointments(shop_id,status,ticket_number);
create index if not exists appointments_chair_idx on public.appointments(chair_id,status);

create or replace function public.is_shop_member(target_shop uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.shop_members where shop_id=target_shop and user_id=auth.uid());
$$;

create or replace function public.assign_ticket_number()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if exists(select 1 from public.appointments where id=new.id) then return new; end if;
  if new.booked_by='customer' and not exists(select 1 from public.shops where id=new.shop_id and bookings_open=true) then
    raise exception 'Bookings are currently closed';
  end if;
  insert into public.shop_ticket_counters(shop_id,next_ticket) values(new.shop_id,2)
  on conflict(shop_id) do update set next_ticket=public.shop_ticket_counters.next_ticket+1;
  select next_ticket-1 into new.ticket_number from public.shop_ticket_counters where shop_id=new.shop_id;
  return new;
end;
$$;
drop trigger if exists appointments_assign_ticket on public.appointments;
create trigger appointments_assign_ticket before insert on public.appointments
for each row execute function public.assign_ticket_number();

create or replace function public.claim_first_admin(target_shop uuid)
returns boolean language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'You must be signed in'; end if;
  perform pg_advisory_xact_lock(hashtext('barberz-first-admin-'||target_shop::text));
  if exists(select 1 from public.shop_members where shop_id=target_shop) then return false; end if;
  insert into public.shop_members(shop_id,user_id,role) values(target_shop,auth.uid(),'owner') on conflict do nothing;
  return found;
end;
$$;
grant execute on function public.claim_first_admin(uuid) to authenticated;

create or replace function public.create_public_booking(
  target_shop uuid, customer text, phone text, selected_services uuid[], preferred_chair uuid default null
)
returns table(appointment_id uuid,assigned_ticket integer)
language plpgsql security definer set search_path=public as $$
declare
  total_pence integer; total_minutes integer; summaries text; chosen_barber text:=''; new_id uuid; new_status text:='waiting';
begin
  if coalesce(trim(customer),'')='' then raise exception 'Customer name is required'; end if;
  if selected_services is null or cardinality(selected_services)=0 then raise exception 'Choose at least one service'; end if;
  if not exists(select 1 from public.shops where id=target_shop and bookings_open=true) then raise exception 'Bookings are currently closed'; end if;
  if preferred_chair is not null then
    select barber_name into chosen_barber from public.chairs where id=preferred_chair and shop_id=target_shop and status<>'unavailable';
    if not found then raise exception 'Selected barber is unavailable'; end if;
  else
    select c.id,c.barber_name into preferred_chair,chosen_barber
    from public.chairs c left join public.appointments a on a.chair_id=c.id and a.status in ('waiting','called','serving')
    where c.shop_id=target_shop and c.status<>'unavailable'
    group by c.id,c.chair_number,c.barber_name order by count(a.id),c.chair_number limit 1;
  end if;
  select sum(price_pence),sum(duration_minutes),string_agg(name,', ' order by name)
  into total_pence,total_minutes,summaries from public.services
  where shop_id=target_shop and active=true and id=any(selected_services);
  if total_pence is null or (select count(*) from public.services where shop_id=target_shop and active=true and id=any(selected_services))<>cardinality(selected_services) then
    raise exception 'One or more selected services are unavailable';
  end if;
  if preferred_chair is not null and not exists(select 1 from public.appointments where chair_id=preferred_chair and status in ('waiting','called','serving')) then new_status:='called'; end if;
  insert into public.appointments(shop_id,ticket_number,customer_name,customer_phone,chair_id,barber_name,service_ids,service_summary,total_price_pence,estimated_duration_minutes,status,booked_by)
  values(target_shop,1,trim(customer),coalesce(phone,''),preferred_chair,coalesce(chosen_barber,''),selected_services,summaries,total_pence,greatest(total_minutes,5),new_status,'customer')
  returning id,ticket_number into new_id,assigned_ticket;
  appointment_id:=new_id; return next;
end;
$$;
grant execute on function public.create_public_booking(uuid,text,text,uuid[],uuid) to anon,authenticated;

alter table public.shops enable row level security;
alter table public.shop_members enable row level security;
alter table public.chairs enable row level security;
alter table public.services enable row level security;
alter table public.shop_ticket_counters enable row level security;
alter table public.appointments enable row level security;

drop policy if exists "Public can view shops" on public.shops;
create policy "Public can view shops" on public.shops for select to anon,authenticated using(true);
drop policy if exists "Members manage shops" on public.shops;
create policy "Members manage shops" on public.shops for update to authenticated using(public.is_shop_member(id)) with check(public.is_shop_member(id));
drop policy if exists "Members view own membership" on public.shop_members;
create policy "Members view own membership" on public.shop_members for select to authenticated using(user_id=auth.uid() or public.is_shop_member(shop_id));
drop policy if exists "Public can view chairs" on public.chairs;
create policy "Public can view chairs" on public.chairs for select to anon,authenticated using(true);
drop policy if exists "Members manage chairs" on public.chairs;
create policy "Members manage chairs" on public.chairs for all to authenticated using(public.is_shop_member(shop_id)) with check(public.is_shop_member(shop_id));
drop policy if exists "Public can view active services" on public.services;
create policy "Public can view active services" on public.services for select to anon,authenticated using(active=true or public.is_shop_member(shop_id));
drop policy if exists "Members manage services" on public.services;
create policy "Members manage services" on public.services for all to authenticated using(public.is_shop_member(shop_id)) with check(public.is_shop_member(shop_id));
drop policy if exists "Members view appointments" on public.appointments;
create policy "Members view appointments" on public.appointments for select to authenticated using(public.is_shop_member(shop_id));
drop policy if exists "Members manage appointments" on public.appointments;
create policy "Members manage appointments" on public.appointments for update to authenticated using(public.is_shop_member(shop_id)) with check(public.is_shop_member(shop_id));
drop policy if exists "Members create admin appointments" on public.appointments;
create policy "Members create admin appointments" on public.appointments for insert to authenticated with check(public.is_shop_member(shop_id) and booked_by='admin');
drop policy if exists "Members manage ticket counters" on public.shop_ticket_counters;
create policy "Members manage ticket counters" on public.shop_ticket_counters for all to authenticated using(public.is_shop_member(shop_id)) with check(public.is_shop_member(shop_id));

drop view if exists public.public_queue;
create view public.public_queue as
select a.id,a.shop_id,a.ticket_number,a.chair_id,a.barber_name,a.service_summary,a.estimated_duration_minutes,a.status,a.created_at,a.called_at,a.started_at,a.completed_at,a.service_ids
from public.appointments a where a.status in ('waiting','called','serving');
grant select on public.public_queue to anon,authenticated;
grant select on public.shops,public.chairs,public.services to anon,authenticated;
grant insert on public.appointments to authenticated;
grant select,update,insert on public.appointments to authenticated;
grant usage on schema public to anon,authenticated;

insert into public.shops(name,slug) values('Barberz Studio','barberz') on conflict(slug) do nothing;
insert into public.shop_ticket_counters(shop_id,next_ticket) select id,1 from public.shops where slug='barberz' on conflict(shop_id) do nothing;
insert into public.chairs(shop_id,chair_number,barber_name,status)
select s.id,v.chair_number,v.barber_name,'idle' from public.shops s
cross join(values(1,'Barber 1'),(2,'Barber 2'),(3,'Barber 3')) as v(chair_number,barber_name)
where s.slug='barberz' on conflict(shop_id,chair_number) do nothing;
insert into public.services(shop_id,name,description,price_pence,duration_minutes)
select s.id,v.name,v.description,v.price_pence,v.duration_minutes from public.shops s
cross join(values('Standard haircut','Classic haircut',1500,20),('Skin fade','Fade haircut',2000,30),('Beard trim','Beard tidy and shape',1000,15),('Haircut + beard','Haircut and beard trim',2500,35)) as v(name,description,price_pence,duration_minutes)
where s.slug='barberz' and not exists(select 1 from public.services x where x.shop_id=s.id and x.name=v.name);


-- Customer lookup: ticket number alone loads booking status/details; phone remains required for edits/cancellation.
create or replace function public.customer_booking_details_by_ticket(target_ticket integer)
returns table(appointment_id uuid, ticket_number integer, customer_name text, customer_phone text, chair_id uuid, barber_name text, service_ids uuid[], service_summary text, total_price_pence integer, estimated_duration_minutes integer, status text, created_at timestamptz, called_at timestamptz, started_at timestamptz, completed_at timestamptz)
language sql security definer set search_path=public as $
  select a.id,a.ticket_number,a.customer_name,''::text,a.chair_id,a.barber_name,a.service_ids,a.service_summary,a.total_price_pence,a.estimated_duration_minutes,a.status,a.created_at,a.called_at,a.started_at,a.completed_at
  from public.appointments a join public.shops s on s.id=a.shop_id
  where s.slug='barberz' and a.ticket_number=target_ticket
  limit 1;
$;
revoke all on function public.customer_booking_details_by_ticket(integer) from public;
grant execute on function public.customer_booking_details_by_ticket(integer) to anon,authenticated;

-- Customer self-service: booking access is verified with the phone number used at booking.
create or replace function public.customer_booking_details(target_ticket integer, target_phone text)
returns table(appointment_id uuid, ticket_number integer, customer_name text, customer_phone text, chair_id uuid, barber_name text, service_ids uuid[], service_summary text, total_price_pence integer, estimated_duration_minutes integer, status text, created_at timestamptz, called_at timestamptz, started_at timestamptz, completed_at timestamptz)
language plpgsql security definer set search_path=public as $$
begin
  return query
  select a.id,a.ticket_number,a.customer_name,a.customer_phone,a.chair_id,a.barber_name,a.service_ids,a.service_summary,a.total_price_pence,a.estimated_duration_minutes,a.status,a.created_at,a.called_at,a.started_at,a.completed_at
  from public.appointments a join public.shops s on s.id=a.shop_id
  where s.slug='barberz' and a.ticket_number=target_ticket
    and regexp_replace(coalesce(a.customer_phone,''),'[^0-9]','','g') = regexp_replace(coalesce(target_phone,''),'[^0-9]','','g')
    and length(regexp_replace(coalesce(target_phone,''),'[^0-9]','','g')) >= 7;
end; $$;
revoke all on function public.customer_booking_details(integer,text) from public;
grant execute on function public.customer_booking_details(integer,text) to anon,authenticated;

create or replace function public.update_public_booking(target_ticket integer, target_phone text, selected_services uuid[], preferred_chair uuid default null)
returns table(appointment_id uuid, assigned_ticket integer)
language plpgsql security definer set search_path=public as $$
declare a public.appointments%rowtype; total_pence integer; total_minutes integer; summaries text; chosen_barber text;
begin
  if selected_services is null or cardinality(selected_services)=0 then raise exception 'Choose at least one service'; end if;
  select ap.* into a from public.appointments ap join public.shops s on s.id=ap.shop_id
  where s.slug='barberz' and ap.ticket_number=target_ticket
    and regexp_replace(coalesce(ap.customer_phone,''),'[^0-9]','','g')=regexp_replace(coalesce(target_phone,''),'[^0-9]','','g')
    and length(regexp_replace(coalesce(target_phone,''),'[^0-9]','','g'))>=7
  for update;
  if not found then raise exception 'Booking not found. Check your ticket number and phone number.'; end if;
  if a.status not in ('waiting','called') then raise exception 'This booking can no longer be edited'; end if;
  if preferred_chair is not null then
    select barber_name into chosen_barber from public.chairs where id=preferred_chair and shop_id=a.shop_id and status<>'unavailable';
    if not found then raise exception 'Selected barber is unavailable'; end if;
  else
    select c.id,c.barber_name into preferred_chair,chosen_barber from public.chairs c
    left join public.appointments x on x.chair_id=c.id and x.status in ('waiting','called','serving')
    where c.shop_id=a.shop_id and c.status<>'unavailable'
    group by c.id,c.chair_number,c.barber_name order by count(x.id),c.chair_number limit 1;
  end if;
  select sum(price_pence),sum(duration_minutes),string_agg(name,', ' order by name)
  into total_pence,total_minutes,summaries from public.services
  where shop_id=a.shop_id and active=true and id=any(selected_services);
  if total_pence is null or (select count(*) from public.services where shop_id=a.shop_id and active=true and id=any(selected_services))<>cardinality(selected_services) then
    raise exception 'One or more selected services are unavailable';
  end if;
  update public.appointments set chair_id=preferred_chair,barber_name=coalesce(chosen_barber,''),service_ids=selected_services,
    service_summary=summaries,total_price_pence=total_pence,estimated_duration_minutes=greatest(total_minutes,5),
    status=case when exists(select 1 from public.appointments x where x.chair_id=preferred_chair and x.id<>a.id and x.status in ('waiting','called','serving')) then 'waiting' else 'called' end,
    called_at=case when exists(select 1 from public.appointments x where x.chair_id=preferred_chair and x.id<>a.id and x.status in ('waiting','called','serving')) then null else now() end
  where id=a.id returning id,ticket_number into appointment_id,assigned_ticket;
  return next;
end; $$;
revoke all on function public.update_public_booking(integer,text,uuid[],uuid) from public;
grant execute on function public.update_public_booking(integer,text,uuid[],uuid) to anon,authenticated;

create or replace function public.cancel_public_booking(target_ticket integer, target_phone text)
returns boolean language plpgsql security definer set search_path=public as $$
declare n integer;
begin
  update public.appointments a set status='cancelled'
  from public.shops s
  where s.id=a.shop_id and s.slug='barberz' and a.ticket_number=target_ticket
    and regexp_replace(coalesce(a.customer_phone,''),'[^0-9]','','g')=regexp_replace(coalesce(target_phone,''),'[^0-9]','','g')
    and length(regexp_replace(coalesce(target_phone,''),'[^0-9]','','g'))>=7
    and a.status in ('waiting','called');
  get diagnostics n = row_count;
  if n=0 then raise exception 'Booking not found or can no longer be cancelled'; end if;
  return true;
end; $$;
revoke all on function public.cancel_public_booking(integer,text) from public;
grant execute on function public.cancel_public_booking(integer,text) to anon,authenticated;

-- Realtime refresh for chair, appointment, service and shop changes.
do $$ begin
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='appointments') then alter publication supabase_realtime add table public.appointments; end if;
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='chairs') then alter publication supabase_realtime add table public.chairs; end if;
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='services') then alter publication supabase_realtime add table public.services; end if;
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='shops') then alter publication supabase_realtime add table public.shops; end if;
end $$;
