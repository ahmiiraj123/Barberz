-- Encrypted gateway state; no plaintext WhatsApp auth or app credentials are stored.
create table if not exists bz_wa_private.gateway_state (
 singleton boolean primary key default true check(singleton),
 generation uuid not null default gen_random_uuid(),
 ciphertext text check(ciphertext is null or length(ciphertext)<=4000000),
 updated_at timestamptz not null default now()
);
insert into bz_wa_private.gateway_state(singleton) values(true) on conflict do nothing;
alter table bz_wa_private.gateway_state enable row level security;
revoke all on bz_wa_private.gateway_state from public,anon,authenticated;
create or replace function public.bz_wa_gateway_claim() returns jsonb language plpgsql security definer set search_path='' as $$
declare r bz_wa_private.gateway_state;
begin update bz_wa_private.gateway_state set generation=gen_random_uuid() where singleton returning * into r;return jsonb_build_object('generation',r.generation,'ciphertext',r.ciphertext);end $$;
create or replace function public.bz_wa_gateway_put(p_generation uuid,p_ciphertext text) returns boolean language plpgsql security definer set search_path='' as $$
begin if p_ciphertext is null or length(p_ciphertext)<40 or length(p_ciphertext)>4000000 then return false;end if;
update bz_wa_private.gateway_state set ciphertext=p_ciphertext,updated_at=now() where singleton and generation=p_generation;return found;end $$;
revoke all on function public.bz_wa_gateway_claim() from public,anon,authenticated;
revoke all on function public.bz_wa_gateway_put(uuid,text) from public,anon,authenticated;
grant execute on function public.bz_wa_gateway_claim() to service_role;
grant execute on function public.bz_wa_gateway_put(uuid,text) to service_role;
