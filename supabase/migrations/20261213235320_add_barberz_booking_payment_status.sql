-- Payment is recorded by staff; historical absence of a value does not imply nonpayment.
alter table public.appointments add column payment_status text;
alter table public.appointments alter column payment_status set default 'unpaid',
 add constraint appointments_recorded_payment_status_check check(payment_status in ('paid','unpaid'));

create function public.record_barberz_booking_payment(target_shop uuid,target_ticket integer,expected_status text,new_status text)
returns text language plpgsql security invoker set search_path = '' as $fn$
declare recorded text;
begin
 if not public.is_shop_member(target_shop) then raise exception 'Staff access is required.' using errcode='42501'; end if;
 if new_status is null or new_status not in ('paid','unpaid') then raise exception 'Choose Paid or Unpaid.' using errcode='22023'; end if;
 update public.appointments a set payment_status=new_status
 where a.shop_id=target_shop and a.ticket_number=target_ticket and a.status in('completed','cancelled','no_show')
   and a.payment_status is not distinct from expected_status
 returning a.payment_status into recorded;
 if not found then raise exception 'The booking or payment status changed. Refresh and try again.' using errcode='40001'; end if;
 return recorded;
end;
$fn$;
revoke all on function public.record_barberz_booking_payment(uuid,integer,text,text) from public,anon,authenticated;
grant execute on function public.record_barberz_booking_payment(uuid,integer,text,text) to authenticated;

create function public.admin_past_appointments_with_payment(
 target_shop uuid,from_date date,to_date date,search_text text default '',filter_status text default 'all',
 page_offset integer default 0,page_size integer default 20
)
returns table(ticket_number integer,customer_name text,customer_user_id uuid,barber_name text,service_summary text,status text,history_at timestamptz,total_price_pence integer,total_count bigint,payment_status text)
language sql stable security invoker set search_path = '' as $fn$
 select h.ticket_number,h.customer_name,h.customer_user_id,h.barber_name,h.service_summary,h.status,h.history_at,h.total_price_pence,h.total_count,a.payment_status
 from public.admin_past_appointments_in_range(target_shop,from_date,to_date,search_text,filter_status,page_offset,page_size) h
 join public.appointments a on a.shop_id=target_shop and a.ticket_number=h.ticket_number
 order by h.history_at desc,h.ticket_number desc;
$fn$;
revoke all on function public.admin_past_appointments_with_payment(uuid,date,date,text,text,integer,integer) from public,anon,authenticated;
grant execute on function public.admin_past_appointments_with_payment(uuid,date,date,text,text,integer,integer) to authenticated;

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
    a.loyalty_reward_type,a.loyalty_points_claimed,a.loyalty_discount_pence,a.loyalty_reward_label,a.booked_by,a.payment_status
    from public.appointments a where a.shop_id=w.id and (
     a.status in ('waiting','called','serving') or
     (a.status in ('completed','cancelled','no_show') and coalesce(a.completed_at,a.started_at,a.created_at)>=((select day from london_day)::timestamp at time zone 'Europe/London')
       and coalesce(a.completed_at,a.started_at,a.created_at)<(((select day from london_day)+1)::timestamp at time zone 'Europe/London'))
    )) q
  ),'[]'::jsonb) end)
 from workspace w;
$function$
;
CREATE OR REPLACE FUNCTION public.admin_customer_detail(target_shop uuid, target_user uuid, page_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare output jsonb; offset_at integer:=greatest(0,coalesce(page_offset,0));
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if not public.barberz_customer_in_shop(target_shop,target_user) then raise exception 'Customer not found for this shop' using errcode='22023'; end if;
 select jsonb_build_object(
  'name',coalesce(nullif(p.full_name,''),'Registered customer'),'email',u.email,'phone',coalesce(p.phone,''),
  'member_code',p.member_code,'loyalty_points',coalesce(p.loyalty_points,0),'banned',b.customer_user_id is not null,
  'banned_at',b.banned_at,'ban_reason',b.reason,
  'visits', (select count(*) from public.appointments a where a.shop_id=target_shop and a.customer_user_id=target_user and a.status='completed'),
  'last_visit',(select max(coalesce(a.completed_at,a.started_at,a.created_at)) from public.appointments a where a.shop_id=target_shop and a.customer_user_id=target_user and a.status='completed'),
  'booking_count',(select count(*) from public.appointments a where a.shop_id=target_shop and a.customer_user_id=target_user),
  'bookings',coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc,t.ticket_number desc) from
    (select a.ticket_number,a.payment_status,a.status,a.service_summary,a.barber_name,a.total_price_pence,a.created_at,a.completed_at
    from public.appointments a where a.shop_id=target_shop and a.customer_user_id=target_user
    order by a.created_at desc,a.ticket_number desc offset offset_at limit 15) t),'[]'::jsonb)
 ) into output from auth.users u
 left join public.customer_profiles p on p.user_id=u.id
 left join public.customer_booking_bans b on b.customer_user_id=u.id and b.shop_id=target_shop
 where u.id=target_user;
 return output;
end;
$function$
;
