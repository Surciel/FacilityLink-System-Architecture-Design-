# Phase 3: reports from the ledger

*Prepared 2026-12-03, on top of Phases 0–2. **Not applied to the live database, not deployed.** Builds C7 (and the signatories part of C15) from [SYSTEM_ASSESSMENT_AND_ROADMAP.md](SYSTEM_ASSESSMENT_AND_ROADMAP.md).*

## In one paragraph

Analytics no longer reads the old tables. Every chart and every printed form gets its numbers from the stock ledger through database functions, using **one definition of "issued"**: stock that actually left on an approved request, dated when it left, in Manila time. Pending, rejected and cancelled requests can't appear on an RIS any more (F7). Each week includes its last day (F8). The RIS shows what was requested next to what was given. A past month can be **closed**: its figures are stored and the month is locked, so nothing dated inside it can be added until an admin **reopens** it with a reason. Signatories moved into **Settings**. The broken snapshot function is gone.

## Definitions (one place, in SQL)

| Term | Meaning |
|---|---|
| Report date | `stock_movements.occurred_at` in `Asia/Manila`. A period is a Manila calendar month. |
| Weeks | Days 1–8, 9–15, 16–22, 23–end, as on the PLM forms. |
| Issued | `ISSUE` rows in the ledger. Only issued requests create them. A past request counts on the day it really happened. |
| Returned / delivered / adjustments | `RETURN` / `DELIVERY` / `ADJUSTMENT` + `OPENING` rows. |
| Requested (demand) | `request_items.qty_requested` by `requested_at`, cancelled requests excluded. Charts call it "requested", never "issued". |
| Unmet demand | Requested minus approved, on issued lines cut with the reason *Only this many available*. |
| Reports start | The cutover month. That month opens at the physical count; earlier months were never fully recorded and are refused. |

## Files

| File | What it is |
|---|---|
| `supabase/migrations/20261203120000_phase3_reports.sql` | The migration: helpers, month figures, close/reopen/lock, report and analytics functions, signatories, snapshot removal |
| `supabase/rollback/phase3_rollback.sql` | Returns the database exactly to the Phase 2 state |
| `src/lib/reports/` | The printed forms: `ris.ts`, `ssmi.ts`, `procurement.ts`, shared `pdfCommon.ts`, and `loanPolicy.ts` (the D6 hook) |
| `src/app/pages/AnalyticsPage.tsx` + `src/app/pages/analytics/` | The rebuilt screen (it was 3,150 lines with 22 direct table reads; now a thin page and four section files, all through `src/lib/api.ts`) |
| `src/app/pages/SettingsPage.tsx` | New "Report signatories" card |
| `supabase/local-tests/phase3/` | Fixture, SQL checks, close-month race test, browser tests |

## Database changes

**New tables (admin read only; written only by functions):**
- `report_periods`: one row per month that has been closed. Keeps who closed it, and who reopened it, when and why.
- `period_item_totals`: each item's stored figures for a closed month: opening, deliveries, issued per week, total issued, returned, adjustments, closing. The item's code, description, unit, type, section and unit cost are copied, because those can be edited later. Two checks enforce `opening + deliveries − issued + returned + adjustments = closing` and that the weeks add up to the total.

**Month lock:** a trigger on `stock_movements` and `loan_returns` refuses any row dated inside a closed month, whoever writes it (*"November 2026 is closed. Reopen it in Analytics to add this."*). That covers `record_delivery`, `record_return`, `record_past_request` and anything added later. The Phase 1 functions are unchanged.

**Functions (all admin only):**

| Function | What it does |
|---|---|
| `close_month(period)` | Closes a past month. Months close in order from the cutover month, and the current month can't be closed. It locks the ledger while it works, so a delivery that's mid-save is either included or refused, never lost. It checks itself before storing anything: every item's closing must equal its ledger total, and its opening must equal last month's stored closing. |
| `reopen_month(period, reason)` | Reason required. Only the latest closed month (so later openings can't shift). Removes its stored figures until it is closed again. |
| `admin_list_report_periods()` | Months from the cutover to now, with status. Feeds the month pickers and the close table. |
| `admin_report_month(period, section)` | Per-item figures for a month: the stored ones if closed, computed live otherwise (same shape). Used by the SSMI. |
| `admin_report_ris(from, to, section)` | RIS lines for a date range, grouped by item and requester: requested and issued quantities. Used by the weekly and daily RIS. |
| `admin_analytics_summary`, `admin_issue_trend`, `admin_top_requested`, `admin_item_velocity`, `admin_department_activity`, `admin_consumption`, `admin_procurement_summary` | The Analytics charts and the procurement summary |

**Settings:** a `signatories` key, seeded with the names and titles the PDFs printed before, so the forms look the same until GSO edits them. `admin_update_setting` validates it: all 7 roles, each with a non-blank name.

**Removed:** `capture_monthly_snapshot()`. Its cron job was already unscheduled in Phase 0; `close_month` replaces it. The old tables stay until Phase 4.

## What changed on the screen and the forms

| | Before | Now |
|---|---|---|
| RIS (weekly, daily) | Counted pending and rejected requests; dropped the last day of each week; both quantity columns showed the requested amount | Only issued requests; exact weeks; **Requisition** = requested, **Issuance** = given (a cut shows 6 vs 4, a left-out line 5 vs 0). Same layout and RIS numbering. |
| SSMI | Only for months with a snapshot (none exist live, so it never printed); DELIVERY column always blank; Balance ignored deliveries | Any month since the cutover; closed months print their stored figures. DELIVERY filled; Balance is the real closing. Same layout and "No." line. |
| Procurement summary | Items at or below critical stock | The same, plus items cut for lack of stock in the last 30 days, and weeks of stock left |
| Month picker | Empty ("No data available") | Every month since the cutover, marked closed, open or to date |
| Capture Monthly Snapshot | Wrote zeros; could erase itself | Replaced by **Close month** / **Reopen month** (with a reason) |
| Charts | Mixed requested and issued; the 13-month chart called consumables "JMS" and borrowables "GYM"; burn rate and utilization computed but never shown | Requested and issued kept apart and labelled; consumables and borrowables named as such; a stock usage table (burn rate, weeks left, suggested order; borrowables lent out ÷ owned) |
| Signatories | Typed into the code | Settings → Report signatories |

## D6 gap (borrowable loans on SSMI and RIS)

D6 is still waiting on GSO, so Phase 3 **doesn't decide it**:
- **Interim behaviour:** the reports keep what they did before, so borrowable items are listed and counted like consumables. That is the status quo, not a choice.
- **What's ready:** every report row carries `item_type`, and the stored monthly figures keep issued and returned separately per item. **Nothing in the database has to change** whatever GSO answers.
- **When GSO answers:** set `LOAN_POLICY` in [`src/lib/reports/loanPolicy.ts`](../src/lib/reports/loanPolicy.ts):
  - `"same_as_consumables"` (today);
  - `"separate"`: borrowables get their own "BORROWABLE ITEMS" table on the RIS and SSMI (already built);
  - `"excluded"`: borrowables are left off.

  If GSO wants something else again (for example a "returned" column on the SSMI), it goes in `ssmi.ts` / `ris.ts`; the data is already there.
- **Then update** the PDF assertions in `supabase/local-tests/phase3/e2e/e2e.js` (the SSMI and RIS steps check that `GYM-S-012`, a borrowable, is printed).

## Questions for GSO (they don't block anything; the defaults are in place)

1. **D6**: how loans appear on the SSMI and RIS (above).
2. **SSMI columns.** Stock Hand is printed as the month's opening balance, DELIVERY as that month's deliveries, Balance on Hand as the real closing balance. Returns and stock adjustments have no column on the form, so on a row that has them, Stock + Delivery − Issued won't equal Balance. Should Stock Hand include them, or is a note enough?
3. **Unit costs.** None of the 94 items has one, so the SSMI cost columns print blank until they're entered (Inventory → Edit).
4. **Header text.** The RIS and procurement summary print "GYMNASIUM MANAGEMENT SECTION" even for JMS items. That's unchanged from before; tell us if JMS slips need a different header.

## How it was tested

Local PostgreSQL **17.6** (the live version) on Windows, with the same Supabase stand-in as Phases 0–2. The live data was re-exported read-only on 2026-12-03 (into the scratchpad, not git) and matches the 2026-11-30 checksums. Nothing in Supabase was changed.

- **Fixture** (`01_fixture.sql`): moves the test cutover back four months and builds three full months through the real functions (`record_delivery`, `record_past_request`, `record_return`), plus requests in the current month through the request page and the Inbox. It covers issues at 23:59 on the 8th, 15th, 22nd and month-end and at 00:00 the next day, a borrowable lent, partly returned and partly lost, an adjustment, a cut, a zero line, and rejected, cancelled and pending requests. Dates are relative to the run month, so it works on any day.
- **`03_phase3_checks.sql`, 9 groups, all passing:**
  - access: anon and non-admin refused by every new function and table;
  - RIS lines, exact for every week, day and section, with F7 and F8 covered;
  - month figures for five months and the balance identity on every row; the cutover month opening at the count;
  - close refusals (skipping, current month, before cutover, twice), closing in order, stored = live;
  - the lock on every writer, including the table owner;
  - reopen rules, then re-close recomputing;
  - signatory validation; every analytics function against hand-computed numbers;
  - invariants: on hand = ledger total, `GYMS--` items unchanged, old snapshot gone.
- **Deliberately broken, and caught:** the week boundary (days `< 8`), counting every request regardless of status, and removing the lock trigger. Each made the checks fail.
- **`04_close_concurrency.sh`:** closing a month while a delivery dated in it is being saved, both ways round: a delivery in progress is waited for and included; one that arrives during the close is refused. With the lock removed, the close's self-check refuses the mismatch instead.
- **Phase 0, 1 and 2 checks still pass** with Phase 3 applied, as do the Phase 1 concurrency and the 15 cutover edge cases. One Phase 0 check called the snapshot function, which Phase 3 drops on purpose; it now runs only while the function exists.
- **Rollback:** `phase3_rollback.sql` returns a full schema dump identical to the Phase 2 state (ignoring Windows line endings in the older working-tree files) and identical settings.
- **Run like Supabase (2026-12-03).** A second local cluster mirrors Supabase's roles: superuser `supabase_admin`, and a **non-superuser `postgres`** that owns everything. As `postgres`, everything above was re-run:
  - the baseline and data load, all Phase 0–3 migrations and the cutover;
  - the Phase 0, 1, 2 and 3 checks, the two race tests, and the 15 cutover edge cases;
  - the Phase 3 rollback, which gave an exact schema and settings match with Phase 2.

  All passed.
- **Type check** (`npx tsc -p tsconfig.json`, strict, now including Analytics and the report code) and a **production build**.
- **Browser, in Edge:**
  - The 30 Phase 2 checks all pass against the new build.
  - The new Phase 3 suite (`phase3/e2e/`, 19 checks) all pass: summary cards, the item trend, every chart, weekly/daily RIS, SSMI (normal and in-demand), procurement, closing two months from the screen, a delivery into a closed month refused in Inventory, reopen with a reason, a signatory edited in Settings appearing on the next SSMI, only RPC calls, no sideways scroll at phone width, no page errors, ledger totals.
  - The downloaded PDFs are read back to check names and quantities.
- **Not tested:** the app against real Supabase. Check once after applying.

## How to apply (after review)

Phases 0, 1 and 2 first, then this migration, the same way: `supabase db push`, or paste the file into the SQL editor, or ask Claude to apply it through the connector. It needs `admin_update_setting` from Phase 2.

**Go-live order:** apply Phases 0 → 3, deploy the new build, then do the physical count and cutover on the same day (PHASE_1_STOCK_LEDGER.md).
- The cutover month can be closed from the 1st of the next month.
- Enter any late paper slips for a month before closing it.

## Open points

- D6 and the three other GSO questions above.
- The bundle is still about 1.5 MB (Phase 4: code splitting).
- The old tables (`requests`, `inventory`, `deliveries`, `inventory_history`) stay until Phase 4.
