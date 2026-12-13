alter table public.shops add column call_voice text not null default 'female' check(call_voice in ('female','male'));
create function public.admin_set_barber_call_audio(target_shop uuid,speed_percent integer,voice_name text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare saved jsonb;
begin
 if not public.barberz_can_manage_customers(target_shop) then raise exception 'Not authorised' using errcode='42501'; end if;
 if speed_percent is null or speed_percent not between 75 and 150 then raise exception 'Choose a speed between 75 and 150 percent' using errcode='22023'; end if;
 if voice_name is null or voice_name not in ('female','male') then raise exception 'Choose a supported announcement voice' using errcode='22023'; end if;
 update public.shops s set call_speed_percent=speed_percent,call_voice=voice_name where s.id=target_shop
 returning jsonb_build_object('speed',s.call_speed_percent,'voice',s.call_voice) into saved;
 return saved;
end;
$$;
revoke all on function public.admin_set_barber_call_audio(uuid,integer,text) from PUBLIC,anon,authenticated;
grant execute on function public.admin_set_barber_call_audio(uuid,integer,text) to authenticated;
