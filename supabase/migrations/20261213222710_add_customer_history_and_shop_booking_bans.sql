-- Private, shop-scoped customer booking bans. Existing appointments and points are retained.
create table public.customer_booking_bans (
 shop_id uuid not null references public.shops(id) on delete cascade,
 customer_user_id uuid not null references auth.users(id) on delete cascade,
 banned_at timestamptz not null default now(),
 banned_by uuid references auth.users(id) on delete set null,
 reason text not null default '' check (length(reason)<=240),
 primary key (shop_id,customer_user_id)
);
alter table public.customer_booking_bans enable row level security;
revoke all on public.customer_booking_bans from PUBLIC,anon,authenticated;

create function public.barberz_can_manage_customers(target_shop uuid) returns boolean
language sql stable security invoker set search_path='' as $$
 select auth.uid() is not null and exists (
   select 1 from public.shop_members m where m.shop_id=target_shop and m.user_id=auth.uid() and m.role in ('owner','admin')
 );
$$;
revoke all on function public.barberz_can_manage_customers(uuid) from PUBLIC,anon,authenticated;

create function public.barberz_customer_in_shop(target_shop uuid,target_user uuid) returns boolean
language sql stable security invoker set search_path='' as $$
 select not exists (select 1 from public.shop_members m where m.shop_id=target_shop and m.user_id=target_user)
 and (exists (select 1 from public.appointments a where a.shop_id=target_shop and a.customer_user_id=target_user)
 or (exists (select 1 from public.customer_profiles p where p.user_id=target_user)
 and not exists (select 1 from public.shops s where s.id<>target_shop)));
$$;
revoke all on function public.barberz_customer_in_shop(uuid,uuid) from PUBLIC,anon,authenticated;

create or replace function public.admin_customer_loyalty_overview(target_shop uuid)
returns table(user_id uuid,email text,full_name text,phone text,loyalty_points integer,booking_count bigint)
language plpgsql security definer set search_path='' as $$
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 return query select u.id,u.email::text,coalesce(cp.full_name,''),coalesce(cp.phone,''),coalesce(cp.loyalty_points,0),
  count(a.id)::bigint from auth.users u
 left join public.customer_profiles cp on cp.user_id=u.id
 left join public.appointments a on a.customer_user_id=u.id and a.shop_id=target_shop
 where public.barberz_customer_in_shop(target_shop,u.id)
 group by u.id,u.email,cp.full_name,cp.phone,cp.loyalty_points order by coalesce(cp.full_name,''),u.email;
end;
$$;
revoke all on function public.admin_customer_loyalty_overview(uuid) from PUBLIC,anon,authenticated;
grant execute on function public.admin_customer_loyalty_overview(uuid) to authenticated;

create function public.admin_past_appointments(target_shop uuid,search_text text default '',filter_status text default '',page_offset integer default 0,page_size integer default 20)
returns table(ticket_number integer,customer_name text,customer_user_id uuid,barber_name text,service_summary text,status text,history_at timestamptz,total_price_pence integer,total_count bigint)
language plpgsql stable security definer set search_path='' as $$
declare needle text:=lower(left(btrim(coalesce(search_text,'')),100)); filter_value text:=coalesce(filter_status,'');
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if filter_value not in ('','all','completed','cancelled','no_show') then raise exception 'Unknown history filter' using errcode='22023'; end if;
 return query select a.ticket_number,a.customer_name,a.customer_user_id,a.barber_name,a.service_summary,a.status,
  coalesce(a.completed_at,a.started_at,a.created_at),a.total_price_pence,count(*) over()
 from public.appointments a where a.shop_id=target_shop and a.status in ('completed','cancelled','no_show')
  and (filter_value in ('','all') or a.status=filter_value)
  and (needle='' or strpos(lower(concat_ws(' ',a.customer_name,a.barber_name,a.service_summary,
  a.ticket_number,'B'||repeat('0',greatest(0,3-length(a.ticket_number::text)))||a.ticket_number,a.customer_user_id)),needle)>0)
 order by coalesce(a.completed_at,a.started_at,a.created_at) desc,a.ticket_number desc
 offset greatest(coalesce(page_offset,0),0) limit least(50,greatest(1,coalesce(page_size,20)));
end;
$$;
revoke all on function public.admin_past_appointments(uuid,text,text,integer,integer) from PUBLIC,anon,authenticated;
grant execute on function public.admin_past_appointments(uuid,text,text,integer,integer) to authenticated;

create function public.admin_customer_detail(target_shop uuid,target_user uuid,page_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare output jsonb; offset_at integer:=greatest(0,coalesce(page_offset,0));
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if not public.barberz_customer_in_shop(target_shop,target_user) then raise exception 'Customer not found for this shop' using errcode='22023'; end if;
 select jsonb_build_object(
  'name',coalesce(nullif(p.full_name,''),'Registered customer'),'email',u.email,'phone',coalesce(p.phone,''),
  'loyalty_points',coalesce(p.loyalty_points,0),'banned',b.customer_user_id is not null,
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
$$;
revoke all on function public.admin_customer_detail(uuid,uuid,integer) from PUBLIC,anon,authenticated;
grant execute on function public.admin_customer_detail(uuid,uuid,integer) to authenticated;

create function public.admin_set_customer_booking_ban(target_shop uuid,target_user uuid,should_ban boolean,staff_reason text default '')
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if not public.barberz_customer_in_shop(target_shop,target_user) then raise exception 'Customer not found for this shop' using errcode='22023'; end if;
 if should_ban is null then raise exception 'Choose whether to ban the customer' using errcode='22023'; end if;
 if length(btrim(coalesce(staff_reason,'')))>240 then raise exception 'Reason must be 240 characters or fewer' using errcode='22023'; end if;
 if should_ban then
   insert into public.customer_booking_bans(shop_id,customer_user_id,banned_by,reason)
   values(target_shop,target_user,auth.uid(),btrim(coalesce(staff_reason,'')))
   on conflict (shop_id,customer_user_id) do nothing;
 else delete from public.customer_booking_bans b where b.shop_id=target_shop and b.customer_user_id=target_user; end if;
 return should_ban;
end;
$$;
revoke all on function public.admin_set_customer_booking_ban(uuid,uuid,boolean,text) from PUBLIC,anon,authenticated;
grant execute on function public.admin_set_customer_booking_ban(uuid,uuid,boolean,text) to authenticated;

create function public.guard_customer_booking_ban() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.customer_booking_bans b where b.shop_id=new.shop_id
  and (b.customer_user_id=new.customer_user_id or (new.booked_by='customer' and b.customer_user_id=auth.uid())))
 then raise exception 'This account is not allowed to make new bookings at this shop.' using errcode='42501'; end if;
 return new;
end;
$$;
revoke all on function public.guard_customer_booking_ban() from PUBLIC,anon,authenticated;
create trigger guard_customer_booking_ban before insert on public.appointments
for each row execute function public.guard_customer_booking_ban();

create index if not exists appointments_barberz_customer_history_idx
 on public.appointments(shop_id,customer_user_id,created_at desc) where customer_user_id is not null;
