#!/bin/bash
# fresh e2e database: live data + all migrations + cutover + seed
pkill -f "node server.js" ; sleep 1
# needs the Phase 0/1 test setup: a fresh database with baseline + live data + all migrations, then both cutover scripts (see PHASE_1_STOCK_LEDGER.md)
"${FRESH:-/tmp/fresh.sh}" fle2e >/dev/null && "${CUT:-/tmp/cut.sh}" fle2e >/dev/null 2>&1
psql -h /tmp -p 54329 -U postgres -d fle2e -q -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
insert into auth.users(id) values ('00000000-0000-0000-0000-0000000000b0') on conflict do nothing;
update settings set value = to_jsonb(now() - interval '2 days') where key='cutover_at';
begin;
select set_config('role','authenticated',true), set_config('request.jwt.claims','{"sub":"1b887311-7bf8-4d95-b493-06f08715bf68","role":"authenticated"}',true);
select public.record_delivery((select id from public.items where item_code=c), 20, now(), 'e2e seed')
from unnest(array['GYM-S-002','GYM-S-003','GYM-S-005']) c;
select public.submit_request('Paging Person ' || lpad(g::text,2,'0'), 'faculty',
  jsonb_build_array(jsonb_build_object('item_id',(select id from public.items where item_code='JMS134'),'qty',1)),
  p_contact_no => '+63 917 000 ' || lpad(g::text,4,'0'), p_department => 'Utility worker')
from generate_series(1,25) g;
commit;
SQL
cd $(dirname $0); (DB=fle2e PORT=54400 nohup node server.js > emu.log 2>&1 &); sleep 1; echo reset done
