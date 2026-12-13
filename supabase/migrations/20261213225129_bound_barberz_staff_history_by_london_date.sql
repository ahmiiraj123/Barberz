-- Bound staff history by UK trading dates; keep archive queries off the operational dashboard.
create index if not exists appointments_shop_closed_report_date_idx on public.appointments
 (shop_id, (coalesce(completed_at,started_at,created_at)) desc, ticket_number desc)
 where status in ('completed','cancelled','no_show');

CREATE OR REPLACE FUNCTION public.admin_past_appointments_in_range(target_shop uuid, from_date date, to_date date, search_text text DEFAULT '', filter_status text DEFAULT 'all', page_offset integer DEFAULT 0, page_size integer DEFAULT 20)
 RETURNS TABLE(ticket_number integer, customer_name text, customer_user_id uuid, barber_name text, service_summary text, status text, history_at timestamp with time zone, total_price_pence integer, total_count bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare needle text:=lower(left(btrim(coalesce(search_text,'')),100)); filter_value text:=coalesce(filter_status,'');
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if filter_value not in ('','all','completed','cancelled','no_show') then raise exception 'Unknown history filter' using errcode='22023'; end if;
 if from_date is null or to_date is null or to_date-from_date not between 0 and 365 then
  raise exception 'Choose a date range of up to 366 days' using errcode='22023';
 end if;
 return query select a.ticket_number,a.customer_name,a.customer_user_id,a.barber_name,a.service_summary,a.status,
  coalesce(a.completed_at,a.started_at,a.created_at),a.total_price_pence,count(*) over()
 from public.appointments a where a.shop_id=target_shop and a.status in ('completed','cancelled','no_show')
  and coalesce(a.completed_at,a.started_at,a.created_at)>=(from_date::timestamp at time zone 'Europe/London')
  and coalesce(a.completed_at,a.started_at,a.created_at)<((to_date+1)::timestamp at time zone 'Europe/London')
  and (filter_value in ('','all') or a.status=filter_value)
  and (needle='' or strpos(lower(concat_ws(' ',a.customer_name,a.barber_name,a.service_summary,
  a.ticket_number,'B'||repeat('0',greatest(0,3-length(a.ticket_number::text)))||a.ticket_number,a.customer_user_id)),needle)>0)
 order by coalesce(a.completed_at,a.started_at,a.created_at) desc,a.ticket_number desc
 offset greatest(coalesce(page_offset,0),0) limit least(50,greatest(1,coalesce(page_size,20)));
end;
$function$;
revoke all on function public.admin_past_appointments_in_range(uuid,date,date,text,text,integer,integer) from public, anon;
grant execute on function public.admin_past_appointments_in_range(uuid,date,date,text,text,integer,integer) to authenticated;

CREATE OR REPLACE FUNCTION public.barberz_dashboard_bootstrap()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 with london_day as (select (now() at time zone 'Europe/London')::date as day), workspace as (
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
    from public.appointments a where a.shop_id=w.id and (
     a.status in ('waiting','called','serving') or
     (a.status in ('completed','cancelled','no_show') and coalesce(a.completed_at,a.started_at,a.created_at)>=((select day from london_day)::timestamp at time zone 'Europe/London')
       and coalesce(a.completed_at,a.started_at,a.created_at)<(((select day from london_day)+1)::timestamp at time zone 'Europe/London'))
    )) q
  ),'[]'::jsonb) end)
 from workspace w;
$function$;
