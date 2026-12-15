alter table bz_push_private.subscriptions
  add column if not exists queue_alerts boolean not null default false,
  add column if not exists approaching_queued boolean not null default false,
  add column if not exists delay_queued boolean not null default false;

create or replace function public.bz_booking_queue_alerts(
  p_booking_id uuid,p_proof uuid,p_endpoint text,p_enabled boolean default null
) returns boolean language plpgsql security definer set search_path='' as $fn$
declare result boolean;
begin
 if not exists(select 1 from public.appointments a where a.id=p_booking_id
     and a.status='waiting' and bz_push_private.can_follow(a,p_proof)) then
   raise exception 'This waiting booking could not be verified.' using errcode='42501';
 end if;
 if p_enabled is not null then
   update bz_push_private.subscriptions s set queue_alerts=p_enabled
    where s.booking_id=p_booking_id and s.endpoint=p_endpoint and s.expires_at>now()
    returning queue_alerts into result;
   if not found then raise exception 'Enable booking alerts on this device first.' using errcode='22023'; end if;
 else
   select queue_alerts into result from bz_push_private.subscriptions s
    where s.booking_id=p_booking_id and s.endpoint=p_endpoint and s.expires_at>now();
 end if;
 return coalesce(result,false);
end
$fn$;
revoke all on function public.bz_booking_queue_alerts(uuid,uuid,text,boolean) from public;
grant execute on function public.bz_booking_queue_alerts(uuid,uuid,text,boolean) to anon,authenticated;

-- Conservative: only a particular assigned, on-shift barber's next booking can
-- be 'approaching'. For Any barber, any eligible chair can qualify; no ETA is promised.
create or replace function bz_push_private.queue_alert_signals(b public.appointments, at_time timestamptz)
returns text language sql stable security definer set search_path='' as $fn$
 with chairs as (
   select c.id,c.staff_id,
     c.status in ('idle','busy') and sp.is_active and sp.archived_at is null
       and barberz_private.barber_shift_state(c.staff_id,at_time)='available' as available,
     now_serving.status as current_status,
     (now_serving.started_at + make_interval(mins=>greatest(5,coalesce(now_serving.estimated_duration_minutes,20))+10))<=at_time as running_late
   from public.chairs c
   join public.staff_profiles sp on sp.id=c.staff_id and sp.shop_id=b.shop_id
   left join lateral (
     select a.status,a.started_at,a.estimated_duration_minutes from public.appointments a
       where a.shop_id=b.shop_id and a.chair_id=c.id and a.status in ('called','serving')
       order by (a.status='serving') desc,a.created_at limit 1
   ) now_serving on true
   where c.shop_id=b.shop_id
    and (case when b.requested_staff_id is not null then c.staff_id=b.requested_staff_id
              when b.chair_id is not null then c.id=b.chair_id else true end)
 ), candidates as (
   select c.*,not exists (
     select 1 from public.appointments ahead
      where ahead.shop_id=b.shop_id and ahead.status='waiting'
      and (ahead.created_at,ahead.ticket_number,ahead.id)<(b.created_at,b.ticket_number,b.id)
      and (
        ahead.requested_staff_id=c.staff_id or
        (ahead.requested_staff_id is null and (ahead.chair_id is null or ahead.chair_id=c.id))
      )
   ) as first_in_line from chairs c
 )
 select case when b.status<>'waiting' then null
   when b.created_at<=at_time-interval '10 minutes' and (
     not exists(select 1 from candidates where available)
     or not exists(select 1 from candidates where available and running_late is not true)
   ) then 'queue_delay'
   when exists(select 1 from candidates where available and first_in_line
     and (current_status is null or current_status='serving') and running_late is not true)
     then 'queue_approaching'
   else null end
$fn$;
revoke all on function bz_push_private.queue_alert_signals(public.appointments,timestamptz) from public, anon, authenticated;

create or replace function bz_push_private.enqueue_queue_alerts()
returns integer language plpgsql security definer set search_path='' as $fn$
declare total integer;
begin
 with subscribed as materialized (
   select s.id,s.approaching_queued,s.delay_queued,bz_push_private.queue_alert_signals(a,now()) as signal
   from bz_push_private.subscriptions s join public.appointments a on a.id=s.booking_id
   where s.queue_alerts and s.expires_at>now() and a.status='waiting'
     and not (s.approaching_queued and s.delay_queued)
 ), marked as (
   update bz_push_private.subscriptions s
   set approaching_queued=s.approaching_queued or x.signal='queue_approaching',
       delay_queued=s.delay_queued or x.signal='queue_delay'
   from subscribed x where s.id=x.id and s.queue_alerts and
     ((x.signal='queue_approaching' and not s.approaching_queued) or (x.signal='queue_delay' and not s.delay_queued))
   returning s.id,x.signal
 )
 insert into bz_push_private.jobs(subscription_id,status) select id,signal from marked on conflict do nothing;
 get diagnostics total=row_count;
 return total;
end
$fn$;
revoke all on function bz_push_private.enqueue_queue_alerts() from public, anon, authenticated;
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
   and (j.status='test' or o.status=j.status or (
     j.status in ('queue_delay','queue_approaching') and o.status='waiting'
     and s.queue_alerts and j.created_at>now()-interval '2 minutes'
     and j.status=bz_push_private.queue_alert_signals(o,now())
   ))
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
select cron.schedule('bz-booking-queue-alerts','* * * * *','select bz_push_private.enqueue_queue_alerts()');
