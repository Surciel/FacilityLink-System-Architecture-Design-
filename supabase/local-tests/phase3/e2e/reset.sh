#!/bin/bash
# Fresh Phase 3 e2e database: live data + all migrations + cutover + the Phase 3
# fixture (committed), then (re)start the API stand-in on :54400.
# Needs the Phase 0/1 test setup (see PHASE_1_STOCK_LEDGER.md): FRESH makes a
# database with baseline + live data + all migrations, CUT runs both cutover
# scripts with counts = system stock. Connection: PGHOST/PGPORT (default /tmp:54329).
set -e
cd "$(dirname "$0")"
DB=${DB:-fle2e3}
export PGHOST=${PGHOST:-/tmp} PGPORT=${PGPORT:-54329}
pkill -f "node server.js" 2>/dev/null || true
"${FRESH:-/tmp/fresh.sh}" "$DB" >/dev/null && "${CUT:-/tmp/cut.sh}" "$DB" >/dev/null 2>&1
psql -X -q -U postgres -d "$DB" -v ON_ERROR_STOP=1 -1 -f ../01_fixture.sql >/dev/null
cd ../../phase2/e2e
(DB=$DB PORT=54400 nohup node server.js > emu.log 2>&1 &)
sleep 1
echo "reset done ($DB)"
