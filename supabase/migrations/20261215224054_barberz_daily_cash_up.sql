
alter table public.appointments add column if not exists payment_method text;
alter table public.appointments add column if not exists payment_recorded_at timestamptz;
alter table public.appointments add constraint bz_payment_method_valid check (payment_method is null or payment_method in ('cash','card'));
create index if not exists bz_cashup_paid_date_idx on public.appointments(shop_id,payment_recorded_at) where status='completed' and payment_status='paid';
create index if not exists bz_cashup_completed_date_idx on public.appointments(shop_id,completed_at) where status='completed';

create or replace function barberz_private.track_barberz_payment_receipt()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.payment_status is distinct from 'paid' then
  new.payment_method:=null; new.payment_recorded_at:=null;
 elsif tg_op='INSERT' or old.payment_status is distinct from 'paid' then
  new.payment_recorded_at:=coalesce(new.payment_recorded_at,statement_timestamp());
 end if;
 return new;
end $$;
revoke all on function barberz_private.track_barberz_payment_receipt() from public,anon,authenticated;
drop trigger if exists bz_track_barberz_payment_receipt on public.appointments;
create trigger bz_track_barberz_payment_receipt before insert or update of payment_status on public.appointments for each row execute function barberz_private.track_barberz_payment_receipt();

create or replace function public.complete_barberz_booking_cash_up(target_shop uuid,target_booking uuid,chosen_payment text,chosen_method text default null)
returns jsonb language plpgsql set search_path='' as $$
declare r jsonb; saved text;
begin
 if chosen_payment not in ('paid','unpaid') or chosen_payment is null
    or (chosen_payment='paid' and (chosen_method is null or chosen_method not in ('cash','card')))
    or (chosen_payment='unpaid' and chosen_method is not null)
 then raise exception using errcode='22023',message='Choose Cash, Card or Unpaid.';end if;
 r:=public.complete_barberz_booking_with_payment(target_shop,target_booking,chosen_payment);
 if chosen_method is not null then
  update public.appointments a set payment_method=chosen_method
    where a.id=target_booking and a.shop_id=target_shop and a.status='completed' and a.payment_status='paid'
    returning a.payment_method into saved;
  if saved is distinct from chosen_method then raise exception 'Payment method not confirmed.';end if;
 end if;
 return r||jsonb_build_object('payment_method',saved);
end $$;

create or replace function barberz_private.bz_cashup_is_owner(p_shop uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists(select 1 from public.shop_members m
 where m.shop_id=p_shop and m.user_id=auth.uid() and m.role='owner')
$$;

create or replace function public.bz_get_daily_cashup(p_shop uuid,p_day date default null,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare today date:=(now() at time zone 'Europe/London')::date; day date:=coalesce(p_day,today); lo timestamptz; hi timestamptz; payload jsonb;
begin
 if not barberz_private.bz_cashup_is_owner(p_shop) then raise exception using errcode='42501',message='Only the shop owner can open cash-up.';end if;
 if day>today or p_offset not between 0 and 20000 then raise exception 'Choose a valid date or page.';end if;
 lo:=day::timestamp at time zone 'Europe/London';hi:=(day+1)::timestamp at time zone 'Europe/London';
 with relevant as materialized (
   select a.id,a.ticket_number,a.total_price_pence as amount,a.payment_status,a.payment_method,a.payment_recorded_at,a.completed_at
   from public.appointments a where a.shop_id=p_shop and a.status='completed'
   and ((a.completed_at>=lo and a.completed_at<hi) or (a.payment_status='paid' and a.payment_recorded_at>=lo and a.payment_recorded_at<hi))
 ), sums as (
  select coalesce(sum(amount) filter(where payment_status='paid' and payment_recorded_at>=lo and payment_recorded_at<hi and payment_method='cash'),0) as cash,
   coalesce(sum(amount) filter(where payment_status='paid' and payment_recorded_at>=lo and payment_recorded_at<hi and payment_method='card'),0) as card,
   coalesce(sum(amount) filter(where payment_status='paid' and payment_recorded_at>=lo and payment_recorded_at<hi and payment_method is null),0) as method_unknown,
   coalesce(sum(amount) filter(where payment_status='unpaid' and completed_at>=lo and completed_at<hi),0) as unpaid,
   coalesce(sum(amount) filter(where payment_status is null and completed_at>=lo and completed_at<hi),0) as status_unknown,
   coalesce(sum(amount) filter(where payment_status='paid' and payment_recorded_at is null and completed_at>=lo and completed_at<hi),0) as legacy_paid,
   count(*) as row_count from relevant
 ), paged as (
   select * from relevant order by greatest(payment_recorded_at,completed_at) desc nulls last,id desc limit 25 offset p_offset
 )
 select jsonb_build_object('day',day,'today',today,'totals',to_jsonb(sums),'rows',coalesce((select jsonb_agg(to_jsonb(p)) from paged p),'[]'::jsonb))
 into payload from sums;
 return payload;
end $$;

create or replace function public.bz_record_cashup_method(p_shop uuid,p_booking uuid,p_method text,p_expected_status text,p_expected_at timestamptz,p_expected_method text,p_paid_day date default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.appointments%rowtype; at_time timestamptz; today date:=(now() at time zone 'Europe/London')::date;
begin
 if not barberz_private.bz_cashup_is_owner(p_shop) then raise exception using errcode='42501',message='Only the shop owner can record cash-up payments.';end if;
 if p_method is null or p_method not in ('cash','card') then raise exception 'Choose Cash or Card.';end if;
 select * into a from public.appointments x where x.shop_id=p_shop and x.id=p_booking and x.status='completed' for update;
 if not found or a.payment_status is distinct from p_expected_status or a.payment_recorded_at is distinct from p_expected_at or a.payment_method is distinct from p_expected_method then
  raise exception using errcode='40001',message='Payment changed. Refresh before recording it.';end if;
 if a.payment_status='paid' and a.payment_recorded_at is null then
  if p_paid_day is null or p_paid_day>today or p_paid_day<((coalesce(a.completed_at,a.created_at) at time zone 'Europe/London')::date) then
   raise exception 'Enter the known payment date, no earlier than the visit date.';end if;
  at_time:=(p_paid_day::timestamp+interval '12 hours') at time zone 'Europe/London';
 else at_time:=coalesce(a.payment_recorded_at,statement_timestamp());end if;
 update public.appointments x set payment_status='paid',payment_method=p_method,payment_recorded_at=at_time where x.id=a.id;
 return jsonb_build_object('payment_status','paid','payment_method',p_method,'payment_recorded_at',at_time);
end $$;

revoke all on function barberz_private.bz_cashup_is_owner(uuid),public.complete_barberz_booking_cash_up(uuid,uuid,text,text),public.bz_get_daily_cashup(uuid,date,integer),public.bz_record_cashup_method(uuid,uuid,text,text,timestamptz,text,date) from public,anon,authenticated;
grant execute on function public.complete_barberz_booking_cash_up(uuid,uuid,text,text),public.bz_get_daily_cashup(uuid,date,integer),public.bz_record_cashup_method(uuid,uuid,text,text,timestamptz,text,date) to authenticated;
