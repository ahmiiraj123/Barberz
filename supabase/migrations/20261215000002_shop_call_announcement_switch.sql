alter table public.shops add column if not exists call_announcements_enabled boolean not null default true;

create or replace function public.bz_set_call_announcements(target_shop uuid, enabled boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare saved boolean;
begin
  if enabled is null then
    raise exception 'Choose whether announcements are on or off' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.shop_members m
    where m.shop_id = target_shop and m.user_id = auth.uid() and m.role in ('owner','admin')
  ) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  update public.shops s set call_announcements_enabled = enabled
  where s.id = target_shop and s.slug = 'barberz'
  returning s.call_announcements_enabled into saved;
  if not found then
    raise exception 'Shop not found' using errcode = '22023';
  end if;
  return saved;
end;
$$;

revoke all on function public.bz_set_call_announcements(uuid, boolean) from public, anon;
grant execute on function public.bz_set_call_announcements(uuid, boolean) to authenticated;

create or replace function public.bz_guard_call_announcement_setting()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.call_announcements_enabled is distinct from old.call_announcements_enabled
 and coalesce(auth.role(),'') in ('authenticated','anon')
 and not exists (
   select 1 from public.shop_members m
   where m.shop_id = old.id and m.user_id = auth.uid() and m.role in ('owner','admin')
 ) then
   raise exception 'Not authorised' using errcode='42501';
 end if;
 return new;
end;
$$;
revoke execute on function public.bz_guard_call_announcement_setting() from public, anon, authenticated;
drop trigger if exists bz_guard_call_announcement_setting on public.shops;
create trigger bz_guard_call_announcement_setting before update of call_announcements_enabled on public.shops
for each row execute function public.bz_guard_call_announcement_setting();