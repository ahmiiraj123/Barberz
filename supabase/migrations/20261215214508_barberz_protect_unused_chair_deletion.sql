create or replace function public.bz_delete_unused_chair(target_shop uuid, target_chair uuid)
returns uuid language plpgsql security definer set search_path = '' as $fn$
declare c public.chairs%rowtype; open_flag boolean; acting_user uuid := auth.uid();
begin
 if acting_user is null or not exists(
  select 1 from public.shop_members m where m.shop_id=target_shop and m.user_id=acting_user and m.role='owner'
 ) then raise exception using errcode='42501',message='Only the shop owner can delete a chair.'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(target_shop::text,0));
 select s.bookings_open into open_flag from public.shops s where s.id=target_shop for update;
 select * into c from public.chairs x where x.shop_id=target_shop and x.id=target_chair for update;
 if not found then raise exception using errcode='P0002',message='Chair not found. Refresh Settings.'; end if;
 if c.status='busy' or c.staff_id is not null or btrim(coalesce(c.barber_name,''))<>'' then
  raise exception using errcode='P0001',message='This chair is in use or has a barber assigned.';
 end if;
 if exists(select 1 from public.appointments a where a.chair_id=c.id)
    or exists(select 1 from public.customer_profiles p where p.preferred_chair_id=c.id)
    or exists(select 1 from public.public_queue q where q.chair_id=c.id) then
  raise exception using errcode='P0001',message='This chair is linked to bookings, queue entries or customer preferences.';
 end if;
 if coalesce(open_flag,true) and c.status<>'unavailable' and not exists(
  select 1 from public.chairs x where x.shop_id=target_shop and x.id<>c.id and x.status in ('idle','busy')
 ) then raise exception using errcode='P0001',message='Keep at least one working chair while bookings are open.'; end if;
 delete from public.chairs x where x.shop_id=target_shop and x.id=c.id;
 return c.id;
end;
$fn$;
revoke all on function public.bz_delete_unused_chair(uuid,uuid) from public, anon, authenticated;
grant execute on function public.bz_delete_unused_chair(uuid,uuid) to authenticated;
revoke delete on table public.chairs from public, anon, authenticated;
