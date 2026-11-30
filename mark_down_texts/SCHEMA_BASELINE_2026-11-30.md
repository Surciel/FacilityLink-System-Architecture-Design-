# FacilityLink: Live Supabase schema baseline

*Captured 2026-11-30 from project **"FacilityLink Revamped"** (`ajpbjgyjxwjvcgczxczz`). Read-only: nothing in Supabase was changed.*
*The full reconstructed DDL, policies and function bodies are in [`supabase/baseline/2026-11-30_live_schema.sql`](../supabase/baseline/2026-11-30_live_schema.sql).*

This answers the Phase 0 "check these unknowns" list in [HANDOFF.md](HANDOFF.md) and compares the live database with section 2 and the findings in [SYSTEM_ASSESSMENT_AND_ROADMAP.md](SYSTEM_ASSESSMENT_AND_ROADMAP.md).

## 1. What is there

| Object | Live state |
|---|---|
| Tables | `units` (15 rows), `inventory` (94), `requests` (1, approved), `deliveries` (4), `inventory_history` (0), `profiles` (1). `auth.users`: 1 (created 2026-05-23). |
| Migration history | **Empty.** Everything was created by hand in the SQL editor (confirms F17). |
| RLS | Enabled on all 6 tables, not forced. 10 policies, all permissive (section 3). |
| Functions | `adjust_request_quantity(uuid, int)` (SECURITY DEFINER), `capture_monthly_snapshot()` (invoker). Both executable by `anon`. Neither sets `search_path`. |
| Triggers | **None** on any public or auth table. |
| Enums, views, edge functions, storage buckets | None. |
| Cron | `monthly-inventory-snapshot`, `0 0 1 * *` (08:00 Manila on the 1st), runs `capture_monthly_snapshot()`. 2 runs, both "succeeded", last 2026-08-01. |
| Realtime | `public.requests` only. |
| Extensions | Defaults (pgcrypto, uuid-ossp, pg_stat_statements, vault, plpgsql) plus **pg_cron**. |
| Grants | Supabase defaults: anon and authenticated have every privilege on every table. RLS is the only barrier. |

Inventory mix: JMS 51 consumable + 4 borrowable, GYM-S- 20 consumable + 16 borrowable, **3 consumables with neither prefix** (facility unknown). No item lacks a unit, and no stock is null or negative.

## 2. Answers to the Phase 0 unknowns

| Question (HANDOFF.md) | Answer |
|---|---|
| Can anon `UPDATE` or `DELETE` anything? (F1) | **Not directly.** Anon can only `SELECT` units, inventory and profiles, and `INSERT` requests. But anon can change stock through the RPC (section 3, S1). |
| Triggers on `inventory_history`? (F6) | **None.** Nothing fills `week1-4` or `total_qty_issued`. A database snapshot function exists, but it writes NULLs for those (section 4, B2). |
| Does `requests.request_date` exist? | **No.** The backfill branch's writes to it will fail. |
| `adjust_request_quantity` definition | Exists; captured in the SQL file. It has a control-flow bug (B1). |
| FK `ON DELETE` actions (F4, F5) | All `NO ACTION` (no cascade), except `profiles.user_id → auth.users` which cascades. |

## 3. Security

**S1 (Critical, new): anyone with the public key can set any item's stock.**
`adjust_request_quantity` is `SECURITY DEFINER` (bypasses RLS) and anon can execute it. Anon can also insert a request with any `pkid`, `status` and quantity, because the insert policy is `WITH CHECK (true)` and `status` has no CHECK. So, with no login: insert a request with a chosen `pkid` and `status = 'approved'`, then call the RPC with a large positive or negative quantity, and that item's `remaining_stock` moves by that amount. The stock check doesn't stop it (B1). This was not tested (read-only), but it follows directly from the definitions.

**S2 (Critical): any signed-in user is an admin.**
Every "admin" policy is `TO authenticated USING (true)`. `profiles.access_role` is checked only in the browser ([AdminLogin.tsx](../src/app/pages/AdminLogin.tsx)). If Auth sign-ups are open, anyone can create an account and get full read/write on every table, including requesters' personal data. *Check Auth → Providers → "Allow new users to sign up" in the dashboard; it can't be seen from SQL.*

**S3 (High): `profiles` is publicly readable, including `access_key`.**
`access_key` is not used anywhere in the app. Whatever it holds is readable with the anon key. Treat it as leaked and remove or rotate it.

**S4 (Medium): public requests can be inserted as already approved**, with any `created_at` and any quantity (zero or negative). Requester PII is *not* readable by anon (no anon SELECT on `requests`), which is better than F1 feared.

**Advisors (security):** mutable `search_path` on both functions; anon and authenticated can execute a SECURITY DEFINER function; leaked-password protection is off. [Linter docs](https://supabase.com/docs/guides/database/database-linter).

## 4. Bugs in the database functions

**B1: `adjust_request_quantity` doesn't stop on errors.** In PL/pgSQL, `RETURN QUERY` adds a row but does not exit. On "insufficient stock" it still deducts, still updates the request, and returns two rows: `(false, 'insufficient stock')` then `(true, 'ok')`. [InboxPage.tsx:403-427](../src/app/pages/InboxPage.tsx#L403-L427) reads the first row, sees `false`, and runs its client-side fallback, which **applies the delta a second time**. Result: a double deduction and possibly negative stock. This makes F23 worse.

**B2: `capture_monthly_snapshot` writes empty rows, and on the cron schedule it writes none.** The week, delivery, total and balance variables are declared but never assigned, so they are NULL, and `stock_on_hand = remaining_stock + NULL` is NULL. At 00:00 UTC on the 1st, `NOW()` is already the new month, so it only picks items with activity since midnight. That is why `inventory_history` is empty after two runs. It does carry `item_type` correctly, unlike the browser snapshot.

## 5. Differences from the assessment and older docs

| Doc says | Live |
|---|---|
| RLS "unknown" (F1) | Known now: S1-S4 above. |
| No snapshot logic outside the browser (F6) | A DB function plus a monthly pg_cron job exist. Both are broken (B2). The browser snapshot ([AnalyticsPage.tsx:1416](../src/app/pages/AnalyticsPage.tsx#L1416)) still upserts zeros. |
| RPC "isn't in the repo" (F23) | Exists live; now captured. |
| Project unreachable (F12) | Reachable as "FacilityLink Revamped". *Confirm `.env` points at `ajpbjgyjxwjvcgczxczz`.* |
| Rename rollback may cascade-delete (F4) | FKs don't cascade, so the rollback delete **fails** and leaves a duplicate item instead. |
| Delete destroys history (F5) | Still true: the browser deletes children first, then the item. |
| ER diagram, section 2 | Small gaps: `deliveries.delivery_date` is `timestamptz` (not date) and has a `pkid`; `inventory` also has a nullable non-unique `pkid`; `units.created_at` exists; `profiles` has `access_key`, and `access_role` is **unique**, so only one admin row can exist. |
| [DATABASE_SCHEMA.md](DATABASE_SCHEMA.md) | Its tables (`categories`, `stock_movements`, `request_items`, `notifications`) don't exist live. Only dead `supabaseFigma.ts` uses them. Confirms "don't trust". |
| F13 data model | Confirmed, plus: `requests.status` has no CHECK, `created_at` has no default, quantities have no CHECK, `inventory.remaining_stock` can go negative. |

**Advisors (performance):** unindexed FKs on `deliveries.item_no`, `requests.item_no`, `inventory.unit_id`; duplicate unique index on `inventory_history (item_no, period_label)`; overlapping permissive policies on inventory, requests and units.

## 6. What it means for the roadmap

**Phase 0 is unblocked.** The project is reachable, the dump is captured, and the unknowns are answered. The minimal RLS step should also:
1. `REVOKE EXECUTE ON FUNCTION adjust_request_quantity FROM anon, authenticated` (or drop it; Phase 1 replaces it with `approve_and_issue`). This closes S1 and B1 and makes the Inbox use its fallback path.
2. Replace the `TO authenticated USING (true)` policies with `is_admin()` checks (S2), and turn off public sign-ups.
3. Replace the public `profiles` read with `user_id = auth.uid()`; the login check still works because it runs after sign-in (S3). Clear `access_key`.
4. Tighten the request insert check to `status = 'pending'` and `quantity_requested > 0` (S4).
5. Unschedule the cron job, or leave it until Phase 3; it currently writes nothing.
6. Turn on leaked-password protection.

**Phase 1:** the data migration (C14) is small: 94 items, 15 units, 4 deliveries, 1 request and no history. There's no past SSMI data to preserve, so the opening balance is the physical count on cutover day. Decide the facility for the 3 items without a JMS/GYM-S- prefix. Drop `capture_monthly_snapshot` and its cron job when `close_month` ships.

**Backfill branch:** it writes `requests.request_date`, which doesn't exist. Another reason not to merge it as it is.
