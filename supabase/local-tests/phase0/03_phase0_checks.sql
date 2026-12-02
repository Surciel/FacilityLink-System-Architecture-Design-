-- Run AFTER the Phase 0 migrations. Every check raises on failure; a clean
-- run prints only PASS notices. Everything is rolled back at the end.
\set ON_ERROR_STOP 1
\set QUIET 1
begin;

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000b0'); -- signed-in, not admin

create temp table ids as select
  '1b887311-7bf8-4d95-b493-06f08715bf68'::uuid as admin_id,
  '00000000-0000-0000-0000-0000000000b0'::uuid as user_id;
grant select on ids to anon, authenticated;

-- =====================================================================
-- 1. anon (the public request page)
-- =====================================================================
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);

do $$
declare n int;
begin
  -- UserRequestPage: .from("inventory").select("item_no, description, unit_id, units(name), remaining_stock").ilike(...)
  select count(*) into n from public.inventory i left join public.units u on u.pkid = i.unit_id where i.item_no ilike 'JMS%';
  if n <> 55 then raise exception 'anon inventory read: expected 55 JMS rows, got %', n; end if;
  select count(*) into n from public.units;
  if n <> 15 then raise exception 'anon units read: got %', n; end if;
  raise notice 'PASS anon can read inventory and units (request page)';

  -- UserRequestPage submit payload
  insert into public.requests (item_no, quantity_requested, requested_by, requester_type, requester_info,
                               department, request_group_id, created_at, status)
  values ('JMS010', 2, 'Test Person', 'faculty', '+63 900 000 0000', 'Utility worker',
          '00000000-0000-0000-0000-00000000c001', now(), 'pending');
  raise notice 'PASS anon can submit a pending request (request page payload)';

  begin
    insert into public.requests (item_no, quantity_requested, status, created_at) values ('JMS010', 1, 'approved', now());
    raise exception 'FAIL anon inserted an approved request';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.requests (item_no, quantity_requested, status, created_at) values ('JMS010', 0, 'pending', now());
    raise exception 'FAIL anon inserted quantity 0';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.requests (item_no, quantity_requested, status, created_at) values ('JMS010', -5, 'pending', now());
    raise exception 'FAIL anon inserted a negative quantity';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.requests (item_no, quantity_requested, created_at) values ('JMS010', 3, now());  -- status defaults to pending
  exception when insufficient_privilege then raise exception 'FAIL default-status insert was blocked'; end;
  raise notice 'PASS anon cannot insert approved / zero / negative requests (S4)';

  select count(*) into n from public.requests;
  if n <> 0 then raise exception 'FAIL anon can read % requests', n; end if;
  raise notice 'PASS anon reads no requests';

  begin perform 1 from public.profiles; raise exception 'FAIL anon read profiles';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.deliveries; raise exception 'FAIL anon read deliveries';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.inventory_history; raise exception 'FAIL anon read inventory_history';
  exception when insufficient_privilege then null; end;
  raise notice 'PASS anon cannot read profiles, deliveries, inventory_history (S3)';

  begin update public.inventory set remaining_stock = 999; raise exception 'FAIL anon updated inventory';
  exception when insufficient_privilege then null; end;
  begin delete from public.inventory; raise exception 'FAIL anon deleted inventory';
  exception when insufficient_privilege then null; end;
  begin update public.requests set status = 'approved'; raise exception 'FAIL anon updated requests';
  exception when insufficient_privilege then null; end;
  begin delete from public.requests; raise exception 'FAIL anon deleted requests';
  exception when insufficient_privilege then null; end;
  begin insert into public.units (name) values ('x'); raise exception 'FAIL anon inserted a unit';
  exception when insufficient_privilege then null; end;
  begin insert into public.deliveries (item_no, quantity_delivered) values ('JMS010', 5); raise exception 'FAIL anon inserted a delivery';
  exception when insufficient_privilege then null; end;
  begin truncate public.requests; raise exception 'FAIL anon truncated requests';
  exception when insufficient_privilege then null; end;
  raise notice 'PASS anon cannot update, delete, truncate or insert outside requests';

  begin perform public.adjust_request_quantity('bd3090c0-843a-4872-b626-a3dc6dcc7370', 1);
    raise exception 'FAIL anon called adjust_request_quantity';
  exception when insufficient_privilege then null; end;
  if to_regprocedure('public.capture_monthly_snapshot()') is not null then  -- dropped in Phase 3
    begin perform public.capture_monthly_snapshot(); raise exception 'FAIL anon called capture_monthly_snapshot';
    exception when insufficient_privilege then null; end;
  end if;
  begin perform public.is_admin(); raise exception 'FAIL anon called is_admin';
  exception when insufficient_privilege then null; end;
  raise notice 'PASS anon cannot call any of the functions (S1)';
end $$;
reset role;

do $$ begin
  if (select remaining_stock from public.inventory where item_no = 'JMS010') <> 80 then
    raise exception 'FAIL JMS010 stock changed during anon tests';
  end if;
end $$;

-- =====================================================================
-- 2. signed in, but not an admin (e.g. someone who signed up)
-- =====================================================================
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000b0","role":"authenticated"}', true);

do $$
declare n int;
begin
  if public.is_admin() then raise exception 'FAIL non-admin is_admin() = true'; end if;

  select count(*) into n from public.inventory;
  if n <> 94 then raise exception 'non-admin inventory read: %', n; end if;

  select count(*) into n from public.requests;     if n <> 0 then raise exception 'FAIL non-admin reads % requests', n; end if;
  select count(*) into n from public.deliveries;   if n <> 0 then raise exception 'FAIL non-admin reads % deliveries', n; end if;
  select count(*) into n from public.profiles;     if n <> 0 then raise exception 'FAIL non-admin reads % profiles', n; end if;
  raise notice 'PASS non-admin reads only public data (S2)';

  update public.inventory set remaining_stock = 999 where item_no = 'JMS134';
  get diagnostics n = row_count; if n <> 0 then raise exception 'FAIL non-admin updated inventory'; end if;
  delete from public.units;
  get diagnostics n = row_count; if n <> 0 then raise exception 'FAIL non-admin deleted units'; end if;
  begin insert into public.deliveries (item_no, quantity_delivered) values ('JMS010', 5);
    raise exception 'FAIL non-admin inserted a delivery';
  exception when insufficient_privilege then null; end;
  begin insert into public.inventory (item_no, description) values ('ZZZ', 'x');
    raise exception 'FAIL non-admin inserted an item';
  exception when insufficient_privilege then null; end;
  begin insert into public.requests (item_no, quantity_requested, status) values ('JMS010', 1, 'approved');
    raise exception 'FAIL non-admin inserted an approved request';
  exception when insufficient_privilege then null; end;
  insert into public.requests (item_no, quantity_requested, status) values ('JMS010', 1, 'pending');
  raise notice 'PASS non-admin cannot write admin data, can still submit a pending request';

  begin perform public.adjust_request_quantity('bd3090c0-843a-4872-b626-a3dc6dcc7370', 1);
    raise exception 'FAIL non-admin called adjust_request_quantity';
  exception when insufficient_privilege then null; end;
  if to_regprocedure('public.capture_monthly_snapshot()') is not null then  -- dropped in Phase 3
    begin perform public.capture_monthly_snapshot(); raise exception 'FAIL non-admin called capture_monthly_snapshot';
    exception when insufficient_privilege then null; end;
  end if;
  raise notice 'PASS non-admin cannot call the RPCs';
end $$;
reset role;

-- =====================================================================
-- 3. the admin (every admin page)
-- =====================================================================
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"1b887311-7bf8-4d95-b493-06f08715bf68","role":"authenticated"}', true);

do $$
declare n int; s int; ok boolean; msg text; rows int; v_role text;
begin
  if not public.is_admin() then raise exception 'FAIL admin is_admin() = false'; end if;

  -- AdminLogin.tsx: .from("profiles").select("access_role").eq("user_id", id).eq("access_role","admin").maybeSingle()
  select access_role into v_role from public.profiles
   where user_id = '1b887311-7bf8-4d95-b493-06f08715bf68' and access_role = 'admin';
  if v_role is distinct from 'admin' then raise exception 'FAIL admin login profile check returned %', v_role; end if;
  raise notice 'PASS admin login profile check still works';

  -- Dashboard / Inbox / Analytics reads
  select count(*) into n from public.requests;
  if n <> 4 then raise exception 'FAIL admin sees % requests (expected 1 live + 3 test)', n; end if;
  select count(*) into n from public.deliveries;  if n <> 4 then raise exception 'FAIL admin deliveries %', n; end if;
  perform 1 from public.inventory_history;
  raise notice 'PASS admin reads requests, deliveries, inventory_history';

  -- InboxPage approve: client deducts stock and flips status
  update public.inventory set remaining_stock = 78 where item_no = 'JMS010';
  get diagnostics n = row_count; if n <> 1 then raise exception 'FAIL admin stock update'; end if;
  update public.requests set status = 'approved' where request_group_id = '00000000-0000-0000-0000-00000000c001';
  get diagnostics n = row_count; if n <> 1 then raise exception 'FAIL admin approve'; end if;
  -- reject
  update public.requests set status = 'rejected' where status = 'pending' and item_no = 'JMS010' and requested_by is null;
  get diagnostics n = row_count; if n <> 2 then raise exception 'FAIL admin reject (% rows)', n; end if;
  raise notice 'PASS admin approve / reject from the Inbox';

  -- adjust_request_quantity on the request just approved (JMS010, qty 2, stock 78)
  select count(*) into rows from public.adjust_request_quantity(
    (select pkid from public.requests where request_group_id = '00000000-0000-0000-0000-00000000c001'), 5);
  select remaining_stock into s from public.inventory where item_no = 'JMS010';
  if rows <> 1 or s <> 75 then raise exception 'FAIL RPC increase: rows %, stock %', rows, s; end if;
  select r.success, r.message into ok, msg from public.adjust_request_quantity(
    (select pkid from public.requests where request_group_id = '00000000-0000-0000-0000-00000000c001'), 1) r;
  select remaining_stock into s from public.inventory where item_no = 'JMS010';
  if not ok or s <> 79 then raise exception 'FAIL RPC decrease: %, stock %', msg, s; end if;
  raise notice 'PASS RPC moves stock by the delta once (75 after +3, 79 after -4)';

  -- B1: JMS003 has 0 in stock; its approved request is for 5. Ask for 9.
  select count(*) into rows from public.adjust_request_quantity('bd3090c0-843a-4872-b626-a3dc6dcc7370', 9);
  select r.success, r.message into ok, msg from public.adjust_request_quantity('bd3090c0-843a-4872-b626-a3dc6dcc7370', 9) r;
  select remaining_stock into s from public.inventory where item_no = 'JMS003';
  select quantity_requested into n from public.requests where pkid = 'bd3090c0-843a-4872-b626-a3dc6dcc7370';
  if rows <> 1 or ok or msg <> 'insufficient stock' or s <> 0 or n <> 5 then
    raise exception 'FAIL B1: rows %, ok %, msg %, stock %, qty %', rows, ok, msg, s, n;
  end if;
  raise notice 'PASS insufficient stock: one row, false, nothing changed (B1 fixed)';

  select r.success into ok from public.adjust_request_quantity('bd3090c0-843a-4872-b626-a3dc6dcc7370', 0) r;
  if ok then raise exception 'FAIL RPC accepted 0'; end if;
  select r.success, r.message into ok, msg from public.adjust_request_quantity('00000000-0000-0000-0000-000000000000', 3) r;
  if ok or msg <> 'request not found' then raise exception 'FAIL RPC missing request: %', msg; end if;
  -- pending request: quantity changes, stock does not
  select r.success into ok from public.adjust_request_quantity(
    (select pkid from public.requests where status = 'rejected' limit 1), 4) r;
  if not ok then raise exception 'FAIL RPC on non-approved request'; end if;
  select remaining_stock into s from public.inventory where item_no = 'JMS010';
  if s <> 79 then raise exception 'FAIL non-approved request moved stock'; end if;
  raise notice 'PASS RPC edge cases (0, missing request, non-approved)';

  -- InventoryPage: add item, edit, delivery, units, delete item with children
  insert into public.units (name) values ('test-unit');
  insert into public.inventory (item_no, description, remaining_stock, critical_stock, unit_id, item_type, stock_threshold)
    values ('JMS999', 'Test item', 0, 1, (select pkid from public.units where name = 'test-unit'), 'consumable', 3);
  update public.inventory set description = 'Test item 2', unit_cost = 12.5 where item_no = 'JMS999';
  insert into public.deliveries (item_no, quantity_delivered, delivery_date) values ('JMS999', 10, now());
  update public.inventory set remaining_stock = 10 where item_no = 'JMS999';
  update public.deliveries set quantity_delivered = 12 where item_no = 'JMS999';
  -- AnalyticsPage snapshot: upsert on (item_no, period_label)
  insert into public.inventory_history (item_no, stock_on_hand, period_label, snapshot_date, item_type)
    values ('JMS999', 10, 'November 2026', now(), 'consumable')
    on conflict (item_no, period_label) do update set stock_on_hand = excluded.stock_on_hand;
  insert into public.inventory_history (item_no, stock_on_hand, period_label, snapshot_date, item_type)
    values ('JMS999', 11, 'November 2026', now(), 'consumable')
    on conflict (item_no, period_label) do update set stock_on_hand = excluded.stock_on_hand;
  -- delete flow (children first, then item)
  delete from public.requests where item_no = 'JMS999';
  delete from public.deliveries where item_no = 'JMS999';
  delete from public.inventory_history where item_no = 'JMS999';
  delete from public.inventory where item_no = 'JMS999';
  get diagnostics n = row_count; if n <> 1 then raise exception 'FAIL admin delete item'; end if;
  delete from public.units where name = 'test-unit';
  raise notice 'PASS admin inventory, delivery, unit and snapshot writes';

  -- admin still cannot change profiles through the API (same as before)
  begin update public.profiles set access_role = 'x'; raise exception 'FAIL admin updated profiles';
  exception when insufficient_privilege then null; end;
  raise notice 'PASS profiles stay read-only through the API';
end $$;
reset role;

-- =====================================================================
-- 4. catalog
-- =====================================================================
do $$ begin
  if exists (select 1 from cron.job where jobname = 'monthly-inventory-snapshot') then
    raise exception 'FAIL cron job still scheduled';
  end if;
  if exists (select 1 from pg_policies where schemaname = 'public'
             and 'authenticated' = any(roles) and qual = 'true' and cmd <> 'SELECT') then
    raise exception 'FAIL an authenticated write policy still uses true';
  end if;
  if has_function_privilege('anon', 'public.adjust_request_quantity(uuid,integer)', 'execute') then
    raise exception 'FAIL anon still has EXECUTE on adjust_request_quantity';
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'public' and p.proconfig is null) then
    raise exception 'FAIL a public function has no search_path';
  end if;
  raise notice 'PASS cron job removed, no USING(true) write policies, functions locked down';
end $$;

rollback;
\echo ALL PHASE 0 CHECKS PASSED
