-- Complete the service and record the chosen payment in the same transaction.
create or replace function public.complete_barberz_booking_with_payment(target_shop uuid, target_booking uuid, chosen_payment text)
returns jsonb language plpgsql set search_path = ''
as $$
declare selected_chair uuid; finished_at timestamptz; finished_payment text;
begin
 if not public.is_shop_member(target_shop) then
  raise exception 'Staff access is required.' using errcode='42501';
 end if;
 if chosen_payment is null or chosen_payment not in ('paid','unpaid') then
  raise exception 'Choose Paid or Unpaid.' using errcode='22023';
 end if;
 -- Match the dashboard's lock order (chair first) so separate staff screens can work together.
 select a.chair_id into selected_chair from public.appointments a where a.shop_id=target_shop and a.id=target_booking and a.status='serving';
 if not found then raise exception 'This ticket is no longer being served. Refresh the queue.' using errcode='40001'; end if;
 if selected_chair is not null then
  perform 1 from public.chairs c where c.shop_id=target_shop and c.id=selected_chair for update;
 end if;
 update public.appointments a set status='completed',payment_status=chosen_payment,completed_at=statement_timestamp()
  where a.shop_id=target_shop and a.id=target_booking and a.status='serving' and a.chair_id is not distinct from selected_chair
  returning a.completed_at,a.payment_status into finished_at,finished_payment;
 if not found then raise exception 'This ticket changed before completion. Refresh the queue.' using errcode='40001'; end if;
 -- Preserve unavailable chairs and never assign, call or start any later ticket.
 update public.chairs c set status='idle' where c.shop_id=target_shop and c.id=selected_chair and c.status='busy'
  and not exists(select 1 from public.appointments a where a.shop_id=target_shop and a.chair_id=c.id and a.status='serving');
 return jsonb_build_object('status','completed','payment_status',finished_payment,'completed_at',finished_at);
end;
$$;

revoke all on function public.complete_barberz_booking_with_payment(uuid,uuid,text) from public,anon;
grant execute on function public.complete_barberz_booking_with_payment(uuid,uuid,text) to authenticated;
