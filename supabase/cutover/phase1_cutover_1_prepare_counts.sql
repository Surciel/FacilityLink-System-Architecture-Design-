-- Phase 1 cutover, part 1 of 2: prepare the physical count sheet
--
-- Run on cutover day, after the Phase 1 migrations are applied and before
-- part 2. It creates public.cutover_counts with one row per current item,
-- showing what the old system says (system_stock) and an empty `counted`.
--
-- Then fill `counted` for EVERY row from the physical count (Supabase
-- Table Editor, or UPDATE statements). Part 2 refuses to run while any
-- row is empty. Nothing in the old tables is changed.
--
-- Only the dashboard (service role / SQL editor) can see this table.

create table if not exists public.cutover_counts (
  item_no       varchar primary key,
  description   text,
  system_stock  integer,           -- old inventory.remaining_stock, for reference only
  counted       integer check (counted >= 0),
  counted_by    text,
  note          text
);
alter table public.cutover_counts enable row level security;
revoke all on public.cutover_counts from anon, authenticated;

insert into public.cutover_counts (item_no, description, system_stock)
select item_no, description, remaining_stock
from public.inventory
on conflict (item_no) do update
  set description = excluded.description, system_stock = excluded.system_stock;

select count(*) as items_to_count from public.cutover_counts where counted is null;
