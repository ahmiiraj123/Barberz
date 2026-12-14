create schema if not exists bz_storefront_private;
revoke all on schema bz_storefront_private from public,anon,authenticated;
create table if not exists bz_storefront_private.preferences (
 shop_id uuid primary key references public.shops(id) on delete cascade,
 headline text not null default '' check (char_length(headline)<=80),
 notice text not null default '' check (char_length(notice)<=240),
 show_services boolean not null default true,
 show_queue boolean not null default true
);
alter table bz_storefront_private.preferences enable row level security;
revoke all on table bz_storefront_private.preferences from public,anon,authenticated;

create or replace function public.get_barberz_storefront_preferences(target_shop uuid)
returns jsonb language sql stable security definer set search_path to ''
as $$
 select pg_catalog.jsonb_build_object(
   'headline',coalesce(p.headline,''), 'notice',coalesce(p.notice,''),
   'show_services',coalesce(p.show_services,true),'show_queue',coalesce(p.show_queue,true))
 from public.shops s left join bz_storefront_private.preferences p on p.shop_id=s.id
 where s.id=target_shop and s.slug='barberz'
$$;
revoke all on function public.get_barberz_storefront_preferences(uuid) from public;
grant execute on function public.get_barberz_storefront_preferences(uuid) to anon,authenticated;

create or replace function public.set_barberz_storefront_preferences(
 target_shop uuid,p_headline text,p_notice text,p_show_services boolean,p_show_queue boolean)
returns jsonb language plpgsql security definer set search_path to ''
as $$
declare
 actor uuid:=auth.uid();
 clean_headline text:=pg_catalog.btrim(coalesce(p_headline,''));
 clean_notice text:=pg_catalog.btrim(coalesce(p_notice,''));
begin
 if actor is null or not exists (
    select 1 from public.shop_members m join public.shops s on s.id=m.shop_id
    where m.shop_id=target_shop and s.slug='barberz' and m.user_id=actor and m.role in ('owner','admin')
 ) then raise exception using errcode='42501',message='Only a shop owner or admin can change the customer page.'; end if;
 clean_notice:=pg_catalog.replace(pg_catalog.replace(clean_notice,E'\r\n',E'\n'),E'\r',E'\n');
 if pg_catalog.char_length(clean_headline)>80 or pg_catalog.char_length(clean_notice)>240
    or clean_headline ~ '[[:cntrl:]]'
    or pg_catalog.replace(clean_notice,E'\n','') ~ '[[:cntrl:]]'
    or p_show_services is null or p_show_queue is null then
   raise exception using errcode='22023',message='Check the headline, notice and display settings.';
 end if;
 insert into bz_storefront_private.preferences(shop_id,headline,notice,show_services,show_queue)
 values(target_shop,clean_headline,clean_notice,p_show_services,p_show_queue)
 on conflict (shop_id) do update set
  headline=excluded.headline,notice=excluded.notice,show_services=excluded.show_services,show_queue=excluded.show_queue;
 return public.get_barberz_storefront_preferences(target_shop);
end;
$$;
revoke all on function public.set_barberz_storefront_preferences(uuid,text,text,boolean,boolean) from public,anon;
grant execute on function public.set_barberz_storefront_preferences(uuid,text,text,boolean,boolean) to authenticated;
