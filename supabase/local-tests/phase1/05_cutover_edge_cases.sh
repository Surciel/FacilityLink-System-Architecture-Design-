#!/usr/bin/env bash
# Cutover script edge cases on a scratch database that has the baseline
# schema + live data + Phase 0/1 migrations but has NOT been cut over.
# Adds synthetic legacy rows, then checks the script's refusals and results.
# Usage: PSQL="psql -h /tmp -p 54329 -U postgres -d fl2" ./05_cutover_edge_cases.sh <repo root>
set -euo pipefail
PSQL=${PSQL:-psql}
ROOT=${1:-.}
q() { $PSQL -X -q -At -v ON_ERROR_STOP=1 "$@"; }
expect_fail() {  # $1 = label, $2 = expected text, rest = psql args
  local label=$1 want=$2; shift 2
  if out=$(q "$@" 2>&1); then echo "FAIL $label: ran but should have refused"; exit 1; fi
  grep -q "$want" <<<"$out" || { echo "FAIL $label: unexpected error: $out"; exit 1; }
  echo "PASS $label"
}

# Synthetic legacy data (old tables) ------------------------------------
q -c "
insert into public.deliveries (item_no, quantity_delivered, delivery_date) values
  ('GYM-S-012', 10, '2026-08-01T01:00:00Z'),   -- borrowable
  ('JMS002',     6, '2026-08-02T01:00:00Z');
insert into public.requests (pkid, item_no, quantity_requested, requested_by, department, created_at,
                             request_group_id, requester_info, requester_type, status) values
  -- issued group with one rejected line
  ('00000000-0000-0000-0000-0000000000a1','JMS002',   4,'Ana','Utility worker','2026-08-03T02:00:00Z','00000000-0000-0000-0000-00000000aa01','+63 900 1','faculty','approved'),
  ('00000000-0000-0000-0000-0000000000a2','JMS010',   2,'Ana','Utility worker','2026-08-03T02:00:00Z','00000000-0000-0000-0000-00000000aa01','+63 900 1','faculty','rejected'),
  -- borrowable lent before cutover
  ('00000000-0000-0000-0000-0000000000b1','GYM-S-012',3,'Ben',null,'2026-08-04T02:00:00Z','00000000-0000-0000-0000-00000000bb01','2026-00001','student','approved'),
  -- still pending
  ('00000000-0000-0000-0000-0000000000c1','JMS134',   5,'Cy','CET','2026-11-29T02:00:00Z','00000000-0000-0000-0000-00000000cc01','+63 900 3','faculty','pending'),
  -- rejected, no group id
  ('00000000-0000-0000-0000-0000000000d1','JMS134',   1,'Di','CET','2026-09-01T02:00:00Z',null,'+63 900 4','faculty','rejected');
"

q -f "$ROOT/supabase/cutover/phase1_cutover_1_prepare_counts.sql" >/dev/null

expect_fail "refuses while counts are missing" "have no physical count" -f "$ROOT/supabase/cutover/phase1_cutover_2_migrate.sql"

# Counts: GYM-S-012 counted 9 (3 out on loan per history -> system thinks 7),
# JMS002 counted 0 (history says 6 - 4 = 2, so a -2 opening), rest = system stock.
q -c "update public.cutover_counts set counted = coalesce(system_stock, 0);
      update public.cutover_counts set counted = 9 where item_no = 'GYM-S-012';
      update public.cutover_counts set counted = 0 where item_no = 'JMS002';"

# A half-finished group (pending + approved) must stop the cutover
q -c "insert into public.requests (pkid, item_no, quantity_requested, requested_by, created_at, request_group_id, requester_info, requester_type, status)
      values ('00000000-0000-0000-0000-0000000000c2','JMS010',1,'Cy','2026-11-29T02:00:00Z','00000000-0000-0000-0000-00000000cc01','+63 900 3','faculty','approved');"
expect_fail "refuses a half-approved request group" "both pending and approved" -f "$ROOT/supabase/cutover/phase1_cutover_2_migrate.sql"
q -c "delete from public.requests where pkid = '00000000-0000-0000-0000-0000000000c2';"

q -f "$ROOT/supabase/cutover/phase1_cutover_2_migrate.sql" 2>&1 | grep -o 'Cutover OK.*'

check() {  # $1 label, $2 sql returning t
  [[ "$(q -c "$2")" == "t" ]] && echo "PASS $1" || { echo "FAIL $1"; exit 1; }
}
check "every item's on_hand equals its count" \
  "select bool_and(i.on_hand = c.counted) from public.items i join public.cutover_counts c on c.item_no = i.item_code"
check "6 requests -> 5 supply_requests (lines grouped)" \
  "select (select count(*) from public.supply_requests) = 5 and (select count(*) from public.request_items) = 6"
check "issued group: approved line 4, rejected line 0" \
  "select r.status = 'issued' and (select array_agg(qty_approved order by qty_approved) from public.request_items where request_id = r.id) = '{0,4}'
   from public.supply_requests r where r.legacy_group_id = '00000000-0000-0000-0000-00000000aa01'"
check "pending stays pending, nothing issued" \
  "select r.status = 'pending' and (select qty_approved from public.request_items where request_id = r.id) is null
   from public.supply_requests r where r.legacy_group_id = '00000000-0000-0000-0000-00000000cc01'"
check "rejected without a group id is its own request, with a reason" \
  "select status = 'rejected' and reject_reason is not null from public.supply_requests where legacy_group_id = '00000000-0000-0000-0000-0000000000d1'"
check "student number and contact number split by requester type" \
  "select (select student_no from public.supply_requests where requester_name = 'Ben') = '2026-00001'
      and (select contact_no from public.supply_requests where requester_name = 'Ana') = '+63 900 1'"
check "pre-cutover loan closed, not in open_loans" \
  "select (select loan_closed_at is not null from public.request_items where legacy_request_pkid = '00000000-0000-0000-0000-0000000000b1')
      and not exists (select 1 from public.open_loans)"
check "JMS002 history kept with a -2 opening" \
  "select array_agg(kind || ':' || qty_change order by id) = '{DELIVERY:6,ISSUE:-4,OPENING:-2}'
   from public.stock_movements where item_id = (select id from public.items where item_code = 'JMS002')"
check "GYMS-- items keep code and type, no facility" \
  "select bool_and(facility_id is null and item_type = 'consumable') and count(*) = 3 from public.items where item_code like 'GYMS--%'"
check "ref numbers use the original year and are unique" \
  "select bool_and(ref_no like 'FL-2026-%') and count(distinct ref_no) = count(*) from public.supply_requests"

check "cutover time stored for past requests" \
  "select exists (select 1 from public.settings where key = 'cutover_at')"

expect_fail "refuses to run twice" "already run" -f "$ROOT/supabase/cutover/phase1_cutover_2_migrate.sql"
echo "PASS cutover edge cases"
