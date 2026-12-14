create table if not exists public.barberz_call_templates(
  shop_id uuid primary key references public.shops(id) on delete cascade,
  body text not null,
  constraint barberz_announcement_body_format check(
    body = '' or (
      char_length(body) between 16 and 160
      and body like '%{booking}%'
      and body like '%{chair}%'
      and replace(replace(body, '{booking}', ''), '{chair}', '') !~ '[{}<>]'
      and char_length(body) - char_length(replace(body, '{booking}', '')) = 9
      and char_length(body) - char_length(replace(body, '{chair}', '')) = 7
    )
  )
);
alter table public.barberz_call_templates enable row level security;
revoke all on public.barberz_call_templates from public, anon, authenticated;
grant select, insert, update on public.barberz_call_templates to authenticated;
create policy "Team can read calls" on public.barberz_call_templates for select to authenticated
using (exists (select 1 from public.shop_members m where m.shop_id=barberz_call_templates.shop_id and m.user_id=(select auth.uid())));
create policy "Managers can create calls" on public.barberz_call_templates for insert to authenticated
with check (exists (select 1 from public.shop_members m where m.shop_id=barberz_call_templates.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')));
create policy "Managers can edit calls" on public.barberz_call_templates for update to authenticated
using (exists (select 1 from public.shop_members m where m.shop_id=barberz_call_templates.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')))
with check (exists (select 1 from public.shop_members m where m.shop_id=barberz_call_templates.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')));
