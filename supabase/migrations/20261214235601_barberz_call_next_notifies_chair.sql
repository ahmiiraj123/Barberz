CREATE OR REPLACE FUNCTION public.bz_push_claim(p_job_token text, p_limit integer DEFAULT 12)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  'booking_id',s.booking_id,'ticket_number',o.ticket_number,'chair_number',c.chair_number
 )), '[]'::jsonb)
 into result from claimed j join bz_push_private.subscriptions s on s.id=j.subscription_id left join public.appointments o on o.id=s.booking_id left join public.chairs c on c.id=o.chair_id and c.shop_id=o.shop_id;
 return jsonb_build_object('public_key',v_pub,'private_key',v_priv,'jobs',result);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.bz_push_watch(p_booking_id uuid, p_proof uuid, p_endpoint text, p_p256dh text, p_auth text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

 return true;
end;
$function$
;
CREATE OR REPLACE FUNCTION bz_push_private.queue_status()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if new.status is not distinct from old.status
   or new.status not in ('serving','completed','cancelled','no_show') then return new; end if;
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
$function$
;
create or replace function public.bz_call_chair_ticket(chair uuid,booking uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.chairs%rowtype; b public.appointments%rowtype; sent integer;
begin
 select x.* into c from public.chairs x join public.shops s on s.id=x.shop_id where x.id=chair and s.slug='barberz' and exists(select 1 from public.shop_members m where m.shop_id=x.shop_id and m.user_id=auth.uid()) for update of x;
 if not found then raise exception using errcode='42501',message='Staff access required.';end if;
 if c.status='unavailable' then raise exception 'This chair is unavailable.';end if;
 select a.* into b from public.appointments a where a.id=booking and a.shop_id=c.shop_id for update;
 if not found or b.status not in ('waiting','called') or (b.chair_id is not null and b.chair_id<>c.id)
 or (b.status='called' and b.chair_id is distinct from c.id)
 or exists(select 1 from public.appointments a where a.shop_id=c.shop_id and a.chair_id=c.id and a.id<>b.id and a.status in ('called','serving'))
 or (b.chair_id is null and exists(select 1 from public.appointments a where a.shop_id=c.shop_id and a.chair_id=c.id and a.status='waiting'))
 or (b.chair_id=c.id and b.status='waiting' and exists(select 1 from public.appointments a where a.shop_id=c.shop_id and a.chair_id=c.id and a.status='waiting' and a.ticket_number<b.ticket_number))
 then raise exception 'The queue changed. Check the ticket and try again.';end if;
 if b.status='waiting' then
  update public.appointments set chair_id=c.id,barber_name=coalesce(c.barber_name,''),status='called',called_at=now() where id=b.id;
 end if;
 insert into bz_push_private.jobs(subscription_id,status)
 select d.id,'called' from bz_push_private.subscriptions d where d.booking_id=b.id and d.expires_at>now()
 on conflict do nothing;
 get diagnostics sent=row_count;
 if sent>0 then perform bz_push_private.kick();end if;
 return jsonb_build_object('called',true,'queued',sent);
end $$;
revoke all on function public.bz_call_chair_ticket(uuid,uuid) from public,anon;
grant execute on function public.bz_call_chair_ticket(uuid,uuid) to authenticated;
