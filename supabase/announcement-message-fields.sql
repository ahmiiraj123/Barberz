alter table public.barberz_call_templates
 drop constraint barberz_announcement_body_format,
 add constraint barberz_announcement_body_format check(
   char_length(body) <= 160
   and regexp_replace(body, '\{(booking|customer|barber|chair)\}', '', 'g') !~ '[{}<>]'
 );
