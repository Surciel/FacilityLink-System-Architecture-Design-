-- Phase 1 checks. Run AFTER the Phase 1 migrations and a cutover dry run
-- (see PHASE_1_STOCK_LEDGER.md). Every check raises on failure; a clean run
-- ends with ALL PHASE 1 CHECKS PASSED. Everything is rolled back.
\set ON_ERROR_STOP 1
\set QUIET 1
begin;

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000b0'); -- signed in, not admin

-- helpers for switching identity inside DO blocks
create function pg_temp.as_admin() returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims', '{"sub":"1b887311-7bf8-4d95-b493-06f08715bf68","role":"authenticated"}', true) $$;
create function pg_temp.as_user() returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000b0","role":"authenticated"}', true) $$;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('role', 'anon', true),
         set_config('request.jwt.claims', '{"role":"anon"}', true) $$;
create function pg_temp.item(p_code text) returns uuid language sql as $$
  select id from public.items where item_code = p_code $$;
grant execute on all functions in schema pg_temp to anon, authenticated;

-- =====================================================================
-- A. Ledger guards
-- =====================================================================
do $$
begin
  -- even the table owner can't touch on_hand or rewrite the ledger
  begin update public.items set on_hand = 999 where item_code = 'JMS010';
    raise exception 'FAIL owner changed on_hand directly';
  exception when insufficient_privilege then null; end;
  begin insert into public.items (item_code, description, on_hand) values ('X1', 'x', 5);
    raise exception 'FAIL item inserted with on_hand 5';
  exception when insufficient_privilege then null; end;
  begin update public.stock_movements set qty_change = 1;
    raise exception 'FAIL ledger row updated';
  exception when insufficient_privilege then null; end;
  begin delete from public.stock_movements;
    raise exception 'FAIL ledger row deleted';
  exception when insufficient_privilege then null; end;
  begin truncate public.stock_movements;
    raise exception 'FAIL ledger truncated';
  exception when insufficient_privilege then null; end;
  begin insert into public.stock_movements (item_id, qty_change, kind)
        values (pg_temp.item('JMS010'), -81, 'ADJUSTMENT');
    raise exception 'FAIL adjustment without reason accepted';
  exception when check_violation then null; end;
  begin insert into public.stock_movements (item_id, qty_change, kind, reason)
        values (pg_temp.item('JMS010'), -81, 'ADJUSTMENT', 'test');
    raise exception 'FAIL on_hand went negative';
  exception when check_violation then null; end;
  begin insert into public.stock_movements (item_id, qty_change, kind, reason)
        values (pg_temp.item('JMS010'), 5, 'ISSUE', 'test');
    raise exception 'FAIL positive ISSUE accepted';
  exception when check_violation then null; end;
  raise notice 'PASS ledger is append-only and on_hand can''t be set or go negative';
end $$;

-- =====================================================================
-- B. Who can see and do what
-- =====================================================================
do $$
declare n int;
begin
  perform pg_temp.as_anon();
  select count(*) into n from public.items;               -- active items only
  if n <> 94 then raise exception 'FAIL anon sees % items', n; end if;
  begin perform unit_cost from public.items limit 1; raise exception 'FAIL anon read unit_cost';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.stock_movements; raise exception 'FAIL anon read ledger';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.supply_requests; raise exception 'FAIL anon read requests';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.settings; raise exception 'FAIL anon read settings';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.open_loans; raise exception 'FAIL anon read open_loans';
  exception when insufficient_privilege then null; end;
  begin perform public.record_delivery(pg_temp.item('JMS010'), 5); raise exception 'FAIL anon recorded a delivery';
  exception when insufficient_privilege then null; end;
  begin perform public.approve_and_issue(gen_random_uuid(), '[]'); raise exception 'FAIL anon called approve_and_issue';
  exception when insufficient_privilege then null; end;
  begin insert into public.supply_requests (requester_name, requester_type) values ('x', 'student');
    raise exception 'FAIL anon wrote supply_requests directly';
  exception when insufficient_privilege then null; end;
  perform set_config('role', 'postgres', true);

  perform pg_temp.as_user();
  select count(*) into n from public.supply_requests; if n <> 0 then raise exception 'FAIL non-admin sees requests'; end if;
  select count(*) into n from public.stock_movements; if n <> 0 then raise exception 'FAIL non-admin sees ledger'; end if;
  begin perform public.record_delivery(pg_temp.item('JMS010'), 5); raise exception 'FAIL non-admin recorded a delivery';
  exception when insufficient_privilege then null; end;
  begin perform public.adjust_stock(pg_temp.item('JMS010'), 5, 'x'); raise exception 'FAIL non-admin adjusted stock';
  exception when insufficient_privilege then null; end;
  begin update public.items set description = 'x' where item_code = 'JMS010';   -- RLS: 0 rows (Phase 1) or no privilege (Phase 2)
    get diagnostics n = row_count; if n <> 0 then raise exception 'FAIL non-admin edited an item'; end if;
  exception when insufficient_privilege then null; end;
  perform set_config('role', 'postgres', true);

  perform pg_temp.as_admin();
  begin update public.items set on_hand = 1 where item_code = 'JMS010'; raise exception 'FAIL admin set on_hand';
  exception when insufficient_privilege then null; end;
  begin insert into public.stock_movements (item_id, qty_change, kind, reason) values (pg_temp.item('JMS010'), 1, 'ADJUSTMENT', 'x');
    raise exception 'FAIL admin wrote the ledger directly';
  exception when insufficient_privilege then null; end;
  begin delete from public.items where item_code = 'JMS010'; raise exception 'FAIL admin deleted an item';
  exception when insufficient_privilege then null; end;
  select count(*) into n from public.stock_movements; if n = 0 then raise exception 'FAIL admin can''t read ledger'; end if;
  perform set_config('role', 'postgres', true);
  raise notice 'PASS anon / non-admin / admin access';
end $$;

-- =====================================================================
-- C. submit_request (the public request page)
-- =====================================================================
do $$
declare v_id uuid; v_ref text; n int;
begin
  perform pg_temp.as_anon();
  select request_id, ref_no into v_id, v_ref from public.submit_request(
    'Juan Dela Cruz', 'faculty',
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 10),
                      jsonb_build_object('item_id', pg_temp.item('JMS010'), 'qty', 5)),
    p_contact_no => '+63 917 000 0001', p_department => 'Utility worker');
  if v_ref !~ '^FL-\d{4}-\d{6}$' then raise exception 'FAIL ref_no %', v_ref; end if;
  perform set_config('fl.req1', v_id::text, false);

  begin perform public.submit_request('A', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 201)), p_contact_no => '1', p_department => 'Utility worker');
    raise exception 'FAIL more than on hand accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('A', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 0)), p_contact_no => '1', p_department => 'Utility worker');
    raise exception 'FAIL qty 0 accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('A', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1),
                                                                         jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)), p_contact_no => '1', p_department => 'Utility worker');
    raise exception 'FAIL duplicate line accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('A', 'student', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1),
                                                                         jsonb_build_object('item_id', pg_temp.item('GYM-S-001'), 'qty', 1)), p_student_no => '2026-00001');
    raise exception 'FAIL mixed sections accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('A', 'student', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)));
    raise exception 'FAIL student without number accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('A', 'faculty', '[]'::jsonb, p_contact_no => '1', p_department => 'Utility worker');
    raise exception 'FAIL empty request accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('A', 'faculty', '[{"item_id":"nope","qty":1}]'::jsonb, p_contact_no => '1', p_department => 'Utility worker');
    raise exception 'FAIL bad item id accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request(' ', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)), p_contact_no => '1', p_department => 'Utility worker');
    raise exception 'FAIL blank name accepted';
  exception when invalid_parameter_value then null; end;

  -- rate limit: 5 per hour per contact number
  for n in 1..4 loop
    perform public.submit_request('Rate', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)), p_contact_no => '+63 917 000 0001', p_department => 'Utility worker');
  end loop;
  begin perform public.submit_request('Rate', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)), p_contact_no => '+63 917 000 0001', p_department => 'Utility worker');
    raise exception 'FAIL 6th request in an hour accepted';
  exception when program_limit_exceeded then null; end;
  perform set_config('role', 'postgres', true);

  select count(*) into n from public.request_items where request_id = v_id;
  if n <> 2 then raise exception 'FAIL request lines %', n; end if;
  if (select facility_id from public.supply_requests where id = v_id) <> (select id from public.facilities where code = 'JMS') then
    raise exception 'FAIL facility not set';
  end if;
  if exists (select 1 from public.stock_movements s join public.request_items ri on ri.id = s.request_item_id where ri.request_id = v_id) then
    raise exception 'FAIL submit moved stock';
  end if;
  raise notice 'PASS submit_request validates, rate-limits and doesn''t move stock';
end $$;

-- =====================================================================
-- D. approve_and_issue
-- =====================================================================
do $$
declare
  v_req uuid := current_setting('fl.req1')::uuid;
  v_134 uuid; v_010 uuid; n int; s134 int; s010 int; v_lines jsonb;
begin
  select id into v_134 from public.request_items where request_id = v_req and item_id = pg_temp.item('JMS134');
  select id into v_010 from public.request_items where request_id = v_req and item_id = pg_temp.item('JMS010');

  perform pg_temp.as_user();
  begin perform public.approve_and_issue(v_req, '[]'); raise exception 'FAIL non-admin approved';
  exception when insufficient_privilege then null; end;

  perform pg_temp.as_admin();
  -- incomplete lines
  begin perform public.approve_and_issue(v_req, jsonb_build_array(jsonb_build_object('request_item_id', v_134, 'qty_approved', 8)));
    raise exception 'FAIL missing line accepted';
  exception when invalid_parameter_value then null; end;
  -- over-issue is off by default
  begin perform public.approve_and_issue(v_req, jsonb_build_array(
          jsonb_build_object('request_item_id', v_134, 'qty_approved', 11, 'qty_note', 'has a reason'),
          jsonb_build_object('request_item_id', v_010, 'qty_approved', 5)));
    raise exception 'FAIL over-issue accepted while switched off';
  exception when invalid_parameter_value then null; end;
  -- 'other' needs a note
  begin perform public.approve_and_issue(v_req, jsonb_build_array(
          jsonb_build_object('request_item_id', v_134, 'qty_approved', 8, 'qty_reason', 'other'),
          jsonb_build_object('request_item_id', v_010, 'qty_approved', 5)));
    raise exception 'FAIL reason other without note accepted';
  exception when invalid_parameter_value then null; end;
  -- nothing to issue
  begin perform public.approve_and_issue(v_req, jsonb_build_array(
          jsonb_build_object('request_item_id', v_134, 'qty_approved', 0),
          jsonb_build_object('request_item_id', v_010, 'qty_approved', 0)));
    raise exception 'FAIL all-zero approval accepted';
  exception when invalid_parameter_value then null; end;

  -- the real approval: cut JMS134 from 10 to 8
  select count(*) into n from public.approve_and_issue(v_req, jsonb_build_array(
          jsonb_build_object('request_item_id', v_134, 'qty_approved', 8, 'qty_reason', 'only_available'),
          jsonb_build_object('request_item_id', v_010, 'qty_approved', 5)));
  if n <> 2 then raise exception 'FAIL approve returned % rows', n; end if;
  select on_hand into s134 from public.items where item_code = 'JMS134';
  select on_hand into s010 from public.items where item_code = 'JMS010';
  if s134 <> 192 or s010 <> 75 then raise exception 'FAIL stock after issue: % %', s134, s010; end if;
  if (select status from public.supply_requests where id = v_req) <> 'issued'
     or (select reviewed_by from public.supply_requests where id = v_req) <> '1b887311-7bf8-4d95-b493-06f08715bf68' then
    raise exception 'FAIL request not marked issued by the admin';
  end if;
  if (select qty_requested from public.request_items where id = v_134) <> 10 then
    raise exception 'FAIL qty_requested was overwritten';
  end if;
  raise notice 'PASS approve_and_issue: one step, cut recorded, qty_requested kept (192, 75)';

  -- double approval
  begin perform public.approve_and_issue(v_req, jsonb_build_array(
          jsonb_build_object('request_item_id', v_134, 'qty_approved', 8),
          jsonb_build_object('request_item_id', v_010, 'qty_approved', 5)));
    raise exception 'FAIL second approval accepted';
  exception when object_not_in_prerequisite_state then null; end;
  if (select on_hand from public.items where item_code = 'JMS134') <> 192 then raise exception 'FAIL double deduction'; end if;
  begin perform public.reject_request(v_req, 'x'); raise exception 'FAIL rejected an issued request';
  exception when object_not_in_prerequisite_state then null; end;
  raise notice 'PASS double approval refused, stock unchanged';
  perform set_config('role', 'postgres', true);
end $$;

-- insufficient stock leaves everything as it was; over-issue with the switch on
do $$
declare v_req uuid; v_line uuid;
begin
  perform pg_temp.as_anon();
  select request_id into v_req from public.submit_request('Maria', 'faculty',
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS010'), 'qty', 70)), p_contact_no => '+63 917 000 0002', p_department => 'Utility worker');
  perform pg_temp.as_admin();
  select id into v_line from public.request_items where request_id = v_req;
  perform public.adjust_stock(pg_temp.item('JMS010'), -10, 'Damaged in storage');   -- 75 -> 65, below 70
  begin perform public.approve_and_issue(v_req, jsonb_build_array(jsonb_build_object('request_item_id', v_line, 'qty_approved', 70)));
    raise exception 'FAIL issued more than on hand';
  exception when check_violation then null; end;
  if (select status from public.supply_requests where id = v_req) <> 'pending'
     or (select qty_approved from public.request_items where id = v_line) is not null
     or (select on_hand from public.items where item_code = 'JMS010') <> 65 then
    raise exception 'FAIL failed approval left changes behind';
  end if;
  raise notice 'PASS not enough stock: refused, nothing changed';

  perform set_config('role', 'postgres', true);
  update public.settings set value = 'true' where key = 'allow_over_issue';
  perform pg_temp.as_admin();
  perform public.adjust_stock(pg_temp.item('JMS010'), 15, 'Found in second storeroom');  -- 80
  begin perform public.approve_and_issue(v_req, jsonb_build_array(jsonb_build_object('request_item_id', v_line, 'qty_approved', 72)));
    raise exception 'FAIL over-issue without a reason accepted';
  exception when invalid_parameter_value then null; end;
  perform public.approve_and_issue(v_req, jsonb_build_array(jsonb_build_object('request_item_id', v_line, 'qty_approved', 72, 'qty_note', 'Two extra for the second floor')));
  if (select on_hand from public.items where item_code = 'JMS010') <> 8 then raise exception 'FAIL over-issue stock'; end if;
  perform set_config('role', 'postgres', true);
  update public.settings set value = 'false' where key = 'allow_over_issue';
  raise notice 'PASS over-issue only with the switch on and a reason';
end $$;

-- =====================================================================
-- E. reject / cancel
-- =====================================================================
do $$
declare v_a uuid; v_b uuid;
begin
  perform pg_temp.as_anon();
  select request_id into v_a from public.submit_request('Ana', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)), p_contact_no => '+63 917 000 0003', p_department => 'Utility worker');
  select request_id into v_b from public.submit_request('Ben', 'faculty', jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 1)), p_contact_no => '+63 917 000 0004', p_department => 'Utility worker');
  perform pg_temp.as_admin();
  begin perform public.reject_request(v_a, '  '); raise exception 'FAIL reject without reason';
  exception when invalid_parameter_value then null; end;
  perform public.reject_request(v_a, 'Not a GSO item');
  perform public.cancel_request(v_b);
  begin perform public.approve_and_issue(v_a, jsonb_build_array(jsonb_build_object(
          'request_item_id', (select id from public.request_items where request_id = v_a), 'qty_approved', 1)));
    raise exception 'FAIL approved a rejected request';
  exception when object_not_in_prerequisite_state then null; end;
  begin perform public.cancel_request(v_a); raise exception 'FAIL cancelled a rejected request';
  exception when object_not_in_prerequisite_state then null; end;
  perform set_config('role', 'postgres', true);
  if (select status || '/' || reject_reason from public.supply_requests where id = v_a) <> 'rejected/Not a GSO item'
     or (select status from public.supply_requests where id = v_b) <> 'cancelled' then
    raise exception 'FAIL reject/cancel state';
  end if;
  raise notice 'PASS reject needs a reason; cancel; no approval after either';
end $$;

-- =====================================================================
-- F. Borrowables: loans, partial returns, lost items
-- =====================================================================
do $$
declare v_req uuid; v_line uuid; v_out int; v_on int; n int;
begin
  perform pg_temp.as_admin();
  perform public.record_delivery(pg_temp.item('GYM-S-012'), 10, now() - interval '2 days', 'PO 123');
  perform pg_temp.as_anon();
  select request_id into v_req from public.submit_request('Pedro', 'student',
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('GYM-S-012'), 'qty', 3)), p_student_no => '2026-12345', p_college => 'CET');
  perform pg_temp.as_admin();
  select id into v_line from public.request_items where request_id = v_req;
  perform public.approve_and_issue(v_req, jsonb_build_array(jsonb_build_object(
    'request_item_id', v_line, 'qty_approved', 3, 'due_back', ((now() at time zone 'Asia/Manila')::date - 1)::text)));
  select qty_out into v_out from public.open_loans where request_item_id = v_line;
  if v_out <> 3 or not (select is_overdue from public.open_loans where request_item_id = v_line) then
    raise exception 'FAIL open loan after issue';
  end if;
  if (select on_hand from public.items where item_code = 'GYM-S-012') <> 7 then raise exception 'FAIL borrowable stock after issue'; end if;

  select qty_out, on_hand_after into v_out, v_on from public.record_return(v_line, 1);
  if v_out <> 2 or v_on <> 8 then raise exception 'FAIL partial return: out %, on hand %', v_out, v_on; end if;
  begin perform public.record_return(v_line, 1, 1); raise exception 'FAIL lost without note accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.record_return(v_line, 3); raise exception 'FAIL returned more than out';
  exception when invalid_parameter_value then null; end;
  select qty_out, on_hand_after into v_out, v_on from public.record_return(v_line, 1, 1, 'One ball punctured');
  if v_out <> 0 or v_on <> 9 then raise exception 'FAIL final return: out %, on hand %', v_out, v_on; end if;
  select count(*) into n from public.open_loans where request_item_id = v_line;
  if n <> 0 then raise exception 'FAIL loan still open'; end if;
  begin perform public.record_return(v_line, 1); raise exception 'FAIL return after loan closed';
  exception when invalid_parameter_value then null; end;
  -- consumables can't be "returned"
  begin perform public.record_return((select id from public.request_items where item_id = pg_temp.item('JMS134') and qty_approved > 0 limit 1), 1);
    raise exception 'FAIL return on a consumable';
  exception when object_not_in_prerequisite_state then null; end;
  perform set_config('role', 'postgres', true);
  if (select count(*) from public.loan_returns where request_item_id = v_line) <> 2 then raise exception 'FAIL loan_returns rows'; end if;
  raise notice 'PASS loans: issue opens, partial return, lost with note, closes (on hand 10 -> 7 -> 8 -> 9)';
end $$;

-- =====================================================================
-- G. Deliveries, adjustments, counts, archive, rename
-- =====================================================================
do $$
declare v_on int; n int; v_003 uuid := pg_temp.item('JMS003');
begin
  perform pg_temp.as_admin();
  begin perform public.adjust_stock(pg_temp.item('JMS003'), -1, 'x'); raise exception 'FAIL adjusted below 0';
  exception when check_violation then null; end;
  begin perform public.adjust_stock(pg_temp.item('JMS003'), 1, ''); raise exception 'FAIL adjustment without reason';
  exception when invalid_parameter_value then null; end;
  begin perform public.record_delivery(pg_temp.item('JMS003'), 0); raise exception 'FAIL delivery of 0';
  exception when invalid_parameter_value then null; end;
  begin perform public.record_delivery(pg_temp.item('JMS003'), 5, now() + interval '3 days'); raise exception 'FAIL future delivery';
  exception when invalid_parameter_value then null; end;
  v_on := public.record_delivery(pg_temp.item('JMS003'), 12);
  v_on := public.set_stock_count(pg_temp.item('JMS003'), 10, 'Monthly count');
  if v_on <> 10 or (select on_hand from public.items where item_code = 'JMS003') <> 10 then raise exception 'FAIL count'; end if;
  select count(*) into n from public.stock_movements where item_id = pg_temp.item('JMS003') and kind = 'ADJUSTMENT' and qty_change = -2;
  if n <> 1 then raise exception 'FAIL count adjustment row'; end if;

  -- archive: hidden from the request page, can't be requested or delivered
  perform public.archive_item(pg_temp.item('JMS003'));
  perform set_config('role', 'postgres', true);
  perform pg_temp.as_anon();
  select count(*) into n from public.items where item_code = 'JMS003';
  if n <> 0 then raise exception 'FAIL anon sees archived item'; end if;
  begin perform public.submit_request('A', 'faculty', jsonb_build_array(jsonb_build_object('item_id', (select id from public.items where item_code = 'JMS010'), 'qty', 1),
                                                                         jsonb_build_object('item_id', v_003, 'qty', 1)), p_contact_no => '9', p_department => 'Utility worker');
    raise exception 'FAIL archived item was requested';
  exception when invalid_parameter_value then null; end;
  perform set_config('role', 'postgres', true);
  perform pg_temp.as_admin();
  begin perform public.record_delivery(pg_temp.item('JMS003'), 1); raise exception 'FAIL delivery to archived item';
  exception when object_not_in_prerequisite_state then null; end;
  perform public.restore_item(pg_temp.item('JMS003'));

  perform set_config('role', 'postgres', true);
  -- rename is a plain edit now: history follows the uuid
  update public.items set item_code = 'JMS003-R', unit_cost = 25 where item_code = 'JMS003';
  if (select count(*) from public.stock_movements where item_id = pg_temp.item('JMS003-R')) < 4 then
    raise exception 'FAIL history lost on rename';
  end if;
  update public.items set item_code = 'JMS003' where item_code = 'JMS003-R';
  raise notice 'PASS deliveries, adjustments, counts, archive/restore, rename';
end $$;

-- =====================================================================
-- G2. Record past request (outage backfill)
-- =====================================================================
do $$
declare
  v_cut   timestamptz := (select (value #>> '{}')::timestamptz from public.settings where key = 'cutover_at');
  v_id uuid; v_ref text; v_ded boolean; v_on int; v_line uuid; n int;
  v_items jsonb := jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 5));
begin
  if v_cut is null then raise exception 'FAIL cutover did not store cutover_at'; end if;
  -- pretend the count happened a day ago, so "after the count" can be in the past
  v_cut := now() - interval '1 day';
  update public.settings set value = to_jsonb(v_cut) where key = 'cutover_at';

  perform pg_temp.as_user();
  begin perform public.record_past_request(v_cut, 'Power outage', 'A', 'faculty', v_items, p_contact_no => '1');
    raise exception 'FAIL non-admin recorded a past request';
  exception when insufficient_privilege then null; end;

  perform pg_temp.as_admin();
  select on_hand into v_on from public.items where item_code = 'JMS134';

  -- dated before the cutover count: history only
  select request_id, ref_no, stock_deducted into v_id, v_ref, v_ded
  from public.record_past_request(v_cut - interval '3 days', 'Power outage', 'Old Outage', 'faculty', v_items, p_contact_no => '+63 917 111 0001');
  if v_ded or (select on_hand from public.items where item_code = 'JMS134') <> v_on then
    raise exception 'FAIL pre-cutover backfill moved stock';
  end if;
  if exists (select 1 from public.stock_movements s join public.request_items ri on ri.id = s.request_item_id where ri.request_id = v_id) then
    raise exception 'FAIL pre-cutover backfill wrote ledger rows';
  end if;
  if (select status || is_backfill::text || backfill_reason from public.supply_requests where id = v_id) <> 'issuedtruePower outage'
     or (select entered_by from public.supply_requests where id = v_id) <> '1b887311-7bf8-4d95-b493-06f08715bf68'
     or (select requested_at from public.supply_requests where id = v_id) <> v_cut - interval '3 days'
     or (select qty_approved from public.request_items where request_id = v_id) <> 5 then
    raise exception 'FAIL pre-cutover backfill record';
  end if;
  raise notice 'PASS past request dated before the count: recorded as issued, no stock change';

  -- dated after the count: deducts now, dated on the original day
  select request_id, stock_deducted into v_id, v_ded
  from public.record_past_request(v_cut + interval '1 second', 'Power outage', 'New Outage', 'faculty', v_items, p_contact_no => '+63 917 111 0002');
  if not v_ded or (select on_hand from public.items where item_code = 'JMS134') <> v_on - 5 then
    raise exception 'FAIL post-cutover backfill did not deduct';
  end if;
  if (select s.occurred_at from public.stock_movements s join public.request_items ri on ri.id = s.request_item_id
      where ri.request_id = v_id and s.kind = 'ISSUE') <> v_cut + interval '1 second' then
    raise exception 'FAIL ISSUE row not dated on the original day';
  end if;
  raise notice 'PASS past request dated after the count: deducts stock, ISSUE dated on the original day';

  -- borrowables: before the count -> closed loan; after -> open loan
  select request_id into v_id from public.record_past_request(v_cut - interval '1 day', 'Power outage', 'Loan Before', 'student',
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('GYM-S-014'), 'qty', 2)), p_student_no => '2026-55555');
  select count(*) into n from public.open_loans where request_id = v_id;
  if n <> 0 then raise exception 'FAIL pre-cutover past loan is open'; end if;
  perform public.record_delivery(pg_temp.item('GYM-S-014'), 4);
  select request_id into v_id from public.record_past_request(v_cut + interval '1 second', 'Power outage', 'Loan After', 'student',
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('GYM-S-014'), 'qty', 2)), p_student_no => '2026-55556');
  select request_item_id into v_line from public.open_loans where request_id = v_id;
  if v_line is null then raise exception 'FAIL post-cutover past loan not open'; end if;
  perform public.record_return(v_line, 2);
  if (select on_hand from public.items where item_code = 'GYM-S-014') <> 4 then raise exception 'FAIL past loan return'; end if;
  raise notice 'PASS past borrowables: closed before the count, open loan after it';

  -- refusals
  select on_hand into v_on from public.items where item_code = 'JMS134';
  begin perform public.record_past_request(v_cut + interval '1 second', 'Power outage', 'Too Many', 'faculty',
          jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', v_on + 1)), p_contact_no => '3');
    raise exception 'FAIL past request beyond stock accepted';
  exception when check_violation then null; end;
  if exists (select 1 from public.supply_requests where requester_name = 'Too Many') then raise exception 'FAIL refused request was saved'; end if;
  begin perform public.record_past_request(v_cut, ' ', 'A', 'faculty', v_items, p_contact_no => '3');
    raise exception 'FAIL no reason accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.record_past_request(now() + interval '1 hour', 'x', 'A', 'faculty', v_items, p_contact_no => '3');
    raise exception 'FAIL future date accepted';
  exception when invalid_parameter_value then null; end;
  perform set_config('role', 'postgres', true);
  delete from public.settings where key = 'cutover_at';
  perform pg_temp.as_admin();
  begin perform public.record_past_request(v_cut, 'x', 'A', 'faculty', v_items, p_contact_no => '3');
    raise exception 'FAIL accepted before cutover';
  exception when object_not_in_prerequisite_state then null; end;
  perform set_config('role', 'postgres', true);
  insert into public.settings (key, value) values ('cutover_at', to_jsonb(v_cut));
  raise notice 'PASS past request refusals (stock, reason, future date, before cutover)';
end $$;

-- =====================================================================
-- H. Invariants
-- =====================================================================
do $$ begin
  if exists (select 1 from public.items i
             where i.on_hand <> coalesce((select sum(qty_change) from public.stock_movements s where s.item_id = i.id), 0)) then
    raise exception 'FAIL on_hand differs from the ledger total';
  end if;
  if exists (select 1 from public.items where on_hand < 0) then raise exception 'FAIL negative stock'; end if;
  if exists (select 1 from public.items where item_code in ('GYMS--016', 'GYMS--019', 'GYMS--023') and facility_id is not null) then
    raise exception 'FAIL GYMS-- items were given a facility';
  end if;
  -- old tables untouched by Phase 1
  if (select count(*) from public.inventory) <> 94 or (select remaining_stock from public.inventory where item_no = 'JMS010') <> 80 then
    raise exception 'FAIL old tables changed';
  end if;
  raise notice 'PASS on_hand = ledger total for every item; old tables untouched';
end $$;

rollback;
\echo ALL PHASE 1 CHECKS PASSED
