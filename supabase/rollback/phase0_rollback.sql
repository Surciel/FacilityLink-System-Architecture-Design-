-- Phase 0 ROLLBACK: puts policies, grants, functions and the cron job back
-- exactly as captured on 2026-11-30 (supabase/baseline/2026-11-30_live_schema.sql).
-- Only for emergencies: it reopens the S1-S4 holes. Not a migration; run it
-- by hand in the SQL editor if Phase 0 breaks something you can't fix forward.

begin;

-- Policies -------------------------------------------------------------
drop policy if exists "Admins can manage units" on public.units;
drop policy if exists "Admins can manage inventory" on public.inventory;
drop policy if exists "Admins can manage deliveries" on public.deliveries;
drop policy if exists "Admins can manage requests" on public.requests;
drop policy if exists "Public can submit pending requests" on public.requests;
drop policy if exists "Admins can manage inventory_history" on public.inventory_history;
drop policy if exists "Users can read their own profile" on public.profiles;

create policy "Allow admin full access to units" on public.units for all to authenticated using (true) with check (true);
create policy "Allow admin full access to inventory" on public.inventory for all to authenticated using (true) with check (true);
create policy "Allow admin full access to deliveries" on public.deliveries for all to authenticated using (true) with check (true);
create policy "Allow admin to modify requests" on public.requests for all to authenticated using (true) with check (true);
create policy "Allow admin to select requests" on public.requests for select to authenticated using (true);
create policy "Allow public to insert requests" on public.requests for insert to anon, authenticated with check (true);
create policy "Allow admin full access to inventory_history" on public.inventory_history for all to authenticated using (true) with check (true);
create policy "Allow public read access to profiles" on public.profiles for select to anon, authenticated using (true);

-- Grants (Supabase defaults) -------------------------------------------
grant all on public.units, public.inventory, public.deliveries, public.requests,
             public.inventory_history, public.profiles
  to anon, authenticated;

-- adjust_request_quantity: original body (with its B1 bug) -------------
create or replace function public.adjust_request_quantity(p_pkid uuid, p_new_qty integer)
 returns table(success boolean, message text)
 language plpgsql
 security definer
as $function$
DECLARE
  r RECORD;
  inv RECORD;
  delta integer;
BEGIN
  -- Lock request row
  SELECT * INTO r FROM requests WHERE pkid = p_pkid FOR UPDATE;
  IF NOT FOUND THEN
    RETURN QUERY SELECT false, 'request not found';
  END IF;

  -- Lock inventory row for the requested item
  SELECT * INTO inv FROM inventory WHERE item_no = r.item_no FOR UPDATE;
  IF NOT FOUND THEN
    RETURN QUERY SELECT false, 'inventory not found';
  END IF;

  delta := p_new_qty - r.quantity_requested;

  IF r.status = 'approved' THEN
    IF delta > 0 THEN
      IF inv.remaining_stock < delta THEN
        RETURN QUERY SELECT false, 'insufficient stock';
      END IF;
      UPDATE inventory SET remaining_stock = remaining_stock - delta WHERE item_no = inv.item_no;
    ELSIF delta < 0 THEN
      UPDATE inventory SET remaining_stock = remaining_stock + abs(delta) WHERE item_no = inv.item_no;
    END IF;
  END IF;

  UPDATE requests SET quantity_requested = p_new_qty WHERE pkid = p_pkid;

  RETURN QUERY SELECT true, 'ok';
END;
$function$;
alter function public.adjust_request_quantity(uuid, integer) reset search_path;
grant execute on function public.adjust_request_quantity(uuid, integer) to public, anon, authenticated, service_role;

-- capture_monthly_snapshot: body was never changed --------------------
alter function public.capture_monthly_snapshot() reset search_path;
grant execute on function public.capture_monthly_snapshot() to public, anon, authenticated, service_role;

do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron')
     and not exists (select 1 from cron.job where jobname = 'monthly-inventory-snapshot') then
    perform cron.schedule('monthly-inventory-snapshot', '0 0 1 * *', 'SELECT capture_monthly_snapshot()');
  end if;
end
$$;

-- is_admin() is no longer used by anything ----------------------------
drop function if exists public.is_admin();

commit;
