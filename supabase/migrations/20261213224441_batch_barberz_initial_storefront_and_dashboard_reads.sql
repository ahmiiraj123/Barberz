-- Aggregate existing reads into one browser round trip. All policies remain invoker-scoped.
create function public.barberz_storefront_bootstrap() returns jsonb
language sql stable security invoker set search_path='' as $$
 select jsonb_build_object(
 'shop',jsonb_build_object('id',s.id,'name',s.name,'bookings_open',s.bookings_open),
 'chairs',coalesce((select jsonb_agg(to_jsonb(c) order by c.chair_number) from
  (select x.id,x.chair_number,x.barber_name,x.status from public.chairs x where x.shop_id=s.id) c),'[]'::jsonb),
 'services',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at) from
  (select v.id,v.name,v.price_pence,v.duration_minutes,v.created_at from public.services v where v.shop_id=s.id and v.active) x),'[]'::jsonb),
 'loyalty',(select to_jsonb(l) from (select v.enabled,v.reward_type,v.points_required,v.discount_percent from public.loyalty_settings v where v.shop_id=s.id) l),
 'queue',coalesce((select jsonb_agg(to_jsonb(q) order by q.ticket_number) from public.public_queue q where q.shop_id=s.id),'[]'::jsonb))
 from public.shops s where s.slug='barberz';
$$;
revoke all on function public.barberz_storefront_bootstrap() from PUBLIC,anon,authenticated;
grant execute on function public.barberz_storefront_bootstrap() to anon,authenticated;

create function public.barberz_dashboard_bootstrap() returns jsonb
language sql stable security invoker set search_path='' as $$
 with workspace as (
  select s.id,s.name,s.bookings_open,s.call_speed_percent,s.call_voice,
   (select m.role from public.shop_members m where m.shop_id=s.id and m.user_id=auth.uid()) as staff_role
  from public.shops s where s.slug='barberz'
 )
 select jsonb_build_object(
 'shop',jsonb_build_object('id',w.id,'name',w.name,'bookings_open',w.bookings_open,'call_speed_percent',w.call_speed_percent,'call_voice',w.call_voice),
 'staff_role',w.staff_role,
 'chairs',case when w.staff_role is null then '[]'::jsonb else coalesce((
   select jsonb_agg(to_jsonb(c) order by c.chair_number) from
   (select x.id,x.chair_number,x.barber_name,x.status,x.staff_id from public.chairs x where x.shop_id=w.id) c
  ),'[]'::jsonb) end,
 'services',case when w.staff_role is null then '[]'::jsonb else coalesce((
   select jsonb_agg(to_jsonb(v) order by v.created_at) from
   (select x.id,x.name,x.price_pence,x.duration_minutes,x.created_at from public.services x where x.shop_id=w.id and x.active) v
  ),'[]'::jsonb) end,
 'appointments',case when w.staff_role is null then '[]'::jsonb else coalesce((
   select jsonb_agg(to_jsonb(q) order by q.ticket_number) from
   (select a.id,a.ticket_number,a.customer_name,a.customer_phone,a.service_ids,a.service_summary,a.estimated_duration_minutes,a.chair_id,a.barber_name,
    a.status,a.created_at,a.called_at,a.started_at,a.completed_at,a.total_price_pence,
    a.loyalty_reward_type,a.loyalty_points_claimed,a.loyalty_discount_pence,a.loyalty_reward_label,a.booked_by
    from public.appointments a where a.shop_id=w.id) q
  ),'[]'::jsonb) end)
 from workspace w;
$$;
revoke all on function public.barberz_dashboard_bootstrap() from PUBLIC,anon,authenticated;
grant execute on function public.barberz_dashboard_bootstrap() to authenticated;
