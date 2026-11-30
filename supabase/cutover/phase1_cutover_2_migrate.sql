-- Phase 1 cutover, part 2 of 2: copy the old data into the new schema (C14)
--
-- Run ONCE on cutover day in the SQL editor, after part 1 and after every
-- cutover_counts.counted is filled in. It runs in one transaction and
-- either does everything or nothing. It refuses to run twice.
--
-- What it does:
--   inventory        -> items (same item codes; facility from the JMS / GYM-S- prefix;
--                       anything else, e.g. GYMS--016, keeps its code and type and
--                       gets no facility)
--   requests         -> supply_requests (one per request_group_id) + request_items
--                       approved -> issued, pending -> pending, rejected -> rejected
--   deliveries       -> DELIVERY movements (original dates)
--   approved lines   -> ISSUE movements (original dates)
--   physical count   -> one OPENING movement per item, so on_hand = counted.
--                       Past decreases were never recorded, so the OPENING row
--                       holds the difference between the count and the imported
--                       history. The ledger is exact from this moment on.
--   pre-cutover borrowable issues are imported as closed loans (their stock is
--   already settled by the physical count).
--
-- The old tables are not changed. They stay as a read-only record until the
-- Phase 2 UI no longer uses them.

begin;

do $$
declare
  v_missing  integer;
  v_problem  text;
begin
  if exists (select 1 from public.items) or exists (select 1 from public.supply_requests) then
    raise exception 'The new tables already have data. The cutover has already run.';
  end if;
  if to_regclass('public.cutover_counts') is null then
    raise exception 'Run phase1_cutover_1_prepare_counts.sql first.';
  end if;

  select count(*) into v_missing
  from public.inventory i
  left join public.cutover_counts c on c.item_no = i.item_no
  where c.counted is null;
  if v_missing > 0 then
    raise exception '% item(s) have no physical count in cutover_counts.counted.', v_missing;
  end if;

  -- Data checks: stop with a clear list instead of guessing
  select string_agg(item_no, ', ') into v_problem
  from public.inventory where description is null or btrim(description) = '';
  if v_problem is not null then raise exception 'Items with no description: %', v_problem; end if;

  select string_agg(item_no || ' (' || coalesce(quantity_delivered::text, 'null') || ')', ', ') into v_problem
  from public.deliveries where quantity_delivered is null or quantity_delivered <= 0 or item_no is null;
  if v_problem is not null then raise exception 'Deliveries with a bad quantity or no item: %', v_problem; end if;

  select string_agg(pkid::text, ', ') into v_problem
  from public.requests
  where item_no is null or quantity_requested is null or quantity_requested <= 0
     or created_at is null or requested_by is null or btrim(requested_by) = ''
     or coalesce(requester_type, '') not in ('student', 'faculty')
     or coalesce(status, 'pending') not in ('pending', 'approved', 'rejected');
  if v_problem is not null then raise exception 'Requests that can''t be copied as they are: %', v_problem; end if;

  -- A group with pending lines must be all pending (no half-issued requests)
  select string_agg(g::text, ', ') into v_problem
  from (
    select coalesce(request_group_id, pkid) g
    from public.requests
    group by 1
    having bool_or(coalesce(status, 'pending') = 'pending')
       and bool_or(coalesce(status, 'pending') <> 'pending')
  ) x;
  if v_problem is not null then
    raise exception 'Request groups with both pending and approved/rejected lines (finish them in the old Inbox first): %', v_problem;
  end if;
end $$;

-- Facilities by prefix ---------------------------------------------------
create temp table cutover_item_map on commit drop as
select
  i.item_no,
  gen_random_uuid() as item_id,
  case
    when i.item_no like 'JMS%'    then (select id from public.facilities where code = 'JMS')
    when i.item_no like 'GYM-S-%' then (select id from public.facilities where code = 'GYM-S')
    else null
  end as facility_id
from public.inventory i;

-- Items --------------------------------------------------------------------
insert into public.items
  (id, item_code, description, facility_id, unit_id, item_type, unit_cost,
   critical_stock, stock_threshold)
select m.item_id, i.item_no, i.description, m.facility_id, i.unit_id, i.item_type, i.unit_cost,
       i.critical_stock, i.stock_threshold
from public.inventory i
join cutover_item_map m on m.item_no = i.item_no;

-- Office staff may request these (was OFFICE_ALLOWED_ITEMS in the request
-- page). The column comes from the Phase 2 migration.
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'items' and column_name = 'office_staff_may_request') then
    execute $q$update public.items set office_staff_may_request = true
               where item_code in ('JMS134','JMS145','JMS059','JMS012','JMS087','JMS021','JMS010','JMS063A')$q$;
  end if;
end $$;

-- Requests -----------------------------------------------------------------
create temp table cutover_groups on commit drop as
select
  coalesce(r.request_group_id, r.pkid)             as legacy_group_id,
  gen_random_uuid()                                 as request_id,
  min(r.created_at)                                 as requested_at,
  case
    when bool_and(coalesce(r.status, 'pending') = 'pending')  then 'pending'
    when bool_or(r.status = 'approved')                       then 'issued'
    else 'rejected'
  end                                               as status
from public.requests r
group by 1;

insert into public.supply_requests
  (id, ref_no, requester_name, requester_type, student_no, contact_no, department,
   facility_id, status, reject_reason, requested_at, legacy_group_id, created_at)
select
  g.request_id,
  'FL-' || to_char(g.requested_at at time zone 'Asia/Manila', 'YYYY') || '-'
        || lpad(nextval('public.supply_request_ref_seq')::text, 6, '0'),
  f.requested_by,
  f.requester_type,
  case when f.requester_type = 'student' then f.requester_info end,
  case when f.requester_type = 'faculty' then f.requester_info end,
  f.department,
  (select m.facility_id from cutover_item_map m where m.item_no = f.item_no),
  g.status,
  case when g.status = 'rejected' then 'Rejected before cutover (no reason was recorded).' end,
  g.requested_at,
  g.legacy_group_id,
  g.requested_at
from cutover_groups g
cross join lateral (
  select * from public.requests r
  where coalesce(r.request_group_id, r.pkid) = g.legacy_group_id
  order by r.created_at, r.pkid
  limit 1
) f
order by g.requested_at;

insert into public.request_items
  (request_id, item_id, qty_requested, qty_approved, qty_note, legacy_request_pkid, created_at)
select
  g.request_id,
  m.item_id,
  r.quantity_requested,
  case
    when r.status = 'approved' then r.quantity_requested
    when g.status = 'issued'   then 0      -- rejected line inside an issued request
  end,
  case when g.status = 'issued' and r.status = 'rejected' then 'Rejected before cutover.' end,
  r.pkid,
  r.created_at
from public.requests r
join cutover_groups g on g.legacy_group_id = coalesce(r.request_group_id, r.pkid)
join cutover_item_map m on m.item_no = r.item_no;

-- Close pre-cutover borrowable loans (stock is settled by the count)
update public.request_items ri
   set loan_closed_at = now(),
       loan_closed_note = 'Issued before the new system. Stock was reset by the cutover physical count.'
  from public.items i
 where i.id = ri.item_id and i.item_type = 'borrowable' and coalesce(ri.qty_approved, 0) > 0;

-- Ledger -----------------------------------------------------------------
-- Inserted positives first, then negatives, so on_hand never dips below 0
-- on the way to the counted total.
create temp table cutover_history on commit drop as
select m.item_id,
       coalesce(sum(d.quantity_delivered), 0)::integer as delivered
from cutover_item_map m
left join public.deliveries d on d.item_no = m.item_no
group by m.item_id;

create temp table cutover_opening on commit drop as
select
  m.item_id,
  c.counted,
  h.delivered - coalesce(iss.issued, 0)               as history_net,
  c.counted - (h.delivered - coalesce(iss.issued, 0)) as opening
from cutover_item_map m
join public.cutover_counts c on c.item_no = m.item_no
join cutover_history h on h.item_id = m.item_id
left join (
  select ri.item_id, sum(ri.qty_approved)::integer as issued
  from public.request_items ri where ri.qty_approved > 0
  group by ri.item_id
) iss on iss.item_id = m.item_id;

-- 1. deliveries (+)
insert into public.stock_movements (item_id, qty_change, kind, reason, occurred_at, created_at)
select m.item_id, d.quantity_delivered, 'DELIVERY', 'Imported from the old deliveries table',
       coalesce(d.delivery_date, now()), now()
from public.deliveries d
join cutover_item_map m on m.item_no = d.item_no
order by d.delivery_date, d.pkid;

-- 2. positive openings (+)
insert into public.stock_movements (item_id, qty_change, kind, reason, occurred_at)
select o.item_id, o.opening, 'OPENING',
       'Cutover physical count: counted ' || o.counted || '; imported history net ' || o.history_net,
       now()
from cutover_opening o where o.opening > 0;

-- 3. pre-cutover issues (-)
insert into public.stock_movements (item_id, qty_change, kind, request_item_id, reason, occurred_at)
select ri.item_id, -ri.qty_approved, 'ISSUE', ri.id, 'Imported from the old requests table', r.requested_at
from public.request_items ri
join public.supply_requests r on r.id = ri.request_id
where ri.qty_approved > 0
order by r.requested_at, ri.id;

-- 4. negative openings (-)
insert into public.stock_movements (item_id, qty_change, kind, reason, occurred_at)
select o.item_id, o.opening, 'OPENING',
       'Cutover physical count: counted ' || o.counted || '; imported history net ' || o.history_net,
       now()
from cutover_opening o where o.opening < 0;

-- Remember when the count happened. record_past_request uses it: outage
-- requests dated before this are already in the count (history only),
-- later ones deduct stock.
insert into public.settings (key, value) values ('cutover_at', to_jsonb(now()));

-- Verify ---------------------------------------------------------------
do $$
declare
  v_bad text;
begin
  select string_agg(i.item_code || ' on_hand ' || i.on_hand || ' <> counted ' || c.counted, '; ') into v_bad
  from public.items i join public.cutover_counts c on c.item_no = i.item_code
  where i.on_hand <> c.counted;
  if v_bad is not null then raise exception 'Cutover check failed: %', v_bad; end if;

  select string_agg(i.item_code, ', ') into v_bad
  from public.items i
  where i.on_hand <> coalesce((select sum(qty_change) from public.stock_movements s where s.item_id = i.id), 0);
  if v_bad is not null then raise exception 'Ledger total differs from on_hand for: %', v_bad; end if;

  if (select count(*) from public.items) <> (select count(*) from public.inventory)
     or (select count(*) from public.request_items) <> (select count(*) from public.requests)
     or (select count(*) from public.stock_movements where kind = 'DELIVERY') <> (select count(*) from public.deliveries) then
    raise exception 'Row counts differ between the old and new tables.';
  end if;
  raise notice 'Cutover OK: % items, % requests (% lines), % movements.',
    (select count(*) from public.items), (select count(*) from public.supply_requests),
    (select count(*) from public.request_items), (select count(*) from public.stock_movements);
end $$;

commit;
