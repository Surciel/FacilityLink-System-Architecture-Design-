# FacilityLink: Handoff

*Last updated: 2026-12-03. Phases 0–2 on branch `phase-0-2`, Phase 3 on branch `phase-3`; `main` is still the old app.*

## What this is

FacilityLink is PLM GSO's supply request and inventory system. It is a Vite + React 18 + TypeScript app on Supabase, used on **two devices**:
- a **request device** (public page `/`), where students and faculty submit requests;
- an **admin device** (`/admin/*`), with Dashboard, Inbox (approve or reject), Inventory, and Analytics (SSMI, RIS and procurement PDFs).

A full integrity assessment came first, then Phases 0–3 of its roadmap: security fixes, the stock ledger, the screens on the ledger, and reports from the ledger. **All four are built and tested locally; none is applied to live Supabase yet.**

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
| Code changes | Every screen, including Analytics since Phase 3, uses the Phase 1 ledger through database functions only. New screens: Lent out, Record past request, Settings. |
| Phase 0 | **Prepared, not applied (2026-11-30).** Migrations in `supabase/migrations/`, tested locally; see [PHASE_0_SECURITY_FIXES.md](PHASE_0_SECURITY_FIXES.md). The Supabase project is reachable again. |
| Phase 1 | **Prepared, not applied (2026-11-30).** Ledger, approve_and_issue, archive, loans and the cutover script, tested locally; see [PHASE_1_STOCK_LEDGER.md](PHASE_1_STOCK_LEDGER.md). Cutover runs on the day the Phase 2 screens go live. |
| Phase 2 | **Prepared, not applied or deployed (2026-11-30).** App screens on the ledger, Settings, shared admin layout; tested with SQL checks and 30 end-to-end browser checks on a local copy; see [PHASE_2_APP_SCREENS.md](PHASE_2_APP_SCREENS.md). |
| Phase 3 | **Prepared, not applied or deployed (2026-12-03).** Reports from the ledger (RIS, SSMI, procurement, charts), monthly close with a month lock and reopen-with-reason, signatories in Settings; tested with SQL checks, a race test and 19 browser checks; see [PHASE_3_REPORTS.md](PHASE_3_REPORTS.md). Borrowables on SSMI/RIS keep today's behaviour until GSO answers D6. |
| Branch `checkpoint/power-outage-backfill-prechange` | Unmerged. **Do not merge as it is** (assessment section 8). |

### Waiting on

| What | Who | Blocks |
|---|---|---|
| Review, then the go-ahead to apply Phases 0–3 to live Supabase | team | go-live |
| How borrowable loans appear on SSMI and RIS (D6) | GSO | nothing (the status quo prints until then; one setting to change) |
| SSMI columns: should Stock Hand include returns and adjustments, which have no column? | GSO | nothing (opening balance printed until then) |
| Unit costs for the 94 items (none are set, so SSMI cost columns print blank) | GSO | nothing (enter in Inventory → Edit) |
| Does the RIS need a JMS header instead of "GYMNASIUM MANAGEMENT SECTION"? (unchanged from before) | GSO | nothing |
| PLM's real office list (the current one is placeholders) | GSO | nothing (edit it in Settings) |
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
| Month close | **Built now** (Phase 3), storing raw figures so it doesn't decide D6. **Late entries into a closed month are refused**; an admin can reopen the latest closed month with a reason, add the entry, and close it again. |

**Quantity rules** (agreed 2026-11-29):
- Never overwrite `qty_requested`. Store `qty_approved` separately.
- Reducing is the normal case. The admin agrees the cut with the requester at the counter. Approving `0` leaves one item out without rejecting the whole request.
- Picking a reason is optional: *Only this amount is available*, *Allowed limit for this item*, or *Other*. Cuts for "only this amount" feed unmet demand in the procurement report.
- **Issuing more than requested** is a Settings switch, **off by default**. GSO never does it today. When it's on, a reason is required, and `approve_and_issue` enforces this.
- No quantity edits after issue. Use Return or a stock adjustment with a reason instead.

## Next steps

**Plan (agreed 2026-12-03):** apply Phases 0–3 to the current project (`ajpbjgyjxwjvcgczxczz`) and test there. Treat it as staging from then on: everything written after its cutover is test data. Create a new project for production once everything is final; its cutover copies from the old tables, which testing doesn't touch.

**Backup taken first (2026-12-03):** `../backups/2026-12-03_before-phase0-3/`, next to the repo and deliberately not in git. It holds the full data, verified against live with checksums, plus the schema, a README and restore steps.

1. **Review Phases 0–3**, then apply them in order. Each phase doc has a "How to apply" section and checks to run afterwards.
   - **Phase 0** also works with the old app and closes the security holes that are open live today (anyone with the public key can change stock).
   - It could go in ahead of the rest.
2. **Go-live day:**
   - deploy the new build;
   - do the physical count and the cutover ([PHASE_1_STOCK_LEDGER.md](PHASE_1_STOCK_LEDGER.md));
   - check Realtime on the Inbox once.
3. **Monthly, from the 1st:** enter any late paper slips, then close the previous month in Analytics. The cutover month is the first one to close.
4. **When GSO answers D6:** change `LOAN_POLICY` in `src/lib/reports/loanPolicy.ts` and the e2e PDF checks ([PHASE_3_REPORTS.md](PHASE_3_REPORTS.md), "D6 gap").
5. **Phase 4:**
   - cleanup (old tables, dead code, unused packages, `dist/` out of git);
   - code splitting (the bundle is about 1.5 MB);
   - backups and the campus server;
   - handover notes.

## Safe-use rules until the new version goes live

The old app on `main` is still the one in use. Until Phases 0–3 are applied and deployed, tell admins:
1. **Don't delete inventory items.** It deletes their requests, deliveries and history (F5).
2. **Don't rename item IDs.** It's a 4-table migration that can fail halfway (F4).
3. **Don't edit quantities on approved requests, and never press Undo on one.** Undo leaves stock too high (F23).
4. **Capture the monthly snapshot only once per month.** Doing it again resets the issued figures to 0 (F6).
5. **Only one admin, in one tab, approving at a time.** Stock updates can overwrite each other (F2, F10).
6. **Check the RIS PDF before printing.** It can include pending or rejected requests (F7), and it leaves out the last day of each week (F8).

## Gotchas found while working on this

- **`.env` has Windows line endings.** When sourcing it in bash, strip `\r`: `tr -d '\r' < .env`. Otherwise URLs come out broken.
- **The Supabase project** (`ajpbjgyjxwjvcgczxczz`) is reachable again; on 2026-11-29 it briefly didn't resolve in DNS.
- **Build:** `npx vite build` works and takes about 2 minutes. The main bundle is about 1.5 MB. `npx tsc -p tsconfig.json` type-checks every Phase 2–3 screen and the report code (strict); only the unused ui kit is left out.
- **`dist/` is committed.** A build changes tracked files, so build into another folder (`--outDir`) when you only want to test.
- **The router lives in [App.tsx](../src/app/App.tsx).** Admin screens are children of `AdminLayout`, which does the one admin check.
- **Plain HTTP on the campus LAN:** fixed in Phase 2. The request page no longer calls `crypto.randomUUID()`; the database makes the ids.
- **Admin screens share one layout and guard** ([AdminLayout.tsx](../src/app/pages/AdminLayout.tsx)) since Phase 2.
- **Closed months are locked** (Phase 3). A delivery, past request or return dated in a closed month is refused until the month is reopened in Analytics.
- **All screen data goes through [src/lib/api.ts](../src/lib/api.ts)**, one typed wrapper per database function.
- **Facility is encoded in the item code prefix** (`JMS…` vs `GYM-S-…`), and filters are string matches.

## Code map

*Updated for Phase 3.*

| File | What it does | Notes |
|---|---|---|
| [api.ts](../src/lib/api.ts) | Every database call: one typed wrapper per function, types, date helpers | the only place that calls `supabase.rpc` |
| [AdminLayout.tsx](../src/app/pages/AdminLayout.tsx) | Header, sidebar, admin guard (`is_admin()`), pending badge | wraps all `/admin/*` routes |
| [UserRequestPage.tsx](../src/app/pages/UserRequestPage.tsx) | Public request form | items from `list_requestable_items`, submit via `submit_request` |
| [InboxPage.tsx](../src/app/pages/InboxPage.tsx) | Requests, approve & issue, reject, cancel | server paging; realtime on `supply_requests` |
| [InventoryPage.tsx](../src/app/pages/InventoryPage.tsx) | Items, deliveries, adjustments, counts, history, archive | `save_item` for edits |
| [LoansPage.tsx](../src/app/pages/LoansPage.tsx) | Lent-out list and returns | `open_loans` via `admin_list_open_loans` |
| [PastRequestPage.tsx](../src/app/pages/PastRequestPage.tsx) | Record past request (outages) | `record_past_request` |
| [SettingsPage.tsx](../src/app/pages/SettingsPage.tsx) | Settings (C15), including report signatories | `admin_update_setting` |
| [Dashboard.tsx](../src/app/pages/Dashboard.tsx) | Summary | `admin_dashboard` |
| [AdminLogin.tsx](../src/app/pages/AdminLogin.tsx) | Supabase Auth, then `is_admin()` | nothing stored in localStorage |
| [AnalyticsPage.tsx](../src/app/pages/AnalyticsPage.tsx) + [analytics/](../src/app/pages/analytics/) | Charts, reports panel, monthly close | `admin_report_*`, analytics functions, `close_month` / `reopen_month` |
| [src/lib/reports/](../src/lib/reports/) | The printed RIS, SSMI and procurement summary | layouts unchanged; `loanPolicy.ts` is the D6 hook |
| [forecastUtils.ts](../src/lib/forecastUtils.ts) | Regression helpers for Analytics | none |
