# Phase 0: security fixes

*Prepared 2026-11-30. **Not applied to the live database yet.** Supabase project "FacilityLink Revamped" (`ajpbjgyjxwjvcgczxczz`).*

This closes the holes found in [SCHEMA_BASELINE_2026-11-30.md](SCHEMA_BASELINE_2026-11-30.md) (S1-S4, B1, B2) with four migrations and one small Inbox change. Nothing in the live database has been changed. A read-only data export was taken first.

## What changes

| # | File (`supabase/migrations/`) | Fixes | Effect |
|---|---|---|---|
| 1 | `20261130120000_phase0_is_admin.sql` | (helper) | Adds `public.is_admin()`: true when the signed-in user has an `admin` row in `profiles`. |
| 2 | `20261130120100_phase0_rls_policies.sql` | S2, S3, S4 | Every "admin" policy now requires `is_admin()` instead of "any signed-in user". `profiles` is readable only by its own user (the login check still works). Public request inserts must be `status = 'pending'` with `quantity_requested > 0`. Removes anon write privileges and `TRUNCATE` (which RLS doesn't cover). |
| 3 | `20261130120200_phase0_fix_adjust_request_quantity.sql` | S1, B1 | `adjust_request_quantity` is admin-only (EXECUTE revoked from PUBLIC and anon, plus an `is_admin()` check inside). Every error path now stops, so "insufficient stock" no longer deducts. Same signature and result shape. |
| 4 | `20261130120300_phase0_snapshot_job.sql` | B2 | Unschedules the `monthly-inventory-snapshot` cron job (it writes empty rows) and stops the public key from calling `capture_monthly_snapshot()`. The function is kept until Phase 3. |

**What stays the same:** the request page can still read inventory and units and submit requests. The admin can still do everything in the admin pages. `profiles` still can't be changed through the API, as before.

**Inbox change** ([InboxPage.tsx](../src/app/pages/InboxPage.tsx)): editing a quantity no longer falls back to client-side stock updates when the server function says no. That fallback was what applied a change twice (B1). **Undo** now goes through the same server function, so undoing an edit on an approved request also moves its stock back (part of F23). The old and new frontend both work with the old and new database, so the deploy order doesn't matter.

## How it was tested

On a local PostgreSQL 16 with a small Supabase stand-in (roles `anon`/`authenticated`/`service_role`, `auth.uid()`, default grants, a pg_cron stub). The live project runs PostgreSQL 17.6; nothing used here differs between the two.

1. Built the baseline schema from `supabase/baseline/2026-11-30_live_schema.sql` and loaded the live data export. Checksums of every table match the live database.
2. `local-tests/phase0/02_baseline_holes.sql` **reproduced the holes** on the baseline: anon raised JMS010 stock 80 → 1080 through the RPC; anon read `profiles`; "insufficient stock" returned two rows and drove stock to -4; a non-admin account updated inventory.
3. Applied the four migrations, then `local-tests/phase0/03_phase0_checks.sql` ran **19 checks, all passing**: as anon (request page reads and submit work; approved, zero and negative requests rejected; no update/delete/truncate; no RPC), as a signed-in non-admin (sees no requests, deliveries or profiles; can't write; can't call the RPC), and as the admin (login profile check, approve, reject, RPC edits including insufficient stock, add/edit/delete items, deliveries, units, snapshot upsert).
4. Ran it all again with the tables owned by a **non-superuser** role, like Supabase's `postgres`: same result.
5. `supabase/rollback/phase0_rollback.sql` put the policies, grants, functions and cron job back **identical** to the baseline (catalog diff empty), and the holes came back.
6. `vite build` succeeds with the Inbox change.

Not tested: the app clicked through in a browser against a real Supabase API. Do the checks under "After applying" for that.

To run the tests yourself (needs a local Postgres):
```bash
createdb fl_test
psql -d fl_test -f supabase/local-tests/phase0/00_supabase_stub.sql
psql -d fl_test -f supabase/baseline/2026-11-30_live_schema.sql
psql -d fl_test -v backup_file=/path/to/live_data_2026-11-30.json -f supabase/local-tests/phase0/01_load_backup.sql
psql -d fl_test -f supabase/local-tests/phase0/02_baseline_holes.sql
for f in supabase/migrations/*.sql; do psql -d fl_test -1 -v ON_ERROR_STOP=1 -f "$f"; done
psql -d fl_test -f supabase/local-tests/phase0/03_phase0_checks.sql   # ends with ALL PHASE 0 CHECKS PASSED
```
The data export holds requester details, so it is **not in git**. It's in the project files under `phase-0/backup/`.

## How to apply

Pick one:
- **Supabase CLI** (records migration history): run `supabase init` once if there is no `supabase/config.toml`, then `supabase link --project-ref ajpbjgyjxwjvcgczxczz`, then `supabase db push`. The remote history is empty, so it applies exactly these four files.
- **SQL editor:** paste `phase0_apply_all.sql` (from the project files; the four files in order, inside one transaction) and run it once.
- Or ask Claude to apply them through the Supabase connector after you've reviewed them.

## After applying

1. **Check from outside** with the anon key (replace `$URL` and `$ANON`). Each should be refused (HTTP 401/403, or an RLS error). If any succeeds, stop and roll back.
   ```bash
   curl -s -X PATCH "$URL/rest/v1/inventory?item_no=eq.JMS010" -H "apikey: $ANON" -H "Authorization: Bearer $ANON" -H "Content-Type: application/json" -d '{"remaining_stock":1}'
   curl -s -X POST "$URL/rest/v1/rpc/adjust_request_quantity" -H "apikey: $ANON" -H "Authorization: Bearer $ANON" -H "Content-Type: application/json" -d '{"p_pkid":"00000000-0000-0000-0000-000000000000","p_new_qty":1}'
   curl -s "$URL/rest/v1/profiles?select=*" -H "apikey: $ANON" -H "Authorization: Bearer $ANON"
   curl -s -X POST "$URL/rest/v1/requests" -H "apikey: $ANON" -H "Authorization: Bearer $ANON" -H "Content-Type: application/json" -d '{"item_no":"JMS010","quantity_requested":1,"status":"approved"}'
   ```
   (The PATCH may return `[]` or nothing with status 401; either way JMS010 must still show 80 in the app.)
2. **Use the app once:** submit a request from `/`, log in at `/admin/login`, approve it, edit its quantity and press Undo, add and delete a test item. Then delete the test request.
3. **Dashboard settings** (not reachable from SQL):
   - Authentication → Sign In / Providers: turn off **Allow new users to sign up**. Sign-ups no longer get admin rights after this migration, but nobody needs to sign up.
   - Authentication → **Leaked password protection**: turn it on if your plan has it.
4. **`.env` on your laptop:** remove `VITE_ADMIN_USERNAME` and `VITE_ADMIN_PASSWORD` (unused), and check `VITE_SUPABASE_URL` points at `ajpbjgyjxwjvcgczxczz`.
5. **`profiles.access_key`** was readable by anyone with the public key until now. The app never uses it. If it holds a real password or secret, change that secret wherever it's used. Dropping the column is left to Phase 1.

## Rollback

`supabase/rollback/phase0_rollback.sql` restores the 2026-11-30 state exactly (including the holes). Run it in the SQL editor only if something breaks that can't be fixed forward.

## Still open in Phase 0

- The campus server setup (assessment section 7) needs campus IT and a machine; not started.
- The "Safe-use rules" in [HANDOFF.md](HANDOFF.md) still apply until Phase 1. Rule 3 (don't edit quantities on approved requests or press Undo) is safer now, but the approve flow itself still updates stock from the browser (F2, F10).
