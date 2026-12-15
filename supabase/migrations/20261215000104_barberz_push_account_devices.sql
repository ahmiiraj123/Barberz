create table if not exists bz_push_private.account_devices(
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) on delete cascade,
 session_id uuid not null references auth.sessions(id) on delete cascade,
 endpoint text not null unique,p256dh text not null,auth_key text not null
);
alter table bz_push_private.account_devices enable row level security;
revoke all on bz_push_private.account_devices from public,anon,authenticated;
alter table bz_push_private.subscriptions add column if not exists account_device_id uuid references bz_push_private.account_devices(id) on delete cascade;
create index if not exists bz_push_account_device_subscriptions_idx on bz_push_private.subscriptions(account_device_id) where account_device_id is not null;
create or replace function bz_push_private.attach_account_devices(p_booking uuid,p_account uuid) returns void language sql security definer set search_path='' as $$
 insert into bz_push_private.subscriptions(booking_id,endpoint,p256dh,auth_key,expires_at,account_device_id)
 select a.id,d.endpoint,d.p256dh,d.auth_key,greatest(a.created_at+interval '7 days',now()+interval '1 day'),d.id
 from public.appointments a join bz_push_private.account_devices d on d.user_id=a.customer_user_id
 join public.shops s on s.id=a.shop_id
 where a.id=p_booking and a.customer_user_id=p_account and s.slug='barberz' and a.status in ('waiting','called','serving')
 on conflict (booking_id,endpoint) where booking_id is not null do update
 set p256dh=excluded.p256dh,auth_key=excluded.auth_key,expires_at=excluded.expires_at,account_device_id=excluded.account_device_id;
$$;
revoke all on function bz_push_private.attach_account_devices(uuid,uuid) from public,anon,authenticated;
create or replace function bz_push_private.follow_owned_booking() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.customer_user_id is not null and new.status in ('waiting','called','serving') then
  perform bz_push_private.attach_account_devices(new.id,new.customer_user_id);
 end if;
 return new;
exception when others then
 return new;
end $$;
revoke all on function bz_push_private.follow_owned_booking() from public,anon,authenticated;
drop trigger if exists bz_zz_push_follow_owned on public.appointments;
create trigger bz_zz_push_follow_owned after insert or update of customer_user_id on public.appointments for each row execute function bz_push_private.follow_owned_booking();
create or replace function public.bz_push_account_enable(p_endpoint text,p_p256dh text,p_auth text) returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); sid uuid; row_id uuid;
begin
 sid:=nullif(auth.jwt()->>'session_id','')::uuid;
 if actor is null or sid is null or not exists(select 1 from auth.sessions where id=sid and user_id=actor) then return false;end if;
 if not bz_push_private.valid_device(p_endpoint,p_p256dh,p_auth) then return false;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_endpoint,71324));
 delete from bz_push_private.subscriptions d using public.appointments a where d.endpoint=p_endpoint and d.booking_id=a.id and a.customer_user_id is not null and a.customer_user_id<>actor;
 delete from bz_push_private.account_devices where endpoint=p_endpoint and (user_id<>actor or session_id<>sid);
 insert into bz_push_private.account_devices(user_id,session_id,endpoint,p256dh,auth_key) values(actor,sid,p_endpoint,p_p256dh,p_auth)
 on conflict(endpoint) do update set p256dh=excluded.p256dh,auth_key=excluded.auth_key;
 for row_id in select a.id from public.appointments a join public.shops s on s.id=a.shop_id where s.slug='barberz' and a.customer_user_id=actor and a.status in ('waiting','called','serving') loop
   perform bz_push_private.attach_account_devices(row_id,actor);
 end loop;
 return true;
end $$;
create or replace function public.bz_push_account_disable(p_endpoint text) returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
 if actor is null or p_endpoint is null then return false;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_endpoint,71324));
 delete from bz_push_private.subscriptions d using public.appointments a where d.endpoint=p_endpoint and d.booking_id=a.id and a.customer_user_id=actor;
 delete from bz_push_private.account_devices where endpoint=p_endpoint and user_id=actor;
 return true;
end $$;
revoke all on function public.bz_push_account_enable(text,text,text),public.bz_push_account_disable(text) from public,anon;
grant execute on function public.bz_push_account_enable(text,text,text),public.bz_push_account_disable(text) to authenticated;
