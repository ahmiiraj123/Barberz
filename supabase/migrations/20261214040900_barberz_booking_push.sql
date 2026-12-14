-- Customer Web Push; subscriptions, endpoints, and delivery state are private.
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;
create schema if not exists bz_push_private;
revoke all on schema bz_push_private from public, anon, authenticated;

create table bz_push_private.subscriptions (
 id uuid primary key default gen_random_uuid(),
 booking_id uuid references public.appointments(id) on delete cascade,
 test_user uuid,
 endpoint text not null,
 p256dh text not null,
 auth_key text not null,
 expires_at timestamptz not null,
 created_at timestamptz not null default now(),
 check ((booking_id is null) <> (test_user is null))
);
create unique index bz_push_order_endpoint on bz_push_private.subscriptions(booking_id,endpoint) where booking_id is not null;
create unique index bz_push_test_endpoint on bz_push_private.subscriptions(test_user,endpoint) where test_user is not null;
create index bz_push_subscriptions_expire on bz_push_private.subscriptions(expires_at);

create table bz_push_private.jobs (
 id uuid primary key default gen_random_uuid(),
 subscription_id uuid not null references bz_push_private.subscriptions(id) on delete cascade,
 status text not null,
 created_at timestamptz not null default now(),
 next_at timestamptz not null default now(),
 lease_id uuid,
 lease_until timestamptz,
 attempts smallint not null default 0,
 done_at timestamptz
);
create unique index bz_push_once_per_status on bz_push_private.jobs(subscription_id,status) where status <> 'test';
create index bz_push_pending on bz_push_private.jobs(next_at,created_at) where done_at is null;
create table bz_push_private.proofs (
 booking_id uuid primary key references public.appointments(id) on delete cascade,
 token_hash bytea not null,
 expires_at timestamptz not null
);
alter table bz_push_private.proofs enable row level security;
alter table bz_push_private.subscriptions enable row level security;
alter table bz_push_private.jobs enable row level security;
revoke all on all tables in schema bz_push_private from public,anon,authenticated;

create function bz_push_private.valid_device(p_endpoint text,p_p256dh text,p_auth text)
returns boolean language sql immutable set search_path='' as $$
 select coalesce(
   char_length(p_endpoint) between 25 and 1800 and
   p_endpoint ~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.push\.apple\.com|[a-z0-9.-]+\.notify\.windows\.com)/[^[:space:]#]+$'
   and p_p256dh ~ '^B[A-Za-z0-9_-]{86}$' and p_auth ~ '^[A-Za-z0-9_-]{22}$',false)
$$;

create function bz_push_private.can_follow(b public.appointments, proof uuid)
returns boolean language sql stable set search_path='' as $$
 select b.customer_user_id=auth.uid() or (b.customer_user_id is null and proof is not null and exists(
  select 1 from bz_push_private.proofs q where q.booking_id=b.id and q.expires_at>now()
  and q.token_hash=pg_catalog.sha256(convert_to(proof::text,'UTF8'))
 ))
$$;

-- Create the exact same public booking, issuing a capability only for guest bookings.
create function public.create_public_booking_with_push(
 target_shop uuid, customer text, phone text, selected_services uuid[], preferred_chair uuid, claimed_reward_type text
)
returns table(appointment_id uuid, assigned_ticket integer, push_proof uuid)
language plpgsql security definer set search_path='' as $$
begin
 select b.appointment_id,b.assigned_ticket into strict appointment_id,assigned_ticket
 from public.create_public_booking(target_shop,customer,phone,selected_services,preferred_chair,claimed_reward_type) b;
 if auth.uid() is null then
  push_proof:=gen_random_uuid();
  insert into bz_push_private.proofs values(appointment_id,pg_catalog.sha256(convert_to(push_proof::text,'UTF8')),now()+interval '7 days');
 end if;
 return next;
end;
$$;
revoke all on function public.create_public_booking_with_push(uuid,text,text,uuid[],uuid,text) from public,anon,authenticated;
grant execute on function public.create_public_booking_with_push(uuid,text,text,uuid[],uuid,text) to anon,authenticated;

create function public.bz_push_public_key()
returns text language sql stable security definer set search_path='' as $$
 select decrypted_secret from vault.decrypted_secrets where name='bz_booking_push_vapid_public' limit 1
$$;
revoke all on function public.bz_push_public_key() from public,anon,authenticated;
grant execute on function public.bz_push_public_key() to anon,authenticated;

create function public.bz_push_watch(p_booking_id uuid,p_proof uuid,p_endpoint text,p_p256dh text,p_auth text)
returns boolean language plpgsql security definer set search_path='' as $$
declare b public.appointments%rowtype;
begin
 if not bz_push_private.valid_device(p_endpoint,p_p256dh,p_auth) then
  raise exception 'Unsupported push subscription.' using errcode='22023';
 end if;
 select * into b from public.appointments a where a.id=p_booking_id
  and a.status in ('waiting','called','serving')
  and a.created_at>now()-interval '7 days' and bz_push_private.can_follow(a,p_proof);
 if not found then raise exception 'This booking could not be verified.' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_booking_id::text,714023));
 if (select count(*) from bz_push_private.subscriptions where booking_id=p_booking_id and expires_at>now())>=8
  and not exists(select 1 from bz_push_private.subscriptions where booking_id=p_booking_id and endpoint=p_endpoint) then
  raise exception 'Too many devices are following this booking.' using errcode='22023';
 end if;
 insert into bz_push_private.subscriptions(booking_id,endpoint,p256dh,auth_key,expires_at)
 values(p_booking_id,p_endpoint,p_p256dh,p_auth,least(b.created_at+interval '7 days',now()+interval '7 days'))
 on conflict (booking_id,endpoint) where booking_id is not null do update
 set p256dh=excluded.p256dh,auth_key=excluded.auth_key,expires_at=excluded.expires_at;
 return true;
end;
$$;
revoke all on function public.bz_push_watch(uuid,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.bz_push_watch(uuid,uuid,text,text,text) to anon,authenticated;

create function public.bz_push_unwatch(p_booking_id uuid,p_proof uuid,p_endpoint text)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.appointments a where a.id=p_booking_id and bz_push_private.can_follow(a,p_proof)) then
  raise exception 'This booking could not be verified.' using errcode='42501';
 end if;
 delete from bz_push_private.subscriptions where booking_id=p_booking_id and endpoint=p_endpoint;
 return true;
end;
$$;
revoke all on function public.bz_push_unwatch(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.bz_push_unwatch(uuid,uuid,text) to anon,authenticated;

create function bz_push_private.kick()
returns void language plpgsql security definer set search_path='' as $$
declare k text;
begin
 if current_setting('bz.push_kicked',true)='1' then return; end if;
 select decrypted_secret into k from vault.decrypted_secrets where name='bz_booking_push_job_token' limit 1;
 if k is null or not exists(select 1 from bz_push_private.jobs where done_at is null and next_at<=now()
   and (lease_until is null or lease_until<=now()) and attempts<5 and created_at>now()-interval '25 minutes') then return; end if;
 perform set_config('bz.push_kicked','1',true);
 perform net.http_post(
  url:='https://rbaavcndlqzlykjpvgut.supabase.co/functions/v1/bz-booking-push',
  headers:=jsonb_build_object('content-type','application/json','x-bz-job-token',k),
  body:='{}'::jsonb,timeout_milliseconds:=15000);
exception when others then
 -- Delivery must never block or abort a real order/status change; Cron retries.
 return;
end;
$$;

create function public.bz_push_test(p_endpoint text,p_p256dh text,p_auth text)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); sub_id uuid;
begin
 if actor is null or not exists(select 1 from public.shop_members m join public.shops s on s.id=m.shop_id
   where s.slug='barberz' and m.user_id=actor and m.role in ('owner','admin')) then
  raise exception 'Owner or administrator access is required.' using errcode='42501';
 end if;
 if not bz_push_private.valid_device(p_endpoint,p_p256dh,p_auth) then
  raise exception 'Unsupported push subscription.' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,714014));
 if exists(select 1 from bz_push_private.jobs j join bz_push_private.subscriptions d on d.id=j.subscription_id
   where d.test_user=actor and j.created_at>now()-interval '30 seconds') then
  raise exception 'Wait 30 seconds before sending another test.' using errcode='22023';
 end if;
 insert into bz_push_private.subscriptions(test_user,endpoint,p256dh,auth_key,expires_at)
 values(actor,p_endpoint,p_p256dh,p_auth,now()+interval '10 minutes')
 on conflict (test_user,endpoint) where test_user is not null do update
 set p256dh=excluded.p256dh,auth_key=excluded.auth_key,expires_at=excluded.expires_at returning id into sub_id;
 insert into bz_push_private.jobs(subscription_id,status) values(sub_id,'test');
 perform bz_push_private.kick();
 return true;
end;
$$;
revoke all on function public.bz_push_test(text,text,text) from public,anon,authenticated;
grant execute on function public.bz_push_test(text,text,text) to authenticated;

create function bz_push_private.queue_status()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status is not distinct from old.status
   or new.status not in ('called','serving','completed','cancelled','no_show') then return new; end if;
 insert into bz_push_private.jobs(subscription_id,status)
 select s.id,new.status from bz_push_private.subscriptions s
 where s.booking_id=new.id and s.expires_at>now()
 on conflict do nothing;
 if found then perform bz_push_private.kick(); end if;
 return new;
exception when others then
 -- Fail open for ordering, not for push delivery.
 return new;
end;
$$;
create function bz_push_private.reset_owner() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.customer_user_id is distinct from old.customer_user_id then
  delete from bz_push_private.proofs where booking_id=new.id;
  delete from bz_push_private.subscriptions where booking_id=new.id;
 end if;
 return new;
end $$;
create trigger bz_00_push_reset_owner after update of customer_user_id on public.appointments for each row execute function bz_push_private.reset_owner();
create trigger bz_push_booking_status_changed after update of status on public.appointments for each row execute function bz_push_private.queue_status();

create function public.bz_push_claim(p_job_token text,p_limit integer default 12)
returns jsonb language plpgsql security definer set search_path='' as $$
declare k text; v_pub text; v_priv text; result jsonb;
begin
 select decrypted_secret into k from vault.decrypted_secrets where name='bz_booking_push_job_token' limit 1;
 if k is null or p_job_token is null or k<>p_job_token then raise exception 'Not authorised' using errcode='42501'; end if;
 select decrypted_secret into v_pub from vault.decrypted_secrets where name='bz_booking_push_vapid_public' limit 1;
 select decrypted_secret into v_priv from vault.decrypted_secrets where name='bz_booking_push_vapid_private' limit 1;
 if v_pub is null or v_priv is null then raise exception 'Delivery is not configured.'; end if;
 with selection as (
  select j.id from bz_push_private.jobs j
  join bz_push_private.subscriptions s on s.id=j.subscription_id
  left join public.appointments o on o.id=s.booking_id
  where j.done_at is null and j.next_at<=now() and (j.lease_until is null or j.lease_until<=now())
   and j.attempts<5 and j.created_at>now()-interval '25 minutes' and s.expires_at>now()
   and (j.status='test' or o.status=j.status)
  order by j.next_at,j.created_at limit least(20,greatest(1,coalesce(p_limit,12))) for update of j skip locked
 ), claimed as (
  update bz_push_private.jobs j set lease_id=gen_random_uuid(),lease_until=now()+interval '50 seconds',attempts=j.attempts+1
  from selection a where j.id=a.id returning j.*
 )
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',j.id,'lease',j.lease_id,'status',j.status,'endpoint',s.endpoint,'p256dh',s.p256dh,'auth',s.auth_key,
  'booking_id',s.booking_id,'ticket_number',o.ticket_number
 )), '[]'::jsonb)
 into result from claimed j join bz_push_private.subscriptions s on s.id=j.subscription_id left join public.appointments o on o.id=s.booking_id;
 return jsonb_build_object('public_key',v_pub,'private_key',v_priv,'jobs',result);
end;
$$;
revoke all on function public.bz_push_claim(text,integer) from public,anon,authenticated;
grant execute on function public.bz_push_claim(text,integer) to service_role;

create function public.bz_push_finish(p_id uuid,p_lease uuid,p_result text)
returns void language plpgsql security definer set search_path='' as $$
declare s_id uuid;
begin
 if p_result is null or p_result not in ('ok','drop','gone','retry') then raise exception 'Invalid delivery result.' using errcode='22023'; end if;
 if p_result='gone' then
  select subscription_id into s_id from bz_push_private.jobs where id=p_id and lease_id=p_lease and done_at is null;
  if found then delete from bz_push_private.subscriptions where id=s_id; end if;
 elsif p_result='retry' then
  update bz_push_private.jobs
  set lease_id=null,lease_until=null,next_at=now()+make_interval(secs=>least(480,20*(1<<attempts))),
      done_at=case when attempts>=5 then now() else null end
  where id=p_id and lease_id=p_lease and done_at is null;
 else
  update bz_push_private.jobs set done_at=now(),lease_id=null,lease_until=null where id=p_id and lease_id=p_lease and done_at is null;
 end if;
end;
$$;
revoke all on function public.bz_push_finish(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.bz_push_finish(uuid,uuid,text) to service_role;

-- Catch interrupted deliveries and expire old subscriptions. These run even when all customer tabs are closed.
select cron.schedule('bz-booking-push-retry','* * * * *',$job$select bz_push_private.kick()$job$);
select cron.schedule('bz-booking-push-retention','13 * * * *',$job$
 delete from bz_push_private.subscriptions where expires_at<now();
 delete from bz_push_private.proofs where expires_at<now();
 delete from bz_push_private.jobs where created_at<now()-interval '2 days'
$job$);
