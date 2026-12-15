
create or replace function barberz_private.barber_break_booking_end(p_staff uuid,p_at timestamptz)
returns timestamptz language plpgsql stable security definer set search_path='' as $$
declare t timestamptz; s text; manual_until timestamptz;
begin
 if barberz_private.barber_shift_state(p_staff,p_at)<>'on_break' then return null; end if;
 select p.pause_until into manual_until from barberz_private.staff_shift_plans p where p.staff_id=p_staff;
 for t in
    select edge from (
      select generate_series(date_trunc('minute',p_at)+interval '1 minute', p_at+interval '25 hours', interval '1 minute') edge
      union select manual_until where manual_until>p_at and manual_until<=p_at+interval '25 hours'
    ) bounds order by edge
 loop
   s:=barberz_private.barber_shift_state(p_staff,t);
   if s='available' then return t;end if;
   if s='off_shift' then return null;end if;
 end loop;
 return null;
end $$;

create or replace function public.bz_booking_barbers()
returns table(staff_id uuid,display_name text,chair_id uuid,shift_state text,break_ends_at timestamptz)
language sql stable security definer set search_path='' as $$
 select b.id,b.full_name,c.id,st.phase,
 case when st.phase='on_break' then barberz_private.barber_break_booking_end(b.id,now()) else null end
 from public.chairs c
 join public.shops s on s.id=c.shop_id and s.slug='barberz'
 join public.staff_profiles b on b.id=c.staff_id and b.shop_id=c.shop_id and b.is_active and b.archived_at is null
 cross join lateral (select barberz_private.barber_shift_state(b.id,now()) phase) st
 where c.status<>'unavailable'
 order by c.chair_number
$$;

create or replace function barberz_private.confirm_wait_choice(p_chair uuid,p_staff uuid,p_wait boolean)
returns void language plpgsql security definer set search_path='' as $$
declare assigned uuid; chair_state text; phase text;
begin
 if p_chair is null then return;end if;
 select c.staff_id,c.status into assigned,chair_state
 from public.chairs c join public.shops s on s.id=c.shop_id and s.slug='barberz' where c.id=p_chair for share of c;
 if not found or assigned is null or assigned is distinct from p_staff or chair_state='unavailable' then
   raise exception using errcode='22023',message='That barber or chair has changed. Choose again before booking.';
 end if;
 phase:=barberz_private.barber_shift_state(assigned,now());
 if phase='off_shift' or (phase='on_break' and barberz_private.barber_break_booking_end(assigned,now()) is null) then
   raise exception using errcode='22023',message='That barber is off shift. Choose another barber.';
 end if;
 if phase='on_break' and not coalesce(p_wait,false) then
   raise exception using errcode='PBB01',message='Your barber is on a break. Choose to wait or select another barber.';
 end if;
end $$;

create or replace function public.bz_book_with_break_choice(p_shop uuid,p_name text,p_phone text,p_services uuid[],p_chair uuid,p_staff uuid,p_reward text,p_wait boolean)
returns table(appointment_id uuid,assigned_ticket integer,push_proof uuid)
language plpgsql security definer set search_path='' as $$
begin
 perform barberz_private.confirm_wait_choice(p_chair,p_staff,p_wait);
 perform set_config('barberz.wait_through_break',case when coalesce(p_wait,false) then 'yes' else 'no' end,true);
 return query select r.appointment_id,r.assigned_ticket,r.push_proof from public.create_public_booking_with_push(p_shop,p_name,p_phone,p_services,p_chair,p_reward) r;
 perform set_config('barberz.wait_through_break','no',true);
end $$;
create or replace function public.bz_walkin_with_break_choice(p_checkin uuid,p_name text,p_phone text,p_services uuid[],p_chair uuid,p_staff uuid,p_wait boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r jsonb;
begin
 perform barberz_private.confirm_wait_choice(p_chair,p_staff,p_wait);
 perform set_config('barberz.wait_through_break',case when coalesce(p_wait,false) then 'yes' else 'no' end,true);
 r:=public.bz_confirm_walkin_chair(p_checkin,p_name,p_phone,p_services,p_chair);
 perform set_config('barberz.wait_through_break','no',true);
 return r;
end $$;
revoke all on function barberz_private.barber_break_booking_end(uuid,timestamptz),barberz_private.confirm_wait_choice(uuid,uuid,boolean) from public,anon,authenticated;

revoke all on function public.bz_booking_barbers(),public.bz_book_with_break_choice(uuid,text,text,uuid[],uuid,uuid,text,boolean),public.bz_walkin_with_break_choice(uuid,text,text,uuid[],uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.bz_booking_barbers(),public.bz_book_with_break_choice(uuid,text,text,uuid[],uuid,uuid,text,boolean),public.bz_walkin_with_break_choice(uuid,text,text,uuid[],uuid,uuid,boolean) to anon,authenticated;

CREATE OR REPLACE FUNCTION barberz_private.guard_booking_staff_shift()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare target uuid; check_shift boolean; phase text;
begin
 if tg_op='INSERT' then check_shift:=new.status in ('waiting','called');
 else check_shift:=(old.status='waiting' and new.status in ('called','serving'))
    or (old.chair_id is distinct from new.chair_id and new.status='waiting' and old.requested_staff_id is distinct from new.requested_staff_id);
 end if;
 if check_shift and new.chair_id is not null then
  select c.staff_id into target from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id;
  phase:=barberz_private.barber_shift_state(target,now());
  if phase<>'available' and not (new.status='waiting' and phase='on_break' and coalesce(current_setting('barberz.wait_through_break',true),'no')='yes' and barberz_private.barber_break_booking_end(target,now()) is not null) then
   raise exception using errcode='23514',message='This barber is on a break or off shift. Choose another barber or try later.';
  end if;
 end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.create_public_booking(target_shop uuid, customer text, phone text, selected_services uuid[], preferred_chair uuid DEFAULT NULL::uuid, claimed_reward_type text DEFAULT NULL::text)
 RETURNS TABLE(appointment_id uuid, assigned_ticket integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
 total_pence integer; total_minutes integer; summaries text; chosen_barber text := ''; new_id uuid; new_status text := 'waiting'; customer_id uuid := auth.uid(); setting public.loyalty_settings%rowtype; points integer := 0; discount integer := 0; reward_label text := null; applied_percent integer := null; haircut_price integer := 0;
begin
 if coalesce(trim(customer),'')='' then raise exception 'Customer name is required'; end if;
 if selected_services is null or cardinality(selected_services)=0 then raise exception 'Choose at least one service'; end if;
 if not exists(select 1 from public.shops where id=target_shop and bookings_open=true) then raise exception 'Bookings are currently closed'; end if;
 if preferred_chair is not null then
   select barber_name into chosen_barber from public.chairs where id=preferred_chair and shop_id=target_shop;
   if not found then raise exception 'Selected barber is unavailable'; end if;
 else
   preferred_chair := null;
   chosen_barber := '';
 end if;
 select sum(price_pence),sum(duration_minutes),string_agg(name,', ' order by name) into total_pence,total_minutes,summaries
 from public.services where shop_id=target_shop and active=true and id=any(selected_services);
 if total_pence is null or (select count(*) from public.services where shop_id=target_shop and active=true and id=any(selected_services))<>cardinality(selected_services) then raise exception 'One or more selected services are unavailable'; end if;
 if customer_id is not null and claimed_reward_type is not null then
   select * into setting from public.loyalty_settings where shop_id=target_shop;
   select loyalty_points into points from public.customer_profiles where user_id=customer_id;
   if not coalesce(setting.enabled,false) or coalesce(points,0)<coalesce(setting.points_required,999999) or claimed_reward_type<>setting.reward_type then raise exception 'This loyalty reward is not currently available for your account'; end if;
   if exists(select 1 from public.appointments where customer_user_id=customer_id and loyalty_reward_type is not null and status in ('waiting','called','serving')) then raise exception 'You already have a booking with a loyalty reward claimed'; end if;
   if setting.reward_type='discount' then
     applied_percent:=setting.discount_percent; discount:=round(total_pence*setting.discount_percent/100.0); reward_label:=setting.discount_percent||'% loyalty discount ('||setting.points_required||' points)';
   else
     select coalesce(max(price_pence),0) into haircut_price from public.services where shop_id=target_shop and active=true and id=any(selected_services) and (lower(name) like '%haircut%' or lower(name) like '%hair cut%' or lower(name) like '%fade%');
     if haircut_price=0 then raise exception 'Add a haircut or fade service to your booking to claim the free haircut reward'; end if;
     discount:=least(total_pence,haircut_price); reward_label:='Free haircut ('||setting.points_required||' points)';
   end if;
 end if;
 if preferred_chair is not null and exists(select 1 from public.chairs where id=preferred_chair and status<>'unavailable' and barberz_private.barber_shift_state(staff_id,now())='available') and not exists(select 1 from public.appointments where chair_id=preferred_chair and status in ('waiting','called','serving')) then new_status:='called'; end if;
 insert into public.appointments(shop_id,ticket_number,customer_name,customer_phone,customer_user_id,chair_id,barber_name,service_ids,service_summary,total_price_pence,estimated_duration_minutes,status,booked_by,loyalty_reward_type,loyalty_points_claimed,loyalty_discount_pence,loyalty_discount_percent,loyalty_reward_label)
 values(target_shop,1,trim(customer),coalesce(phone,''),customer_id,preferred_chair,coalesce(chosen_barber,''),selected_services,summaries,greatest(0,total_pence-discount),greatest(total_minutes,5),new_status,'customer',claimed_reward_type,case when claimed_reward_type is null then 0 else points end,discount,applied_percent,reward_label)
 returning id,ticket_number into new_id,assigned_ticket;
 if customer_id is not null then
   insert into public.customer_profiles(user_id,full_name,phone) values(customer_id,trim(customer),coalesce(phone,'')) on conflict(user_id) do update set full_name=excluded.full_name,phone=excluded.phone,updated_at=now();
 end if;
 appointment_id:=new_id; return next;
end; $function$;
