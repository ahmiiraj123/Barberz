-- Public brand assets are intentionally visible; writes are restricted to the shop owner/admin.
create table public.barberz_branding (
  shop_id uuid primary key references public.shops(id) on delete cascade,
  display_name text not null default '' check (char_length(display_name)<=52 and display_name=btrim(display_name) and display_name !~ '[[:cntrl:]<>]'),
  logo_data text check (logo_data is null or (octet_length(logo_data)<=150000 and logo_data ~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$')),
  favicon_data text check (favicon_data is null or (octet_length(favicon_data)<=24000 and favicon_data ~ '^data:image/png;base64,[A-Za-z0-9+/]+={0,2}$'))
);
alter table public.barberz_branding enable row level security;
revoke all on public.barberz_branding from public,anon,authenticated;
grant select on public.barberz_branding to anon,authenticated;
grant insert,update on public.barberz_branding to authenticated;
create policy "Public brand is visible" on public.barberz_branding for select to anon,authenticated using (true);
create policy "Managers insert branding" on public.barberz_branding for insert to authenticated
with check (exists (select 1 from public.shop_members m where m.shop_id=barberz_branding.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')));
create policy "Managers update branding" on public.barberz_branding for update to authenticated
using (exists (select 1 from public.shop_members m where m.shop_id=barberz_branding.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')))
with check (exists (select 1 from public.shop_members m where m.shop_id=barberz_branding.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')));
create function public.get_barberz_branding()
returns table(display_name text,logo_data text,favicon_data text)
language sql stable security invoker set search_path = ''
as $$
 select b.display_name,b.logo_data,b.favicon_data
 from public.barberz_branding b join public.shops s on s.id=b.shop_id
 where s.slug='barberz'
$$;
revoke all on function public.get_barberz_branding() from public;
grant execute on function public.get_barberz_branding() to anon,authenticated;
