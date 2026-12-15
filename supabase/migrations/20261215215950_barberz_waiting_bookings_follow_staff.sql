alter table public.appointments add column if not exists requested_staff_id uuid;
comment on column public.appointments.requested_staff_id is 'Barber requested for a waiting ticket, separate from the chair and served staff history.';
create index if not exists bz_waiting_requested_staff_idx on public.appointments (shop_id,requested_staff_id) where status='waiting' and requested_staff_id is not null;

create or replace function barberz_private.capture_requested_barber()
returns trigger language plpgsql security definer set search_path='' as $fn$
declare assigned uuid; capture boolean := false;
begin
 if tg_op='INSERT' then
   capture := new.status='waiting';
 elsif new.status='waiting' and new.chair_id is distinct from old.chair_id then
   capture := true;
 end if;
 if capture then
   select c.staff_id into assigned from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id for share;
   new.requested_staff_id:=assigned;
 end if;
 if tg_op='UPDATE' and old.status='waiting' and new.status in ('called','serving') and old.requested_staff_id is not null then
   if not exists(select 1 from public.chairs c where c.shop_id=new.shop_id and c.id=new.chair_id and c.staff_id=old.requested_staff_id and c.status<>'unavailable') then
     raise exception using errcode='23514',message='Assign this booking’s requested barber to a chair before calling or starting it.';
   end if;
 end if;
 return new;
end;
$fn$;
revoke all on function barberz_private.capture_requested_barber() from public,anon,authenticated;
drop trigger if exists bz_capture_requested_barber on public.appointments;
create trigger bz_capture_requested_barber before insert or update of chair_id,status on public.appointments for each row execute function barberz_private.capture_requested_barber();

create or replace function barberz_private.move_waiting_barber_bookings()
returns trigger language plpgsql security definer set search_path='' as $fn$
begin
 if tg_op='UPDATE' then
   if new.staff_id is not distinct from old.staff_id then return null; end if;
   if old.staff_id is not null and exists(select 1 from public.appointments a where a.shop_id=old.shop_id and a.chair_id=old.id and a.requested_staff_id=old.staff_id and a.status='called') then
    raise exception using errcode='23514',message='This barber already has a called ticket. Return the ticket to waiting or finish the visit before moving chairs.';
   end if;
 end if;
 if new.staff_id is not null then
   update public.appointments a set chair_id=new.id,barber_name=new.barber_name
    where a.shop_id=new.shop_id and a.requested_staff_id=new.staff_id and a.status='waiting' and a.chair_id is distinct from new.id;
 end if;
 return null;
end;
$fn$;
revoke all on function barberz_private.move_waiting_barber_bookings() from public,anon,authenticated;
drop trigger if exists bz_move_waiting_barber_bookings on public.chairs;
create trigger bz_move_waiting_barber_bookings after insert or update of staff_id on public.chairs for each row execute function barberz_private.move_waiting_barber_bookings();

update public.appointments a set requested_staff_id=c.staff_id
from public.chairs c 
where a.status='waiting' and a.chair_id=c.id and a.shop_id=c.shop_id and a.requested_staff_id is null and c.staff_id is not null
  and (nullif(btrim(a.barber_name),'') is null or lower(btrim(a.barber_name))=lower(btrim(c.barber_name)));
