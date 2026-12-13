create function public.add_next_barberz_chair(target_shop uuid)
returns table(id uuid, chair_number integer, barber_name text, status text)
language plpgsql security invoker set search_path='' as $$
declare next_number bigint;
begin
 if auth.uid() is null or not exists (
   select 1 from public.shop_members m where m.shop_id=target_shop and m.user_id=auth.uid() and m.role in ('owner','admin')
 ) then raise exception 'Only a shop owner or admin can add a chair.' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(target_shop::text,0));
 for attempt in 1..3 loop
  select coalesce(max(c.chair_number),0)::bigint+1 into next_number from public.chairs c where c.shop_id=target_shop;
  if next_number>2147483647 then raise exception 'No higher chair number is available.' using errcode='22003'; end if;
  begin
   return query insert into public.chairs as c (id,shop_id,chair_number,barber_name,status)
    values(gen_random_uuid(),target_shop,next_number::integer,'','idle')
    returning c.id,c.chair_number,c.barber_name,c.status;
   return;
  exception when unique_violation then
   if attempt=3 then raise; end if;
  end;
 end loop;
end;
$$;
revoke all on function public.add_next_barberz_chair(uuid) from public,anon,authenticated;
grant execute on function public.add_next_barberz_chair(uuid) to authenticated;
