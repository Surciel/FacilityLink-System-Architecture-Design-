-- Phase 3 ROLLBACK: removes what the Phase 3 migration added and puts back
-- the Phase 2 state. Run by hand, only if the Phase 3 Analytics and Settings
-- screens are also rolled back (they call these functions). Not a migration.
--
-- Data note: closed months (report_periods, period_item_totals) and the
-- signatories setting are deleted. They can be recreated from the ledger by
-- closing the months again after re-applying Phase 3. Requests, items and the
-- ledger are not touched.

begin;

drop trigger if exists stock_movements_closed_period on public.stock_movements;
drop trigger if exists loan_returns_closed_period on public.loan_returns;

drop function if exists public.close_month(date);
drop function if exists public.reopen_month(date, text);
drop function if exists public.admin_list_report_periods();
drop function if exists public.admin_report_month(date, text);
drop function if exists public.admin_report_ris(date, date, text);
drop function if exists public.admin_analytics_summary();
drop function if exists public.admin_issue_trend(integer);
drop function if exists public.admin_top_requested();
drop function if exists public.admin_item_velocity();
drop function if exists public.admin_department_activity(date);
drop function if exists public.admin_consumption(integer);
drop function if exists public.admin_procurement_summary(integer);

drop table if exists public.period_item_totals;
drop table if exists public.report_periods;

drop function if exists app_private.guard_closed_period();
drop function if exists app_private.usage_rows(integer);
drop function if exists app_private.month_figures(date);
drop function if exists app_private.issue_lines(timestamptz, timestamptz);
drop function if exists app_private.report_facility(text);
drop function if exists app_private.require_report_start();
drop function if exists app_private.cutover_at();
drop function if exists app_private.week_of_month(timestamptz);
drop function if exists app_private.period_to(date);
drop function if exists app_private.period_from(date);
drop function if exists app_private.period_of(timestamptz);

delete from public.settings where key = 'signatories';

-- admin_update_setting: back to the Phase 2 body (no 'signatories' case).
-- CREATE OR REPLACE keeps its grants.
create or replace function public.admin_update_setting(p_key text, p_value jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  case p_key
    when 'allow_over_issue' then
      if jsonb_typeof(p_value) <> 'boolean' then
        raise exception 'allow_over_issue must be true or false.' using errcode = '22023';
      end if;
    when 'max_requests_per_hour' then
      if jsonb_typeof(p_value) <> 'number' or (p_value::text)::numeric not between 1 and 100
         or (p_value::text)::numeric <> trunc((p_value::text)::numeric) then
        raise exception 'max_requests_per_hour must be a whole number from 1 to 100.' using errcode = '22023';
      end if;
    when 'colleges', 'offices', 'full_access_departments' then
      if jsonb_typeof(p_value) <> 'array'
         or exists (select 1 from jsonb_array_elements(p_value) e
                    where jsonb_typeof(e) <> 'string' or btrim(e #>> '{}') = '') then
        raise exception '% must be a list of names.', p_key using errcode = '22023';
      end if;
    else
      raise exception 'Unknown or read-only setting %.', p_key using errcode = '22023';
  end case;

  update public.settings
     set value = p_value, updated_at = now(), updated_by = (select auth.uid())
   where key = p_key;
  if not found then
    insert into public.settings (key, value, updated_by) values (p_key, p_value, (select auth.uid()));
  end if;
end;
$$;

-- capture_monthly_snapshot: the baseline body (supabase/baseline/2026-11-30_live_schema.sql),
-- in the state Phase 0 left it (search_path pinned, service_role only, not scheduled).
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
alter function public.capture_monthly_snapshot() set search_path = public;
revoke all on function public.capture_monthly_snapshot() from public, anon, authenticated;
grant execute on function public.capture_monthly_snapshot() to service_role;

commit;
