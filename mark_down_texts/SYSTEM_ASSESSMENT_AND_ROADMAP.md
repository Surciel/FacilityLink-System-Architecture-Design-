# FacilityLink: System Integrity Assessment & Roadmap

*Assessed: 2026-11-29, at commit `2ff44da` (main).*
*Scope: core functions only (requests, approval, stock, reports, security, data model). New features come after this.*

---

## 1. Verdict

FacilityLink works as a **prototype with a good UI**: requesters can submit, admins can approve, stock levels show, and the PLM report formats (SSMI, RIS, procurement) are already laid out. It is **not yet reliable enough to be the office's official record** of inventory.

The problems are in the foundation, not the screens:

1. **Stock is one editable number with no history.** Five different screens overwrite it from the browser, using values that may already be out of date. Decreases leave no trace, so stock can't be audited or reconciled.
2. **Business rules run in the browser, not the database.** Approving a request, restocking or renaming an item are several separate writes with no transaction. A failure halfway leaves the data half-changed, and some errors are never checked.
3. **Access control can't be verified.** The admin check exists only in the browser. Whether the public key can modify data depends on database rules (RLS) that aren't stored anywhere in the repo.
4. **The reports disagree with each other.** Some count pending and rejected requests as issued and others don't, and the monthly snapshot can erase its own data.

**Recommendation: a targeted revamp of the data layer.** Move the rules into PostgreSQL as transactional functions over an append-only stock ledger, lock it down with RLS, then rewire the existing UI to call those functions. Most of the UI can stay. Details are in sections 5 and 6.

---

## 2. How the system works today (as-built)

### Architecture

```
 Request device (browser)          Admin device (browser)
 UserRequestPage  "/"              Dashboard / Inbox / Inventory / Analytics  "/admin/*"
        │                                   │
        │  supabase-js + public anon key    │  supabase-js + anon key + admin session
        └───────────────┬───────────────────┘
                        ▼
              Supabase (hosted PostgreSQL)
      PostgREST API · Realtime · Auth · (RLS: unknown, not in repo)
```

There is **no backend of your own**. All business logic is in the React pages, and the browser writes to tables directly. In this setup the database's RLS policies and SQL functions *are* the backend. Right now they hold almost none of the logic.

### Real database schema (rebuilt from the code)

> `DATABASE_SCHEMA.md` and `src/lib/supabaseFigma.ts` describe a **different, older design** (UUID ids, `request_items`, `stock_movements`). The code does not use it. The diagram below shows what the code actually reads and writes. The live project could not be inspected (see F12).

```mermaid
erDiagram
    units ||--o{ inventory : "unit_id"
    inventory ||--o{ requests : "item_no"
    inventory ||--o{ deliveries : "item_no"
    inventory ||--o{ inventory_history : "item_no"
    profiles }o--|| auth_users : "user_id"

    units { uuid pkid PK
            text name }
    inventory { text item_no PK "JMS010A / GYM-S-010A"
                text description
                uuid unit_id FK
                int remaining_stock "single mutable number"
                int critical_stock
                int stock_threshold
                numeric unit_cost "not editable in UI"
                text item_type "consumable|borrowable, not editable in UI" }
    requests { uuid pkid PK
               uuid request_group_id "groups items, no parent table"
               text item_no FK
               int quantity_requested
               text requested_by
               text requester_type
               text requester_info "student no. OR phone no."
               text department
               text status "pending|approved|rejected"
               timestamptz created_at "set by the browser" }
    deliveries { text item_no FK
                 int quantity_delivered
                 date delivery_date }
    inventory_history { text item_no FK
                        text period_label "free text, unique with item_no"
                        int stock_on_hand
                        int total_qty_issued
                        int week1_to_week4
                        text item_type
                        numeric unit_cost }
    profiles { uuid user_id FK
               text access_role "admin" }
```

There is one RPC, `adjust_request_quantity`, which the code calls but treats as optional.

### Every place that changes stock

| # | Where | What it does | Logged? |
|---|-------|--------------|---------|
| 1 | Approve request ([InboxPage.tsx:301-349](../src/app/pages/InboxPage.tsx#L301-L349)) | reads stock, subtracts in browser, writes back | no movement record; request status only |
| 2 | Edit approved qty ([InboxPage.tsx:395-512](../src/app/pages/InboxPage.tsx#L395-L512)) | applies delta in browser | no |
| 3 | Restock ([InventoryPage.tsx:628-683](../src/app/pages/InventoryPage.tsx#L628-L683)) | inserts delivery, then writes `old + amount` | delivery row |
| 4 | Quick ± adjust ([InventoryPage.tsx:686-731](../src/app/pages/InventoryPage.tsx#L686-L731)) | writes `old ± n` | increases logged as fake "deliveries"; decreases not logged |
| 5 | Edit item modal ([InventoryPage.tsx:511-536](../src/app/pages/InventoryPage.tsx#L511-L536)) | overwrites stock with typed value | same as #4 |

---

## 3. Findings

Severity: **Critical** = data loss/corruption or security hole · **High** = wrong numbers in normal use · **Medium** = design weakness that will bite as usage grows · **Low** = maintainability.

### Critical

**F1: Authorization exists only in the browser.**
Admin pages check `localStorage.facility_link_role === "admin"` plus a session ([Dashboard.tsx:50-64](../src/app/pages/Dashboard.tsx#L50-L64), repeated in each page). Every query uses the public anon key that ships in the JS bundle. What that key can actually do is decided by RLS policies, and none are stored in the repo.
- If RLS is off or permissive, anyone can open the browser console and change stock, approve requests, or delete items.
- If anon can `SELECT` from `requests`, then names, student numbers and phone numbers are public. That is personal data under the Data Privacy Act of 2012.

**F2: Stock updates overwrite each other.**
All five write paths in the table above do *read → compute in browser → write the result*. Restock and quick-adjust use the value from when the page last loaded ([InventoryPage.tsx:661](../src/app/pages/InventoryPage.tsx#L661), [:690](../src/app/pages/InventoryPage.tsx#L690)). Two operations close together (two tabs, an approval during a restock, fast ± clicks) silently lose one update.

**F3: There is no stock ledger.**
Stock decreases from edits and quick-adjust leave no record. Corrections that increase stock are written as "deliveries". Approvals change stock without recording the movement. Nobody can answer "why is stock 12 and not 20?", and the reports have no reliable source to compute from.

**F4: Multi-step operations aren't atomic.**
- **Approve:** stock updates run in a `Promise.all` and their errors are never checked, because supabase-js returns errors instead of throwing them. Then status is set to approved. A failed stock write still shows "approved and stock updated."
- **Restock:** the delivery is inserted first and stock updated second. If the second write fails, deliveries and stock disagree.
- **Rename item ID** ([InventoryPage.tsx:413-509](../src/app/pages/InventoryPage.tsx#L413-L509)): migrates 4 tables from the browser. If it fails halfway, the "rollback" deletes the new inventory row while other tables already point to it. That either fails or, if the foreign keys cascade, deletes those records.

**F5: Deleting an item destroys history.**
[InventoryPage.tsx:582-613](../src/app/pages/InventoryPage.tsx#L582-L613) hard-deletes every request, delivery and history row for the item. Past reports change after the fact.

### High

**F6: The monthly snapshot can erase its own data and mislabels items.** ([AnalyticsPage.tsx:1416-1460](../src/app/pages/AnalyticsPage.tsx#L1416-L1460))
- It upserts with `week1-4 = 0` and `total_qty_issued = 0`, so capturing again in the same month resets any filled-in numbers to zero.
- It reads `item_type` without selecting that column, so **every item is saved as "consumable"**. Borrowables then show up in the wrong series of the trend chart.
- Nothing in the code ever fills `week1-4` or `total_qty_issued`. Unless a database trigger exists outside the repo, **historical SSMI reports always show zero issued.** *(Verify in Supabase → Database → Triggers.)*
- "Opening balance … securely locked" is not true: nothing prevents overwriting.

**F7: Reports disagree on what counts as "issued."**
These count **pending and rejected** requests as if they were issued:
- Top requested items ([:645-650](../src/app/pages/AnalyticsPage.tsx#L645-L650))
- Request velocity ([:1121-1138](../src/app/pages/AnalyticsPage.tsx#L1121-L1138))
- Weekly request count ([:460-468](../src/app/pages/AnalyticsPage.tsx#L460-L468))
- **RIS for the current month** ([:1800-1811](../src/app/pages/AnalyticsPage.tsx#L1800-L1811)). This is an official issue slip that can list rejected requests.

Burn rate counts approved only ([:967-971](../src/app/pages/AnalyticsPage.tsx#L967-L971)). The Dashboard's "Completed today" counts requests *created* today, whatever their status ([Dashboard.tsx:251-264](../src/app/pages/Dashboard.tsx#L251-L264)).

**F8: RIS weekly ranges drop the last day of each week.**
The end date is midnight at the *start* of the last day, and the query uses `.lte` against it ([AnalyticsPage.tsx:1797-1804](../src/app/pages/AnalyticsPage.tsx#L1797-L1804)). Requests on the 8th, 15th, 22nd and month-end are left out.

**F9: The request lifecycle is incomplete.**
- Stock is deducted the moment a request is approved. Nothing records that the items were actually released or picked up.
- There is **no return flow for borrowable items**, so borrowed stock never comes back and "utilization" can't be measured.
- Rejections have no reason attached.

**F10: A request can be approved twice.**
The approve function never checks the database status; the UI only hides the button. Two tabs, or two admins, can approve the same request and deduct stock twice. In quantity edit, if the RPC refuses the change, the code falls back to doing it client-side anyway ([InboxPage.tsx:426](../src/app/pages/InboxPage.tsx#L426)).

**F11: Older pending requests silently disappear from the Inbox.**
The Inbox loads the newest 500 *rows*, which are items rather than requests, and approved rows count toward that limit ([InboxPage.tsx:252-260](../src/app/pages/InboxPage.tsx#L252-L260)). Once history passes 500 rows, older pending requests stop appearing, with no warning.

**F12: Hosting availability.**
The Supabase project in `.env` **doesn't resolve in DNS** (checked 2026-11-29; supabase.com itself was reachable). It is paused, deleted, or `.env` points to an old project. Free-tier projects pause after a period of inactivity, which for a school office means semester breaks. There are no backups under the team's control.

**F23: Changing a quantity in the Inbox loses the original and can corrupt stock.**
The admin can edit quantities from the card or the details panel ([InboxPage.tsx:979-990](../src/app/pages/InboxPage.tsx#L979-L990), [:1074-1121](../src/app/pages/InboxPage.tsx#L1074-L1121), logic at [:381-553](../src/app/pages/InboxPage.tsx#L381-L553)). Problems:
- **The original amount is overwritten.** `quantity_requested` is replaced with the new number. The original is kept only in browser memory for the Undo button, so after a refresh there's no record that the request was cut. Reports show the reduced number as if that's what was asked for.
- **Undo corrupts stock on approved requests.** Reducing an approved request from 10 to 6 puts 4 back into stock. Undo then sets the quantity back to 10 **without taking those 4 out again**, so stock ends up 4 too high ([:514-523](../src/app/pages/InboxPage.tsx#L514-L523)).
- **Edits are allowed after approval** and change stock with an unrecorded delta. Under the confirmed flow (D2) the items have already been handed over by then, so this is really a return or a correction.
- **Quantities can be raised above the request**, not only lowered.
- **An item can't be set to 0.** To leave out one out-of-stock item, the admin has to reject the whole request.
- **The optional `adjust_request_quantity` RPC isn't in the repo.** When it returns nothing, the code treats that as success.

### Medium

**F13: Data model weaknesses.**
- `requests` is flat: one row per item, with requester details copied onto every row. `request_group_id` has no parent table.
- `item_no` is the primary key *and* encodes the facility (`JMS…` vs `GYM-S-…`). That is why a rename needs a 4-table migration, and why facility filters are string matches (`ilike 'JMS%'`).
- `requester_info` holds a student number for students and a **phone number** for faculty.
- `created_at` is sent by the browser after a manual Manila-time conversion ([UserRequestPage.tsx:584-602](../src/app/pages/UserRequestPage.tsx#L584-L602)). It is wrong on any device not set to Philippine time, and it can be faked.
- Requesters get no reference number to follow up with.

**F14: Requester identity isn't verified and there's no spam protection.**
Anyone can submit under any name or student number, as often as they like.

**F15: Business settings are hardcoded.**
- PDF signatory names and designations ([AnalyticsPage.tsx:1718-1731](../src/app/pages/AnalyticsPage.tsx#L1718-L1731), [:2041-2050](../src/app/pages/AnalyticsPage.tsx#L2041-L2050), [:2279-2288](../src/app/pages/AnalyticsPage.tsx#L2279-L2288))
- College and office lists, typed out separately in two files ([AnalyticsPage.tsx:231](../src/app/pages/AnalyticsPage.tsx#L231), [UserRequestPage.tsx:915](../src/app/pages/UserRequestPage.tsx#L915)). The office names look like placeholders ("Marketing Department", "IT Department").
- `OFFICE_ALLOWED_ITEMS`, the 8 item codes non-utility staff may request ([UserRequestPage.tsx:63](../src/app/pages/UserRequestPage.tsx#L63))
- Facility prefixes

`item_type` and `unit_cost` drive the reports but **can't be set from the Inventory page**. The Inventory "category" filter actually filters by unit.

**F16: Items without a unit are invisible.**
The inventory list uses `units!inner(...)` ([InventoryPage.tsx:220](../src/app/pages/InventoryPage.tsx#L220)), which drops any item with no unit set.

**F17: The database isn't reproducible.**
The repo has no migrations, RLS or function definitions, and the schema docs are outdated. If the Supabase project is lost, the database has to be rebuilt by hand.

**F21: Official document numbers never change.**
Every RIS prints `RIS No.: YYYY-MM-001` ([AnalyticsPage.tsx:1885](../src/app/pages/AnalyticsPage.tsx#L1885), [:2178](../src/app/pages/AnalyticsPage.tsx#L2178)). Every SSMI prints `No. GS0<facility>-YYYY-02` ([:1580](../src/app/pages/AnalyticsPage.tsx#L1580)). Different slips end up with the same number.
*Deferred (team decision, 2026-11-29): RIS numbering stays as it is for now.*

**F22: The outage backfill (unmerged branch) has design problems.**
See section 8.

### Low (engineering)

**F18: Duplication and file size.**
Sidebar, auth guard and logout are copy-pasted in 4 pages. About 10,000 lines sit in 6 page files (Analytics alone is 3,262). `src/app/routes.ts` is dead code and imports a missing `AdminLayout`.

**F19: No type-checking and no tests.**
There is no `tsconfig.json`, and Vite strips types without checking them.

**F20: Dead code, unused packages and repo clutter.**
- `supabaseFigma.ts`, `mockData.ts` and all ~48 `components/ui/*` are unused.
- `@mui`, `@emotion`, `react-dnd`, `react-slick` and `motion` are unused.
- The main bundle is 1.5 MB.
- `dist/` is committed.
- The README is Create React App boilerplate.
- `.env` contains unused `VITE_ADMIN_USERNAME`/`VITE_ADMIN_PASSWORD`. Any `VITE_` variable ends up in the public bundle once code reads it.

---

## 4. Can it work as a standalone inventory and request system?

| Capability | Today | Needed to be "solid" |
|---|---|---|
| Item master (items, units, thresholds) | ✅ works | editable type/cost/facility; archive instead of delete |
| Request submission | ✅ works | server-side timestamps, reference no., validation, rate limit |
| Approve / reject | ⚠️ works, unsafe | one atomic server-side operation, reject reason |
| Stock accuracy under concurrent use | ❌ | row-locked transactions |
| Audit trail ("why is stock X?") | ❌ | append-only stock ledger |
| Deliveries / restock | ⚠️ partial | delivery = ledger entry; corrections separate |
| Issue at handover | ⚠️ approval deducts stock but records nothing about who issued | approve-and-issue records who issued what, and when |
| Borrow and return | ❌ | loans, return recording (partial, lost/damaged), currently-lent-out list |
| SSMI / RIS / procurement reports | ⚠️ exist, unreliable | computed from ledger, locked monthly close |
| Access control | ❓ unverifiable | RLS in repo, admin check in DB |
| Backups / recovery | ❌ | scheduled dumps, reproducible schema |
| Two admins at once | ❌ | follows from the transactional design |

**The UI and report layouts are a good base. The data layer needs to be rebuilt.**

---

## 5. Proposed changes

Each change lists the findings it fixes.

**C1: Put the database in the repo** *(F17)*
Add a `supabase/migrations/` folder containing the schema, RLS policies, functions and seed data. The database becomes reproducible and reviewable in pull requests. Start by dumping the current live schema, once the project is reachable again.

**C2: Lock down access with RLS** *(F1, F14)*
- **anon (request device):** `SELECT` on active items (only the needed columns) and `EXECUTE submit_request`. Nothing else.
- **admin:** `is_admin()` checks `profiles.access_role` for `auth.uid()`.
- **Stock and request tables:** no direct `INSERT`/`UPDATE`/`DELETE` from any client. Writes go only through functions (C4).

A minimal version of these policies can go on the *current* tables right away, before the revamp.

**C3: New schema** *(F2, F3, F5, F9, F13, F15, F16)*

```mermaid
erDiagram
    facilities ||--o{ items : ""
    units ||--o{ items : ""
    items ||--o{ stock_movements : ""
    requests ||--o{ request_items : ""
    items ||--o{ request_items : ""
    request_items ||--o{ stock_movements : "issue/return"
    departments ||--o{ requests : ""
    items ||--o{ monthly_closing : ""

    items { uuid id PK
            text item_code UK "JMS010A, editable, display only"
            uuid facility_id FK
            uuid unit_id FK
            text item_type "consumable|borrowable"
            numeric unit_cost
            int on_hand "maintained by trigger, CHECK >= 0"
            int critical_stock
            int stock_threshold
            bool is_active "archive, never delete" }
    stock_movements { uuid id PK
                      uuid item_id FK
                      int qty_change "+ in / - out"
                      text kind "DELIVERY|ISSUE|RETURN|ADJUSTMENT"
                      uuid request_item_id FK "nullable"
                      text reason "required for ADJUSTMENT"
                      uuid performed_by
                      timestamptz created_at "default now()" }
    requests { uuid id PK
               text ref_no UK "FL-2026-000123"
               text requester_name
               text requester_type
               text student_no
               text contact_no
               uuid department_id FK
               uuid facility_id FK
               text status "pending|issued|rejected|cancelled"
               text reject_reason
               uuid reviewed_by
               timestamptz requested_at "original date, differs only for backfill"
               bool is_backfill
               text backfill_reason
               uuid entered_by "admin who typed in a backfill"
               timestamptz created_at "default now(), when entered" }
    request_items { uuid id PK
                    uuid request_id FK
                    uuid item_id FK
                    int qty_requested
                    int qty_approved "0 to qty_requested; higher only if the setting allows"
                    text qty_reason "optional; required when above qty_requested"
                    int qty_returned "borrowables only"
                    int qty_lost "borrowables: lost or damaged, never returns to stock"
                    date due_back "borrowables: optional expected return date" }
    monthly_closing { date period PK
                      uuid item_id PK
                      int opening
                      int deliveries
                      int issued_w1_to_w4
                      int closing
                      numeric unit_cost
                      timestamptz locked_at }
```

Also add:
- `facilities`, `units`, `departments`, and a `settings` table for signatories and the allowed-items policy.
- An `open_loans` view: borrowable request items where `qty_approved > qty_returned + qty_lost`. A loan doesn't need its own status, because it's open until everything is accounted for.

**C4: Business rules as PostgreSQL functions** *(F2, F4, F10)*
- **Functions:** `submit_request`, `approve_and_issue`, `reject_request(reason)`, `cancel_request`, `record_return(request_item, qty_returned, qty_lost, note)`, `record_delivery`, `adjust_stock(reason)`, `archive_item`, `close_month`. Approved quantities are passed into `approve_and_issue`, so there is no separate quantity-edit function and no edits after issue (F23).
- **How each one runs:** a single transaction that locks the affected item rows with `SELECT … FOR UPDATE`, checks the current status, writes ledger rows, and returns a clear error.
- **What the browser does:** calls `supabase.rpc(...)` and nothing else.

**C5: Archive instead of delete** *(F5)*
Items are deactivated, never removed. History stays intact.

**C6: Complete request lifecycle** *(F9)*
Confirmed flow (D2, D3, D4):

1. **Request:** the requester submits at the request device. Status is `pending`.
2. **Review:** the admin opens it in the Inbox.
   - **Approve & issue:** the admin sets the quantity to give per item (`qty_approved`). Stock is deducted with `ISSUE` movements, and who issued it and when is recorded. Status becomes `issued`. **Only then are items handed over.**
   - **Quantity rules (F23):**
     - `qty_requested` is never overwritten, so the record always shows what was asked for and what was given.
     - **Reducing (the normal case):** reviewing is GSO's job, so the admin first agrees the lower amount with the requester at the counter, then approves it. `0` leaves one item out without rejecting the rest of the request. An optional quick-pick reason: *Only this amount is available*, *Allowed limit for this item*, or *Other* (with a typed note).
     - **Issuing more than requested:** GSO doesn't do this, so it is **off by default**. A Settings switch (C15) turns it on, and when it's on, every increase needs a reason. `approve_and_issue` enforces this, so the rule can't be bypassed from the browser.
     - No quantity edits after `issued`. Corrections go through **Return** (borrowables) or **Adjust stock with a reason**.
   - **Cuts become useful data:** an item cut with reason *Only this amount is available* is demand GSO couldn't meet. The procurement report can show it (C7).
   - **Reject:** a reason is required. Status becomes `rejected`.
3. **Borrowables:** issuing a borrowable opens a loan, which appears in a **Currently lent out** list (who has it, how many, since when, optional due date, overdue highlighted).
4. **Return:** the admin records what came back. Partial returns are allowed.
   - Returned quantity goes back into stock with a `RETURN` movement.
   - Lost or damaged quantity is recorded on the loan with a note, and stays out of stock.
   - The loan closes when everything is accounted for.
5. **Housekeeping:** requests still `pending` from earlier days (for example, the requester left) are flagged on the Dashboard for the admin to cancel.

The two kinds of items behave differently in stock and reports:

| | Consumable | Borrowable |
|---|---|---|
| Stock at issue | goes down for good | goes down until returned |
| "Owned" count | = on hand | = on hand + currently lent out |
| Utilization (Analytics) | burn rate | lent out ÷ owned |

**C7: Reports computed from the ledger** *(F6, F7, F8, F15)*
- Use one SQL definition of "issued".
- Compute week buckets (1-8, 9-15, 16-22, 23-end) in SQL using `Asia/Manila`.
- `close_month` writes `monthly_closing` once and refuses to overwrite a locked month.
- Read signatories from `settings`.
- Self-check every month: `opening + deliveries − issued + returns ± adjustments = closing`.
- How borrowable loans appear on SSMI and RIS is still open (D6).
- The procurement summary adds **unmet demand**: requested minus given, for items cut because *Only this amount is available*. It shows what to buy more of, beyond items that are merely low on stock.

**C8: Server-side Inbox paging** *(F11)*
Query by status, with pending first, and use real pagination instead of "latest 500 rows."

**C9: Request device improvements** *(F13, F14, F21)*
- Requesters won't look up status (D4). Each request still gets an internal reference number so the admin can find it. RIS numbering stays as it is (F21, deferred).
- Validate the student number format.
- Rate-limit inside `submit_request` (for example, max N requests per student number per hour).

**C10: Hosting decision, backups, uptime** *(F12)*
See section 7.

**C11: Front-end restructure** *(F18)*
- One `AdminLayout` with a single auth guard that uses the session plus an `is_admin()` RPC, not localStorage.
- A `src/lib/api/` layer that wraps the RPCs.
- DB types generated with `supabase gen types`.
- Large pages split into components.
- Admin routes lazy-loaded.

**C12: Type-checking and tests** *(F19)*
- Add `tsconfig.json` and run `tsc --noEmit` in the build.
- **SQL tests for the functions** give the most value: concurrent approvals, insufficient stock, double approval, locked month.
- A few unit tests for `forecastUtils`.

**C13: Cleanup** *(F17, F20)*
- Delete `routes.ts`, `supabaseFigma.ts`, `mockData.ts`, the unused `ui/` components and the unused packages.
- Add `dist/` to `.gitignore`.
- Remove `VITE_ADMIN_*`.
- Write a real README.
- Replace `DATABASE_SCHEMA.md` with documentation generated from the migrations.

**C14: Data migration and cutover** *(F3)*
Move the current data into the new schema:
- `inventory` → `items`
- each `request_group_id` → one `requests` row plus its `request_items`
- `deliveries` → `DELIVERY` movements
- approved requests → `ISSUE` movements

**Important:** past decreases were never recorded, so exact history can't be rebuilt. **Do a physical stock count on the cutover date** and record it as an opening `ADJUSTMENT` per item. The ledger is exact from that day forward.

**C15: Admin Settings page** *(F15, F21)*
Move the values that change during the system's life out of the code and into a `settings` table with an admin screen:
- **Editable:** signatories, and the college and office lists. The real PLM office list isn't confirmed yet. Once this page exists, GSO can enter it whenever it's ready, with no code change.
- **Not for now:** document number formats (F21, deferred).
- **Per-item checkbox** on the Inventory page: "Office staff may request" (replaces `OFFICE_ALLOWED_ITEMS`).
- **Switch:** "Allow issuing more than requested". **Off by default.** When it's on, each increase needs a reason.
- **Stays in code:** the university header text and the form's week ranges, which only change if the form itself changes.

**C16: Outage backfill, done safely** *(F22)*
A "Record past request" form on the **admin** side (not the request device), built on `submit_request` with `is_backfill = true`:
- Required: original date, reason, items. The admin's identity is recorded automatically.
- Saved directly as `issued`, because the items were already handed over.
- Reports group by `requested_at`, so the entry counts in the week and month it actually happened.

---

## 6. Roadmap

No new features until Phase 3 is done. Sizes are relative (S, M, L), not day estimates.

### Phase 0: Stabilize and secure *(S-M)*
- Restore or confirm the Supabase project, then dump the live schema, triggers and policies into the repo (C1).
- Apply minimal RLS to the current tables (C2-lite) and remove `VITE_ADMIN_*`.
- **Do not merge the backfill branch as it is** (section 8).
- Start the campus server setup (section 7): get permission from campus IT, pick the machine, try a self-hosted install on it.
- **Done when:** the anon key cannot `UPDATE`/`DELETE` any table (tested from a browser console), the schema is in git, and a test install on the campus machine works from both devices.

### Phase 1: Rebuild the data core *(L, the main revamp)*
- New schema (C3), transactional functions (C4), archive (C5), lifecycle with borrowable loans and returns (C6).
- SQL tests for every function (part of C12).
- Migration script, plus a dry run on a copy of the data (C14).
- **Done when:** no client code writes to stock or request tables directly, every stock change has a ledger row, and the concurrency and double-approval tests pass.

### Phase 2: Rewire the UI and restructure *(M)*
- `AdminLayout`, the API layer and generated types (C11).
- Inbox paging (C8), request device improvements (C9).
- UI for approve-and-issue, return recording, the currently-lent-out list, adjustment-with-reason, and editing item type and cost.
- Settings page (C15), admin backfill form (C16).
- **Done when:** every page goes through `src/lib/api`, there is one auth guard, and the old direct `.from(...).update(...)` calls are gone.

### Phase 3: Make reports correct *(M)*
- Ledger-based SSMI, RIS and procurement reports, `close_month`, and settings-driven signatories (C7).
- **Done when:** for one real test month, the SSMI totals equal the ledger totals and the closing balance equals the physical count.

### Phase 4: Harden and hand over *(S-M)*
- Cleanup (C13), `tsc` in the build, bundle splitting.
- Automated backups and a tested restore (C10).
- Setting up the request device as a kiosk.
- Admin user guide and handover notes.
- **Then:** new features.

**Why this order:** Phase 0 is cheap and closes the biggest hole. Phase 1 comes before the UI work because every page has to be rewired to the new functions anyway, and polishing the UI first would be wasted effort.

### Decisions the team needs to make

| ID | Question | Status |
|---|---|---|
| D1 | Cloud-hosted or on the campus network? | **Decided: campus network.** Requirements in section 7. |
| D2 | Does stock leave at **approval** or at **release**? | **Decided: one step.** The admin reviews and approves first, then items are handed over. Stock is deducted at approval (C6). |
| D3 | Does GSO lend items that come back (borrowables)? | **Decided: yes.** Loans and returns are in Phase 1 (C6). |
| D4 | Should requesters be able to check their request status? | **Decided: no.** Items are handed over right after approval. |
| D5 | Which settings must the office be able to edit themselves? | **Proposed:** C15. RIS numbering stays as it is; the office list will be supplied later. |
| D6 | How should borrowable loans appear on SSMI and RIS (counted as issued, listed separately, or left out)? | **Open.** No longer blocks anything: Phase 3 prints the status quo and the answer is one setting (`src/lib/reports/loanPolicy.ts`; see PHASE_3_REPORTS.md, "D6 gap"). |
| D7 | Build the monthly close now or after D6? | **Decided (2026-12-02): now.** It stores raw per-item figures, which don't depend on D6. |
| D8 | What happens to an entry dated inside a closed month? | **Decided (2026-12-02): refused.** An admin can reopen the latest closed month with a reason (kept), add the entry, and close it again. |

---

## 7. Database and backend study (for the two-device setup)

### What this workload needs
- **Tiny scale:** 2 devices, 1 admin role, hundreds of request rows per month. Performance isn't a concern.
- **Relational and transactional:** stock must never go negative or double-count. That calls for transactions, row locks and constraints.
- **Report-heavy:** monthly and weekly aggregates. That calls for SQL.
- **Nice to have:** live Inbox updates (realtime).
- **Operational:** someone at the office must be able to keep it running after the course ends.

### Recommendation (preliminary)

**Keep PostgreSQL.** It is the right engine for this data. Its transactions, `FOR UPDATE` locks and `CHECK` constraints are exactly what fixes F2-F4, and SQL handles the reports. Avoid document databases like Firestore or MongoDB for this: stock ledgers and monthly reconciliation are a poor fit. Avoid browser-only storage (IndexedDB or local SQLite): two devices cannot share it.

**Where to host it depends on one question: is the facility's internet reliable, and does the admin need access off-site?**

| Situation | Recommended setup | Team takes on |
|---|---|---|
| Reliable internet, or admin works off-site | **Hosted Supabase** (what you have now) | Avoid free-tier pausing (paid plan or a scheduled keep-alive), plus your own scheduled `pg_dump` backups |
| Unreliable internet, or data must stay on campus | **One always-on machine on the LAN** running PostgreSQL. Either self-hosted Supabase in Docker (heavier, keeps supabase-js) or plain Postgres with a small Node API (lighter, but the data layer must change) | Uptime, OS updates, backups, a fixed local IP |

Phase 1 puts the schema and all rules into PostgreSQL migrations and functions, so **this choice stays reversible**: the same SQL runs on hosted or local Postgres.

### Decision: campus network (D1). What it requires

**Stack.** The preferred option is **self-hosted Supabase (Docker) on one campus machine**. It keeps supabase-js, Auth, RLS, RPC and Realtime, so the app code barely changes and the Phase 1 SQL runs unchanged. Check the machine against Supabase's self-hosting requirements first. If the hardware is too weak, the fallback is plain PostgreSQL plus a small Node API, at the cost of rewriting the data layer.

**Checklist:**
1. **Serve the website from the same machine**, not from an internet host. If the pages load from the internet and only the database is local, an internet outage still stops the system. When everything is on the LAN, an internet outage changes nothing.
2. **HTTPS on the LAN, or generate IDs in the database.** The request page calls `crypto.randomUUID()` ([UserRequestPage.tsx:584](../src/app/pages/UserRequestPage.tsx#L584)). Browsers only provide it on HTTPS or `localhost`, so at `http://192.168.x.x` **submitting a request throws an error**. Phase 1 generates IDs in Postgres, which fixes this. Serving HTTPS with a local certificate is still worth doing.
3. **Ask campus IT two things:** whether devices on the network can reach each other (many campus Wi-Fi networks isolate clients), and whether they can give the server a fixed IP address.
4. **An always-on server.** If the admin's own PC is the server, the request device only works while that PC is on. A small dedicated machine is better. A UPS lets it ride through short brownouts.
5. **Backups off the machine.** Schedule a nightly `pg_dump` to an external drive or cloud storage, and practise a restore once. A dead disk must not mean dead records.
6. **Power outages still stop everything** (server, network, devices). The paper-then-backfill procedure (section 8) covers that case.

> Supabase's self-hosting requirements change over time. Check the current docs against the actual machine.

### Notes for the two-device setup
- The **request device** only ever needs the anon key and route `/`. Run it in browser kiosk mode. With RLS from C2, even full access to that device can't reach admin functions.
- The **admin device** authenticates with Supabase Auth. Admin rights come from `is_admin()` in the database, not localStorage.
- Realtime is optional. If the Inbox used simple polling (say every 15 s), the system wouldn't depend on websockets, which helps on a flaky campus network.

---

## 8. Outage contingency: review of the backfill branch

**What exists.** Branch `checkpoint/power-outage-backfill-prechange` (commit `1f93272`, not merged) adds a "manual backfill for a power outage / downtime period" checkbox and a date picker to the **public request page**. During an outage, requests are presumably written on paper and typed in afterwards with their original date.

**The idea is right; the implementation shouldn't be merged as it is:**

| # | Problem | Effect |
|---|---|---|
| 1 | The checkbox is on the **request device**, which anyone can use | Any requester can backdate a request |
| 2 | Every insert now sends a `request_date` column, backfill or not | If that column doesn't exist in the database, **every request fails**, not only backfills. *(Couldn't verify, the DB is unreachable.)* |
| 3 | Nothing marks the row as a backfill; `reason` is kept in state but never saved | The note says "the system will record it as a manual outage backfill entry", but it doesn't. Backfills can't be told apart or audited. |
| 4 | Every report and the Inbox group by `created_at`, not `request_date` | A backfilled request still counts in the week it was **typed in**, not the week it happened. That defeats the purpose for SSMI and RIS. |
| 5 | A backfill goes into `pending` and is checked against today's stock | The items already left during the outage, so it should be recorded as issued. A restock since the outage can make the check pass or fail for the wrong reason. |
| 6 | The default date uses `toISOString()`, which is in UTC | Before 8:00 AM Philippine time the picker defaults to yesterday |

**Proposed procedure (C16):**
1. **During an outage:** staff fill in the paper RIS slip as usual and hand the items over.
2. **When power returns:** the admin opens **Record past request** on the admin side and enters each slip: original date, requester, items, and a reason (a default is fine).
3. The entry is saved as `issued`, with `is_backfill = true` and the admin's identity, and it counts in reports on its **original** date.
4. A Dashboard count of "backfills this month" keeps the procedure visible to the supervisor.
