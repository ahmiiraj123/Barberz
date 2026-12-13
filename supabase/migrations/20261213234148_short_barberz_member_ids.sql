-- Add a short display ID without changing internal account IDs or their booking history.
alter table public.customer_profiles add column member_code text;
create unique index customer_profiles_member_code_uidx on public.customer_profiles(member_code);

create function barberz_private.assign_member_code()
returns trigger language plpgsql security definer set search_path = '' as $fn$
declare random_bytes bytea; candidate text; i integer; alphabet constant text := '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
begin
 if tg_op='UPDATE' then
   if old.member_code is not null then
     if new.member_code is distinct from old.member_code then
       raise exception 'Member ID cannot be changed.' using errcode='23514';
     end if;
     return new;
   end if;
 end if;
 loop
   random_bytes:=pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
   candidate:='';
   for i in 0..5 loop
     candidate:=candidate||substr(alphabet,(get_byte(random_bytes,i)&31)+1,1);
   end loop;
   perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('barberz:member-code:'||candidate,0));
   exit when not exists(select 1 from public.customer_profiles p where p.member_code=candidate);
 end loop;
 new.member_code:=candidate;
 return new;
end;
$fn$;
revoke all on function barberz_private.assign_member_code() from public,anon,authenticated;
create trigger customer_profiles_assign_member_code
 before insert or update of member_code on public.customer_profiles
 for each row execute function barberz_private.assign_member_code();
update public.customer_profiles set member_code='' where member_code is null;
alter table public.customer_profiles alter column member_code set not null,
 add constraint customer_profiles_member_code_valid check(member_code ~ '^[0-9A-HJKMNP-TV-Z]{6}$');

create function barberz_private.lookup_booking_member_code(target_shop uuid, supplied_code text)
returns uuid language plpgsql stable security definer set search_path = '' as $fn$
declare found_user uuid; normalized text;
begin
 if not public.is_shop_member(target_shop) then raise exception 'Staff access is required.' using errcode='42501'; end if;
 normalized:=translate(regexp_replace(upper(coalesce(supplied_code,'')),'[[:space:]-]','','g'),'OIL','011');
 if normalized !~ '^[0-9A-HJKMNP-TV-Z]{6}$' then
   raise exception 'Enter the six-character Member ID from the customer profile.';
 end if;
 select p.user_id into found_user
 from public.customer_profiles p
 where p.member_code=normalized and public.barberz_customer_in_shop(target_shop,p.user_id);
 if not found then raise exception 'No registered customer matches that Member ID for this shop.'; end if;
 return found_user;
end;
$fn$;
revoke all on function barberz_private.lookup_booking_member_code(uuid,text) from public,anon,authenticated;
grant execute on function barberz_private.lookup_booking_member_code(uuid,text) to authenticated;

create function public.create_admin_booking_by_member_id(
 target_shop uuid, booking_kind text, member_id text, customer text, phone text,
 selected_services uuid[], preferred_chair uuid default null
) returns table(appointment_id uuid, assigned_ticket integer)
language plpgsql security invoker set search_path = '' as $fn$
declare linked_user uuid; input_id text:=btrim(coalesce(member_id,''));
begin
 if not public.is_shop_member(target_shop) then raise exception 'Staff access is required.' using errcode='42501'; end if;
 if booking_kind='registered' then
   if input_id ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
     linked_user:=input_id::uuid; -- legacy IDs still work for existing staff bookmarks and reference copies
   else
     linked_user:=barberz_private.lookup_booking_member_code(target_shop,input_id);
   end if;
 elsif booking_kind='unregistered' and input_id<>'' then
   raise exception 'Unregistered bookings cannot link to a Member ID.';
 end if;
 return query select b.appointment_id,b.assigned_ticket
 from public.create_admin_booking(target_shop,booking_kind,linked_user,customer,phone,selected_services,preferred_chair) b;
end;
$fn$;
revoke all on function public.create_admin_booking_by_member_id(uuid,text,text,text,text,uuid[],uuid) from public,anon,authenticated;
grant execute on function public.create_admin_booking_by_member_id(uuid,text,text,text,text,uuid[],uuid) to authenticated;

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
    (select a.ticket_number,a.status,a.service_summary,a.barber_name,a.total_price_pence,a.created_at,a.completed_at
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
