-- Additive private outbox. No customer history is backfilled and the integration is off by default.
create schema if not exists bz_wa_private;
revoke all on schema bz_wa_private from public,anon,authenticated;
create table if not exists bz_wa_private.config(singleton boolean primary key default true check(singleton),enabled boolean not null default false,installed_at timestamptz not null default now());
insert into bz_wa_private.config(singleton) values(true) on conflict do nothing;
create table if not exists bz_wa_private.consent(booking_id uuid primary key references public.appointments(id) on delete cascade,phone text not null check(phone ~ '^447[0-9]{9}$'),raw_phone text not null,customer_user_id uuid,proof_nonce uuid unique not null,consented_at timestamptz not null default now(),revoked_at timestamptz);
create table if not exists bz_wa_private.jobs(id uuid primary key default gen_random_uuid(),booking_id uuid not null references bz_wa_private.consent(booking_id) on delete cascade,event text not null check(event in ('confirmed','approaching','called','changed','cancelled','completed')),created_at timestamptz not null default now(),attempted_at timestamptz,finished_at timestamptz,result text check(result in ('accepted','uncertain','rejected')),unique(booking_id,event));
alter table bz_wa_private.config enable row level security;
alter table bz_wa_private.consent enable row level security;
alter table bz_wa_private.jobs enable row level security;
revoke all on all tables in schema bz_wa_private from public,anon,authenticated;
create or replace function public.bz_wa_record_consent(p_booking uuid,p_verified_phone text,p_raw_phone text,p_nonce uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare a public.appointments; t timestamptz; existing bz_wa_private.consent;
begin
 select installed_at into t from bz_wa_private.config where singleton;
 select b.* into a from public.appointments b join public.shops s on s.id=b.shop_id where b.id=p_booking and s.slug='barberz' and b.created_at>=t and b.status in ('waiting','called','serving') and b.phone_verified and b.customer_phone=p_raw_phone for update of b;
 if not found or p_verified_phone !~ '^447[0-9]{9}$' or p_verified_phone ~ '^447700900[0-9]{3}$' or p_nonce is null then return false; end if;
 -- The edge function independently validates ownership, OTP receipt and normalized phone before invoking.
 insert into bz_wa_private.consent(booking_id,phone,raw_phone,customer_user_id,proof_nonce) values(a.id,p_verified_phone,p_raw_phone,a.customer_user_id,p_nonce) on conflict do nothing;
 select * into existing from bz_wa_private.consent where booking_id=a.id;
 if not found or existing.revoked_at is not null or existing.phone<>p_verified_phone or existing.customer_user_id is distinct from a.customer_user_id or existing.raw_phone<>p_raw_phone then return false; end if;
 insert into bz_wa_private.jobs(booking_id,event) values(a.id,'confirmed') on conflict do nothing;
 if a.status='called' then insert into bz_wa_private.jobs(booking_id,event) values(a.id,'called') on conflict do nothing; end if;
 return true;
end $$;
revoke all on function public.bz_wa_record_consent(uuid,text,text,uuid) from public,anon,authenticated;
grant execute on function public.bz_wa_record_consent(uuid,text,text,uuid) to service_role;
create or replace function public.bz_wa_stop(p_booking uuid,p_proof uuid) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.appointments a join public.shops s on s.id=a.shop_id where a.id=p_booking and s.slug='barberz' and bz_push_private.can_follow(a,p_proof)) then raise exception 'Not authorized' using errcode='42501';end if;
 update bz_wa_private.consent set revoked_at=coalesce(revoked_at,now()) where booking_id=p_booking;
 return true;
end $$;
revoke all on function public.bz_wa_stop(uuid,uuid) from public,anon,authenticated;
grant execute on function public.bz_wa_stop(uuid,uuid) to anon,authenticated;
create or replace function bz_wa_private.on_appointment() returns trigger language plpgsql security definer set search_path='' as $$
declare e text;
begin
 if new.customer_phone is distinct from old.customer_phone or new.customer_user_id is distinct from old.customer_user_id or not new.phone_verified then
  update bz_wa_private.consent set revoked_at=coalesce(revoked_at,now()) where booking_id=new.id;return new;
 end if;
 if new.status is distinct from old.status and new.status in ('called','cancelled','completed') then e=new.status;
 elsif new.status in ('waiting','called') and (new.chair_id is distinct from old.chair_id or new.service_ids is distinct from old.service_ids) then e='changed';end if;
 if e is not null then insert into bz_wa_private.jobs(booking_id,event) select c.booking_id,e from bz_wa_private.consent c where c.booking_id=new.id and c.revoked_at is null on conflict do nothing;end if;
 return new;
exception when others then return new; -- notifications cannot block bookings
end $$;
revoke all on function bz_wa_private.on_appointment() from public,anon,authenticated;
create trigger bz_wa_appointment_change after update on public.appointments for each row execute function bz_wa_private.on_appointment();
-- Service role only. Claiming is a durable one-attempt decision even after a worker crash.
create or replace function public.bz_wa_claim(p_limit integer default 5) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not exists(select 1 from bz_wa_private.config where singleton and enabled) then return '[]'::jsonb;end if;
 insert into bz_wa_private.jobs(booking_id,event)
 select c.booking_id,'approaching' from bz_wa_private.consent c join public.appointments a on a.id=c.booking_id
 where c.revoked_at is null and a.phone_verified and a.customer_phone=c.raw_phone and a.customer_user_id is not distinct from c.customer_user_id and a.status='waiting' and bz_push_private.queue_alert_signals(a,now())='queue_approaching' on conflict do nothing;
 with candidates as (select j.id from bz_wa_private.jobs j join bz_wa_private.consent c on c.booking_id=j.booking_id join public.appointments a on a.id=c.booking_id where j.attempted_at is null and j.created_at>now()-interval '15 minutes' and c.revoked_at is null and a.phone_verified and a.customer_phone=c.raw_phone and a.customer_user_id is not distinct from c.customer_user_id and (j.event='confirmed' and a.status in ('waiting','called','serving') or j.event in ('approaching','changed') and a.status='waiting' or j.event=a.status) order by j.created_at,j.id limit least(5,greatest(1,coalesce(p_limit,5))) for update of j skip locked), claim as (update bz_wa_private.jobs j set attempted_at=now() from candidates d where d.id=j.id returning j.*)
 select coalesce(jsonb_agg(jsonb_build_object('eventId',j.id,'event',j.event,'phone',c.phone,'ticket',a.ticket_number)),'[]'::jsonb) into result from claim j join bz_wa_private.consent c on c.booking_id=j.booking_id join public.appointments a on a.id=j.booking_id;
 return result;
end $$;
revoke all on function public.bz_wa_claim(integer) from public,anon,authenticated;
grant execute on function public.bz_wa_claim(integer) to service_role;
create or replace function public.bz_wa_finish(p_id uuid,p_result text) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if p_result not in ('accepted','uncertain','rejected') then return false;end if;
 update bz_wa_private.jobs set result=p_result,finished_at=now() where id=p_id and attempted_at is not null and finished_at is null;
 return found;
end $$;
revoke all on function public.bz_wa_finish(uuid,text) from public,anon,authenticated;
grant execute on function public.bz_wa_finish(uuid,text) to service_role;
-- Job runner: wake only for actual pending recent events or opted-in waiting visits.
-- Activate the config and create the named Vault secret only after a safe test.
create or replace function bz_wa_private.kick() returns void language plpgsql security definer set search_path='' as $$
declare k text;
begin
 if not exists(select 1 from bz_wa_private.config where singleton and enabled) then return;end if;
 if not exists(select 1 from bz_wa_private.jobs j join bz_wa_private.consent c on c.booking_id=j.booking_id where j.attempted_at is null and j.created_at>now()-interval '15 minutes' and c.revoked_at is null) and not exists(select 1 from bz_wa_private.consent c join public.appointments a on a.id=c.booking_id where c.revoked_at is null and a.status='waiting' and a.created_at>now()-interval '6 hours' and not exists(select 1 from bz_wa_private.jobs j where j.booking_id=c.booking_id and j.event='approaching') and bz_push_private.queue_alert_signals(a,now())='queue_approaching') then return;end if;
 select decrypted_secret into k from vault.decrypted_secrets where name='bz_wa_job_token' limit 1;
 if k is null or length(k)<32 then return;end if;
 perform net.http_post(url:='https://rbaavcndlqzlykjpvgut.supabase.co/functions/v1/bz-whatsapp-notify',headers:=jsonb_build_object('Content-Type','application/json','x-bz-wa-job-token',k),body:='{}'::jsonb,timeout_milliseconds:=30000);
exception when others then return;
end $$;
revoke all on function bz_wa_private.kick() from public,anon,authenticated;
-- Schedule only upon explicit activation after secret setup and verified test.
