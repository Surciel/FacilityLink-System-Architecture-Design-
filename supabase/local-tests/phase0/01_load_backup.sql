-- Loads the read-only data export (JSON) into the baseline tables and adds
-- the live cron job. Run with:  psql -v backup_file=/path/to/live_data.json
-- The export itself is NOT in git (it holds requester details); it lives in
-- the project files under phase-0/backup/.

\set content `cat :backup_file`
select set_config('fl.backup', :'content', false);

insert into public.units
  select * from json_populate_recordset(null::public.units, current_setting('fl.backup')::json -> 'units');
insert into public.inventory
  select * from json_populate_recordset(null::public.inventory, current_setting('fl.backup')::json -> 'inventory');
insert into public.deliveries
  select * from json_populate_recordset(null::public.deliveries, current_setting('fl.backup')::json -> 'deliveries');
insert into public.requests
  select * from json_populate_recordset(null::public.requests, current_setting('fl.backup')::json -> 'requests');
insert into public.inventory_history
  select * from json_populate_recordset(null::public.inventory_history, current_setting('fl.backup')::json -> 'inventory_history');

-- profiles: access_key was deliberately not exported
insert into auth.users (id, email)
  select (p ->> 'user_id')::uuid, 'admin@example.test'
  from json_array_elements(current_setting('fl.backup')::json -> 'profiles_without_access_key') p;
insert into public.profiles (pkid, access_role, access_key, user_id)
  select (p ->> 'pkid')::uuid, p ->> 'access_role', 'not-exported', (p ->> 'user_id')::uuid
  from json_array_elements(current_setting('fl.backup')::json -> 'profiles_without_access_key') p;

insert into cron.job (jobname, schedule, command)
  values ('monthly-inventory-snapshot', '0 0 1 * *', 'SELECT capture_monthly_snapshot()');

-- Same checksums as the query run against the live project on 2026-11-30.
select
 (select md5(string_agg(concat_ws('|',pkid,name,created_at),';' order by pkid)) from public.units) = 'c374719610400683c17400639305f2bf' as units_ok,
 (select md5(string_agg(concat_ws('|',item_no,description,remaining_stock,critical_stock,pkid,unit_cost,unit_id,item_type,stock_threshold),';' order by item_no)) from public.inventory) = '0227c046a225d13520f5379499cd0672' as inventory_ok,
 (select md5(string_agg(concat_ws('|',pkid,item_no,quantity_delivered,extract(epoch from delivery_date)),';' order by pkid)) from public.deliveries) = '3781019f0086fa3871526e4621fa3ab6' as deliveries_ok,
 (select md5(string_agg(concat_ws('|',pkid,item_no,quantity_requested,requested_by,department,extract(epoch from created_at),request_group_id,requester_info,requester_type,status),';' order by pkid)) from public.requests) = 'c722c258134e2359490a4d4bd8e64f8b' as requests_ok,
 (select md5(string_agg(concat_ws('|',pkid,access_role,user_id),';' order by pkid)) from public.profiles) = '4494440d62365fb1f596869f47e87269' as profiles_ok;
