create schema if not exists bz_presence_private;
revoke all on schema bz_presence_private from public,anon,authenticated;
create table if not exists bz_presence_private.config(shop_id uuid primary key references public.shops(id) on delete cascade,lat double precision not null check(lat between -90 and 90),lng double precision not null check(lng between -180 and 180),radius integer not null check(radius between 25 and 150), enabled boolean not null default false);
create table if not exists bz_presence_private.latest(booking_id uuid primary key references public.appointments(id) on delete cascade, status text not null check(status in ('inside','outside','unknown')), checked_at timestamptz not null default now());
alter table bz_presence_private.config enable row level security;
alter table bz_presence_private.latest enable row level security;
revoke all on all tables in schema bz_presence_private from public,anon,authenticated;
create or replace function bz_presence_private.allowed_booking(b uuid,proof uuid) returns uuid language sql stable security definer set search_path='' as $$
select a.shop_id from public.appointments a where a.id=b and a.status in ('waiting','called','serving') and (
(a.customer_user_id is not null and a.customer_user_id=auth.uid())
or (a.customer_user_id is null and proof is not null and exists(select 1 from bz_push_private.proofs p where p.booking_id=a.id and p.expires_at>now() and p.token_hash=pg_catalog.sha256(pg_catalog.convert_to(proof::text,'UTF8'))))) $$;
revoke all on function bz_presence_private.allowed_booking(uuid,uuid) from public,anon,authenticated;
create or replace function public.bz_presence_config(b uuid,proof uuid default null) returns jsonb language sql stable security definer set search_path='' as $$
select jsonb_build_object('lat',c.lat,'lng',c.lng,'radius',c.radius) from bz_presence_private.config c where c.enabled and c.shop_id=bz_presence_private.allowed_booking(b,proof) $$;
create or replace function public.bz_presence_send(b uuid,proof uuid, reported text) returns boolean language plpgsql security definer set search_path='' as $$
declare sid uuid:=bz_presence_private.allowed_booking(b,proof);
begin
 if sid is null then return false;end if;
 if reported='clear' then delete from bz_presence_private.latest where booking_id=b;return true;end if;
 if reported is null or reported not in ('inside','outside','unknown') or not exists(select 1 from bz_presence_private.config where shop_id=sid and enabled) then return false;end if;
 insert into bz_presence_private.latest(booking_id,status,checked_at) values(b,reported,now()) on conflict(booking_id) do update set status=excluded.status,checked_at=excluded.checked_at;
 return true;
end $$;
create or replace function public.bz_presence_shop_config(sid uuid) returns jsonb language sql stable security definer set search_path='' as $$
select jsonb_build_object('lat',c.lat,'lng',c.lng,'radius',c.radius,'enabled',c.enabled) from bz_presence_private.config c where c.shop_id=sid and exists(select 1 from public.shop_members m where m.shop_id=sid and m.user_id=auth.uid() and m.role in ('owner','admin')) $$;
create or replace function public.bz_presence_setup(sid uuid,latitude double precision,longitude double precision,radius_m integer,enable_sharing boolean) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.shop_members m where m.shop_id=sid and m.user_id=auth.uid() and m.role in ('owner','admin')) then return false;end if;
 insert into bz_presence_private.config(shop_id,lat,lng,radius,enabled) values(sid,latitude,longitude,radius_m,enable_sharing)
 on conflict(shop_id) do update set lat=excluded.lat,lng=excluded.lng,radius=excluded.radius,enabled=excluded.enabled;
 delete from bz_presence_private.latest x using public.appointments a where x.booking_id=a.id and a.shop_id=sid;
 return true;
end $$;
create or replace function public.bz_presence_staff(sid uuid) returns table(booking_id uuid,status text,checked_at timestamptz) language sql stable security definer set search_path='' as $$
select x.booking_id,x.status,x.checked_at from bz_presence_private.latest x join public.appointments a on a.id=x.booking_id
 join bz_presence_private.config c on c.shop_id=a.shop_id and c.enabled
 where a.shop_id=sid and a.status in ('waiting','called','serving') and x.checked_at > now()-interval '150 seconds'
 and exists(select 1 from public.shop_members m where m.shop_id=sid and m.user_id=auth.uid()) $$;
revoke all on function public.bz_presence_config(uuid,uuid),public.bz_presence_send(uuid,uuid,text),public.bz_presence_shop_config(uuid),public.bz_presence_setup(uuid,double precision,double precision,integer,boolean),public.bz_presence_staff(uuid) from public;
grant execute on function public.bz_presence_config(uuid,uuid),public.bz_presence_send(uuid,uuid,text) to anon,authenticated;
grant execute on function public.bz_presence_shop_config(uuid),public.bz_presence_setup(uuid,double precision,double precision,integer,boolean),public.bz_presence_staff(uuid) to authenticated;
create or replace function bz_presence_private.cleanup() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status not in ('waiting','called','serving') or new.customer_user_id is distinct from old.customer_user_id then delete from bz_presence_private.latest where booking_id=new.id;end if;
 return new;
end $$;
revoke all on function bz_presence_private.cleanup() from public,anon,authenticated;
drop trigger if exists bz_presence_cleanup on public.appointments;
create trigger bz_presence_cleanup after update of status,customer_user_id on public.appointments for each row execute function bz_presence_private.cleanup();
