create function public.bz_delete_customer_account(p_shop uuid,p_customer uuid,p_confirm text)
returns boolean language plpgsql security definer set search_path='' as $$
declare
 v_actor uuid := auth.uid();
begin
 if v_actor is null or p_confirm is distinct from 'DELETE' or p_customer is null or p_customer=v_actor
  or not exists(select 1 from auth.sessions s where s.user_id=v_actor and s.id::text=(auth.jwt()->>'session_id') and (s.not_after is null or s.not_after>now()))
  or not exists(select 1 from public.shop_members m join public.shops h on h.id=m.shop_id
    where m.shop_id=p_shop and m.user_id=v_actor and m.role='owner' and h.slug='barberz') then
  raise exception using errcode='42501',message='Only the signed-in Barberz owner can delete a customer account.';
 end if;
 if exists(select 1 from public.shops h where h.id<>p_shop) then
  raise exception using errcode='42501',message='Account deletion is not available in a shared-shop database.';
 end if;
 perform 1 from auth.users u where u.id=p_customer for update;
 if not found or not exists(select 1 from public.customer_profiles c where c.user_id=p_customer)
   or exists(select 1 from public.shop_members m where m.user_id=p_customer) then
  raise exception using errcode='42501',message='This account cannot be deleted from Users and Loyalty.';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bz active user:'||p_shop::text||':'||p_customer::text,0));
 perform 1 from public.appointments a where a.shop_id=p_shop and a.customer_user_id=p_customer order by a.id for update;
 if exists(select 1 from public.appointments a where a.shop_id=p_shop and a.customer_user_id=p_customer and a.status in ('waiting','called','serving')) then
  raise exception using errcode='PBA02',message='This customer has an active booking. Complete or cancel it before deleting the account.';
 end if;
 update public.appointments
  set customer_user_id=null,customer_name='Deleted customer',customer_phone='',customer_claim_blocked=true
  where shop_id=p_shop and customer_user_id=p_customer;
 delete from auth.users where id=p_customer;
 return found;
end $$;
revoke all on function public.bz_delete_customer_account(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.bz_delete_customer_account(uuid,uuid,text) to authenticated;
