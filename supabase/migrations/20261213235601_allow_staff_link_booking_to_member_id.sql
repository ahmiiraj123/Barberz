-- Deliberate staff linking by the short customer Member ID.
-- Keep existing booking, receipt and payment fields unchanged.
create or replace function public.admin_booking_member_link_state(target_shop uuid, booking_ticket integer)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare booking record;
begin
 if not public.barberz_can_manage_customers(target_shop) then
  raise exception 'Owner or administrator access is required.' using errcode='42501';
 end if;
 select a.customer_user_id into booking
 from public.appointments a where a.shop_id=target_shop and a.ticket_number=booking_ticket;
 if not found then raise exception 'Booking not found for this shop.' using errcode='P0002'; end if;
 return jsonb_build_object('linked',booking.customer_user_id is not null);
end;
$$;

create or replace function public.admin_link_booking_to_member(target_shop uuid, booking_ticket integer, supplied_member_id text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare booking public.appointments%rowtype; linked_user uuid; awarded boolean := false;
begin
 if not public.barberz_can_manage_customers(target_shop) then
  raise exception 'Owner or administrator access is required.' using errcode='42501';
 end if;
 if supplied_member_id is null or char_length(supplied_member_id) > 24 then
  raise exception 'Enter the six-character Member ID from the customer profile.' using errcode='22023';
 end if;
 select a.* into booking from public.appointments a
  where a.shop_id=target_shop and a.ticket_number=booking_ticket for update;
 if not found then raise exception 'Booking not found for this shop.' using errcode='P0002'; end if;
 if booking.customer_user_id is not null then
  raise exception 'This booking is already linked. It cannot be reassigned.' using errcode='40001';
 end if;
 linked_user := barberz_private.lookup_booking_member_code(target_shop,supplied_member_id);
 if not exists(select 1 from barberz_private.resolve_registered_booking_customer(target_shop,linked_user)) then
  raise exception 'No registered customer matches that Member ID for this shop.' using errcode='22023';
 end if;
 if exists(select 1 from public.customer_booking_bans b where b.shop_id=target_shop and b.customer_user_id=linked_user)
   or exists(select 1 from auth.users u where u.id=linked_user and u.banned_until>now()) then
  raise exception 'This customer account is not allowed to receive bookings at this shop.' using errcode='42501';
 end if;
 if exists(select 1 from public.loyalty_ledger l where l.appointment_id=booking.id and l.customer_user_id<>linked_user) then
  raise exception 'This booking is already recorded against a different loyalty account.' using errcode='40001';
 end if;
 update public.appointments a set customer_user_id=linked_user, customer_claim_blocked=false
  where a.id=booking.id and a.shop_id=target_shop and a.customer_user_id is null;
 if not found then raise exception 'This booking changed. Please try again.' using errcode='40001'; end if;
 if booking.status='completed' and booking.loyalty_reward_type is null then
  insert into public.loyalty_ledger(appointment_id,customer_user_id,points)
  values(booking.id,linked_user,1) on conflict(appointment_id) do nothing;
  awarded:=found;
  if awarded then
   update public.customer_profiles p set loyalty_points=p.loyalty_points+1,updated_at=now()
    where p.user_id=linked_user;
  end if;
 end if;
 return jsonb_build_object('linked',true,'point_awarded',awarded);
end;
$$;

revoke all on function public.admin_booking_member_link_state(uuid,integer),
 public.admin_link_booking_to_member(uuid,integer,text) from public, anon;
grant execute on function public.admin_booking_member_link_state(uuid,integer),
 public.admin_link_booking_to_member(uuid,integer,text) to authenticated;
