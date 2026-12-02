-- Phase 3: reports from the ledger (C7)
--
-- Every chart and PDF in Analytics reads these functions instead of the old
-- requests / inventory / inventory_history tables. One definition of each
-- number, in one place:
--
--   * Report dates are stock_movements.occurred_at in Asia/Manila. A period is
--     a Manila calendar month; weeks are days 1-8, 9-15, 16-22, 23-end.
--   * Issued   = ISSUE rows. Only issued requests create them, so pending,
--                rejected and cancelled requests never count (F7). Past
--                requests count on the day they really happened.
--   * Returned = RETURN rows, deliveries = DELIVERY rows,
--     adjustments = ADJUSTMENT + OPENING rows.
--   * Requested (demand) = request_items.qty_requested by requested_at,
--     cancelled requests excluded. Charts call it "requested", never "issued".
--   * Reports start in the cutover month. That month opens at the physical
--     count (the OPENING rows stamped at cutover_at); earlier months were
--     never fully recorded.
--
-- Monthly close: close_month() stores each item's raw figures for a past
-- month in period_item_totals and locks the month. A trigger then refuses
-- any ledger row (or loan return) dated inside a closed month, whoever
-- writes it. reopen_month() unlocks the latest closed month, with a reason.
--
-- D6 (how borrowable loans appear on SSMI/RIS) is NOT decided here. The
-- stored figures keep issued and returned separately for every item, and
-- every report row carries item_type, so the SSMI/RIS can follow GSO's
-- answer without changing anything in this file. See PHASE_3_REPORTS.md.
--
-- Also: report signatories move into Settings, and the old
-- capture_monthly_snapshot() (unscheduled in Phase 0) is dropped. The old
-- tables stay until Phase 4.

-- ---------------------------------------------------------------------
-- Helpers (not exposed through the API)
-- ---------------------------------------------------------------------
create function app_private.period_of(p_ts timestamptz)
returns date
language sql
stable
set search_path = ''
as $$
  select date_trunc('month', p_ts at time zone 'Asia/Manila')::date
$$;

create function app_private.period_from(p_period date)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select p_period::timestamp at time zone 'Asia/Manila'
$$;

create function app_private.period_to(p_period date)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select (p_period + interval '1 month')::timestamp at time zone 'Asia/Manila'
$$;

-- Week of the month on PLM forms: 1-8, 9-15, 16-22, 23-end.
create function app_private.week_of_month(p_ts timestamptz)
returns integer
language sql
stable
set search_path = ''
as $$
  select case when d <= 8 then 1 when d <= 15 then 2 when d <= 22 then 3 else 4 end
  from (select extract(day from p_ts at time zone 'Asia/Manila')::int as d) x
$$;

create function app_private.cutover_at()
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select (app_private.setting('cutover_at') #>> '{}')::timestamptz
$$;

-- First reportable period (the cutover month). Raises before the cutover.
create function app_private.require_report_start()
returns date
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cutover timestamptz := app_private.cutover_at();
begin
  if v_cutover is null then
    raise exception 'Reports start after the cutover, which hasn''t run yet.' using errcode = '55000';
  end if;
  return app_private.period_of(v_cutover);
end;
$$;

-- 'ALL' or an existing facility code (JMS, GYM-S).
create function app_private.report_facility(p_facility text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v text := upper(coalesce(app_private.nonblank(p_facility), 'ALL'));
begin
  if v = 'ALL' or exists (select 1 from public.facilities where code = v) then
    return v;
  end if;
  raise exception 'Unknown section %.', p_facility using errcode = '22023';
end;
$$;

-- One row per line of an issued request, dated when the items went out:
-- the request's ISSUE rows (approve_and_issue: the moment of approval;
-- record_past_request: the real date). A line approved as 0 has no ISSUE
-- row, so it takes its request's date. Past requests from before the
-- cutover count are history only (no ledger rows) and use requested_at.
create function app_private.issue_lines(p_from timestamptz, p_to timestamptz)
returns table (
  request_id      uuid,
  ref_no          text,
  issued_at       timestamptz,
  requester_name  text,
  requester_type  text,
  department      text,
  item_id         uuid,
  item_code       text,
  description     text,
  unit_name       text,
  item_type       text,
  facility_code   text,
  qty_requested   integer,
  qty_issued      integer,
  qty_reason      text,
  is_backfill     boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  with x as (
    select r.id,
           coalesce(
             (select min(s.occurred_at)
                from public.stock_movements s
                join public.request_items ri2 on ri2.id = s.request_item_id
               where ri2.request_id = r.id and s.kind = 'ISSUE'),
             case when r.is_backfill then r.requested_at else r.reviewed_at end,
             r.requested_at) as issued_at
      from public.supply_requests r
     where r.status = 'issued'
  )
  select r.id, r.ref_no, x.issued_at, r.requester_name, r.requester_type,
         coalesce(app_private.nonblank(r.department), app_private.nonblank(r.college)),
         ri.item_id, i.item_code, i.description, u.name, i.item_type, f.code,
         ri.qty_requested, coalesce(ri.qty_approved, 0), ri.qty_reason, r.is_backfill
    from x
    join public.supply_requests r on r.id = x.id
    join public.request_items ri on ri.request_id = r.id
    join public.items i on i.id = ri.item_id
    left join public.units u on u.pkid = i.unit_id
    left join public.facilities f on f.id = i.facility_id
   where x.issued_at >= p_from and x.issued_at < p_to
$$;

-- Raw figures for one month, per item, straight from the ledger.
-- opening + deliveries - issued_total + returned + adjustments = closing.
-- In the cutover month the opening is the physical count: everything dated
-- before cutover_at plus the OPENING rows stamped at cutover_at.
create function app_private.month_figures(p_period date)
returns table (
  item_id        uuid,
  item_code      text,
  description    text,
  unit_name      text,
  item_type      text,
  facility_code  text,
  unit_cost      numeric,
  opening        integer,
  deliveries     integer,
  issued_w1      integer,
  issued_w2      integer,
  issued_w3      integer,
  issued_w4      integer,
  issued_total   integer,
  returned       integer,
  adjustments    integer,
  closing        integer
)
language sql
stable
security definer
set search_path = ''
as $$
  with b as (
    select app_private.period_from(p_period) as f,
           app_private.period_to(p_period)   as t,
           app_private.cutover_at()          as c,
           app_private.period_of(app_private.cutover_at()) = p_period as cut_month
  ),
  m as (
    select s.item_id, s.kind, s.qty_change,
           app_private.week_of_month(s.occurred_at) as wk,
           case when b.cut_month
                then s.occurred_at < b.c or (s.occurred_at = b.c and s.kind = 'OPENING')
                else s.occurred_at < b.f end as in_opening
      from public.stock_movements s, b
     where s.occurred_at < b.t
  ),
  a as (
    select m.item_id,
           sum(qty_change) filter (where in_opening)                                    as opening,
           sum(qty_change) filter (where not in_opening and kind = 'DELIVERY')          as deliveries,
           -sum(qty_change) filter (where not in_opening and kind = 'ISSUE' and wk = 1) as w1,
           -sum(qty_change) filter (where not in_opening and kind = 'ISSUE' and wk = 2) as w2,
           -sum(qty_change) filter (where not in_opening and kind = 'ISSUE' and wk = 3) as w3,
           -sum(qty_change) filter (where not in_opening and kind = 'ISSUE' and wk = 4) as w4,
           sum(qty_change) filter (where not in_opening and kind = 'RETURN')            as returned,
           sum(qty_change) filter (where not in_opening and kind in ('ADJUSTMENT', 'OPENING')) as adjustments,
           sum(qty_change)                                                              as closing
      from m
     group by m.item_id
  )
  select i.id, i.item_code, i.description, u.name, i.item_type, f.code, i.unit_cost,
         coalesce(a.opening, 0)::int,
         coalesce(a.deliveries, 0)::int,
         coalesce(a.w1, 0)::int, coalesce(a.w2, 0)::int, coalesce(a.w3, 0)::int, coalesce(a.w4, 0)::int,
         (coalesce(a.w1, 0) + coalesce(a.w2, 0) + coalesce(a.w3, 0) + coalesce(a.w4, 0))::int,
         coalesce(a.returned, 0)::int,
         coalesce(a.adjustments, 0)::int,
         coalesce(a.closing, 0)::int
    from public.items i
    left join a on a.item_id = i.id
    left join public.units u on u.pkid = i.unit_id
    left join public.facilities f on f.id = i.facility_id
   where a.item_id is not null
      or (i.is_active and i.created_at < (select t from b))
$$;

-- Weekly burn rate over the last p_days (ISSUE rows), per active item.
create function app_private.usage_rows(p_days integer)
returns table (
  item_id       uuid,
  item_code     text,
  description   text,
  unit_name     text,
  item_type     text,
  facility_code text,
  on_hand       integer,
  critical_stock  integer,
  stock_threshold integer,
  issued        integer,
  weekly_rate   numeric,
  qty_out       integer,
  unmet         integer
)
language sql
stable
security definer
set search_path = ''
as $$
  with iss as (
    select s.item_id, -sum(s.qty_change) as issued
      from public.stock_movements s
     where s.kind = 'ISSUE' and s.occurred_at >= now() - make_interval(days => p_days)
     group by s.item_id
  ),
  outs as (
    select l.item_id, sum(l.qty_out) as qty_out from public.open_loans l group by l.item_id
  ),
  unmet as (
    select ri.item_id, sum(ri.qty_requested - ri.qty_approved) as unmet
      from public.request_items ri
      join public.supply_requests r on r.id = ri.request_id
     where r.status = 'issued' and ri.qty_reason = 'only_available'
       and ri.qty_approved < ri.qty_requested
       and r.reviewed_at >= now() - make_interval(days => p_days)
     group by ri.item_id
  )
  select i.id, i.item_code, i.description, u.name, i.item_type, f.code,
         i.on_hand, i.critical_stock, i.stock_threshold,
         coalesce(iss.issued, 0)::int,
         round(coalesce(iss.issued, 0) / (p_days / 7.0), 2),
         coalesce(outs.qty_out, 0)::int,
         coalesce(unmet.unmet, 0)::int
    from public.items i
    left join iss on iss.item_id = i.id
    left join outs on outs.item_id = i.id
    left join unmet on unmet.item_id = i.id
    left join public.units u on u.pkid = i.unit_id
    left join public.facilities f on f.id = i.facility_id
   where i.is_active
$$;

-- ---------------------------------------------------------------------
-- Monthly close: tables
-- ---------------------------------------------------------------------
create table public.report_periods (
  period         date primary key check (extract(day from period) = 1),
  status         text not null check (status in ('closed', 'open')),
  closed_at      timestamptz,
  closed_by      uuid,
  reopened_at    timestamptz,
  reopened_by    uuid,
  reopen_reason  text,
  constraint report_periods_reopen_reason_chk
    check (reopened_at is null or nullif(btrim(reopen_reason), '') is not null)
);
comment on table public.report_periods is
  'Closed months are locked: no ledger row or loan return may be dated inside them.';

-- Frozen per-item figures of a closed month. The item's code, description,
-- unit, type, section and cost are copied because they can be edited later.
create table public.period_item_totals (
  period         date not null references public.report_periods(period),
  item_id        uuid not null references public.items(id),
  item_code      text not null,
  description    text not null,
  unit_name      text,
  item_type      text not null,
  facility_code  text,
  unit_cost      numeric,
  opening        integer not null,
  deliveries     integer not null,
  issued_w1      integer not null,
  issued_w2      integer not null,
  issued_w3      integer not null,
  issued_w4      integer not null,
  issued_total   integer not null,
  returned       integer not null,
  adjustments    integer not null,
  closing        integer not null,
  primary key (period, item_id),
  constraint period_item_totals_balance_chk
    check (opening + deliveries - issued_total + returned + adjustments = closing),
  constraint period_item_totals_weeks_chk
    check (issued_w1 + issued_w2 + issued_w3 + issued_w4 = issued_total)
);
create index period_item_totals_item_idx on public.period_item_totals (item_id);

alter table public.report_periods     enable row level security;
alter table public.period_item_totals enable row level security;
revoke all on public.report_periods, public.period_item_totals from anon, authenticated;
grant select on public.report_periods, public.period_item_totals to authenticated;
create policy "Admins can read report_periods" on public.report_periods
  for select to authenticated using ((select public.is_admin()));
create policy "Admins can read period_item_totals" on public.period_item_totals
  for select to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- Month lock: nothing may be dated inside a closed month
-- ---------------------------------------------------------------------
-- TG_ARGV[0] names the date column (occurred_at / returned_at).
create function app_private.guard_closed_period()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_period date := app_private.period_of((to_jsonb(new) ->> tg_argv[0])::timestamptz);
begin
  if exists (select 1 from public.report_periods where period = v_period and status = 'closed') then
    raise exception '% is closed. Reopen it in Analytics to add this.', to_char(v_period, 'FMMonth YYYY')
      using errcode = '55000';
  end if;
  return new;
end;
$$;

create trigger stock_movements_closed_period
  before insert on public.stock_movements
  for each row execute function app_private.guard_closed_period('occurred_at');
create trigger loan_returns_closed_period
  before insert on public.loan_returns
  for each row execute function app_private.guard_closed_period('returned_at');

revoke all on all functions in schema app_private from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Monthly close: admin functions
-- ---------------------------------------------------------------------
create function public.close_month(p_period date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_start   date;
  v_period  date := date_trunc('month', p_period)::date;
  v_to      timestamptz;
  v_bad     text;
  v_items   integer;
begin
  perform app_private.require_admin();
  v_start := app_private.require_report_start();
  if p_period is null then
    raise exception 'Choose a month.' using errcode = '22023';
  end if;
  if v_period < v_start then
    raise exception 'Reports start in % (the cutover month).', to_char(v_start, 'FMMonth YYYY') using errcode = '22023';
  end if;
  if v_period >= app_private.period_of(now()) then
    raise exception '% isn''t over yet. It can be closed from the 1st of the next month.',
      to_char(v_period, 'FMMonth YYYY') using errcode = '22023';
  end if;

  -- Wait for any ledger insert in progress, and hold new ones until this
  -- commits. A late insert for this month then sees it closed and is refused;
  -- one that committed first is included below. Never lost either way.
  lock table public.stock_movements in share row exclusive mode;
  lock table public.report_periods in share row exclusive mode;

  if exists (select 1 from public.report_periods where period = v_period and status = 'closed') then
    raise exception '% is already closed.', to_char(v_period, 'FMMonth YYYY') using errcode = '55000';
  end if;
  if v_period > v_start and not exists (
       select 1 from public.report_periods
        where period = (v_period - interval '1 month')::date and status = 'closed') then
    raise exception 'Close % first.', to_char(v_period - interval '1 month', 'FMMonth YYYY') using errcode = '55000';
  end if;

  insert into public.report_periods (period, status, closed_at, closed_by)
  values (v_period, 'closed', now(), (select auth.uid()))
  on conflict (period) do update
    set status = 'closed', closed_at = now(), closed_by = (select auth.uid());

  insert into public.period_item_totals (
    period, item_id, item_code, description, unit_name, item_type, facility_code, unit_cost,
    opening, deliveries, issued_w1, issued_w2, issued_w3, issued_w4, issued_total,
    returned, adjustments, closing)
  select v_period, f.*
    from app_private.month_figures(v_period) f;
  get diagnostics v_items = row_count;

  -- Self-checks. Any failure raises, and nothing above is kept.
  v_to := app_private.period_to(v_period);
  select t.item_code into v_bad
    from public.period_item_totals t
   where t.period = v_period
     and t.closing <> (select coalesce(sum(s.qty_change), 0) from public.stock_movements s
                        where s.item_id = t.item_id and s.occurred_at < v_to)
   limit 1;
  if v_bad is not null then
    raise exception 'Close check failed: % closing doesn''t match the ledger.', v_bad using errcode = 'XX000';
  end if;
  if exists (select 1 from public.stock_movements s
              where s.occurred_at < v_to
                and not exists (select 1 from public.period_item_totals t
                                 where t.period = v_period and t.item_id = s.item_id)) then
    raise exception 'Close check failed: an item with stock movements is missing.' using errcode = 'XX000';
  end if;
  if v_period > v_start then
    select coalesce(t.item_code, p.item_code) into v_bad
      from (select * from public.period_item_totals where period = v_period) t
      full join (select * from public.period_item_totals
                  where period = (v_period - interval '1 month')::date) p on p.item_id = t.item_id
     where coalesce(t.opening, 0) <> coalesce(p.closing, 0)
     limit 1;
    if v_bad is not null then
      raise exception 'Close check failed: % opening doesn''t match last month''s closing.', v_bad using errcode = 'XX000';
    end if;
  end if;

  return jsonb_build_object(
    'period', v_period,
    'items', v_items,
    'issued_total', (select coalesce(sum(issued_total), 0) from public.period_item_totals where period = v_period),
    'deliveries', (select coalesce(sum(deliveries), 0) from public.period_item_totals where period = v_period));
end;
$$;

create function public.reopen_month(p_period date, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_period date := date_trunc('month', p_period)::date;
  v_later  date;
begin
  perform app_private.require_admin();
  if p_period is null then
    raise exception 'Choose a month.' using errcode = '22023';
  end if;
  if app_private.nonblank(p_reason) is null then
    raise exception 'A reason is required to reopen a month.' using errcode = '22023';
  end if;
  lock table public.report_periods in share row exclusive mode;
  if not exists (select 1 from public.report_periods where period = v_period and status = 'closed') then
    raise exception '% isn''t closed.', to_char(v_period, 'FMMonth YYYY') using errcode = '55000';
  end if;
  select max(period) into v_later from public.report_periods where period > v_period and status = 'closed';
  if v_later is not null then
    raise exception 'Reopen % first. Only the latest closed month can be reopened.',
      to_char(v_later, 'FMMonth YYYY') using errcode = '55000';
  end if;

  delete from public.period_item_totals where period = v_period;
  update public.report_periods
     set status = 'open', reopened_at = now(), reopened_by = (select auth.uid()),
         reopen_reason = app_private.nonblank(p_reason)
   where period = v_period;
end;
$$;

create function public.admin_list_report_periods()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cutover timestamptz;
  v_current date := app_private.period_of(now());
begin
  perform app_private.require_admin();
  v_cutover := app_private.cutover_at();
  if v_cutover is null then
    return jsonb_build_object('cutover_at', null, 'periods', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'cutover_at', v_cutover,
    'periods', coalesce((
      select jsonb_agg(jsonb_build_object(
               'period', g.p,
               'status', coalesce(rp.status, 'open'),
               'is_current', g.p = v_current,
               'closed_at', rp.closed_at,
               'reopened_at', rp.reopened_at,
               'reopen_reason', rp.reopen_reason,
               'can_close', g.p < v_current and coalesce(rp.status, 'open') <> 'closed'
                            and (g.p = app_private.period_of(v_cutover)
                                 or exists (select 1 from public.report_periods q
                                             where q.period = (g.p - interval '1 month')::date and q.status = 'closed')),
               'can_reopen', coalesce(rp.status = 'closed', false)
                             and not exists (select 1 from public.report_periods q
                                              where q.period > g.p and q.status = 'closed'))
             order by g.p desc)
        from (select generate_series(app_private.period_of(v_cutover)::timestamp, v_current::timestamp,
                                     interval '1 month')::date as p) g
        left join public.report_periods rp on rp.period = g.p), '[]'::jsonb));
end;
$$;

-- ---------------------------------------------------------------------
-- SSMI / RIS data
-- ---------------------------------------------------------------------
-- One month, per item. Closed months come from the stored figures; open
-- months (and the current one, to date) are computed live in the same shape.
create function public.admin_report_month(p_period date, p_facility text default 'ALL')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start  date;
  v_period date := date_trunc('month', p_period)::date;
  v_fac    text;
  v_rp     public.report_periods%rowtype;
  v_rows   jsonb;
begin
  perform app_private.require_admin();
  v_start := app_private.require_report_start();
  if p_period is null then
    raise exception 'Choose a month.' using errcode = '22023';
  end if;
  if v_period < v_start then
    raise exception 'Reports start in % (the cutover month).', to_char(v_start, 'FMMonth YYYY') using errcode = '22023';
  end if;
  if v_period > app_private.period_of(now()) then
    raise exception '% hasn''t started yet.', to_char(v_period, 'FMMonth YYYY') using errcode = '22023';
  end if;
  v_fac := app_private.report_facility(p_facility);

  select * into v_rp from public.report_periods where period = v_period;
  if v_rp.status = 'closed' then
    select coalesce(jsonb_agg(to_jsonb(t) - 'period' order by t.item_code), '[]'::jsonb) into v_rows
      from public.period_item_totals t
     where t.period = v_period and (v_fac = 'ALL' or t.facility_code = v_fac);
  else
    select coalesce(jsonb_agg(to_jsonb(t) order by t.item_code), '[]'::jsonb) into v_rows
      from app_private.month_figures(v_period) t
     where v_fac = 'ALL' or t.facility_code = v_fac;
  end if;

  return jsonb_build_object(
    'period', v_period,
    'facility', v_fac,
    'is_closed', coalesce(v_rp.status = 'closed', false),
    'closed_at', case when v_rp.status = 'closed' then v_rp.closed_at end,
    'is_cutover_month', v_period = v_start,
    'rows', v_rows);
end;
$$;

-- RIS lines for a date range (inclusive, Manila days), grouped by item and
-- requester. Requisition = requested, Issuance = what was actually issued.
create function public.admin_report_ris(p_from date, p_to date, p_facility text default 'ALL')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start date;
  v_fac   text;
begin
  perform app_private.require_admin();
  v_start := app_private.require_report_start();
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range.' using errcode = '22023';
  end if;
  if p_to - p_from > 31 then
    raise exception 'An RIS covers at most one month.' using errcode = '22023';
  end if;
  if p_from < v_start then
    raise exception 'Reports start in % (the cutover month).', to_char(v_start, 'FMMonth YYYY') using errcode = '22023';
  end if;
  v_fac := app_private.report_facility(p_facility);

  return jsonb_build_object(
    'from', p_from,
    'to', p_to,
    'facility', v_fac,
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
               'item_code', g.item_code, 'description', g.description, 'unit_name', g.unit_name,
               'item_type', g.item_type, 'requester_name', g.requester_name,
               'qty_requested', g.qty_requested, 'qty_issued', g.qty_issued)
             order by g.item_code, g.requester_name)
        from (select l.item_code, l.description, l.unit_name, l.item_type, l.requester_name,
                     sum(l.qty_requested)::int as qty_requested, sum(l.qty_issued)::int as qty_issued
                from app_private.issue_lines(p_from::timestamp at time zone 'Asia/Manila',
                                             (p_to + 1)::timestamp at time zone 'Asia/Manila') l
               where v_fac = 'ALL' or l.facility_code = v_fac
               group by l.item_code, l.description, l.unit_name, l.item_type, l.requester_name) g),
      '[]'::jsonb));
end;
$$;

-- ---------------------------------------------------------------------
-- Analytics
-- ---------------------------------------------------------------------
create function public.admin_analytics_summary()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return jsonb_build_object(
    'requests_this_week', (select count(*) from public.supply_requests
                            where status <> 'cancelled' and requested_at >= now() - interval '7 days'),
    'items_out_of_stock', (select count(*) from public.items where is_active and on_hand = 0),
    'cutover_at', app_private.cutover_at());
end;
$$;

-- Issued per month (ISSUE rows), oldest first. Months before the cutover
-- hold imported history only and are flagged.
create function public.admin_issue_trend(p_months integer default 13)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_current date := app_private.period_of(now());
  v_cut     date := app_private.period_of(app_private.cutover_at());
begin
  perform app_private.require_admin();
  if p_months is null or p_months not between 1 and 24 then
    raise exception 'Choose between 1 and 24 months.' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'period', g.p,
             'consumables', coalesce(x.consumables, 0),
             'borrowables', coalesce(x.borrowables, 0),
             'before_cutover', v_cut is null or g.p < v_cut,
             'is_current', g.p = v_current)
           order by g.p)
      from (select generate_series((v_current - make_interval(months => p_months - 1))::timestamp,
                                   v_current::timestamp, interval '1 month')::date as p) g
      left join (
        select app_private.period_of(s.occurred_at) as p,
               -sum(s.qty_change) filter (where i.item_type = 'consumable') as consumables,
               -sum(s.qty_change) filter (where i.item_type = 'borrowable') as borrowables
          from public.stock_movements s
          join public.items i on i.id = s.item_id
         where s.kind = 'ISSUE'
           and s.occurred_at >= app_private.period_from((v_current - make_interval(months => p_months - 1))::date)
         group by 1) x on x.p = g.p), '[]'::jsonb);
end;
$$;

-- Requested this month vs last month (demand, not issuance).
create function public.admin_top_requested()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_this date := app_private.period_of(now());
  v_last date := (app_private.period_of(now()) - interval '1 month')::date;
begin
  perform app_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'item_id', i.id, 'item_code', i.item_code, 'description', i.description,
             'item_type', i.item_type, 'this_month', q.this_month, 'last_month', q.last_month)
           order by q.this_month desc, q.last_month desc, i.item_code)
      from (select ri.item_id,
                   coalesce(sum(ri.qty_requested) filter (where app_private.period_of(r.requested_at) = v_this), 0)::int as this_month,
                   coalesce(sum(ri.qty_requested) filter (where app_private.period_of(r.requested_at) = v_last), 0)::int as last_month
              from public.request_items ri
              join public.supply_requests r on r.id = ri.request_id
             where r.status <> 'cancelled'
               and r.requested_at >= app_private.period_from(v_last)
             group by ri.item_id) q
      join public.items i on i.id = q.item_id), '[]'::jsonb);
end;
$$;

-- Issued per item over the last three months (ISSUE rows).
create function public.admin_item_velocity()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_this date := app_private.period_of(now());
begin
  perform app_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'item_id', i.id, 'item_code', i.item_code, 'description', i.description,
             'item_type', i.item_type, 'two_months_ago', v.m2, 'last_month', v.m1, 'this_month', v.m0)
           order by v.m2 + v.m1 + v.m0 desc, i.item_code)
      from (select s.item_id,
                   coalesce(-sum(s.qty_change) filter (where app_private.period_of(s.occurred_at) = (v_this - interval '2 months')::date), 0)::int as m2,
                   coalesce(-sum(s.qty_change) filter (where app_private.period_of(s.occurred_at) = (v_this - interval '1 month')::date), 0)::int as m1,
                   coalesce(-sum(s.qty_change) filter (where app_private.period_of(s.occurred_at) = v_this), 0)::int as m0
              from public.stock_movements s
             where s.kind = 'ISSUE'
               and s.occurred_at >= app_private.period_from((v_this - interval '2 months')::date)
             group by s.item_id) v
      join public.items i on i.id = v.item_id), '[]'::jsonb);
end;
$$;

-- Requests submitted per department (faculty) or college (students) in a
-- month, cancelled excluded. Defaults to the current month.
create function public.admin_department_activity(p_period date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_period date := coalesce(date_trunc('month', p_period)::date, app_private.period_of(now()));
begin
  perform app_private.require_admin();
  return jsonb_build_object(
    'period', v_period,
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object('name', d.name, 'requester_type', d.requester_type,
                                          'requests', d.requests, 'qty_requested', d.qty)
             order by d.requests desc, d.name)
        from (select coalesce(app_private.nonblank(r.department), app_private.nonblank(r.college), 'Unknown') as name,
                     r.requester_type,
                     count(distinct r.id)::int as requests,
                     coalesce(sum(ri.qty_requested), 0)::int as qty
                from public.supply_requests r
                left join public.request_items ri on ri.request_id = r.id
               where r.status <> 'cancelled'
                 and r.requested_at >= app_private.period_from(v_period)
                 and r.requested_at <  app_private.period_to(v_period)
               group by 1, 2) d), '[]'::jsonb));
end;
$$;

-- Consumables: issued over the last p_days, weekly rate, weeks of stock left.
-- Borrowables: how many are out and the share of the owned stock that is out.
create function public.admin_consumption(p_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  if p_days is null or p_days not between 7 and 365 then
    raise exception 'Choose between 7 and 365 days.' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'days', p_days,
    'consumables', coalesce((
      select jsonb_agg(jsonb_build_object(
               'item_id', u.item_id, 'item_code', u.item_code, 'description', u.description,
               'unit_name', u.unit_name, 'on_hand', u.on_hand, 'issued', u.issued,
               'weekly_rate', u.weekly_rate,
               'weeks_left', case when u.on_hand = 0 then 0
                                  when u.weekly_rate > 0 then round(u.on_hand / u.weekly_rate, 1) end)
             order by u.weekly_rate desc, u.item_code)
        from app_private.usage_rows(p_days) u where u.item_type = 'consumable'), '[]'::jsonb),
    'borrowables', coalesce((
      select jsonb_agg(jsonb_build_object(
               'item_id', u.item_id, 'item_code', u.item_code, 'description', u.description,
               'unit_name', u.unit_name, 'on_hand', u.on_hand, 'qty_out', u.qty_out,
               'owned', u.on_hand + u.qty_out, 'issued', u.issued,
               'utilization', case when u.on_hand + u.qty_out > 0
                                   then round(100.0 * u.qty_out / (u.on_hand + u.qty_out), 1) else 0 end)
             order by case when u.on_hand + u.qty_out > 0 then u.qty_out::numeric / (u.on_hand + u.qty_out) else 0 end desc,
                      u.item_code)
        from app_private.usage_rows(p_days) u where u.item_type = 'borrowable'), '[]'::jsonb));
end;
$$;

-- Items at or below critical stock, or with demand that couldn't be met
-- ("only this many available") in the last p_days.
create function public.admin_procurement_summary(p_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  if p_days is null or p_days not between 7 and 365 then
    raise exception 'Choose between 7 and 365 days.' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'days', p_days,
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
               'item_id', u.item_id, 'item_code', u.item_code, 'description', u.description,
               'unit_name', u.unit_name, 'item_type', u.item_type, 'facility_code', u.facility_code,
               'on_hand', u.on_hand, 'critical_stock', u.critical_stock, 'stock_threshold', u.stock_threshold,
               'is_critical', u.critical_stock is not null and u.on_hand <= u.critical_stock,
               'weekly_rate', u.weekly_rate,
               'weeks_left', case when u.on_hand = 0 then 0
                                  when u.weekly_rate > 0 then round(u.on_hand / u.weekly_rate, 1) end,
               'unmet', u.unmet)
             order by (u.critical_stock is not null and u.on_hand <= u.critical_stock) desc,
                      u.unmet desc, u.on_hand, u.item_code)
        from app_private.usage_rows(p_days) u
       where (u.critical_stock is not null and u.on_hand <= u.critical_stock) or u.unmet > 0), '[]'::jsonb));
end;
$$;

-- ---------------------------------------------------------------------
-- Settings: report signatories (D5). Seeded with what the PDFs print today.
-- ---------------------------------------------------------------------
insert into public.settings (key, value) values
  ('signatories', jsonb_build_object(
     'prepared_by',      jsonb_build_object('name', 'GRACIANO B. MONTIADORA', 'designation', 'Store keeper I'),
     'noted_by',         jsonb_build_object('name', 'EMILY E. ESPERO',        'designation', 'Chief, GSO'),
     'posted_by',        jsonb_build_object('name', 'MA. ELVIRA B. SALAMAT',  'designation', 'Administrative Assistant I'),
     'ris_requested_by', jsonb_build_object('name', 'UTILITY WORKERS',        'designation', 'GSO'),
     'ris_approved_by',  jsonb_build_object('name', 'EMILY E. ESPERO',        'designation', 'Chief, GSO'),
     'ris_issued_by',    jsonb_build_object('name', 'GRACIANO MONTIADORA',    'designation', 'STOREKEEPER'),
     'ris_received_by',  jsonb_build_object('name', 'UTILITY WORKERS',        'designation', 'GSO')))
on conflict (key) do nothing;

-- Same as Phase 2, plus the 'signatories' case.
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
    when 'signatories' then
      if jsonb_typeof(p_value) <> 'object'
         or (select array_agg(k order by k) from jsonb_object_keys(p_value) k)
            <> array['noted_by','posted_by','prepared_by','ris_approved_by',
                     'ris_issued_by','ris_received_by','ris_requested_by']
         or exists (select 1 from jsonb_each(p_value) e
                    where jsonb_typeof(e.value) <> 'object'
                       or jsonb_typeof(e.value -> 'name') is distinct from 'string'
                       or btrim(e.value ->> 'name') = ''
                       or jsonb_typeof(e.value -> 'designation') is distinct from 'string') then
        raise exception 'Every signatory needs a name (and a designation, which may be blank).'
          using errcode = '22023';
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

-- ---------------------------------------------------------------------
-- Retire the old snapshot (B2). Its cron job was unscheduled in Phase 0;
-- close_month replaces it. The old inventory_history table stays until Phase 4.
-- ---------------------------------------------------------------------
drop function if exists public.capture_monthly_snapshot();

-- ---------------------------------------------------------------------
-- EXECUTE privileges
-- ---------------------------------------------------------------------
revoke all on function
  public.close_month(date),
  public.reopen_month(date, text),
  public.admin_list_report_periods(),
  public.admin_report_month(date, text),
  public.admin_report_ris(date, date, text),
  public.admin_analytics_summary(),
  public.admin_issue_trend(integer),
  public.admin_top_requested(),
  public.admin_item_velocity(),
  public.admin_department_activity(date),
  public.admin_consumption(integer),
  public.admin_procurement_summary(integer)
  from public, anon, authenticated;

grant execute on function
  public.close_month(date),
  public.reopen_month(date, text),
  public.admin_list_report_periods(),
  public.admin_report_month(date, text),
  public.admin_report_ris(date, date, text),
  public.admin_analytics_summary(),
  public.admin_issue_trend(integer),
  public.admin_top_requested(),
  public.admin_item_velocity(),
  public.admin_department_activity(date),
  public.admin_consumption(integer),
  public.admin_procurement_summary(integer)
  to authenticated, service_role;
