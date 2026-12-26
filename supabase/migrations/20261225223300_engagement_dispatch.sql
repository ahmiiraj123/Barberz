begin;
create or replace function public.bz_campaign_claim(p_email_ready boolean,p_whatsapp_ready boolean,p_limit integer default 5) returns jsonb language plpgsql security definer set search_path='' as $$
declare j record; payload jsonb:='[]'::jsonb; address text; allowed boolean;
begin
 -- Never retry a send with an unknown outcome automatically (prevents duplicates).
 update bz_growth_private.campaign_jobs set status='failed',result='delivery unknown',finished_at=now() where status='sending' and attempted_at<now()-interval '5 minutes';
 for j in select q.* from bz_growth_private.campaign_jobs q where q.status='queued' and (q.channel='email' or p_whatsapp_ready) order by q.id for update skip locked limit least(greatest(p_limit,1),8) loop
  address:=null;allowed:=false;
  if j.channel='email' then
   select a.email into address from auth.users a join bz_growth_private.marketing m on m.user_id=a.id where a.id=j.user_id and a.email_confirmed_at is not null and m.email_opt and m.email_address=a.email and not bz_growth_private.staff(a.id);
   allowed:=p_email_ready;
  else
   select v.phone into address from bz_growth_private.verified_phones v join bz_growth_private.marketing m on m.user_id=v.user_id where v.user_id=j.user_id and m.whatsapp_opt and m.phone=v.phone and not bz_growth_private.staff(v.user_id);
   allowed:=p_whatsapp_ready;
  end if;
  if address is null or not coalesce(allowed,false) then
   update bz_growth_private.campaign_jobs set status=case when address is null then 'skipped' else 'blocked' end,result=case when address is null then 'no current consent' else 'delivery provider unavailable' end,finished_at=now() where id=j.id;
  else
   update bz_growth_private.campaign_jobs set status='sending',attempted_at=now() where id=j.id;
   payload:=payload||jsonb_build_array((select jsonb_build_object('id',j.id,'channel',j.channel,'address',address,'subject',c.subject,'body',c.body,'unsubscribe',j.unsubscribe_token) from bz_growth_private.campaigns c where c.id=j.campaign_id));
  end if;
 end loop;
 return payload;
end $$;
create or replace function public.bz_campaign_pending() returns boolean language sql stable security definer set search_path='' as $$ select exists(select 1 from bz_growth_private.campaign_jobs where status='queued' or status='sending') $$;
revoke all on function public.bz_campaign_pending() from public,anon,authenticated;grant execute on function public.bz_campaign_pending() to service_role;
commit;
