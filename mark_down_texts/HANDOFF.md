# FacilityLink: Handoff

*Last updated: 2026-11-30. State of `main` at commit `2ff44da`.*

## What this is

FacilityLink is PLM GSO's supply request and inventory system. It is a Vite + React 18 + TypeScript app on Supabase, used on **two devices**:
- a **request device** (public page `/`), where students and faculty submit requests;
- an **admin device** (`/admin/*`), with Dashboard, Inbox (approve or reject), Inventory, and Analytics (SSMI, RIS and procurement PDFs).

A full integrity assessment was done before adding new features. **No application code has been changed yet.** The work so far is analysis, decisions and a roadmap.

## Read these first

1. **[SYSTEM_ASSESSMENT_AND_ROADMAP.md](SYSTEM_ASSESSMENT_AND_ROADMAP.md)** is the source of truth. It contains:
   - findings F1-F23, each linked to code lines;
   - proposed changes C1-C16;
   - the roadmap (Phases 0-4) and the decisions log;
   - database and hosting advice, and a review of the outage-backfill branch.
2. This file, for current status and next steps.

**Don't trust** [DATABASE_SCHEMA.md](DATABASE_SCHEMA.md) or [src/lib/supabaseFigma.ts](../src/lib/supabaseFigma.ts). They describe an older design the code doesn't use. The real schema, rebuilt from the code, is in section 2 of the assessment.

## Status

| Item | State |
|---|---|
| Assessment and roadmap doc | Done; committed |
| This handoff doc | Done; committed |
| Code changes | Phase 0 only: the Inbox quantity edit and Undo now go through `adjust_request_quantity` with no client fallback |
| Phase 0 | **Prepared, not applied (2026-11-30).** Migrations in `supabase/migrations/`, tested locally; see [PHASE_0_SECURITY_FIXES.md](PHASE_0_SECURITY_FIXES.md). The Supabase project is reachable again. |
| Phase 1 | **Prepared, not applied (2026-11-30).** Ledger, approve_and_issue, archive, loans and the cutover script, tested locally; see [PHASE_1_STOCK_LEDGER.md](PHASE_1_STOCK_LEDGER.md). Cutover runs on the day the Phase 2 screens go live. |
| Branch `checkpoint/power-outage-backfill-prechange` | Unmerged. **Do not merge as it is** (assessment section 8). |

### Waiting on

| What | Who | Blocks |
|---|---|---|
| Reopen or restore the Supabase project, and share the new URL and key if they changed | team colleague | Phase 0 |
| How borrowable loans appear on SSMI and RIS (D6) | GSO | Phase 3 only |
| PLM's real office list (the current one is placeholders) | GSO | nothing (it goes into Settings later) |
| Can campus Wi-Fi devices reach each other? Can the server get a fixed IP? | campus IT | campus server setup |
| Which machine will be the always-on server | team | campus server setup |

## Decisions made

| ID | Decision |
|---|---|
| D1 | **Host on the campus network.** Self-hosted Supabase (Docker) is preferred, with plain Postgres plus a small API as the fallback if hardware is weak. The website must be served from the same machine. Checklist in assessment section 7. |
| D2 | **Admin reviews and approves first, then hands items over.** Approve & issue is one step, and stock is deducted at approval. |
| D3 | **Borrowables are in scope**: loans, partial returns, lost or damaged items, and a currently-lent-out list. |
| D4 | **Requesters don't check their request status.** |
| D5 | **Settings page** for signatories, the college and office lists, the per-item "office staff may request" flag, and the over-issue switch. **RIS numbering stays as it is** for now (F21 deferred). |
| D6 | **Open:** waiting on GSO. |

**Quantity rules** (agreed 2026-11-29):
- Never overwrite `qty_requested`. Store `qty_approved` separately.
- Reducing is the normal case. The admin agrees the cut with the requester at the counter. Approving `0` leaves one item out without rejecting the whole request.
- Picking a reason is optional: *Only this amount is available*, *Allowed limit for this item*, or *Other*. Cuts for "only this amount" feed unmet demand in the procurement report.
- **Issuing more than requested** is a Settings switch, **off by default**. GSO never does it today. When it's on, a reason is required, and `approve_and_issue` enforces this.
- No quantity edits after issue. Use Return or a stock adjustment with a reason instead.

## Next steps

### When the Supabase project is back (Phase 0)
1. **Dump the live schema, policies, triggers and functions into the repo** as `supabase/migrations/` (Supabase CLI `supabase db dump`, or copy from the SQL editor).
2. **Check these unknowns** against what the assessment assumed:
   - **RLS policies** on every table (F1). Can the anon key `UPDATE` or `DELETE` anything?
   - **Triggers on `inventory_history`** (F6). Does anything fill `week1-4` and `total_qty_issued`? If not, historical SSMI reports always show zero issued.
   - Whether **`requests.request_date`** exists. The backfill branch writes to it.
   - The definition of the **`adjust_request_quantity`** RPC, and whether it exists at all.
   - **Foreign key `ON DELETE` actions** on `requests`, `deliveries` and `inventory_history` (F4, F5).
3. **Apply minimal RLS** to the current tables:
   - anon: `SELECT` on inventory and `INSERT` on requests only;
   - admin: full access through an `is_admin()` function that reads `profiles`.
   - Test from a browser console with the anon key.
4. **Remove** `VITE_ADMIN_USERNAME` and `VITE_ADMIN_PASSWORD` from `.env`. They're unused, and they'd leak into the bundle if code ever read them.

### Can start now (Phase 1, on a new branch)
- Write the new schema as migrations: items, stock_movements ledger, requests and request_items, loans view, monthly_closing, settings (assessment C3).
- Write the transactional functions: `submit_request`, `approve_and_issue`, `reject_request`, `cancel_request`, `record_return`, `record_delivery`, `adjust_stock`, `archive_item`, `close_month` (C4), plus SQL tests for concurrency, double approval and locked months.
- The data migration script (C14) needs the live schema first. **Plan a physical stock count on cutover day**, because past stock decreases were never recorded.

## Safe-use rules until Phase 1 ships

If the current version is used for real before the fix, tell admins:
1. **Don't delete inventory items.** It deletes their requests, deliveries and history (F5).
2. **Don't rename item IDs.** It's a 4-table migration that can fail halfway (F4).
3. **Don't edit quantities on approved requests, and never press Undo on one.** Undo leaves stock too high (F23).
4. **Capture the monthly snapshot only once per month.** Doing it again resets the issued figures to 0 (F6).
5. **Only one admin, in one tab, approving at a time.** Stock updates can overwrite each other (F2, F10).
6. **Check the RIS PDF before printing.** It can include pending or rejected requests (F7), and it leaves out the last day of each week (F8).

## Gotchas found while working on this

- **`.env` has Windows line endings.** When sourcing it in bash, strip `\r`: `tr -d '\r' < .env`. Otherwise URLs come out broken.
- **The Supabase URL in `.env` didn't resolve in DNS** on 2026-11-29, while supabase.com itself loaded fine. So the project is paused, deleted, or `.env` points to an old one.
- **Build:** `npx vite build` works and takes about 2 minutes. The main bundle is about 1.5 MB. There is **no `tsconfig.json`**, so nothing type-checks the code.
- **`dist/` is committed.** A build changes tracked files, so build into another folder (`--outDir`) when you only want to test.
- **The router lives in [App.tsx](../src/app/App.tsx).** [routes.ts](../src/app/routes.ts) is dead code and imports a missing `AdminLayout`.
- **On the campus LAN over plain HTTP, request submission breaks.** `crypto.randomUUID()` ([UserRequestPage.tsx:584](../src/app/pages/UserRequestPage.tsx#L584)) only exists on HTTPS or localhost. Use HTTPS, or generate IDs in the database, which Phase 1 does.
- **Each admin page has its own copy of the auth check, sidebar and logout.** Fix them in one shared place (C11), not four times.
- **Facility is encoded in the item code prefix** (`JMS…` vs `GYM-S-…`), and filters are string matches.

## Code map

| File | What it does | Hotspots |
|---|---|---|
| [UserRequestPage.tsx](../src/app/pages/UserRequestPage.tsx) | Public request form | submit at [:519-620](../src/app/pages/UserRequestPage.tsx#L519-L620), hardcoded `OFFICE_ALLOWED_ITEMS` at [:63](../src/app/pages/UserRequestPage.tsx#L63) |
| [InboxPage.tsx](../src/app/pages/InboxPage.tsx) | Approve, reject, edit quantities | approve at [:301-349](../src/app/pages/InboxPage.tsx#L301-L349), quantity edit and undo at [:381-553](../src/app/pages/InboxPage.tsx#L381-L553), 500-row limit at [:252-260](../src/app/pages/InboxPage.tsx#L252-L260) |
| [InventoryPage.tsx](../src/app/pages/InventoryPage.tsx) | Items, units, restock, adjust, delete | edit and rename at [:394-579](../src/app/pages/InventoryPage.tsx#L394-L579), delete at [:582-613](../src/app/pages/InventoryPage.tsx#L582-L613), restock at [:628-683](../src/app/pages/InventoryPage.tsx#L628-L683) |
| [AnalyticsPage.tsx](../src/app/pages/AnalyticsPage.tsx) | Charts, forecasting, PDFs (3,262 lines) | snapshot at [:1416-1460](../src/app/pages/AnalyticsPage.tsx#L1416-L1460), SSMI at [:1463](../src/app/pages/AnalyticsPage.tsx#L1463), RIS at [:1751](../src/app/pages/AnalyticsPage.tsx#L1751) |
| [Dashboard.tsx](../src/app/pages/Dashboard.tsx) | Summary cards, realtime | "Completed today" counts every request created today, whatever its status ([:251-264](../src/app/pages/Dashboard.tsx#L251-L264)) |
| [AdminLogin.tsx](../src/app/pages/AdminLogin.tsx) | Supabase Auth, then a `profiles.access_role` check | stores the role in localStorage |
| [forecastUtils.ts](../src/lib/forecastUtils.ts) | Regression helpers for Analytics | none |
