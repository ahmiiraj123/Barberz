revoke all privileges on table public.public_queue from public, anon, authenticated;
grant select on table public.public_queue to anon, authenticated;
comment on view public.public_queue is 'Read-only public projection of active queue tickets. Customer identity and contact details are not exposed.';
notify pgrst, 'reload schema';
