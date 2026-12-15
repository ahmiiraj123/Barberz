create or replace function public.bz_confirm_walkin_chair(p_checkin_key uuid,p_name text,p_phone text,p_services uuid[],p_chair uuid default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb; b uuid;
begin
 if p_checkin_key is null or p_services is null or cardinality(p_services) not between 1 and 20 then raise exception using errcode='22023',message='Choose at least one service.';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz walkin:'||p_checkin_key::text,0));
 r:=public.bz_create_walkin_checkin(p_checkin_key,p_name,p_phone);
 b:=(r->>'appointment_id')::uuid;
 if coalesce(cardinality((select service_ids from public.appointments where id=b)),0)>0 then return r;end if;
 if p_chair is not null and not exists(select 1 from public.chairs c join public.appointments a on a.shop_id=c.shop_id where a.id=b and c.id=p_chair and c.status<>'unavailable') then raise exception using errcode='22023',message='That chair is no longer available. Choose another chair or Any available barber.';end if;
 perform public.bz_edit_active_booking(b,case when (r->>'linked')::boolean then null else p_checkin_key end,p_services,p_chair);
 return public.bz_walkin_status(p_checkin_key);
end $$;
revoke all on function public.bz_confirm_walkin_chair(uuid,text,text,uuid[],uuid) from public;
grant execute on function public.bz_confirm_walkin_chair(uuid,text,text,uuid[],uuid) to anon,authenticated;
