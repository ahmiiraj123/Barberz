-- Dedicated read-only bearer token, never a guest-management credential.
alter table bz_wa_private.consent add column if not exists tracking_token uuid not null default gen_random_uuid();
create unique index if not exists bz_wa_consent_tracking_token on bz_wa_private.consent(tracking_token);
create or replace function public.bz_wa_tracking(p_token uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('ticket',a.ticket_number,'status',a.status,'services',coalesce(a.service_summary,''),'barber',coalesce(nullif(a.barber_name,''),nullif(ch.barber_name,''),'Any available barber'),'totalPence',a.total_price_pence,'bookedAt',a.created_at,'approaching',case when a.status='waiting' then coalesce(bz_push_private.queue_alert_signals(a,now())='queue_approaching',false) else false end)
 from bz_wa_private.consent c join public.appointments a on a.id=c.booking_id
 join public.shops s on s.id=a.shop_id and s.slug='barberz'
 left join public.chairs ch on ch.id=a.chair_id and ch.shop_id=a.shop_id
 where c.tracking_token=p_token and c.revoked_at is null and c.consented_at>now()-interval '7 days'
 and a.phone_verified and a.customer_phone=c.raw_phone and a.customer_user_id is not distinct from c.customer_user_id
 limit 1;
$$;
revoke all on function public.bz_wa_tracking(uuid) from public,anon,authenticated;
grant execute on function public.bz_wa_tracking(uuid) to anon,authenticated,service_role;
-- Keep the original claim contract for existing gateway deployments.
create or replace function public.bz_wa_claim_with_tracking(p_limit integer default 5) returns jsonb
language sql security definer set search_path='' as $$
 select coalesce(jsonb_agg(x.job || jsonb_build_object('trackingToken',c.tracking_token)),'[]'::jsonb)
 from jsonb_array_elements(public.bz_wa_claim(p_limit)) as x(job)
 join bz_wa_private.jobs j on j.id=(x.job->>'eventId')::uuid
 join bz_wa_private.consent c on c.booking_id=j.booking_id;
$$;
revoke all on function public.bz_wa_claim_with_tracking(integer) from public,anon,authenticated;
grant execute on function public.bz_wa_claim_with_tracking(integer) to service_role;
