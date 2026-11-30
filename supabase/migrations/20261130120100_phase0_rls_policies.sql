-- Phase 0, step 2 of 4: real admin checks in RLS, and tighter anon access
--
-- Fixes (see mark_down_texts/SCHEMA_BASELINE_2026-11-30.md):
--   S2  every "admin" policy was `to authenticated using (true)`, so any
--       signed-in account was an admin. Now they require public.is_admin().
--   S3  profiles (including access_key) was readable with the anon key.
--       Now a signed-in user can read only their own row. AdminLogin.tsx
--       reads the row after sign-in with .eq("user_id", <own id>), so it
--       still works.
--   S4  anon could insert requests that were already 'approved', or with a
--       zero/negative quantity. Public inserts now must be 'pending' with
--       quantity_requested > 0. Admins can still insert anything.
--
-- What stays the same:
--   * anon and authenticated can still read units and inventory (the
--     request page needs them).
--   * anon can still insert requests (the request page).
--   * admins keep full read/write on every table except profiles, which
--     stays read-only through the API as before (no write policies).

-- ---------------------------------------------------------------------
-- units
-- ---------------------------------------------------------------------
drop policy if exists "Allow admin full access to units" on public.units;
drop policy if exists "Admins can manage units" on public.units;  -- makes this file safe to re-run
create policy "Admins can manage units"
  on public.units for all to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));
-- kept: "Allow public read access to units" (select, anon + authenticated)

-- ---------------------------------------------------------------------
-- inventory
-- ---------------------------------------------------------------------
drop policy if exists "Allow admin full access to inventory" on public.inventory;
drop policy if exists "Admins can manage inventory" on public.inventory;  -- makes this file safe to re-run
create policy "Admins can manage inventory"
  on public.inventory for all to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));
-- kept: "Allow public read access to inventory" (select, anon + authenticated)

-- ---------------------------------------------------------------------
-- deliveries
-- ---------------------------------------------------------------------
drop policy if exists "Allow admin full access to deliveries" on public.deliveries;
drop policy if exists "Admins can manage deliveries" on public.deliveries;  -- makes this file safe to re-run
create policy "Admins can manage deliveries"
  on public.deliveries for all to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- requests
-- ---------------------------------------------------------------------
drop policy if exists "Allow admin to modify requests" on public.requests;
drop policy if exists "Allow admin to select requests" on public.requests;
drop policy if exists "Allow public to insert requests" on public.requests;

drop policy if exists "Admins can manage requests" on public.requests;  -- makes this file safe to re-run
create policy "Admins can manage requests"
  on public.requests for all to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

drop policy if exists "Public can submit pending requests" on public.requests;  -- makes this file safe to re-run
create policy "Public can submit pending requests"
  on public.requests for insert to anon, authenticated
  with check (
    status = 'pending'
    and quantity_requested > 0
    and item_no is not null
  );

-- ---------------------------------------------------------------------
-- inventory_history
-- ---------------------------------------------------------------------
drop policy if exists "Allow admin full access to inventory_history" on public.inventory_history;
drop policy if exists "Admins can manage inventory_history" on public.inventory_history;  -- makes this file safe to re-run
create policy "Admins can manage inventory_history"
  on public.inventory_history for all to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- profiles
-- ---------------------------------------------------------------------
drop policy if exists "Allow public read access to profiles" on public.profiles;
drop policy if exists "Users can read their own profile" on public.profiles;  -- makes this file safe to re-run
create policy "Users can read their own profile"
  on public.profiles for select to authenticated
  using (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------
-- Table privileges (defense in depth; RLS above is still the main rule)
--
-- Supabase's defaults gave anon and authenticated ALL privileges on every
-- table. TRUNCATE is not covered by RLS at all, so remove it, and remove
-- every anon privilege the request page doesn't use.
-- ---------------------------------------------------------------------
revoke truncate, references, trigger
  on public.units, public.inventory, public.deliveries, public.requests,
     public.inventory_history, public.profiles
  from anon, authenticated;

revoke insert, update, delete
  on public.units, public.inventory, public.deliveries, public.requests,
     public.inventory_history, public.profiles
  from anon;

revoke select
  on public.deliveries, public.inventory_history, public.profiles
  from anon;

-- requests: anon keeps INSERT (the public request page) and the table
-- SELECT privilege, so PostgREST's insert statement behaves exactly as
-- before. There is no anon SELECT policy, so anon still reads no rows.
grant insert on public.requests to anon;

-- Profiles is managed from the dashboard only (no write policies existed
-- before either); make that explicit for signed-in users too.
revoke insert, update, delete on public.profiles from authenticated;
