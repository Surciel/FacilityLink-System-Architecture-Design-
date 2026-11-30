# Phase 2: the app screens use the ledger

*Prepared 2026-11-30, on top of Phases 0 and 1. **Not applied to the live database, not deployed.** Builds C8, C9, C11, C15 and C16 from [SYSTEM_ASSESSMENT_AND_ROADMAP.md](SYSTEM_ASSESSMENT_AND_ROADMAP.md).*

## In one paragraph

Every screen except Analytics now works through the Phase 1 ledger. Each one talks to the database **only through functions** (`supabase.rpc`), and the database checks who is calling. The request page no longer decides which items someone may request. The database does, from **Settings**. The admin screens sit inside **one shared layout with one admin check** (`is_admin()` on the server; nothing is stored in localStorage). The Inbox **pages on the server**, so it no longer stops at 500 rows. New screens: **Lent out** (returns), **Record past request** (outage paper slips) and **Settings**.

## What changed on each screen

| Screen | Now |
|---|---|
| Request page (`/`) | Items come from `list_requestable_items`. Students see GYM-S items; faculty and staff see JMS items. Office staff see only the items flagged "office staff may request" (the old hard-coded list of 8). Colleges and offices come from Settings. Submit calls `submit_request`, which checks everything again, and the requester gets a **reference number** (`FL-2026-000123`). The item-code box now takes the whole code (codes like `JMS063A` used to be impossible to type). Works over plain HTTP on the campus LAN, because ids are made in the database. |
| Sign-in | Asks the database `is_admin()` instead of reading `profiles` from the browser. |
| Admin layout | One header, sidebar, guard and sign-out for every admin screen (C11). A pending-requests badge that updates live. A menu drawer on phones. |
| Dashboard | Pending (and how many are from before today), issued today, lent out and overdue, items and low stock, and the latest requests. Updates live. |
| Inbox | Tabs (Pending, Issued, Rejected, Cancelled, All), search across name, ref no, item, department and student no., oldest/newest, 20 per page, paged on the server (C8). **Approve & issue** opens one dialog: a quantity for each item (defaults to what's on hand), an optional reason when it differs, a note, and a due-back date for borrowables. It can't go over stock. **Reject** needs a reason. **Cancel** is for requests nobody came back for. New requests appear by themselves. |
| Inventory | Search and filter by section, type and low stock. Shows archived items on request. Per item: **Edit** (code, description, unit, section, type, cost, reorder and critical levels, the office-staff flag), **Delivery**, **Adjust** (reason required), **Stock count**, **History** (every movement) and **Archive/Restore**. **Add item** takes a starting count, which is saved as the opening balance. You can add a unit from the item form. Stock on hand can't be typed in. The type can't change while some are lent out. |
| Lent out (new) | Every borrowable not fully back: who has it, how many, since when, and the due date. Overdue ones are first and shown in red. **Return** records what came back (back into stock) and what was lost or damaged (needs a note). Partial returns are allowed. |
| Record past request (new, C16) | For paper slips from an outage. Enter when the items went out, why it's late, who took them and what. The page tells you before saving whether it will **deduct stock** (after the cutover count) or be **history only** (before it), following your rule. It's saved as issued, marked "Recorded later". |
| Settings (new, C15) | Over-issue switch (off), requests per hour (5), the college list, the office list, and which departments may request every item ("Utility worker"). Shows the section each requester type uses and the cutover time, read-only. |
| Analytics | **Unchanged.** It still reads the old tables (`requests`, `inventory`, `inventory_history`), so after cutover it would show stale numbers. Moving it is Phase 3 (and part of it waits on D6). It now sits inside the shared layout. |

## Database changes (`20261130140000_phase2_app_api.sql`)

- `items.office_staff_may_request` (the 8 old items are flagged by the migration and by the cutover script, whichever runs second).
- Settings rows: `colleges`, `offices`, `full_access_departments`, `facility_by_requester_type` (faculty → JMS, student → GYM-S).
- `submit_request` now enforces those rules (section, department needed for faculty, office-staff items).
- Read functions for the screens: `get_request_form_options`, `list_requestable_items` (public); `admin_dashboard`, `admin_list_requests` (paged), `admin_get_request`, `admin_list_items`, `admin_item_movements`, `admin_list_units`, `admin_list_facilities`, `admin_list_open_loans`, `admin_get_settings` (admin only).
- Write functions: `save_item`, `admin_add_unit`, `admin_update_setting` (validated; the cutover time and the section mapping can't be changed here).
- Direct `INSERT`/`UPDATE` on `items` is taken away from signed-in users; `save_item` replaces it.
- `supply_requests` is added to Supabase Realtime for the live Inbox. RLS still applies, so only admins get the events.

Rollback: `supabase/rollback/phase2_rollback.sql` returns the database exactly to the Phase 1 state (checked by comparing policies, privileges, column grants, function bodies and settings before and after).

## How it was tested

- **SQL checks** (`supabase/local-tests/phase2/03_phase2_checks.sql`, 10 groups). Who sees which items (55 for utility, 8 for office staff, 36 for students, none of the GYMS-- items). Submit refuses the wrong section, office staff asking for utility items, and faculty without a department. Public and non-admin callers are refused by every admin function, and they can't write to items directly. Inbox paging, sort, search and status filters. Dashboard numbers. Settings are saved and bad values refused. Items: starting count, duplicate codes and descriptions refused, rename, type locked while lent out, and the GYMS-- items kept with no section. On hand equals the ledger total.
- **Phase 0 and Phase 1 checks still pass** with Phase 2 applied, including concurrency and the cutover edge cases. Two Phase 1 tests were updated: faculty now give a department, and direct item updates are refused.
- **Type check** of all new and changed screens (`npx tsc -p tsconfig.json`, strict) and a **production build**.
- **End-to-end in a real browser** (Playwright, 30 checks) against a local copy of the live data with all migrations and the cutover applied. A small local stand-in for the Supabase API ran the real database functions (`supabase/local-tests/phase2/e2e/`). It covered:
  - a student submitting (gets a ref no.) and office staff seeing 8 items;
  - signed-out and non-admin users being kept out, and nothing stored in localStorage;
  - Inbox paging (26 requests over 2 pages), search, approve & issue with a cut and a due date (stock goes down), the over-stock block, reject with a reason, cancel;
  - a partial return, then a lost item with a note, closing the loan;
  - adding an item with a starting count, editing code, type and cost, a delivery, an adjustment, a count, history, archive and restore;
  - past requests before and after the cutover;
  - Settings changes reaching the request page; Analytics still opening; no sideways scroll at phone width; no page errors;
  - that **no new screen reads or writes a table directly**: only function calls.
- Not tested locally: **Realtime** (live Inbox updates). The stand-in has no realtime server. Check it once on Supabase.

## Before going live

1. Review, then apply Phase 0, Phase 1 and Phase 2 migrations (in that order).
2. Deploy the new app build.
3. On the same day: physical count and cutover (see [PHASE_1_STOCK_LEDGER.md](PHASE_1_STOCK_LEDGER.md)).
4. **Analytics:** until Phase 3, its reports come from the old tables and won't include anything issued after cutover. Either do Phase 3 before the cutover, or agree not to rely on Analytics for that gap.

## Open points (unchanged)

- D6 (loans on SSMI/RIS): still waiting on GSO. Nothing here decides it.
- GYMS--016/019/023: kept as they are, with no section, so they don't appear on the request page. Assigning a section is one Edit in Inventory once GSO answers.
- "JMS" is still a placeholder name. Rename it in `facilities`.
- The office list is still the placeholder list, but it's now editable in Settings.
