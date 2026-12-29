-- Lets a signed-in user delete their own sign-in record without a service-role key.
create or replace function public.delete_own_account() returns void
language sql security definer set search_path = ''
as $$ delete from auth.users where id = auth.uid() $$;

-- Supabase grants new public functions to anon by default.
revoke all on function public.delete_own_account() from public, anon;
grant execute on function public.delete_own_account() to authenticated;
