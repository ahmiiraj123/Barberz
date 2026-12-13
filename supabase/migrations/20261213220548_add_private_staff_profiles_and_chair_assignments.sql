-- Private shop staff records (not login accounts).
create table public.staff_profiles (
 id uuid primary key default gen_random_uuid(),
 shop_id uuid not null references public.shops(id) on delete cascade,
 full_name text not null check (length(btrim(full_name)) between 1 and 100),
 phone text not null check (length(btrim(phone)) between 3 and 40),
 email text not null check (length(btrim(email)) between 3 and 254),
 created_at timestamptz not null default now(),
 unique (shop_id,id)
);
create unique index staff_profiles_shop_email_unique on public.staff_profiles(shop_id,lower(email));
alter table public.staff_profiles enable row level security;
revoke all on public.staff_profiles from public,anon,authenticated;
grant select,insert,update on public.staff_profiles to authenticated;
create policy "Owner and admin manage private staff profiles" on public.staff_profiles
 for all to authenticated
 using (exists (select 1 from public.shop_members m where m.shop_id=staff_profiles.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')))
 with check (exists (select 1 from public.shop_members m where m.shop_id=staff_profiles.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')));

alter table public.chairs add column staff_id uuid;
alter table public.chairs add constraint chairs_staff_same_shop
 foreign key (shop_id,staff_id) references public.staff_profiles(shop_id,id);
create unique index chairs_one_active_assignment_per_staff on public.chairs(shop_id,staff_id) where staff_id is not null;

create function public.guard_staff_chair_assignment() returns trigger
language plpgsql security definer set search_path='' as $$
declare is_changed boolean; linked_name text;
begin
 if tg_op='INSERT' then is_changed := new.staff_id is not null;
 else is_changed := new.staff_id is distinct from old.staff_id; end if;

 if is_changed then
   if auth.uid() is not null and not exists (
    select 1 from public.shop_members m where m.shop_id=new.shop_id and m.user_id=auth.uid() and m.role in ('owner','admin')
   ) then raise exception 'Only a shop owner or admin can assign staff.' using errcode='42501'; end if;
   if tg_op='UPDATE' and exists (
    select 1 from public.appointments a where a.shop_id=new.shop_id and a.chair_id=new.id and a.status='serving'
   ) then raise exception 'Complete the active booking before changing staff.' using errcode='23514'; end if;
 end if;
 if new.staff_id is not null then
   select p.full_name into linked_name from public.staff_profiles p where p.shop_id=new.shop_id and p.id=new.staff_id;
   if not found then raise exception 'Choose a staff member from this shop.' using errcode='23503'; end if;
   new.barber_name:=linked_name;
 elsif is_changed then
   new.barber_name:='';
 end if;
 return new;
end;
$$;
revoke all on function public.guard_staff_chair_assignment() from public,anon,authenticated;
create trigger guard_staff_chair_assignment before insert or update of staff_id,barber_name on public.chairs
for each row execute function public.guard_staff_chair_assignment();

create function public.refresh_chair_staff_name() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update public.chairs c set barber_name=new.full_name where c.shop_id=new.shop_id and c.staff_id=new.id;
 return new;
end;
$$;
revoke all on function public.refresh_chair_staff_name() from public,anon,authenticated;
create trigger refresh_chair_staff_name after update of full_name on public.staff_profiles
for each row when (old.full_name is distinct from new.full_name) execute function public.refresh_chair_staff_name();
