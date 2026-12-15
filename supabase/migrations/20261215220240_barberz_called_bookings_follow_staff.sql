CREATE OR REPLACE FUNCTION barberz_private.capture_requested_barber()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare assigned uuid; capture boolean := false;
begin
 if tg_op='INSERT' then
   capture := new.status='waiting';
 elsif old.status in ('waiting','called') and new.status in ('waiting','called') and new.chair_id is distinct from old.chair_id then
   capture := true;
 end if;
 if capture then
   select c.staff_id into assigned from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id for share;
   new.requested_staff_id:=assigned;
 end if;
 if tg_op='UPDATE' and old.status in ('waiting','called') and new.status in ('called','serving') and old.requested_staff_id is not null then
   if not exists(select 1 from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id and c.staff_id=old.requested_staff_id and c.status<>'unavailable') then
     raise exception using errcode='23514',message='Assign this booking’s requested barber to a chair before calling or starting it.';
   end if;
 end if;
 return new;
end;
$function$;

CREATE OR REPLACE FUNCTION barberz_private.move_waiting_barber_bookings()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if tg_op='UPDATE' and new.staff_id is not distinct from old.staff_id then return null; end if;
 if new.staff_id is not null then
   if exists(select 1 from public.appointments a where a.shop_id=new.shop_id and a.chair_id=new.id and a.status='called' and a.requested_staff_id is distinct from new.staff_id)
      and exists(select 1 from public.appointments a where a.shop_id=new.shop_id and a.requested_staff_id=new.staff_id and a.status='called' and a.chair_id is distinct from new.id)
   then raise exception using errcode='23514',message='The destination chair already has a called ticket. Finish it or choose another chair.'; end if;
   update public.appointments a set chair_id=new.id,barber_name=new.barber_name
    where a.shop_id=new.shop_id and a.requested_staff_id=new.staff_id and a.status in ('waiting','called') and a.chair_id is distinct from new.id;
 end if;
 return null;
end;
$function$;

create index if not exists bz_called_requested_staff_idx on public.appointments (shop_id,requested_staff_id) where status='called' and requested_staff_id is not null;
