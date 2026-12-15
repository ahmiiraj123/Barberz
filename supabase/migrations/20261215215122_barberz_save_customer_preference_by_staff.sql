alter table public.customer_profiles add column if not exists preferred_staff_id uuid;
comment on column public.customer_profiles.preferred_staff_id is 'Stable barber choice; intentionally retained after staff removal so the customer can be prompted to choose a replacement.';
create or replace function public.bz_customer_barber_choices()
returns table(staff_id uuid, display_name text, chair_id uuid)
language sql stable security definer set search_path = '' as $fn$
 select b.id,b.full_name,pick.id
 from public.staff_profiles b
 join public.shops s on s.id=b.shop_id and s.slug='barberz'
 left join lateral (
   select c.id from public.chairs c
   where c.shop_id=b.shop_id and c.staff_id=b.id and c.status<>'unavailable'
   order by c.chair_number limit 1
 ) pick on true
 where auth.uid() is not null and b.is_active and b.archived_at is null
 order by b.full_name,b.id
$fn$;
revoke all on function public.bz_customer_barber_choices() from public,anon,authenticated;
grant execute on function public.bz_customer_barber_choices() to authenticated;
create or replace function barberz_private.normalize_customer_barber_preference()
returns trigger language plpgsql security definer set search_path = '' as $fn$
begin
 if not coalesce(new.remember_barber_preference,false) then
   new.preferred_staff_id:=null;
 elsif new.preferred_chair_id is not null then
   select b.id into new.preferred_staff_id from public.chairs c
    join public.shops s on s.id=c.shop_id and s.slug='barberz'
    join public.staff_profiles b on b.shop_id=c.shop_id and b.id=c.staff_id
    where c.id=new.preferred_chair_id and b.is_active and b.archived_at is null;
 elsif new.preferred_staff_id is not null and
       (tg_op='INSERT' or new.preferred_staff_id is distinct from old.preferred_staff_id) and
       not exists(select 1 from public.staff_profiles b join public.shops s on s.id=b.shop_id
                  where s.slug='barberz' and b.id=new.preferred_staff_id and b.is_active and b.archived_at is null)
 then raise exception using errcode='22023',message='This barber is no longer available. Choose another barber.';
 end if;
 new.preferred_chair_id:=null;
 return new;
end;
$fn$;
revoke all on function barberz_private.normalize_customer_barber_preference() from public,anon,authenticated;
drop trigger if exists bz_customer_barber_preference on public.customer_profiles;
create trigger bz_customer_barber_preference before insert or update of preferred_chair_id,preferred_staff_id,remember_barber_preference on public.customer_profiles for each row execute function barberz_private.normalize_customer_barber_preference();
update public.customer_profiles set preferred_chair_id=preferred_chair_id where preferred_chair_id is not null;
