#!/usr/bin/env bash
# close_month racing a ledger insert dated in the month being closed.
#   1. A delivery dated in M-1 is still in its transaction when close_month
#      starts  -> close waits for it, then includes it in the stored figures.
#   2. close_month is still in its transaction when a delivery dated in M-1
#      arrives -> the delivery waits, then is refused ("... is closed").
# Either way the delivery is never lost: it is in the stored figures, or it
# isn't in the ledger at all.
#
# Usage (from this folder): PSQL="psql -d <db>" ./04_close_concurrency.sh
# Needs a scratch database with all migrations and the cutover dry run.
# It COMMITS the fixture and the test data.
set -euo pipefail
cd "$(dirname "$0")"
PSQL=${PSQL:-psql}
ADMIN="set role authenticated; select set_config('request.jwt.claims', '{\"sub\":\"1b887311-7bf8-4d95-b493-06f08715bf68\",\"role\":\"authenticated\"}', false);"
q() { $PSQL -X -q -At -v ON_ERROR_STOP=1 -c "$1"; }
TMP=$(mktemp -d)

M="date_trunc('month', now() at time zone 'Asia/Manila')::date"
m()  { echo "($M + interval '$1 month')::date"; }                                       # first day of M+$1
at() { echo "(((($M + interval '$1 month')::date + $2) + time '10:00') at time zone 'Asia/Manila')"; }  # day $2+1, 10:00

$PSQL -X -q -v ON_ERROR_STOP=1 -1 -f 01_fixture.sql >/dev/null
item=$(q "select id from public.items where item_code = 'JMS002'")
q "$ADMIN select public.close_month($(m -4)); select public.close_month($(m -3)); select public.close_month($(m -2));" >/dev/null

run_pair() {  # $1 first (holds its transaction 2 s), $2 second (starts 0.5 s later)
  ( q "$1" >/dev/null 2>"$TMP/a.err" && echo ok > "$TMP/a" || echo error > "$TMP/a" ) &
  sleep 0.5
  ( q "$2" >/dev/null 2>"$TMP/b.err" && echo ok > "$TMP/b" || echo error > "$TMP/b" ) &
  wait
}
stored() { q "select coalesce((select deliveries from public.period_item_totals where period = $(m -1) and item_id = '$item'), -1)"; }
ledger() { q "select coalesce(sum(qty_change), 0) from public.stock_movements where item_id = '$item' and kind = 'DELIVERY' and reason like 'race%'"; }

# 1. delivery first, close second
run_pair "$ADMIN begin; select public.record_delivery('$item', 5, $(at -1 9), 'race 1'); select pg_sleep(2); commit;" \
         "$ADMIN select public.close_month($(m -1));"
[[ $(cat "$TMP/a") == ok && $(cat "$TMP/b") == ok ]] || { echo "FAIL race 1: delivery $(cat "$TMP/a"), close $(cat "$TMP/b") $(cat "$TMP/a.err" "$TMP/b.err")"; exit 1; }
[[ $(stored) == 5 && $(ledger) == 5 ]] || { echo "FAIL race 1: stored $(stored), ledger $(ledger)"; exit 1; }
echo "PASS close waits for a delivery in progress and includes it"

# 2. close first, delivery second
q "$ADMIN select public.reopen_month($(m -1), 'race 2');" >/dev/null
run_pair "$ADMIN begin; select public.close_month($(m -1)); select pg_sleep(2); commit;" \
         "$ADMIN select public.record_delivery('$item', 7, $(at -1 10), 'race 2');"
[[ $(cat "$TMP/a") == ok && $(cat "$TMP/b") == error ]] || { echo "FAIL race 2: close $(cat "$TMP/a"), delivery $(cat "$TMP/b")"; exit 1; }
grep -q "is closed" "$TMP/b.err" || { echo "FAIL race 2: unexpected error: $(cat "$TMP/b.err")"; exit 1; }
[[ $(stored) == 5 && $(ledger) == 5 ]] || { echo "FAIL race 2: stored $(stored), ledger $(ledger)"; exit 1; }
echo "PASS a delivery that arrives during the close waits and is refused"

rm -rf "$TMP"
echo "ALL PHASE 3 CONCURRENCY CHECKS PASSED"
