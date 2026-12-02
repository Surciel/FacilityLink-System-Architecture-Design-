-- Phase 3 fixture: three full months of history after a test cutover.
--
-- Run on a database with all migrations and the cutover dry run applied
-- (counts = system stock). It doesn't begin or commit by itself:
--   * 03_phase3_checks.sql includes it inside a transaction and rolls back;
--   * the e2e reset runs it with `psql -1` to keep it.
--
-- Dates are relative to the month you run it in (M0). The cutover is moved
-- back to day 20 of M-4, 10:00 Manila, so M-3, M-2 and M-1 are full months
-- that can be closed. Expected figures (items A=JMS002, B=JMS005,
-- C=GYM-S-001, L=GYM-S-012, a borrowable):
--
--            M-4 (cutover)   M-3                         M-2              M-1           M0 (open)
--   A  in    +50 (25th)      +10 (20th)
--      out                   5 w1, 3 w2, 2 w3 = 10       7 w1             4 w4          4 (cut from 6)
--      close 50              50                          43               39            35
--   B  in    +20             -                           adj -2           -
--      out                   4 w2, 1 w4 = 5                                             0 (cut from 5)
--      close 20              15                          13               13            13
--   C  in    +30             -                           -                +5
--      out                   6 w3
--      close 30              24                          24               29            29
--   L  in    +10             -                           returned 2       -
--      out                   4 w4 (lent; 1 later lost)
--      close 10              6                           8                8             8
--
-- Week boundaries: issues at 23:59 on the 8th, 15th, 22nd and month-end and
-- at 00:00 on the 9th, 16th, 23rd and the 1st (F8).
-- The GYMS-- items are only read, never touched.

\set ON_ERROR_STOP 1

-- --------------------------------------------------------------------- helpers
create or replace function pg_temp.m(p_off int) returns date language sql stable as $$
  select (date_trunc('month', now() at time zone 'Asia/Manila') + make_interval(months => p_off))::date $$;
-- Manila wall time on day p_day of month M+p_off
create or replace function pg_temp.at(p_off int, p_day int, p_h int, p_mi int) returns timestamptz language sql stable as $$
  select ((pg_temp.m(p_off) + (p_day - 1)) + make_time(p_h, p_mi, 0)) at time zone 'Asia/Manila' $$;
-- 23:59 Manila on the last day of month M+p_off
create or replace function pg_temp.at_end(p_off int) returns timestamptz language sql stable as $$
  select ((pg_temp.m(p_off + 1) - 1) + make_time(23, 59, 0)) at time zone 'Asia/Manila' $$;
create or replace function pg_temp.item(p_code text) returns uuid language sql stable as $$
  select id from public.items where item_code = p_code $$;
create or replace function pg_temp.as_admin() returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims', '{"sub":"1b887311-7bf8-4d95-b493-06f08715bf68","role":"authenticated"}', true) $$;
create or replace function pg_temp.as_user() returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000b0","role":"authenticated"}', true) $$;
create or replace function pg_temp.as_anon() returns void language sql as $$
  select set_config('role', 'anon', true),
         set_config('request.jwt.claims', '{"role":"anon"}', true) $$;
create or replace function pg_temp.as_owner() returns void language sql as $$
  select set_config('role', 'none', true), set_config('request.jwt.claims', '', true) $$;
create function pg_temp.past(p_at timestamptz, p_name text, p_type text, p_code text, p_qty int,
                             p_due date default null) returns uuid language sql as $$
  select request_id from public.record_past_request(
    p_at, 'fixture outage', p_name, p_type,
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item(p_code), 'qty', p_qty, 'due_back', p_due)),
    p_student_no => case when p_type = 'student' then '2026-0001' end,
    p_contact_no => case when p_type = 'faculty' then '+63 900 ' || p_name end,
    p_college    => case when p_type = 'student' then 'College of Science' end,
    p_department => case when p_type = 'faculty' then (case when p_name = 'Dan Lim' then 'IT Department' else 'Utility worker' end) end) $$;
create function pg_temp.submit(p_name text, p_items jsonb) returns uuid language sql as $$
  select request_id from public.submit_request(p_name, 'faculty', p_items,
    p_contact_no => '+63 911 ' || p_name, p_department => 'Utility worker') $$;
grant execute on all functions in schema pg_temp to anon, authenticated;

-- fixture ids, readable by the check script under any role
create temp table fx (key text primary key, id uuid);
grant select, insert on fx to anon, authenticated;

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000b0') on conflict do nothing;

-- --------------------------------------------------------------------- 1. cutover moved back to M-4 day 20, 10:00
do $$
declare v_old timestamptz := (select (value #>> '{}')::timestamptz from public.settings where key = 'cutover_at');
begin
  if v_old is null then raise exception 'Run the cutover dry run first.'; end if;
  alter table public.stock_movements disable trigger stock_movements_no_update_delete;
  update public.stock_movements set occurred_at = pg_temp.at(-4, 20, 10, 0), created_at = pg_temp.at(-4, 20, 10, 0)
   where kind = 'OPENING' and occurred_at = v_old;
  alter table public.stock_movements enable trigger stock_movements_no_update_delete;
  update public.settings set value = to_jsonb(pg_temp.at(-4, 20, 10, 0)) where key = 'cutover_at';
  -- items the cutover created existed from the cutover on
  update public.items set created_at = pg_temp.at(-4, 20, 10, 0) where created_at = v_old;
end $$;

do $fixture$
begin
-- --------------------------------------------------------------------- 2. history M-4 .. M-1 (admin)
perform pg_temp.as_admin();

perform public.record_delivery(pg_temp.item('JMS002'),    50, pg_temp.at(-4, 25, 9, 0), 'fixture');
perform public.record_delivery(pg_temp.item('JMS005'),    20, pg_temp.at(-4, 25, 9, 0), 'fixture');
perform public.record_delivery(pg_temp.item('GYM-S-001'), 30, pg_temp.at(-4, 25, 9, 0), 'fixture');
perform public.record_delivery(pg_temp.item('GYM-S-012'), 10, pg_temp.at(-4, 25, 9, 0), 'fixture');


perform pg_temp.past(pg_temp.at(-3,  8, 23, 59), 'Ana Cruz',   'faculty', 'JMS002',    5);   -- w1 (last minute)
perform pg_temp.past(pg_temp.at(-3,  9,  0,  0), 'Ana Cruz',   'faculty', 'JMS002',    3);   -- w2 (first minute)
perform pg_temp.past(pg_temp.at(-3, 15, 23, 59), 'Ben Reyes',  'faculty', 'JMS005',    4);   -- w2
perform pg_temp.past(pg_temp.at(-3, 16,  0,  0), 'Carla Diaz', 'student', 'GYM-S-001', 6);   -- w3
perform public.record_delivery(pg_temp.item('JMS002'), 10, pg_temp.at(-3, 20, 12, 0), 'fixture');
perform pg_temp.past(pg_temp.at(-3, 22, 23, 59), 'Ana Cruz',   'faculty', 'JMS002',    2);   -- w3
perform pg_temp.past(pg_temp.at(-3, 23,  0,  0), 'Ben Reyes',  'faculty', 'JMS005',    1);   -- w4
insert into fx select 'R7', pg_temp.past(pg_temp.at_end(-3), 'Carla Diaz', 'student', 'GYM-S-012', 4, pg_temp.m(-2) + 4); -- w4, lent
perform pg_temp.past(pg_temp.at(-2,  1,  0,  0), 'Ana Cruz',   'faculty', 'JMS002',    7);   -- next month w1

insert into fx select 'R7_line', id from public.request_items where request_id = (select id from fx where key = 'R7');
perform public.record_return((select id from fx where key = 'R7_line'), 2, 0, null, pg_temp.at(-2, 3, 10, 0));
perform public.record_return((select id from fx where key = 'R7_line'), 0, 1, 'lost at the game', pg_temp.at(-2, 10, 10, 0));

-- An adjustment dated in M-2. adjust_stock() can only date "now", so the
-- fixture writes the ledger row the way the function would have.
perform pg_temp.as_owner();
insert into public.stock_movements (item_id, qty_change, kind, reason, occurred_at)
values (pg_temp.item('JMS005'), -2, 'ADJUSTMENT', 'damaged in storage', pg_temp.at(-2, 20, 10, 0));
perform pg_temp.as_admin();

perform pg_temp.past(pg_temp.at_end(-1), 'Dan Lim', 'faculty', 'JMS002', 4);                  -- M-1 w4
perform public.record_delivery(pg_temp.item('GYM-S-001'), 5, pg_temp.at(-1, 12, 9, 0), 'fixture');

-- --------------------------------------------------------------------- 3. this month (M0), through the request page and the Inbox
perform pg_temp.as_anon();

insert into fx select 'P1', pg_temp.submit('Eve Santos', jsonb_build_array(
  jsonb_build_object('item_id', pg_temp.item('JMS002'), 'qty', 6),
  jsonb_build_object('item_id', pg_temp.item('JMS005'), 'qty', 5)));
insert into fx select 'P2', pg_temp.submit('Fay Tan',  jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS002'), 'qty', 2)));
insert into fx select 'P3', pg_temp.submit('Gus Yu',   jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS002'), 'qty', 1)));
insert into fx select 'P4', pg_temp.submit('Hal Uy',   jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS005'), 'qty', 3)));

perform pg_temp.as_admin();
perform 1 from public.approve_and_issue((select id from fx where key = 'P1'), (
  select jsonb_agg(jsonb_build_object(
           'request_item_id', ri.id,
           'qty_approved', case when i.item_code = 'JMS002' then 4 else 0 end,
           'qty_reason',   case when i.item_code = 'JMS002' then 'only_available' else 'allowed_limit' end))
    from public.request_items ri join public.items i on i.id = ri.item_id
   where ri.request_id = (select id from fx where key = 'P1')));
perform public.reject_request((select id from fx where key = 'P2'), 'not urgent');
perform public.cancel_request((select id from fx where key = 'P3'), 'requester left');

perform pg_temp.as_owner();
end
$fixture$;
