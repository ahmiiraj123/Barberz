create or replace function public.bz_confirm_walkin_services(p_checkin_key uuid,p_name text,p_phone text,p_services uuid[])
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb; b uuid;
begin
 if p_checkin_key is null or p_services is null or cardinality(p_services) not between 1 and 20 then
  raise exception using errcode='22023',message='Choose at least one service.';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz walkin:'||p_checkin_key::text,0));
 r:=public.bz_create_walkin_checkin(p_checkin_key,p_name,p_phone);
 b:=(r->>'appointment_id')::uuid;
 if coalesce(cardinality((select service_ids from public.appointments where id=b)),0)>0 then return r;end if;
 perform public.bz_edit_active_booking(b,case when (r->>'linked')::boolean then null else p_checkin_key end,p_services,null);
 return public.bz_walkin_status(p_checkin_key);
end
$$;
revoke all on function public.bz_confirm_walkin_services(uuid,text,text,uuid[]) from public;
grant execute on function public.bz_confirm_walkin_services(uuid,text,text,uuid[]) to anon,authenticated;
