create or replace function barberz_private.capture_requested_barber()
returns trigger language plpgsql security definer set search_path='' as $fn$
declare assigned uuid; capture boolean := false;
begin
 if tg_op='INSERT' then
   capture := new.status in ('waiting','called') and new.chair_id is not null;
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
$fn$;
