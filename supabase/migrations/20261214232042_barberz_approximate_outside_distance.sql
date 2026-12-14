alter table bz_presence_private.latest add column if not exists approx_metres integer;
create or replace function public.bz_presence_send_v2(b uuid,proof uuid,reported text,approx_metres integer default null) returns boolean language plpgsql security definer set search_path='' as $$
declare sid uuid:=bz_presence_private.allowed_booking(b,proof);
begin
 if sid is null then return false;end if;
 if reported='clear' then delete from bz_presence_private.latest where booking_id=b;return true;end if;
 if reported is null or reported not in ('inside','outside','unknown') or not exists(select 1 from bz_presence_private.config where shop_id=sid and enabled) then return false;end if;
 if approx_metres is not null and (reported<>'outside' or approx_metres<0 or approx_metres>20100000 or mod(approx_metres,100)<>0) then return false;end if;
 insert into bz_presence_private.latest(booking_id,status,checked_at,approx_metres) values(b,reported,now(),approx_metres) on conflict(booking_id) do update set status=excluded.status,checked_at=excluded.checked_at,approx_metres=excluded.approx_metres;
 return true;
end $$;
create or replace function public.bz_presence_staff_v2(sid uuid) returns table(booking_id uuid,status text,checked_at timestamptz,approx_metres integer) language sql stable security definer set search_path='' as $$
select x.booking_id,x.status,x.checked_at,x.approx_metres from bz_presence_private.latest x join public.appointments a on a.id=x.booking_id
 join bz_presence_private.config c on c.shop_id=a.shop_id and c.enabled
 where a.shop_id=sid and a.status in ('waiting','called','serving') and x.checked_at > now()-interval '150 seconds'
 and exists(select 1 from public.shop_members m where m.shop_id=sid and m.user_id=auth.uid()) $$;

revoke all on function public.bz_presence_send_v2(uuid,uuid,text,integer),public.bz_presence_staff_v2(uuid) from public;
grant execute on function public.bz_presence_send_v2(uuid,uuid,text,integer) to anon,authenticated;
grant execute on function public.bz_presence_staff_v2(uuid) to authenticated;
