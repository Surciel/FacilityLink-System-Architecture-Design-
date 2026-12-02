# FacilityLink

FacilityLink is PLM GSO's supply request and inventory system: Vite + React 18 + TypeScript on Supabase (PostgreSQL). It runs on **two devices**:
- a public **request device** at `/`;
- an **admin device** at `/admin/*`: Dashboard, Inbox, Inventory, Lent out, Record past request, Settings, Analytics (SSMI/RIS/procurement PDFs).

## Where things stand (checked 2026-12-02)

- **All new work is on branch `phase-0-2`** (pushed to origin). `main` is still the old app.
- **Phases 0, 1 and 2 are built and tested locally, but NOT applied to live Supabase.**
- The live project is `ajpbjgyjxwjvcgczxczz` ("FacilityLink Revamped"). Its migration history is **empty**, and it matches the 2026-11-30 baseline exactly:
  - 6 old tables (94 items, 15 units, 1 request, 4 deliveries, 1 profile)
  - the 10 old permissive policies, no `is_admin()`
  - the broken `monthly-inventory-snapshot` cron job is still scheduled

  So holes S1–S4 from the baseline are **still open live**. The old app on `main` is what's in use.

| Phase | State | Doc |
|---|---|---|
| 0: RLS, admin-only RPC, stop snapshot job | built, tested, not applied | `mark_down_texts/PHASE_0_SECURITY_FIXES.md` |
| 1: stock ledger, `approve_and_issue`, loans, cutover script | built, tested, not applied | `mark_down_texts/PHASE_1_STOCK_LEDGER.md` |
| 2: screens on the ledger, Settings, shared admin layout | built, tested (SQL + 30 e2e), not applied or deployed | `mark_down_texts/PHASE_2_APP_SCREENS.md` |
| 3: reports from the ledger | **next**, not started | roadmap C7 |
| 4: harden and hand over | not started | roadmap Phase 4 |

Read before changing anything:
- `mark_down_texts/SYSTEM_ASSESSMENT_AND_ROADMAP.md`: findings F1–F23, changes C1–C16, roadmap, decisions, hosting.
- `mark_down_texts/SCHEMA_BASELINE_2026-11-30.md`: the live schema, holes S1–S4 and bugs B1–B2.
- The three phase docs above.

`mark_down_texts/HANDOFF.md`'s status table is current, but its "Waiting on" first row and "Next steps" section predate Phases 0–2 and are stale. Don't trust `DATABASE_SCHEMA.md` or `src/lib/supabaseFigma.ts`: they describe a design that never existed live.

## Hard rules

1. **Never change live Supabase unless the user explicitly asks in the current session.** That covers migrations, cutover scripts, data edits and cron changes. Read-only `SELECT`s are fine.
2. **Don't touch the 3 `GYMS--` items** (`GYMS--016`, `GYMS--019`, `GYMS--023`). They're waiting on GSO. Don't change their code, type, facility, stock or archive state, and don't "fix" their prefix. The cutover keeps them as-is with no facility, so they stay off the request page.
3. **Don't merge `checkpoint/power-outage-backfill-prechange` as it is.** It lets requesters backdate requests, writes a `requests.request_date` column that doesn't exist live, and reports ignore the date (assessment §8). Phase 1's `record_past_request` plus Phase 2's "Record past request" screen replace it.
4. **Run the cutover scripts only on go-live day**, after the physical count (`supabase/cutover/`, see the Phase 1 doc).
5. **Stock changes only through ledger functions.** Never write `on_hand` or the ledger directly, and never add direct `.from(...).insert/update/delete` calls to app screens. All screen data goes through typed wrappers in `src/lib/api.ts` → `supabase.rpc`.
6. **Don't decide D6** (how borrowable loans appear on SSMI/RIS). It's waiting on GSO.
7. **Keep RIS numbering as it is** (F21 deferred, D5).
8. **Never commit the live data export.** It holds requester personal data and stays in the project files under `phase-0/backup/`, not git.
9. Every new migration needs a matching rollback in `supabase/rollback/` and SQL checks in `supabase/local-tests/`, like Phases 0–2.

## Decisions

| | |
|---|---|
| D1 | Host on the campus network. Self-hosted Supabase (Docker) is preferred; the site is served from the same machine. Assessment §7 has the checklist. |
| D2 | The admin reviews and approves first, then hands items over. Approve & issue is one step that deducts stock. |
| D3 | Borrowables are in scope: loans, partial returns, lost or damaged items, a lent-out list. |
| D4 | Requesters don't check their request status. They get a reference number (`FL-YYYY-NNNNNN`). |
| D5 | Settings page for lists, flags and over-issue. Signatories are still hard-coded in Analytics (Phase 3). RIS numbering unchanged. |
| D6 | **Open, waiting on GSO:** loans on SSMI/RIS. |

Quantity rules:
- `qty_requested` is never overwritten; `qty_approved` is stored separately, from 0 up to the requested amount.
- A reason for a cut is optional: `only_available`, `allowed_limit` or `other`.
- Over-issue is a Settings switch, off by default; when it's on, a reason is required.
- No quantity edits after issue.

## Commands

```bash
npm run dev                                   # local dev server
npx tsc -p tsconfig.json                      # strict type-check: Phase 2 screens only, not Analytics or ui/
npx vite build --outDir <scratch dir>         # dist/ is committed; don't overwrite it while testing
```

Database tests run against a local PostgreSQL loaded with the baseline and the data export. Exact steps are in the "How it was tested" section of each phase doc. The e2e harness is in `supabase/local-tests/phase2/e2e/`.

## Gotchas

- `.env` has CRLF line endings. In bash, read it with `tr -d '\r' < .env`. It points at the live project and still has unused `VITE_ADMIN_*` entries (remove them).
- The Supabase MCP `list_tables` row counts can show 0 from stale statistics. Use `count(*)`.
- **Analytics (`src/app/pages/AnalyticsPage.tsx`, ~3,150 lines) still reads the old tables**: 22 direct `.from()` calls on `requests`, `inventory` and `inventory_history`. After cutover it would show stale numbers. That's Phase 3.
- The old `requests` table still exists, so the new one is `supply_requests`. Facilities live in `facilities`; "JMS" is a placeholder name.
- The office list in Settings is a placeholder until GSO sends the real one.
- Realtime on `supply_requests` hasn't been tested (the local stand-in has no realtime server). Check it once on Supabase.
- Week buckets on PLM forms are days 1–8, 9–15, 16–22 and 23–end. Use the `Asia/Manila` time zone for all report dates.
