-- Phase 3 checks: reports, monthly close, month lock, signatories, analytics.
-- Run AFTER all migrations (Phases 0-3) and a cutover dry run. Loads
-- 01_fixture.sql (expected figures are in its header) and rolls back at the end.
-- Run from this folder:  psql -d <db> -f 03_phase3_checks.sql
\set ON_ERROR_STOP 1
\set QUIET 1
\o NUL
begin;

\ir 01_fixture.sql

-- GYMS-- items before the Phase 3 operations run: they must come out identical
-- (the fixture itself only moves their created_at back with the test cutover)
create temp table gyms_before as
  select (select md5(string_agg(row(i.*)::text, ';' order by i.item_code)) from public.items i
           where i.item_code like 'GYMS--%') as items_hash,
         (select count(*) from public.stock_movements s join public.items i on i.id = s.item_id
           where i.item_code like 'GYMS--%') as moves;
\o

-- --------------------------------------------------------------------- helpers
-- Refusal expected: runs p_sql under the current role; its error must match p_re.
create function pg_temp.refused(p_label text, p_sql text, p_re text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm !~ p_re then
      raise exception 'FAIL %: unexpected error: %', p_label, sqlerrm;
    end if;
    return;
  end;
  raise exception 'FAIL %: ran but should have refused', p_label;
end $$;
-- RIS lines as "code/requester/requested/issued;..."
create function pg_temp.ris(p_from date, p_to date, p_fac text default 'ALL') returns text language sql as $$
  select coalesce(string_agg(l ->> 'item_code' || '/' || (l ->> 'requester_name') || '/'
                             || (l ->> 'qty_requested') || '/' || (l ->> 'qty_issued'), ';'), '')
  from jsonb_array_elements(public.admin_report_ris(p_from, p_to, p_fac) -> 'lines') l $$;
-- Month figures of the four fixture items as "code:open,del,w1,w2,w3,w4,tot,ret,adj,close;..."
create function pg_temp.fig(p_off int, p_fac text default 'ALL') returns text language sql as $$
  select string_agg(r ->> 'item_code' || ':' || concat_ws(',', r->>'opening', r->>'deliveries', r->>'issued_w1',
           r->>'issued_w2', r->>'issued_w3', r->>'issued_w4', r->>'issued_total', r->>'returned',
           r->>'adjustments', r->>'closing'), ';' order by r ->> 'item_code')
  from jsonb_array_elements(public.admin_report_month(pg_temp.m(p_off), p_fac) -> 'rows') r
  where r ->> 'item_code' in ('JMS002', 'JMS005', 'GYM-S-001', 'GYM-S-012') $$;
create function pg_temp.mname(p_off int) returns text language sql as $$
  select to_char(pg_temp.m(p_off), 'FMMonth YYYY') $$;
create function pg_temp.today() returns date language sql as $$
  select (now() at time zone 'Asia/Manila')::date $$;
grant execute on all functions in schema pg_temp to anon, authenticated;

-- =====================================================================
-- 1. Access: only admins
-- =====================================================================
do $$
declare
  f text;
  calls text[] := array[
    'select public.close_month(current_date)',
    'select public.reopen_month(current_date, ''x'')',
    'select public.admin_list_report_periods()',
    'select public.admin_report_month(current_date, ''ALL'')',
    'select public.admin_report_ris(current_date, current_date, ''ALL'')',
    'select public.admin_analytics_summary()',
    'select public.admin_issue_trend(3)',
    'select public.admin_top_requested()',
    'select public.admin_item_velocity()',
    'select public.admin_department_activity(null)',
    'select public.admin_consumption(30)',
    'select public.admin_procurement_summary(30)'];
begin
  foreach f in array calls loop
    perform pg_temp.as_anon();
    perform pg_temp.refused('anon ' || f, f, 'permission denied|Only an admin');
    perform pg_temp.as_user();
    perform pg_temp.refused('non-admin ' || f, f, 'Only an admin');
  end loop;
  perform pg_temp.as_anon();
  perform pg_temp.refused('anon reads report_periods', 'select * from public.report_periods', 'permission denied');
  perform pg_temp.as_user();
  perform pg_temp.refused('non-admin writes period_item_totals',
    'insert into public.period_item_totals (period, item_id) values (current_date, gen_random_uuid())', 'permission denied');
  perform pg_temp.refused('non-admin writes report_periods',
    'insert into public.report_periods (period, status) values (date_trunc(''month'', now())::date, ''closed'')', 'permission denied');
  raise notice 'PASS access';
end $$;

-- =====================================================================
-- 2. RIS: only issued requests, exact weeks (F7, F8), requisition vs issuance
-- =====================================================================
do $$
declare v text; m3 date := pg_temp.m(-3);
begin
  perform pg_temp.as_admin();
  v := pg_temp.ris(m3, m3 + 7);
  if v <> 'JMS002/Ana Cruz/5/5' then raise exception 'FAIL RIS week 1 (incl. 23:59 on the 8th): %', v; end if;
  v := pg_temp.ris(m3 + 8, m3 + 14);
  if v <> 'JMS002/Ana Cruz/3/3;JMS005/Ben Reyes/4/4' then raise exception 'FAIL RIS week 2: %', v; end if;
  v := pg_temp.ris(m3 + 15, m3 + 21);
  if v <> 'GYM-S-001/Carla Diaz/6/6;JMS002/Ana Cruz/2/2' then raise exception 'FAIL RIS week 3: %', v; end if;
  v := pg_temp.ris(m3 + 22, (pg_temp.m(-2) - 1));
  if v <> 'GYM-S-012/Carla Diaz/4/4;JMS005/Ben Reyes/1/1' then raise exception 'FAIL RIS week 4 (incl. 23:59 month-end): %', v; end if;
  v := pg_temp.ris(m3, pg_temp.m(-2) - 1);
  if v <> 'GYM-S-001/Carla Diaz/6/6;GYM-S-012/Carla Diaz/4/4;JMS002/Ana Cruz/10/10;JMS005/Ben Reyes/5/5' then
    raise exception 'FAIL RIS whole month: %', v; end if;
  v := pg_temp.ris(m3, pg_temp.m(-2) - 1, 'JMS');
  if v <> 'JMS002/Ana Cruz/10/10;JMS005/Ben Reyes/5/5' then raise exception 'FAIL RIS JMS only: %', v; end if;
  v := pg_temp.ris(m3, pg_temp.m(-2) - 1, 'gym-s');
  if v <> 'GYM-S-001/Carla Diaz/6/6;GYM-S-012/Carla Diaz/4/4' then raise exception 'FAIL RIS GYM-S only: %', v; end if;
  v := pg_temp.ris(m3 + 7, m3 + 7);
  if v <> 'JMS002/Ana Cruz/5/5' then raise exception 'FAIL daily RIS on the 8th: %', v; end if;
  v := pg_temp.ris(m3 + 8, m3 + 8);
  if v <> 'JMS002/Ana Cruz/3/3' then raise exception 'FAIL daily RIS on the 9th: %', v; end if;
  v := pg_temp.ris(pg_temp.m(-2), pg_temp.m(-2) + 7);
  if v <> 'JMS002/Ana Cruz/7/7' then raise exception 'FAIL RIS next month week 1 (00:00 on the 1st): %', v; end if;
  -- this month: the cut shows requisition 6 vs issuance 4 and the zero line 5 vs 0;
  -- the rejected, cancelled and pending requests never appear
  v := pg_temp.ris(pg_temp.m(0), pg_temp.today());
  if v <> 'JMS002/Eve Santos/6/4;JMS005/Eve Santos/5/0' then raise exception 'FAIL RIS this month: %', v; end if;

  perform pg_temp.refused('RIS before the cutover month',
    format('select public.admin_report_ris(%L, %L, ''ALL'')', pg_temp.m(-5), pg_temp.m(-5) + 7), 'Reports start in');
  perform pg_temp.refused('RIS backwards range',
    format('select public.admin_report_ris(%L, %L, ''ALL'')', m3 + 5, m3), 'valid date range');
  perform pg_temp.refused('RIS over a month',
    format('select public.admin_report_ris(%L, %L, ''ALL'')', m3, m3 + 40), 'at most one month');
  perform pg_temp.refused('RIS unknown section',
    format('select public.admin_report_ris(%L, %L, ''XYZ'')', m3, m3 + 7), 'Unknown section');
  raise notice 'PASS RIS';
end $$;

-- =====================================================================
-- 3. Month figures (live, before any close)
-- =====================================================================
create temp table live_m3 as select pg_temp.fig(-3) as fig,
  (select jsonb_array_length(public.admin_report_month(pg_temp.m(-3), 'ALL') -> 'rows')) as n;
do $$
declare v text; r jsonb; bad int;
begin
  perform pg_temp.as_admin();
  if pg_temp.fig(-4) <> 'GYM-S-001:0,30,0,0,0,0,0,0,0,30;GYM-S-012:0,10,0,0,0,0,0,0,0,10;JMS002:0,50,0,0,0,0,0,0,0,50;JMS005:0,20,0,0,0,0,0,0,0,20' then
    raise exception 'FAIL cutover month figures: %', pg_temp.fig(-4); end if;
  if pg_temp.fig(-3) <> 'GYM-S-001:30,0,0,0,6,0,6,0,0,24;GYM-S-012:10,0,0,0,0,4,4,0,0,6;JMS002:50,10,5,3,2,0,10,0,0,50;JMS005:20,0,0,4,0,1,5,0,0,15' then
    raise exception 'FAIL month M-3 figures: %', pg_temp.fig(-3); end if;
  if pg_temp.fig(-2) <> 'GYM-S-001:24,0,0,0,0,0,0,0,0,24;GYM-S-012:6,0,0,0,0,0,0,2,0,8;JMS002:50,0,7,0,0,0,7,0,0,43;JMS005:15,0,0,0,0,0,0,0,-2,13' then
    raise exception 'FAIL month M-2 figures (return, adjustment): %', pg_temp.fig(-2); end if;
  if pg_temp.fig(-1) <> 'GYM-S-001:24,5,0,0,0,0,0,0,0,29;GYM-S-012:8,0,0,0,0,0,0,0,0,8;JMS002:43,0,0,0,0,4,4,0,0,39;JMS005:13,0,0,0,0,0,0,0,0,13' then
    raise exception 'FAIL month M-1 figures: %', pg_temp.fig(-1); end if;
  if pg_temp.fig(0) !~ 'JMS002:39,0,' or pg_temp.fig(0) !~ ',4,0,0,35;' then
    raise exception 'FAIL this month (to date): %', pg_temp.fig(0); end if;
  if pg_temp.fig(-3, 'JMS') <> 'JMS002:50,10,5,3,2,0,10,0,0,50;JMS005:20,0,0,4,0,1,5,0,0,15' then
    raise exception 'FAIL month JMS filter: %', pg_temp.fig(-3, 'JMS'); end if;

  -- balance identity on every row of every month
  select count(*) into bad
    from (values (-4), (-3), (-2), (-1), (0)) x(p),
         jsonb_array_elements(public.admin_report_month(pg_temp.m(x.p), 'ALL') -> 'rows') e
   where (e->>'opening')::int + (e->>'deliveries')::int - (e->>'issued_total')::int
         + (e->>'returned')::int + (e->>'adjustments')::int <> (e->>'closing')::int
      or (e->>'issued_w1')::int + (e->>'issued_w2')::int + (e->>'issued_w3')::int + (e->>'issued_w4')::int
         <> (e->>'issued_total')::int;
  if bad <> 0 then raise exception 'FAIL % rows break the balance identity', bad; end if;

  -- cutover month opens at the physical count
  r := public.admin_report_month(pg_temp.m(-4), 'ALL');
  if not (r ->> 'is_cutover_month')::boolean then raise exception 'FAIL cutover month flag'; end if;
  if (select (x->>'opening')::int from jsonb_array_elements(r->'rows') x where x->>'item_code' = 'JMS134') <> 200
     or (select (x->>'opening')::int from jsonb_array_elements(r->'rows') x where x->>'item_code' = 'JMS010') <> 80
     or exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'item_code' = 'JMS141' and (x->>'opening')::int <> 0) then
    raise exception 'FAIL cutover month opening is not the count';
  end if;

  -- GYMS-- items: in ALL with no section, never in a section's report
  if not exists (select 1 from jsonb_array_elements(public.admin_report_month(pg_temp.m(-3), 'ALL') -> 'rows') x
                  where x->>'item_code' = 'GYMS--016' and x->>'facility_code' is null and (x->>'closing')::int = 0)
     or exists (select 1 from jsonb_array_elements(public.admin_report_month(pg_temp.m(-3), 'GYM-S') -> 'rows') x
                 where x->>'item_code' like 'GYMS--%') then
    raise exception 'FAIL GYMS-- items in month report';
  end if;

  perform pg_temp.refused('month before cutover',
    format('select public.admin_report_month(%L, ''ALL'')', pg_temp.m(-5)), 'Reports start in');
  perform pg_temp.refused('month in the future',
    format('select public.admin_report_month(%L, ''ALL'')', pg_temp.m(1)), 'hasn''t started yet');
  raise notice 'PASS month figures';
end $$;

-- =====================================================================
-- 4. Close: refusals, order, self-check, stored = live
-- =====================================================================
do $$
declare r jsonb; p jsonb;
begin
  perform pg_temp.as_admin();
  perform pg_temp.refused('close skipping the cutover month',
    format('select public.close_month(%L)', pg_temp.m(-3)), 'Close ' || pg_temp.mname(-4) || ' first');
  perform pg_temp.refused('close the current month',
    format('select public.close_month(%L)', pg_temp.m(0)), 'isn''t over yet');
  perform pg_temp.refused('close before the cutover',
    format('select public.close_month(%L)', pg_temp.m(-5)), 'Reports start in');
  perform pg_temp.refused('close with no month', 'select public.close_month(null)', 'Choose a month');
  perform pg_temp.refused('reopen an open month',
    format('select public.reopen_month(%L, ''x'')', pg_temp.m(-4)), 'isn''t closed');

  p := public.admin_list_report_periods() -> 'periods';
  if jsonb_array_length(p) <> 5
     or not (p -> 4 ->> 'can_close')::boolean          -- oldest last: M-4
     or (p -> 3 ->> 'can_close')::boolean              -- M-3 waits for M-4
     or (p -> 0 ->> 'can_close')::boolean or not (p -> 0 ->> 'is_current')::boolean
     or (p -> 4 ->> 'can_reopen')::boolean then
    raise exception 'FAIL period list before closing: %', p;
  end if;

  perform public.close_month(pg_temp.m(-4));
  r := public.close_month(pg_temp.m(-3));
  if (r ->> 'issued_total')::int <> 25 or (r ->> 'deliveries')::int <> 10 then
    raise exception 'FAIL close M-3 summary: %', r; end if;
  -- any day of the month closes that month
  perform public.close_month(pg_temp.m(-2) + 17);
  perform public.close_month(pg_temp.m(-1));
  perform pg_temp.refused('close twice', format('select public.close_month(%L)', pg_temp.m(-3)), 'already closed');

  r := public.admin_report_month(pg_temp.m(-3), 'ALL');
  if not (r ->> 'is_closed')::boolean or pg_temp.fig(-3) <> (select fig from live_m3)
     or jsonb_array_length(r -> 'rows') <> (select n from live_m3) then
    raise exception 'FAIL stored M-3 differs from live: % vs %', pg_temp.fig(-3), (select fig from live_m3);
  end if;
  if (select count(*) from public.period_item_totals where period = pg_temp.m(-3)) <> (select n from live_m3) then
    raise exception 'FAIL stored row count';
  end if;

  p := public.admin_list_report_periods() -> 'periods';
  if not (p -> 1 ->> 'can_reopen')::boolean or (p -> 2 ->> 'can_reopen')::boolean
     or (p -> 0 ->> 'can_close')::boolean or (p -> 1 ->> 'status') <> 'closed' then
    raise exception 'FAIL period list after closing: %', p;
  end if;
  raise notice 'PASS close';
end $$;

-- =====================================================================
-- 5. Lock: nothing dated inside a closed month, whoever writes it
-- =====================================================================
do $$
begin
  perform pg_temp.as_admin();
  perform pg_temp.refused('delivery in a closed month',
    format('select public.record_delivery(%L, 1, %L, ''late'')', pg_temp.item('JMS002'), pg_temp.at(-3, 20, 12, 0)),
    pg_temp.mname(-3) || ' is closed');
  perform pg_temp.refused('return in a closed month',
    format('select public.record_return(%L, 1, 0, null, %L)', (select id from fx where key = 'R7_line'), pg_temp.at(-2, 15, 10, 0)),
    pg_temp.mname(-2) || ' is closed');
  perform pg_temp.refused('lost-only return in a closed month',
    format('select public.record_return(%L, 0, 1, ''lost'', %L)', (select id from fx where key = 'R7_line'), pg_temp.at(-2, 15, 10, 0)),
    pg_temp.mname(-2) || ' is closed');
  perform pg_temp.refused('past request in a closed month',
    format('select pg_temp.past(%L, ''Late Slip'', ''faculty'', ''JMS002'', 1)', pg_temp.at(-1, 5, 10, 0)),
    pg_temp.mname(-1) || ' is closed');
  perform pg_temp.as_owner();
  perform pg_temp.refused('direct ledger insert in a closed month (table owner)',
    format('insert into public.stock_movements (item_id, qty_change, kind, reason, occurred_at) values (%L, 1, ''ADJUSTMENT'', ''x'', %L)',
           pg_temp.item('JMS002'), pg_temp.at(-3, 2, 9, 0)),
    pg_temp.mname(-3) || ' is closed');
  perform pg_temp.as_admin();
  -- the open month still takes entries
  perform public.record_delivery(pg_temp.item('JMS002'), 1, now(), 'this month is open');
  raise notice 'PASS lock';
end $$;

-- =====================================================================
-- 6. Reopen: latest only, reason required; then re-close recomputes
-- =====================================================================
do $$
declare v text; p jsonb;
begin
  perform pg_temp.as_admin();
  perform pg_temp.refused('reopen an earlier month',
    format('select public.reopen_month(%L, ''x'')', pg_temp.m(-3)), 'Reopen ' || pg_temp.mname(-1) || ' first');
  perform pg_temp.refused('reopen without a reason',
    format('select public.reopen_month(%L, ''  '')', pg_temp.m(-1)), 'reason is required');
  perform public.reopen_month(pg_temp.m(-1), 'late delivery slip found');
  if (select count(*) from public.period_item_totals where period = pg_temp.m(-1)) <> 0
     or (select status from public.report_periods where period = pg_temp.m(-1)) <> 'open'
     or (select reopen_reason from public.report_periods where period = pg_temp.m(-1)) <> 'late delivery slip found'
     or (select reopened_by from public.report_periods where period = pg_temp.m(-1)) <> '1b887311-7bf8-4d95-b493-06f08715bf68' then
    raise exception 'FAIL reopen state';
  end if;

  perform public.record_delivery(pg_temp.item('GYM-S-001'), 3, pg_temp.at(-1, 20, 9, 0), 'late slip');
  perform public.close_month(pg_temp.m(-1));
  v := pg_temp.fig(-1);
  if v !~ 'GYM-S-001:24,8,0,0,0,0,0,0,0,32;' then raise exception 'FAIL re-close M-1: %', v; end if;
  p := public.admin_list_report_periods() -> 'periods';
  if (p -> 1 ->> 'status') <> 'closed' or (p -> 1 ->> 'reopened_at') is null
     or (p -> 1 ->> 'reopen_reason') <> 'late delivery slip found' then
    raise exception 'FAIL period list after re-close: %', p -> 1;
  end if;
  raise notice 'PASS reopen';
end $$;

-- =====================================================================
-- 7. Signatories (Settings)
-- =====================================================================
do $$
declare s jsonb; good jsonb;
begin
  perform pg_temp.as_admin();
  s := public.admin_get_settings() -> 'signatories';
  if (select count(*) from jsonb_object_keys(s)) <> 7
     or s #>> '{prepared_by,name}' <> 'GRACIANO B. MONTIADORA'
     or s #>> '{ris_issued_by,designation}' <> 'STOREKEEPER' then
    raise exception 'FAIL seeded signatories: %', s;
  end if;
  perform pg_temp.refused('signatories missing a role',
    format('select public.admin_update_setting(''signatories'', %L)', s - 'posted_by'), 'Every signatory');
  perform pg_temp.refused('signatory with a blank name',
    format('select public.admin_update_setting(''signatories'', %L)', jsonb_set(s, '{noted_by,name}', '"  "')), 'Every signatory');
  perform pg_temp.refused('signatory with no designation',
    format('select public.admin_update_setting(''signatories'', %L)', s #- '{noted_by,designation}'), 'Every signatory');
  perform pg_temp.refused('signatories as a list',
    'select public.admin_update_setting(''signatories'', ''[]'')', 'Every signatory');
  good := jsonb_set(jsonb_set(s, '{prepared_by,name}', '"JUAN DELA CRUZ"'), '{posted_by,designation}', '""');
  perform public.admin_update_setting('signatories', good);
  if public.admin_get_settings() -> 'signatories' <> good then raise exception 'FAIL signatories not saved'; end if;
  perform pg_temp.as_user();
  perform pg_temp.refused('non-admin edits signatories',
    format('select public.admin_update_setting(''signatories'', %L)', good), 'Only an admin');
  -- the Phase 2 settings still validate as before
  perform pg_temp.as_admin();
  perform pg_temp.refused('old setting still validated',
    'select public.admin_update_setting(''max_requests_per_hour'', ''0'')', 'whole number');
  raise notice 'PASS signatories';
end $$;

-- =====================================================================
-- 8. Analytics
-- =====================================================================
do $$
declare r jsonb; t jsonb; v_r9_week int; v_r9_30 int;
begin
  perform pg_temp.as_admin();
  v_r9_week := case when pg_temp.at_end(-1) >= now() - interval '7 days' then 1 else 0 end;
  v_r9_30   := case when pg_temp.at_end(-1) >= now() - interval '30 days' then 4 else 0 end;

  r := public.admin_analytics_summary();
  if (r ->> 'requests_this_week')::int <> 3 + v_r9_week   -- P1, P2 (rejected), P4 (pending); P3 cancelled
     or (r ->> 'items_out_of_stock')::int <> (select count(*) from public.items where is_active and on_hand = 0) then
    raise exception 'FAIL summary: %', r;
  end if;

  t := public.admin_issue_trend(13);
  if jsonb_array_length(t) <> 13 then raise exception 'FAIL trend length'; end if;
  if (t -> 9 ->> 'consumables')::int <> 21 or (t -> 9 ->> 'borrowables')::int <> 4      -- M-3
     or (t -> 10 ->> 'consumables')::int <> 7 or (t -> 11 ->> 'consumables')::int <> 4   -- M-2, M-1
     or (t -> 12 ->> 'consumables')::int <> 4 or not (t -> 12 ->> 'is_current')::boolean  -- M0
     or (t -> 8 ->> 'before_cutover')::boolean or not (t -> 7 ->> 'before_cutover')::boolean then
    raise exception 'FAIL issue trend: %', t;
  end if;
  perform pg_temp.refused('trend months out of range', 'select public.admin_issue_trend(0)', 'between 1 and 24');

  r := public.admin_top_requested();
  if (select (x->>'this_month')::int from jsonb_array_elements(r) x where x->>'item_code' = 'JMS002') <> 8   -- 6 + 2 rejected; cancelled excluded
     or (select (x->>'last_month')::int from jsonb_array_elements(r) x where x->>'item_code' = 'JMS002') <> 4
     or (select (x->>'this_month')::int from jsonb_array_elements(r) x where x->>'item_code' = 'JMS005') <> 8 then  -- 5 + 3 pending
    raise exception 'FAIL top requested: %', r;
  end if;

  r := public.admin_item_velocity();
  if (select concat_ws(',', x->>'two_months_ago', x->>'last_month', x->>'this_month')
        from jsonb_array_elements(r) x where x->>'item_code' = 'JMS002') <> '7,4,4'
     or exists (select 1 from jsonb_array_elements(r) x where x->>'item_code' = 'GYM-S-012') then
    raise exception 'FAIL velocity: %', r;
  end if;

  r := public.admin_department_activity(null) -> 'rows';
  if (select concat_ws(',', x->>'requests', x->>'qty_requested') from jsonb_array_elements(r) x
       where x->>'name' = 'Utility worker') <> '3,16' then
    raise exception 'FAIL department activity: %', r;
  end if;
  if (select (x->>'requests')::int from jsonb_array_elements(public.admin_department_activity(pg_temp.m(-3)) -> 'rows') x
       where x->>'name' = 'College of Science') <> 2 then
    raise exception 'FAIL department activity for a past month';
  end if;

  r := public.admin_consumption(30);
  if (select (x->>'issued')::int from jsonb_array_elements(r->'consumables') x where x->>'item_code' = 'JMS002') <> 4 + v_r9_30
     or (select x->>'utilization' from jsonb_array_elements(r->'borrowables') x where x->>'item_code' = 'GYM-S-012') <> '11.1'
     or (select concat_ws(',', x->>'on_hand', x->>'qty_out', x->>'owned') from jsonb_array_elements(r->'borrowables') x
          where x->>'item_code' = 'GYM-S-012') <> '8,1,9' then
    raise exception 'FAIL consumption: %', r;
  end if;

  r := public.admin_procurement_summary(30) -> 'rows';
  if (select (x->>'unmet')::int from jsonb_array_elements(r) x where x->>'item_code' = 'JMS002') <> 2
     or exists (select 1 from jsonb_array_elements(r) x where x->>'item_code' = 'JMS005')   -- cut as allowed_limit, not critical
     or not exists (select 1 from jsonb_array_elements(r) x where x->>'item_code' = 'GYM-S-002' and (x->>'is_critical')::boolean) then
    raise exception 'FAIL procurement: %', r;
  end if;
  raise notice 'PASS analytics';
end $$;

-- =====================================================================
-- 9. Invariants: ledger totals, GYMS-- untouched, old snapshot gone
-- =====================================================================
do $$
declare bad int;
begin
  perform pg_temp.as_owner();
  select count(*) into bad from public.items i
   where i.on_hand <> (select coalesce(sum(qty_change), 0) from public.stock_movements s where s.item_id = i.id);
  if bad <> 0 then raise exception 'FAIL % items: on_hand <> ledger total', bad; end if;
  if (select md5(string_agg(row(i.*)::text, ';' order by i.item_code)) from public.items i where i.item_code like 'GYMS--%')
       <> (select items_hash from gyms_before)
     or (select count(*) from public.stock_movements s join public.items i on i.id = s.item_id where i.item_code like 'GYMS--%')
       <> (select moves from gyms_before) then
    raise exception 'FAIL GYMS-- items changed';
  end if;
  if to_regprocedure('public.capture_monthly_snapshot()') is not null then
    raise exception 'FAIL capture_monthly_snapshot still exists';
  end if;
  raise notice 'PASS invariants';
end $$;

rollback;
\echo ALL PHASE 3 CHECKS PASSED
