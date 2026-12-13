alter table public.shops add column call_speed_percent integer not null default 100 check (call_speed_percent between 75 and 150);
create function public.admin_set_barber_call_speed(target_shop uuid,speed_percent integer)
returns integer language plpgsql security definer set search_path='' as $$
declare result integer;
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if speed_percent is null or speed_percent not between 75 and 150 then raise exception 'Choose a speed between 75 and 150 percent' using errcode='22023'; end if;
 update public.shops s set call_speed_percent=speed_percent where s.id=target_shop returning s.call_speed_percent into result;
 return result;
end;
$$;
revoke all on function public.admin_set_barber_call_speed(uuid,integer) from PUBLIC,anon,authenticated;
grant execute on function public.admin_set_barber_call_speed(uuid,integer) to authenticated;
