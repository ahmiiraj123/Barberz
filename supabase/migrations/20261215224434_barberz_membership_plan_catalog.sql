create table public.barberz_membership_plans (
 id uuid primary key default gen_random_uuid(),
 shop_id uuid not null references public.shops(id) on delete restrict,
 name text not null check (name = btrim(name) and char_length(name) between 1 and 80),
 price_pence integer not null check (price_pence between 0 and 9999999),
 billing_period text not null check (billing_period in ('weekly','monthly','yearly')),
 benefits text not null default '' check (char_length(benefits) <= 1500),
 is_active boolean not null default false,
 created_at timestamptz not null default now()
);
create unique index barberz_membership_plans_shop_name on public.barberz_membership_plans (shop_id, lower(name));
alter table public.barberz_membership_plans enable row level security;
revoke all on public.barberz_membership_plans from public, anon, authenticated;
grant select on public.barberz_membership_plans to authenticated;
grant insert (shop_id,name,price_pence,billing_period,benefits,is_active) on public.barberz_membership_plans to authenticated;
grant update (name,price_pence,billing_period,benefits,is_active) on public.barberz_membership_plans to authenticated;
create policy membership_plans_staff on public.barberz_membership_plans
 for all to authenticated
 using (exists (select 1 from public.shop_members m where m.shop_id=barberz_membership_plans.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')))
 with check (exists (select 1 from public.shop_members m where m.shop_id=barberz_membership_plans.shop_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin')));
