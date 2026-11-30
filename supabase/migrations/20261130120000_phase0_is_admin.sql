-- Phase 0, step 1 of 4: is_admin() helper
--
-- Returns true when the signed-in user has an 'admin' row in public.profiles.
-- Used by the RLS policies in the next migration and by
-- adjust_request_quantity. SECURITY DEFINER so it can read profiles no
-- matter what the profiles policies allow; search_path is pinned so it
-- can't be hijacked.

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    where p.user_id = (select auth.uid())
      and p.access_role = 'admin'
  );
$$;

comment on function public.is_admin() is
  'True when auth.uid() has an admin row in public.profiles. Used by RLS policies (Phase 0).';

-- Supabase grants EXECUTE on new public functions to PUBLIC, anon and
-- authenticated by default. Only signed-in users need it.
revoke all on function public.is_admin() from public, anon, authenticated;
grant execute on function public.is_admin() to authenticated, service_role;
