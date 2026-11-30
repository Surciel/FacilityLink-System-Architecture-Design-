-- =====================================================================
-- FacilityLink: live Supabase schema baseline (READ-ONLY CAPTURE)
-- Project: "FacilityLink Revamped" (ajpbjgyjxwjvcgczxczz)
-- Captured: 2026-11-30 from the catalog (pg_catalog, pg_policies,
-- information_schema, cron.job) via read-only queries.
--
-- This is a reconstruction for reference and review, NOT a migration.
-- Do not apply it to the live project. When the Supabase CLI is set up,
-- replace it with `supabase db dump --schema public` output, which is
-- the authoritative dump.
--
-- Supabase migration history (supabase_migrations): EMPTY. Everything
-- below was created by hand in the dashboard SQL editor.
-- Edge functions: none. Storage buckets: none. Views: none.
-- Enums: none. Triggers on public/auth tables: none.
-- Row counts on 2026-11-30: units 15, inventory 94, requests 1,
-- deliveries 4, inventory_history 0, profiles 1, auth.users 1.
-- =====================================================================

-- Extensions installed (Supabase defaults plus pg_cron)
--   pgcrypto 1.3 (extensions), uuid-ossp 1.1 (extensions),
--   pg_stat_statements 1.11 (extensions), supabase_vault 0.3.1 (vault),
--   pg_cron 1.6.4 (pg_catalog), plpgsql 1.0

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------

create table public.units (
  pkid        uuid primary key default gen_random_uuid(),
  name        varchar,
  created_at  timestamptz,                       -- no default
  constraint unique_unit_name unique (name)
);

create table public.inventory (
  item_no          varchar primary key,          -- e.g. JMS010A / GYM-S-010A
  description      text,
  remaining_stock  integer,                      -- nullable, no CHECK >= 0
  critical_stock   integer,
  pkid             uuid default gen_random_uuid(), -- nullable, not unique
  unit_cost        numeric,
  unit_id          uuid references public.units(pkid),   -- ON DELETE NO ACTION
  item_type        varchar not null default 'consumable'
                   constraint inventory_item_type_check
                   check (item_type in ('consumable','borrowable')),
  stock_threshold  integer
);

create table public.deliveries (
  pkid                uuid primary key default gen_random_uuid(),
  item_no             varchar references public.inventory(item_no), -- NO ACTION
  quantity_delivered  integer,
  delivery_date       timestamptz                -- timestamptz, not date
);

create table public.requests (
  pkid                uuid primary key default gen_random_uuid(),
  item_no             varchar references public.inventory(item_no), -- NO ACTION
  quantity_requested  integer,                   -- no CHECK > 0
  requested_by        varchar,
  department          varchar,
  created_at          timestamptz,               -- no default; browser sets it
  request_group_id    uuid,                      -- no parent table
  requester_info      varchar,
  requester_type      varchar,
  status              text default 'pending'     -- no CHECK; any text accepted
  -- NOTE: no request_date column (the backfill branch writes to one)
);

create table public.inventory_history (
  pkid              uuid primary key default gen_random_uuid(),
  item_no           varchar references public.inventory(item_no), -- NO ACTION
  stock_on_hand     integer,
  week1             integer,
  week2             integer,
  week3             integer,
  week4             integer,
  delivery          integer,
  total_qty_issued  integer,
  unit_cost         numeric,
  total_cost        numeric,
  balance_on_hand   integer,
  period_label      varchar,                     -- e.g. 'August 2026'
  snapshot_date     timestamptz,
  item_type         varchar not null default 'consumable',  -- no CHECK here
  constraint inventory_history_item_no_period_label_key unique (item_no, period_label)
);
-- Duplicate of the unique constraint above (advisor: duplicate_index)
create unique index unique_item_period on public.inventory_history (item_no, period_label);

create table public.profiles (
  pkid         uuid primary key default gen_random_uuid(),
  access_role  varchar not null,
  access_key   varchar not null,                 -- unused by the app; readable by anon (see RLS)
  user_id      uuid references auth.users(id) on delete cascade,
  constraint profiles_access_role_key unique (access_role),  -- only ONE row per role
  constraint profiles_user_id_key unique (user_id)
);

-- No indexes beyond PK/unique ones. Unindexed FKs:
--   deliveries.item_no, requests.item_no, inventory.unit_id

-- ---------------------------------------------------------------------
-- Grants: Supabase defaults. anon AND authenticated have ALL privileges
-- (SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER) on
-- every public table. RLS below is the only barrier.
-- ---------------------------------------------------------------------

-- ---------------------------------------------------------------------
-- RLS: enabled on all 6 tables (not FORCEd). Policies are all PERMISSIVE.
-- "admin" policies are granted to the whole `authenticated` role with
-- USING (true): any signed-in user is treated as admin; profiles is not
-- consulted.
-- ---------------------------------------------------------------------
alter table public.units             enable row level security;
alter table public.inventory         enable row level security;
alter table public.deliveries        enable row level security;
alter table public.requests          enable row level security;
alter table public.inventory_history enable row level security;
alter table public.profiles          enable row level security;

create policy "Allow admin full access to units"     on public.units     for all    to authenticated using (true) with check (true);
create policy "Allow public read access to units"    on public.units     for select to anon, authenticated using (true);

create policy "Allow admin full access to inventory"  on public.inventory for all    to authenticated using (true) with check (true);
create policy "Allow public read access to inventory" on public.inventory for select to anon, authenticated using (true);

create policy "Allow admin full access to deliveries" on public.deliveries for all to authenticated using (true) with check (true);

create policy "Allow admin to modify requests"   on public.requests for all    to authenticated using (true) with check (true);
create policy "Allow admin to select requests"   on public.requests for select to authenticated using (true);
create policy "Allow public to insert requests"  on public.requests for insert to anon, authenticated with check (true);
  -- with check (true): anon can insert any status ('approved'), any created_at, any qty

create policy "Allow admin full access to inventory_history" on public.inventory_history for all to authenticated using (true) with check (true);

create policy "Allow public read access to profiles" on public.profiles for select to anon, authenticated using (true);
  -- exposes access_role, access_key and user_id to the public anon key
  -- profiles has no INSERT/UPDATE/DELETE policy: only service role can change it

-- Realtime publication (supabase_realtime): public.requests only.

-- ---------------------------------------------------------------------
-- Functions (both owned by postgres; EXECUTE granted to anon and
-- authenticated; neither sets search_path)
-- ---------------------------------------------------------------------

-- SECURITY DEFINER: bypasses RLS. Callable by anon at /rest/v1/rpc/adjust_request_quantity.
-- BUG: `RETURN QUERY` does not exit a plpgsql function. After 'request not found',
-- 'inventory not found' or 'insufficient stock' it keeps going, so the
-- update still runs and the caller gets two rows (false…, then true 'ok').
-- Insufficient stock therefore still deducts and can drive stock negative.
CREATE OR REPLACE FUNCTION public.adjust_request_quantity(p_pkid uuid, p_new_qty integer)
 RETURNS TABLE(success boolean, message text)
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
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

-- SECURITY INVOKER. Run monthly by pg_cron (below).
-- BUG: v_week1..v_week4, v_delivery, v_total_qty, v_total_cost, v_balance are
-- declared but never assigned, so every row it writes is NULL for those
-- columns, and stock_on_hand = remaining_stock + NULL = NULL.
-- BUG: on the cron schedule (00:00 UTC on the 1st) NOW() is already the new
-- month, so it labels the row with the new month and only picks items with
-- requests/deliveries since midnight. In practice it writes nothing
-- (inventory_history has 0 rows after 2 runs).
CREATE OR REPLACE FUNCTION public.capture_monthly_snapshot()
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_item RECORD;
  v_period_label TEXT;
  v_year INT;
  v_month INT;
  v_month_name TEXT;
  v_first_day DATE;
  v_last_day DATE;
  v_week1 INT;
  v_week2 INT;
  v_week3 INT;
  v_week4 INT;
  v_delivery INT;
  v_total_qty INT;
  v_total_cost NUMERIC;
  v_balance INT;
BEGIN
  v_year  := EXTRACT(YEAR  FROM NOW());
  v_month := EXTRACT(MONTH FROM NOW());

  v_month_name := TO_CHAR(NOW(), 'Month');
  v_month_name := TRIM(v_month_name);

  v_first_day := DATE_TRUNC('month', NOW())::DATE;
  v_last_day  := (DATE_TRUNC('month', NOW()) + INTERVAL '1 month - 1 day')::DATE;

  v_period_label := v_month_name || ' ' || v_year;

  -- Loop through every inventory item
  FOR v_item IN
  SELECT i.* FROM inventory i
  WHERE EXISTS (
    SELECT 1 FROM requests r
    WHERE r.item_no = i.item_no
      AND r.created_at::DATE >= DATE_TRUNC('month', NOW())
  )
  OR EXISTS (
    SELECT 1 FROM deliveries d
    WHERE d.item_no = i.item_no
      AND d.delivery_date >= DATE_TRUNC('month', NOW())
  )
LOOP
    -- Upsert: update if exists, insert if not
    INSERT INTO inventory_history (
      item_no, stock_on_hand, week1, week2, week3, week4, delivery,
      total_qty_issued, unit_cost, total_cost, balance_on_hand,
      period_label, snapshot_date, item_type
    )
    VALUES (
      v_item.item_no,
      v_item.remaining_stock + v_total_qty, -- stock at start = current + issued
      v_week1, v_week2, v_week3, v_week4, v_delivery, v_total_qty,
      COALESCE(v_item.unit_cost, 0),
      v_total_cost, v_balance, v_period_label, NOW(), v_item.item_type
    )
    ON CONFLICT (item_no, period_label)
    DO UPDATE SET
      stock_on_hand    = EXCLUDED.stock_on_hand,
      week1            = EXCLUDED.week1,
      week2            = EXCLUDED.week2,
      week3            = EXCLUDED.week3,
      week4            = EXCLUDED.week4,
      delivery         = EXCLUDED.delivery,
      total_qty_issued = EXCLUDED.total_qty_issued,
      unit_cost        = EXCLUDED.unit_cost,
      total_cost       = EXCLUDED.total_cost,
      balance_on_hand  = EXCLUDED.balance_on_hand,
      snapshot_date    = NOW(),
      item_type        = EXCLUDED.item_type;

  END LOOP;
END;
$function$;
-- (Original body uses CRLF line endings and one column per line; condensed here.)

-- ---------------------------------------------------------------------
-- pg_cron
-- ---------------------------------------------------------------------
-- job: monthly-inventory-snapshot | schedule '0 0 1 * *' (00:00 UTC = 08:00 Manila
-- on the 1st) | command: SELECT capture_monthly_snapshot() | active
-- Runs recorded: 2, last on 2026-08-01 00:00 UTC.
