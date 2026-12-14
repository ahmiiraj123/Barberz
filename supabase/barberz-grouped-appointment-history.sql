-- Return bounded customer groups or one group's paginated history, after the existing staff check.
create function public.admin_grouped_appointment_history(
 target_shop uuid, from_date date, to_date date, search_text text default '', filter_status text default 'all',
 history_mode text default 'groups', target_customer uuid default null, page_offset integer default 0, page_size integer default 20
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $fn$
declare
 needle text := lower(left(btrim(coalesce(search_text,'')),120));
 status_filter text := coalesce(filter_status,'all');
 off integer := greatest(0,coalesce(page_offset,0));
 take integer := least(50,greatest(1,coalesce(page_size,20)));
 response jsonb;
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if history_mode is null or history_mode not in ('groups','registered','unregistered')
  or (history_mode='registered' and target_customer is null)
  or (history_mode<>'registered' and target_customer is not null) then
   raise exception 'Unknown history group' using errcode='22023';
 end if;
 if status_filter not in ('','all','completed','cancelled','no_show') then raise exception 'Unknown history filter' using errcode='22023'; end if;
 if from_date is null or to_date is null or to_date-from_date not between 0 and 365 then
  raise exception 'Choose a date range of up to 366 days' using errcode='22023';
 end if;
 with eligible as (
  select a.ticket_number,a.customer_name,a.customer_user_id,a.barber_name,a.service_summary,a.status,
   coalesce(a.completed_at,a.started_at,a.created_at) as history_at,a.total_price_pence,a.payment_status,
   nullif(btrim(p.full_name),'') as profile_name
  from public.appointments a
  left join public.customer_profiles p on p.user_id=a.customer_user_id
  where a.shop_id=target_shop and a.status in ('completed','cancelled','no_show')
   and coalesce(a.completed_at,a.started_at,a.created_at)>=(from_date::timestamp at time zone 'Europe/London')
   and coalesce(a.completed_at,a.started_at,a.created_at)<((to_date+1)::timestamp at time zone 'Europe/London')
   and (status_filter in ('','all') or a.status=status_filter)
   and (history_mode='groups' or (history_mode='registered' and a.customer_user_id=target_customer) or (history_mode='unregistered' and a.customer_user_id is null))
   and (needle='' or strpos(lower(concat_ws(' ',a.customer_name,p.full_name,a.barber_name,a.service_summary,
    a.ticket_number,'B'||repeat('0',greatest(0,3-length(a.ticket_number::text)))||a.ticket_number,a.customer_user_id,p.member_code)),needle)>0
    or lower(p.member_code)=translate(needle,' -',''))
 ), grouped as (
  select customer_user_id,coalesce(max(profile_name),nullif(btrim(max(customer_name)),''),'Registered customer') as customer_name,
   count(*) as booking_count,max(history_at) as latest_booking
  from eligible group by customer_user_id
 ), registered_page as (
  select * from grouped where customer_user_id is not null
  order by latest_booking desc, customer_user_id offset off limit take
 ), booking_page as (
  select ticket_number,customer_name,customer_user_id,barber_name,service_summary,status,history_at,total_price_pence,payment_status
  from eligible order by history_at desc,ticket_number desc offset off limit take
 )
 select case when history_mode='groups' then jsonb_build_object(
  'groups',coalesce((select jsonb_agg(to_jsonb(g) order by latest_booking desc,customer_user_id) from registered_page g),'[]'::jsonb),
  'registered_count',(select count(*) from grouped where customer_user_id is not null),
  'unregistered_count',coalesce((select booking_count from grouped where customer_user_id is null),0),
  'unregistered_latest',(select latest_booking from grouped where customer_user_id is null)
 ) else jsonb_build_object(
  'bookings',coalesce((select jsonb_agg(to_jsonb(b) order by history_at desc,ticket_number desc) from booking_page b),'[]'::jsonb),
  'booking_count',(select count(*) from eligible)
 ) end into response;
 return response;
end;
$fn$;
revoke all on function public.admin_grouped_appointment_history(uuid,date,date,text,text,text,uuid,integer,integer) from public,anon,authenticated;
grant execute on function public.admin_grouped_appointment_history(uuid,date,date,text,text,text,uuid,integer,integer) to authenticated;
