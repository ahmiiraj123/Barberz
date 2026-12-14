create or replace function public.bz_push_watch(p_booking_id uuid,p_proof uuid,p_endpoint text,p_p256dh text,p_auth text)
returns boolean language plpgsql security definer set search_path='' as $$
declare b public.appointments%rowtype; subscription uuid;
begin
 if not bz_push_private.valid_device(p_endpoint,p_p256dh,p_auth) then
  raise exception 'Unsupported push subscription.' using errcode='22023';
 end if;
 select * into b from public.appointments a where a.id=p_booking_id
  and a.status in ('waiting','called','serving')
  and a.created_at>now()-interval '7 days' and bz_push_private.can_follow(a,p_proof) for update;
 if not found then raise exception 'This booking could not be verified.' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_booking_id::text,714023));
 if (select count(*) from bz_push_private.subscriptions where booking_id=p_booking_id and expires_at>now())>=8
  and not exists(select 1 from bz_push_private.subscriptions where booking_id=p_booking_id and endpoint=p_endpoint) then
  raise exception 'Too many devices are following this booking.' using errcode='22023';
 end if;
 insert into bz_push_private.subscriptions(booking_id,endpoint,p256dh,auth_key,expires_at)
 values(p_booking_id,p_endpoint,p_p256dh,p_auth,least(b.created_at+interval '7 days',now()+interval '7 days'))
 on conflict (booking_id,endpoint) where booking_id is not null do update
 set p256dh=excluded.p256dh,auth_key=excluded.auth_key,expires_at=excluded.expires_at returning id into subscription;
 if b.status='called' then
  insert into bz_push_private.jobs(subscription_id,status) values(subscription,'called') on conflict do nothing;
  if found then perform bz_push_private.kick(); end if;
 end if;
 return true;
end;
$$;
