-- Phase 2 checks (read functions, settings, save_item, request rules).
-- Run AFTER all migrations and a cutover dry run. Rolled back at the end.
\set ON_ERROR_STOP 1
\set QUIET 1
begin;

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000b0');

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
-- Request page
-- =====================================================================
do $$
declare n int; v jsonb; v_134 uuid := pg_temp.item('JMS134'); v_002 uuid := pg_temp.item('JMS002');
begin
  perform pg_temp.as_anon();
  v := public.get_request_form_options();
  if jsonb_array_length(v -> 'colleges') <> 7 or jsonb_array_length(v -> 'offices') <> 10
     or not (v -> 'full_access_departments') ? 'Utility worker' then
    raise exception 'FAIL form options %', v;
  end if;

  select count(*) into n from public.list_requestable_items('faculty', 'Utility worker');
  if n <> 55 then raise exception 'FAIL utility worker sees % items', n; end if;
  select count(*) into n from public.list_requestable_items('faculty', 'IT Department');
  if n <> 8 then raise exception 'FAIL office staff see % items (expected the 8 allowed)', n; end if;
  select count(*) into n from public.list_requestable_items('student', null);
  if n <> 36 then raise exception 'FAIL students see % items', n; end if;
  if exists (select 1 from public.list_requestable_items('student', null) where item_code like 'GYMS--%')
     or exists (select 1 from public.list_requestable_items('faculty', 'Utility worker') where item_code like 'GYMS--%') then
    raise exception 'FAIL GYMS-- items are requestable';
  end if;
  raise notice 'PASS request page lists the right items per requester (55 / 8 / 36)';

  perform public.submit_request('Office', 'faculty', jsonb_build_array(jsonb_build_object('item_id', v_134, 'qty', 1)),
                                p_contact_no => '+63 917 222 0001', p_department => 'IT Department');
  begin perform public.submit_request('Office', 'faculty', jsonb_build_array(jsonb_build_object('item_id', v_002, 'qty', 1)),
                                      p_contact_no => '+63 917 222 0001', p_department => 'IT Department');
    raise exception 'FAIL office staff requested a utility-only item';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('Office', 'faculty', jsonb_build_array(jsonb_build_object('item_id', v_134, 'qty', 1)),
                                      p_contact_no => '+63 917 222 0001');
    raise exception 'FAIL faculty without department accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.submit_request('Stu', 'student', jsonb_build_array(jsonb_build_object('item_id', v_134, 'qty', 1)),
                                      p_student_no => '2026-1');
    raise exception 'FAIL student requested a JMS item';
  exception when invalid_parameter_value then null; end;
  raise notice 'PASS submit_request enforces section and office-staff rules';

  begin perform public.admin_dashboard(); raise exception 'FAIL anon read dashboard';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_list_requests(); raise exception 'FAIL anon listed requests';
  exception when insufficient_privilege then null; end;
  begin perform public.save_item(null, 'X', 'x', null, null, 'consumable', null, null, null);
    raise exception 'FAIL anon saved an item';
  exception when insufficient_privilege then null; end;
  perform set_config('role', 'postgres', true);
end $$;

-- =====================================================================
-- Non-admin is refused everywhere
-- =====================================================================
do $$
begin
  perform pg_temp.as_user();
  begin perform public.admin_dashboard(); raise exception 'FAIL';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_list_items(); raise exception 'FAIL';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_get_settings(); raise exception 'FAIL';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_update_setting('allow_over_issue', 'true'); raise exception 'FAIL';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_add_unit('crate'); raise exception 'FAIL';
  exception when insufficient_privilege then null; end;
  begin perform public.save_item(null, 'X', 'x', null, null, 'consumable', null, null, null); raise exception 'FAIL';
  exception when insufficient_privilege then null; end;
  begin insert into public.items (item_code, description) values ('X9', 'x'); raise exception 'FAIL direct insert';
  exception when insufficient_privilege then null; end;
  perform set_config('role', 'postgres', true);
  raise notice 'PASS non-admin refused by every admin function; no direct item writes';
end $$;

-- =====================================================================
-- Admin reads
-- =====================================================================
do $$
declare v jsonb; n int; v_req uuid;
begin
  perform pg_temp.as_anon();
  select request_id into v_req from public.submit_request('Zed Searchable', 'faculty',
    jsonb_build_array(jsonb_build_object('item_id', pg_temp.item('JMS010'), 'qty', 2),
                      jsonb_build_object('item_id', pg_temp.item('JMS134'), 'qty', 3)),
    p_contact_no => '+63 917 222 0002', p_department => 'Utility worker');

  perform pg_temp.as_admin();
  v := public.admin_list_requests('pending');
  if (v ->> 'total')::int <> 2 then raise exception 'FAIL pending total %', v ->> 'total'; end if;
  if (v -> 'rows' -> 0 ->> 'requester_name') <> 'Zed Searchable' then raise exception 'FAIL newest first'; end if;
  if jsonb_array_length(v -> 'rows' -> 0 -> 'items') <> 2
     or (v -> 'rows' -> 0 -> 'items' -> 0 ->> 'item_code') <> 'JMS010'
     or (v -> 'rows' -> 0 -> 'items' -> 0 ->> 'on_hand')::int <> 80 then
    raise exception 'FAIL request lines %', v -> 'rows' -> 0 -> 'items';
  end if;
  v := public.admin_list_requests('pending', p_limit => 1, p_offset => 1);
  if jsonb_array_length(v -> 'rows') <> 1 or (v -> 'rows' -> 0 ->> 'requester_name') <> 'Office' then
    raise exception 'FAIL paging %', v;
  end if;
  v := public.admin_list_requests('pending', p_sort => 'oldest');
  if (v -> 'rows' -> 0 ->> 'requester_name') <> 'Office' then raise exception 'FAIL oldest first'; end if;
  if (public.admin_list_requests('all', 'searchable') ->> 'total')::int <> 1
     or (public.admin_list_requests('all', 'jms134') ->> 'total')::int <> 2
     or (public.admin_list_requests('issued') ->> 'total')::int <> 1 then
    raise exception 'FAIL search/status filters';
  end if;
  begin perform public.admin_list_requests('weird'); raise exception 'FAIL bad status accepted';
  exception when invalid_parameter_value then null; end;
  if (public.admin_get_request(v_req) ->> 'ref_no') is null then raise exception 'FAIL get request'; end if;
  raise notice 'PASS Inbox list: server paging, sort, search, status filter';

  v := public.admin_dashboard();
  if (v ->> 'total_items')::int <> 94 or (v ->> 'pending_count')::int <> 2
     or jsonb_array_length(v -> 'recent') <> 3 or jsonb_typeof(v -> 'low_stock') <> 'array' then
    raise exception 'FAIL dashboard %', v - 'recent' - 'low_stock';
  end if;
  raise notice 'PASS dashboard summary';

  v := public.admin_list_items();
  if jsonb_array_length(v) <> 94 then raise exception 'FAIL items %', jsonb_array_length(v); end if;
  perform public.archive_item(pg_temp.item('JMS002'));
  if jsonb_array_length(public.admin_list_items()) <> 93 or jsonb_array_length(public.admin_list_items(true)) <> 94 then
    raise exception 'FAIL archived filter';
  end if;
  if jsonb_array_length(public.admin_item_movements(pg_temp.item('JMS010'))) <> 1 then
    raise exception 'FAIL movements';
  end if;
  if jsonb_array_length(public.admin_list_units()) <> 15 or jsonb_array_length(public.admin_list_facilities()) <> 2 then
    raise exception 'FAIL units/facilities';
  end if;
  if jsonb_typeof(public.admin_list_open_loans()) <> 'array' then raise exception 'FAIL loans'; end if;
  raise notice 'PASS items, movements, units, sections, loans';
  perform set_config('role', 'postgres', true);
end $$;

-- =====================================================================
-- Admin writes: settings, units, items
-- =====================================================================
do $$
declare v_id uuid; v_unit uuid; v jsonb; v_req uuid; v_line uuid;
begin
  perform pg_temp.as_admin();
  perform public.admin_update_setting('allow_over_issue', 'true');
  perform public.admin_update_setting('max_requests_per_hour', '10');
  perform public.admin_update_setting('offices', '["Registrar","Clinic"]');
  v := public.admin_get_settings();
  if (v ->> 'allow_over_issue')::boolean is not true or (v ->> 'max_requests_per_hour')::int <> 10
     or (v -> 'offices') <> '["Registrar","Clinic"]'::jsonb then
    raise exception 'FAIL settings %', v;
  end if;
  begin perform public.admin_update_setting('max_requests_per_hour', '0'); raise exception 'FAIL 0 accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_update_setting('max_requests_per_hour', '2.5'); raise exception 'FAIL 2.5 accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_update_setting('offices', '["ok", ""]'); raise exception 'FAIL blank office accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_update_setting('allow_over_issue', '"yes"'); raise exception 'FAIL non-boolean accepted';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_update_setting('cutover_at', '"2020-01-01"'); raise exception 'FAIL cutover_at writable';
  exception when invalid_parameter_value then null; end;
  begin perform public.admin_update_setting('facility_by_requester_type', '{}'); raise exception 'FAIL mapping writable';
  exception when invalid_parameter_value then null; end;
  raise notice 'PASS settings: saved and validated; cutover time and section mapping are read-only';

  v_unit := public.admin_add_unit('crate');
  begin perform public.admin_add_unit('CRATE'); raise exception 'FAIL duplicate unit';
  exception when unique_violation then null; end;

  v_id := public.save_item(null, 'JMS900', 'Test mop', v_unit, (select id from public.facilities where code = 'JMS'),
                           'consumable', 12.50, 2, 5, true, 7);
  if (select on_hand from public.items where id = v_id) <> 7
     or (select kind from public.stock_movements where item_id = v_id) <> 'OPENING' then
    raise exception 'FAIL new item starting count';
  end if;
  begin perform public.save_item(null, 'jms900', 'Other', null, null, 'consumable', null, null, null);
    raise exception 'FAIL duplicate code (case-insensitive)';
  exception when unique_violation then null; end;
  begin perform public.save_item(null, 'JMS901', 'test MOP', null, null, 'consumable', null, null, null);
    raise exception 'FAIL duplicate description';
  exception when unique_violation then null; end;
  begin perform public.save_item(null, 'JMS902', 'Neg', null, null, 'consumable', -1, null, null);
    raise exception 'FAIL negative cost';
  exception when invalid_parameter_value then null; end;

  -- edit: rename, change cost and type; on_hand untouched
  perform public.save_item(v_id, 'JMS900A', 'Test mop, large', v_unit, (select id from public.facilities where code = 'JMS'),
                           'borrowable', 15, 2, 5, false);
  if (select item_code || '|' || item_type || '|' || unit_cost || '|' || on_hand from public.items where id = v_id)
     <> 'JMS900A|borrowable|15|7' then
    raise exception 'FAIL edit item';
  end if;
  -- GYMS-- items can be saved with their odd code and no section
  perform public.save_item(pg_temp.item('GYMS--016'), 'GYMS--016', 'Table Tennis Racket', (select unit_id from public.items where item_code = 'GYMS--016'),
                           null, 'consumable', null, 2, 5, false);
  if (select facility_id from public.items where item_code = 'GYMS--016') is not null then raise exception 'FAIL GYMS facility'; end if;

  -- type can't change while lent out
  perform set_config('role', 'postgres', true);
  update public.settings set value = '"2000-01-01T00:00:00Z"' where key = 'cutover_at';
  perform pg_temp.as_admin();
  select request_id into v_req from public.record_past_request(now() - interval '1 hour', 'Outage', 'Lender', 'faculty',
    jsonb_build_array(jsonb_build_object('item_id', v_id, 'qty', 1)), p_contact_no => '5');
  begin perform public.save_item(v_id, 'JMS900A', 'Test mop, large', v_unit, null, 'consumable', 15, 2, 5, false);
    raise exception 'FAIL type change with open loan';
  exception when object_not_in_prerequisite_state then null; end;
  if (public.admin_list_items() -> 0) ? 'qty_out_on_loan' is false then raise exception 'FAIL qty_out_on_loan missing'; end if;
  perform set_config('role', 'postgres', true);
  raise notice 'PASS units and items: create with starting count, duplicates refused, edit/rename, type lock while lent';
end $$;

do $$ begin
  if exists (select 1 from public.items i
             where i.on_hand <> coalesce((select sum(qty_change) from public.stock_movements s where s.item_id = i.id), 0)) then
    raise exception 'FAIL on_hand differs from the ledger total';
  end if;
  raise notice 'PASS on_hand = ledger total';
end $$;

rollback;
\echo ALL PHASE 2 CHECKS PASSED
