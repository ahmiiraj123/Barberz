create function public.update_barberz_announcement_settings(target_shop uuid,new_speed integer default null,new_voice text default null)
returns jsonb language plpgsql security invoker set search_path='' as $fn$
declare saved jsonb;
begin
 if auth.uid() is null or not exists(select 1 from public.shop_members m where m.shop_id=target_shop and m.user_id=auth.uid() and m.role in ('owner','admin')) then raise exception 'Not authorised' using errcode='42501'; end if;
 if new_speed is null and new_voice is null then raise exception 'Choose a setting to change' using errcode='22023'; end if;
 if new_speed is not null and new_speed not between 75 and 150 then raise exception 'Choose a speed between 75 and 150 percent' using errcode='22023'; end if;
 if new_voice is not null and new_voice not in ('female','male') then raise exception 'Choose a supported announcement voice' using errcode='22023'; end if;
 update public.shops s set call_speed_percent=coalesce(new_speed,s.call_speed_percent),call_voice=coalesce(new_voice,s.call_voice) where s.id=target_shop
 returning jsonb_build_object('speed',s.call_speed_percent,'voice',s.call_voice) into saved;
 if not found then raise exception 'Could not save shop settings' using errcode='42501'; end if;
 return saved;
end;
$fn$;
revoke all on function public.update_barberz_announcement_settings(uuid,integer,text) from public,anon,authenticated;
grant execute on function public.update_barberz_announcement_settings(uuid,integer,text) to authenticated;
