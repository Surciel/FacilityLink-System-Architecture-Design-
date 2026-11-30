-- Phase 1 ROLLBACK: removes everything Phase 1 added and returns the
-- database to the Phase 0 state. The old tables were never changed, so the
-- current app is unaffected either way.
--
-- WARNING: this deletes the new tables and their data, including any
-- requests, issues or ledger rows recorded after cutover. Only for before
-- the new system is in real use. Not a migration; run by hand.

begin;

drop view  if exists public.open_loans;

drop function if exists public.submit_request(text, text, jsonb, text, text, text, text);
drop function if exists public.approve_and_issue(uuid, jsonb);
drop function if exists public.reject_request(uuid, text);
drop function if exists public.cancel_request(uuid, text);
drop function if exists public.record_return(uuid, integer, integer, text, timestamptz);
drop function if exists public.record_delivery(uuid, integer, timestamptz, text);
drop function if exists public.adjust_stock(uuid, integer, text);
drop function if exists public.set_stock_count(uuid, integer, text);
drop function if exists public.archive_item(uuid);
drop function if exists public.restore_item(uuid);
drop function if exists public.record_past_request(timestamptz, text, text, text, jsonb, text, text, text, text);

-- triggers go with their tables
drop table if exists public.loan_returns;
drop table if exists public.stock_movements;
drop table if exists public.request_items;
drop table if exists public.supply_requests;
drop table if exists public.items;
drop table if exists public.settings;
drop table if exists public.facilities;
drop table if exists public.cutover_counts;
drop sequence if exists public.supply_request_ref_seq;

drop schema if exists app_private cascade;

commit;
