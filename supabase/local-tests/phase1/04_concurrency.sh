#!/usr/bin/env bash
# Concurrency checks for approve_and_issue. Two admin sessions run at the
# same time; the first holds its transaction open for 2 seconds.
#   1. Same request approved twice at once  -> exactly one succeeds.
#   2. Two requests for the same item, stock for only one -> exactly one succeeds.
# Usage: PSQL="psql -h /tmp -p 54329 -U postgres -d fl1" ./04_concurrency.sh
# Run on a scratch database after the cutover dry run: it COMMITS test data.
set -euo pipefail
PSQL=${PSQL:-psql}
ADMIN="set role authenticated; select set_config('request.jwt.claims', '{\"sub\":\"1b887311-7bf8-4d95-b493-06f08715bf68\",\"role\":\"authenticated\"}', false);"
ANON="set role anon; select set_config('request.jwt.claims', '{\"role\":\"anon\"}', false);"
q() { $PSQL -X -q -At -v ON_ERROR_STOP=1 -c "$1"; }

item=$(q "select id from public.items where item_code = 'JMS134'")
# Stock it to exactly 10
q "$ADMIN select public.set_stock_count('$item', 10, 'concurrency test')" >/dev/null

mkreq() {  # $1 = qty -> prints request_id|request_item_id
  local rid
  rid=$(q "$ANON select request_id from public.submit_request('Concurrency', 'faculty', jsonb_build_array(jsonb_build_object('item_id', '$item', 'qty', $1)), p_contact_no => 'c-$RANDOM-$RANDOM', p_department => 'Utility worker')" | tail -1)
  echo "$rid|$(q "select id from public.request_items where request_id = '$rid'")"
}
approve_sql() {  # $1 request id, $2 line id, $3 qty, $4 sleep seconds
  echo "$ADMIN begin; select count(*) from public.approve_and_issue('$1', jsonb_build_array(jsonb_build_object('request_item_id', '$2', 'qty_approved', $3))); select pg_sleep($4); commit;"
}
run_pair() {  # runs two approvals concurrently, prints "ok"/"error" for each
  ( q "$1" >/dev/null 2>/tmp/cc_a.err && echo ok > /tmp/cc_a || echo error > /tmp/cc_a ) &
  sleep 0.5
  ( q "$2" >/dev/null 2>/tmp/cc_b.err && echo ok > /tmp/cc_b || echo error > /tmp/cc_b ) &
  wait
  echo "$(cat /tmp/cc_a) $(cat /tmp/cc_b)"
}

# 1. double approval of the same request
IFS='|' read -r r1 l1 <<<"$(mkreq 4)"
res=$(run_pair "$(approve_sql "$r1" "$l1" 4 2)" "$(approve_sql "$r1" "$l1" 4 0)")
stock=$(q "select on_hand from public.items where id = '$item'")
moves=$(q "select count(*) from public.stock_movements where request_item_id = '$l1'")
echo "same request twice: $res, on_hand $stock, ISSUE rows $moves ($(grep -o 'already issued' /tmp/cc_b.err || true))"
[[ "$res" == "ok error" && "$stock" == "6" && "$moves" == "1" ]] || { echo "FAIL double approval"; exit 1; }

# 2. two requests competing for the last 6
IFS='|' read -r r2 l2 <<<"$(mkreq 5)"
IFS='|' read -r r3 l3 <<<"$(mkreq 5)"
res=$(run_pair "$(approve_sql "$r2" "$l2" 5 2)" "$(approve_sql "$r3" "$l3" 5 0)")
stock=$(q "select on_hand from public.items where id = '$item'")
st3=$(q "select status from public.supply_requests where id = '$r3'")
echo "competing requests: $res, on_hand $stock, second request $st3 ($(grep -o 'Not enough stock[^.]*' /tmp/cc_b.err || true))"
[[ "$res" == "ok error" && "$stock" == "1" && "$st3" == "pending" ]] || { echo "FAIL competing approvals"; exit 1; }

echo "PASS concurrency: no double issue, no overdraw"
