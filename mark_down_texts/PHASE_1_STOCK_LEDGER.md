# Phase 1: stock ledger and data core

*Prepared 2026-11-30, on top of Phase 0. **Not applied to the live database.** Builds C3-C6 and C14 from [SYSTEM_ASSESSMENT_AND_ROADMAP.md](SYSTEM_ASSESSMENT_AND_ROADMAP.md).*

## In one paragraph

Stock now changes in exactly one way: by adding a row to an **append-only ledger** (`stock_movements`). Each item's `on_hand` is a running total that a trigger keeps. It can't go below 0, and nobody can set it directly, not even the admin or the table owner. Requests are approved and issued in **one transaction** (`approve_and_issue`). It locks the request and the items, so two admins can't issue the same request twice or overdraw stock. Items are **archived, never deleted**. A **cutover script** copies the old data across and sets each item's opening balance from a **physical count**.

Phase 1 only **adds** objects. The old tables (`inventory`, `requests`, `deliveries`, ...) are not changed, so the current app keeps working until the Phase 2 screens switch over.

## Files

| File | What it is |
|---|---|
| `supabase/migrations/20261130130000_phase1_core_tables.sql` | New tables, ledger triggers, `open_loans` view, RLS and privileges |
| `supabase/migrations/20261130130100_phase1_functions.sql` | The functions the app will call (below) |
| `supabase/cutover/phase1_cutover_1_prepare_counts.sql` | Cutover day, step 1: creates the count sheet (`cutover_counts`) |
| `supabase/cutover/phase1_cutover_2_migrate.sql` | Cutover day, step 2: copies the old data and applies the counts |
| `supabase/rollback/phase1_rollback.sql` | Removes everything Phase 1 added (only before real use) |
| `supabase/local-tests/phase1/` | The tests below |

## New tables

| Table | Purpose |
|---|---|
| `facilities` | JMS and GYM-S (Gymnasium Management Section). Item codes no longer have to encode this. |
| `items` | Replaces `inventory`. `id` is a uuid, so `item_code` is now a plain editable field (F4). It also has `on_hand` (ledger total), `is_active` (archive), type, cost and thresholds. |
| `stock_movements` | The ledger. Kinds: `OPENING`, `DELIVERY`, `ISSUE`, `RETURN`, `ADJUSTMENT`. Each row has `occurred_at` (when it happened) and `created_at` (when it was recorded), plus who did it and a reason. Adjustments need a reason. |
| `supply_requests` | One row per request, with a reference number (`FL-2026-000123`), requester details and status (`pending`, `issued`, `rejected` or `cancelled`). It's named this because the old `requests` table still exists. |
| `request_items` | One row per item. `qty_requested` is never overwritten. `qty_approved` is stored separately, with an optional reason (`only_available`, `allowed_limit` or `other` plus a note). It also holds `qty_returned`, `qty_lost` and `due_back` for borrowables. |
| `loan_returns` | One row per return event: how many came back, how many were lost or damaged, and a note. |
| `settings` | `allow_over_issue` (off) and `max_requests_per_hour` (5). The Settings page is Phase 2. |
| `open_loans` (view) | Borrowables currently out: who has them, how many, since when, due date, and whether overdue. |

## Functions (what the Phase 2 screens will call)

| Function | Who | What it does |
|---|---|---|
| `submit_request` | public page | Validates the items (active, one section, no duplicate lines, not more than on hand), applies a per-number hourly limit, and saves the request as pending. No stock moves. |
| `approve_and_issue` | admin | Takes a quantity for every line (0 leaves a line out), deducts stock with `ISSUE` rows, and marks the request issued, all in one step. Refuses: a request that isn't pending (double approval), not enough stock, archived items, all zeros, and more than requested unless Settings allows it and a reason is given. |
| `reject_request` | admin | Needs a reason. Pending requests only. |
| `cancel_request` | admin | For requests left pending (for example, the requester left). |
| `record_return` | admin | Borrowables only. Partial returns are allowed. Returned items go back into stock. Lost or damaged items need a note and stay out of stock. |
| `record_delivery` | admin | Adds stock. The date can be in the past, but not in the future. |
| `adjust_stock`, `set_stock_count` | admin | Corrections, with a required reason. A count records the difference. |
| `archive_item`, `restore_item` | admin | Hides an item from the request page and stops new issues of it. Its history stays. |
| `record_past_request` | admin | "Record past request" for outages (C16): requests that were handed out and written down on paper. They're saved as issued, dated when they really happened, with a required reason, and they record who entered them. **Stock:** a request dated after the cutover count deducts stock (ISSUE rows on the original date), because the items physically left after the count. One dated before the count is history only, because the count already reflects it. Before the cutover has run, the function refuses. |

Admins can still edit item details (code, description, unit, type, cost, thresholds) directly. They can't change `on_hand`, archive an item without the function, or delete an item. The request page (anon) can read only active items, and only the columns it needs (no cost).

## Cutover (C14): run on cutover day, not before

Applying the two migrations early is safe, because they only add objects. **Run the cutover scripts only on the day the Phase 2 screens go live.** Until then the app keeps writing to the old tables, so copying earlier would leave the new tables out of date. (The script refuses to run twice.)

1. Apply the Phase 1 migrations, if not already applied.
2. Run `phase1_cutover_1_prepare_counts.sql`. It lists every item with what the old system says.
3. Count the stock and fill `cutover_counts.counted` for **every** item (Table Editor). The script won't run with a blank.
4. Finish or reject any half-approved request groups in the old Inbox. The script stops and lists them.
5. Run `phase1_cutover_2_migrate.sql`. In one transaction it:
   - copies the items with the same codes. The facility comes from the `JMS`/`GYM-S-` prefix. **GYMS--016, GYMS--019 and GYMS--023 keep their code and type exactly, with no facility**, until GSO confirms where they belong.
   - groups old request rows by `request_group_id` into requests: approved becomes issued, pending stays pending, rejected stays rejected.
   - imports past deliveries and issues as ledger rows with their original dates.
   - adds one `OPENING` row per item so that `on_hand` equals the count. Past decreases were never recorded, so this row holds the difference. The ledger is exact from that moment.
   - closes borrowable loans issued before cutover, because the count already settles their stock.
   - saves the cutover time (`settings.cutover_at`), which `record_past_request` uses to tell the two cases apart.
   - checks itself: on_hand equals the count and the ledger total for every item, and the row counts match. If anything is off, it rolls back.

Dry run on the live data, with counts set to the current system stock: 94 items, 1 request, 6 movements. JMS141 gets a −4 opening, because 4 were delivered but the system shows 0.

## How it was tested

On the local PostgreSQL copy (live schema, live data and Phase 0 applied), all checks passed:

- **`03_phase1_checks.sql`, 15 groups.** The ledger can't be edited or deleted, even by the owner, and on_hand can't be set or go negative. Access was checked for the public page, a non-admin and the admin. Submit was checked for validation, rate limiting and not moving stock. Approve was checked for the one-step issue, a cut being recorded, `qty_requested` being kept, double approval, not enough stock leaving nothing changed, and the over-issue switch with a required reason. Also covered: reject and cancel; loans (issue, partial return, lost with a note, closed); deliveries, adjustments, counts, archive and restore, and renaming an item without losing its history. Past requests: before the count they're history only; after it they deduct stock dated on the original day; borrowables become a closed loan or an open loan; and refusals cover too little stock, no reason, a future date, and before cutover. At the end, on_hand equals the ledger total for every item.
- **`04_concurrency.sh`.** Two admin sessions at the same time. When both approve the same request, exactly one succeeds with one ISSUE row. When two requests compete for the last 6 units, exactly one succeeds and the other stays pending. If the row lock were ever missed, the `on_hand >= 0` check would still stop an overdraw.
- **`05_cutover_edge_cases.sh`.** It refuses to run with missing counts, a half-approved group, or a second time. It handles a mixed approved and rejected group, a pending group, a request with no group, a pre-cutover loan, a negative opening, the GYMS-- items, and reference numbers.
- **Phase 0 checks still pass** with Phase 1 applied.
- The same tests also pass with a **non-superuser table owner**, which is how Supabase is set up.
- I deliberately broke the double-approval guard and the over-issue switch, and the tests caught both.
- **`phase1_rollback.sql`** returns the database to exactly the Phase 0 state.

To run them: set up the Phase 0 test database (see [PHASE_0_SECURITY_FIXES.md](PHASE_0_SECURITY_FIXES.md)), apply all migrations, run both cutover scripts with `update cutover_counts set counted = system_stock` in between, then `psql -f supabase/local-tests/phase1/03_phase1_checks.sql` and `PSQL="psql -d <db>" supabase/local-tests/phase1/04_concurrency.sh`. `05_cutover_edge_cases.sh` needs a second database that has **not** been cut over.

## Decisions and open points

- **D6 (loans on SSMI/RIS) is still open, so `close_month` and `monthly_closing` are not built.** The ledger records everything a report will need: issues and returns are separate rows tied to the loan line. Phase 3 can count loans any way GSO decides without changing the ledger.
- **GYMS-- items:** left as they are (see above). Once GSO answers, assigning a facility or type is a one-line admin edit.
- **What does JMS stand for?** The facility's name is a placeholder ("JMS"); rename it in `facilities`.
- **Past requests (outage backfill)** follow your rule: a past request deducts stock unless it's dated before the cutover count. One limit: if a *later* stock count (`set_stock_count`) already included an outage, enter that outage before the count. Otherwise it's deducted twice. The admin form is Phase 2.
- **Rules still kept in the request page, not the database:** faculty see JMS items and students see GYM-S items, and the office-staff item list. Both move into Settings in Phase 2 (C15).
- **Rate limit:** 5 requests per hour per student number or contact number. Change it in `settings`.
- **Realtime** for the new Inbox (`supply_requests`) is added in Phase 2 with the screen.
- **Free tier:** no extensions or background jobs. It's 7 small tables, a few triggers, and functions that run only when called.

## How to apply (after review)

Same as Phase 0: `supabase db push`, or paste `phase1_apply_all.sql` (project files) into the SQL editor, or ask Claude to apply it. Phase 0 must be applied first.
