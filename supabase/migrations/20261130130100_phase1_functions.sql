-- Phase 1, step 2 of 3: business rules as transactional functions (C4, C5, C6)
--
-- The browser calls these with supabase.rpc(...) and nothing else writes
-- stock, requests or loans. Each function runs in one transaction, locks the
-- rows it changes (requests first, then items in id order, so two admins
-- can't deadlock or double-issue), checks the current state, and raises a
-- clear error that PostgREST passes back as the message.
--
-- All are SECURITY DEFINER with search_path = ''. Every one except
-- submit_request starts with an admin check.
--
-- Not here on purpose:
--   * close_month / monthly_closing: how borrowable loans count on SSMI
--     and RIS is still open (D6), so it waits for Phase 3.
--   (record_past_request, the outage backfill, is at the end of this file.)

-- ---------------------------------------------------------------------
-- helpers (not exposed through the API)
-- ---------------------------------------------------------------------
create function app_private.require_admin()
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(public.is_admin(), false) then
    raise exception 'Only an admin can do this.' using errcode = '42501';
  end if;
end;
$$;

create function app_private.setting(p_key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select value from public.settings where key = p_key
$$;

create function app_private.nonblank(p text)
returns text
language sql
immutable
as $$
  select nullif(btrim(p), '')
$$;

revoke all on all functions in schema app_private from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- submit_request: the public request page (anon)
--
-- p_items: [{"item_id": "<uuid>", "qty": 2}, ...]
-- Returns the new request's id and reference number.
-- ---------------------------------------------------------------------
create function public.submit_request(
  p_requester_name text,
  p_requester_type text,
  p_items          jsonb,
  p_student_no     text default null,
  p_contact_no     text default null,
  p_college        text default null,
  p_department     text default null
)
returns table (request_id uuid, ref_no text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name        text := app_private.nonblank(p_requester_name);
  v_student_no  text := app_private.nonblank(p_student_no);
  v_contact_no  text := app_private.nonblank(p_contact_no);
  v_limit       integer := coalesce((app_private.setting('max_requests_per_hour'))::text::integer, 5);
  v_recent      integer;
  v_count       integer;
  v_facilities  integer;
  v_facility    uuid;
  v_request     public.supply_requests%rowtype;
  bad           record;
begin
  if v_name is null then
    raise exception 'Please enter your name.' using errcode = '22023';
  end if;
  if p_requester_type is null or p_requester_type not in ('student', 'faculty') then
    raise exception 'Requester type must be student or faculty.' using errcode = '22023';
  end if;
  if p_requester_type = 'student' and v_student_no is null then
    raise exception 'Please enter your student number.' using errcode = '22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Add at least one item.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_items) > 50 then
    raise exception 'Too many items in one request (max 50).' using errcode = '22023';
  end if;

  -- Parse and validate the lines
  if to_regclass('pg_temp.submit_lines') is null then
    create temp table submit_lines (item_id uuid, qty integer) on commit drop;
  end if;
  truncate pg_temp.submit_lines;
  begin
    insert into pg_temp.submit_lines (item_id, qty)
    select (e ->> 'item_id')::uuid, (e ->> 'qty')::integer
    from jsonb_array_elements(p_items) e;
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'Each item needs a valid item_id and a whole-number qty.' using errcode = '22023';
  end;

  if exists (select 1 from pg_temp.submit_lines where item_id is null or qty is null or qty <= 0) then
    raise exception 'Each item needs an item and a quantity of at least 1.' using errcode = '22023';
  end if;
  if (select count(*) from pg_temp.submit_lines) <> (select count(distinct item_id) from pg_temp.submit_lines) then
    raise exception 'The same item is listed twice. Combine them into one line.' using errcode = '22023';
  end if;

  select count(*), count(distinct i.facility_id)
    into v_count, v_facilities
  from pg_temp.submit_lines l
  join public.items i on i.id = l.item_id and i.is_active;
  if v_count <> (select count(*) from pg_temp.submit_lines) then
    raise exception 'One of the items is no longer available.' using errcode = '22023';
  end if;
  if v_facilities > 1 then
    raise exception 'All items in one request must come from the same section.' using errcode = '22023';
  end if;
  select i.facility_id into v_facility
  from pg_temp.submit_lines l join public.items i on i.id = l.item_id
  limit 1;

  -- Same check the request page does today: not more than is on hand now.
  -- (Pending requests don't reserve stock; approve_and_issue checks again.)
  select i.item_code, i.description, i.on_hand, l.qty into bad
  from pg_temp.submit_lines l join public.items i on i.id = l.item_id
  where l.qty > i.on_hand
  order by i.item_code
  limit 1;
  if found then
    raise exception 'Requested quantity for "%" exceeds available stock (%).', bad.description, bad.on_hand
      using errcode = '22023';
  end if;

  -- Simple rate limit per student number / contact number
  select count(*) into v_recent
  from public.supply_requests r
  where r.created_at > now() - interval '1 hour'
    and ((v_student_no is not null and r.student_no = v_student_no)
      or (v_contact_no is not null and r.contact_no = v_contact_no));
  if v_recent >= v_limit then
    raise exception 'Too many requests in the last hour. Please ask at the counter.' using errcode = '54000';
  end if;

  insert into public.supply_requests
    (requester_name, requester_type, student_no, contact_no, college, department, facility_id)
  values
    (v_name, p_requester_type, v_student_no, v_contact_no,
     app_private.nonblank(p_college), app_private.nonblank(p_department), v_facility)
  returning * into v_request;

  insert into public.request_items (request_id, item_id, qty_requested)
  select v_request.id, l.item_id, l.qty from pg_temp.submit_lines l;

  return query select v_request.id, v_request.ref_no;
end;
$$;

-- ---------------------------------------------------------------------
-- approve_and_issue: approve a pending request and deduct stock, in one step (D2)
--
-- p_items must list every line of the request exactly once:
--   [{"request_item_id": "<uuid>", "qty_approved": 3,
--     "qty_reason": "only_available" | "allowed_limit" | "other" | null,
--     "qty_note": "...", "due_back": "2026-12-15"}, ...]
-- qty_approved 0 leaves a line out. More than requested only when the
-- allow_over_issue setting is on, and then qty_note is required.
-- ---------------------------------------------------------------------
create function public.approve_and_issue(p_request_id uuid, p_items jsonb)
returns table (request_item_id uuid, item_code text, qty_issued integer, on_hand_after integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request    public.supply_requests%rowtype;
  v_over_ok    boolean := coalesce((app_private.setting('allow_over_issue'))::text::boolean, false);
  v_lines      integer;
  bad          record;
begin
  perform app_private.require_admin();

  select * into v_request from public.supply_requests where id = p_request_id for update;
  if not found then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'Request % is already %.', v_request.ref_no, v_request.status using errcode = '55000';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'Give the quantity to issue for each item.' using errcode = '22023';
  end if;

  if to_regclass('pg_temp.issue_lines') is null then
    create temp table issue_lines (
      request_item_id uuid, qty_approved integer, qty_reason text, qty_note text, due_back date
    ) on commit drop;
  end if;
  truncate pg_temp.issue_lines;
  begin
    insert into pg_temp.issue_lines
    select (e ->> 'request_item_id')::uuid,
           (e ->> 'qty_approved')::integer,
           app_private.nonblank(e ->> 'qty_reason'),
           app_private.nonblank(e ->> 'qty_note'),
           (app_private.nonblank(e ->> 'due_back'))::date
    from jsonb_array_elements(p_items) e;
  exception when invalid_text_representation or numeric_value_out_of_range
                 or invalid_datetime_format or datetime_field_overflow then
    raise exception 'Each line needs a request_item_id, a whole-number qty_approved and a valid due_back date.'
      using errcode = '22023';
  end;

  -- Exactly the lines of this request, each once
  select count(*) into v_lines from public.request_items where request_id = p_request_id;
  if (select count(*) from pg_temp.issue_lines) <> v_lines
     or (select count(distinct l.request_item_id) from pg_temp.issue_lines l
         join public.request_items ri on ri.id = l.request_item_id and ri.request_id = p_request_id) <> v_lines then
    raise exception 'Give a quantity for every item in the request, once each.' using errcode = '22023';
  end if;

  if exists (select 1 from pg_temp.issue_lines where qty_approved is null or qty_approved < 0) then
    raise exception 'Quantities to issue must be 0 or more.' using errcode = '22023';
  end if;
  if exists (select 1 from pg_temp.issue_lines
             where qty_reason is not null and qty_reason not in ('only_available', 'allowed_limit', 'other')) then
    raise exception 'Reason must be only_available, allowed_limit or other.' using errcode = '22023';
  end if;
  if exists (select 1 from pg_temp.issue_lines where qty_reason = 'other' and qty_note is null) then
    raise exception 'Type a note when the reason is Other.' using errcode = '22023';
  end if;
  if (select coalesce(sum(qty_approved), 0) from pg_temp.issue_lines) = 0 then
    raise exception 'Nothing to issue. Reject the request instead.' using errcode = '22023';
  end if;

  -- Issuing more than requested (off by default)
  select i.item_code, ri.qty_requested, l.qty_approved, l.qty_note into bad
  from pg_temp.issue_lines l
  join public.request_items ri on ri.id = l.request_item_id
  join public.items i on i.id = ri.item_id
  where l.qty_approved > ri.qty_requested
  order by i.item_code limit 1;
  if found then
    if not v_over_ok then
      raise exception 'Can''t issue more than requested for % (% requested). This is turned off in Settings.',
        bad.item_code, bad.qty_requested using errcode = '22023';
    elsif bad.qty_note is null then
      raise exception 'Type a reason for issuing more than requested for %.', bad.item_code using errcode = '22023';
    end if;
  end if;

  -- Lock the items in a fixed order, then check stock
  perform 1 from public.items i
  where i.id in (select ri.item_id from pg_temp.issue_lines l
                 join public.request_items ri on ri.id = l.request_item_id
                 where l.qty_approved > 0)
  order by i.id
  for update;

  select i.item_code, i.is_active, i.on_hand, sum(l.qty_approved)::integer as qty into bad
  from pg_temp.issue_lines l
  join public.request_items ri on ri.id = l.request_item_id
  join public.items i on i.id = ri.item_id
  where l.qty_approved > 0
  group by i.id, i.item_code, i.is_active, i.on_hand
  having not i.is_active or sum(l.qty_approved) > i.on_hand
  order by i.item_code limit 1;
  if found then
    if not bad.is_active then
      raise exception '% is archived. Issue 0 of it.', bad.item_code using errcode = '55000';
    end if;
    raise exception 'Not enough stock for %: % on hand, % to issue.', bad.item_code, bad.on_hand, bad.qty
      using errcode = '23514';
  end if;

  update public.request_items ri
     set qty_approved = l.qty_approved,
         qty_reason   = l.qty_reason,
         qty_note     = l.qty_note,
         due_back     = l.due_back
    from pg_temp.issue_lines l
   where ri.id = l.request_item_id;

  insert into public.stock_movements (item_id, qty_change, kind, request_item_id, performed_by)
  select ri.item_id, -l.qty_approved, 'ISSUE', ri.id, (select auth.uid())
  from pg_temp.issue_lines l
  join public.request_items ri on ri.id = l.request_item_id
  where l.qty_approved > 0
  order by ri.item_id;

  update public.supply_requests
     set status = 'issued', reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_request_id;

  return query
  select ri.id, i.item_code, ri.qty_approved, i.on_hand
  from public.request_items ri
  join public.items i on i.id = ri.item_id
  where ri.request_id = p_request_id
  order by i.item_code;
end;
$$;

-- ---------------------------------------------------------------------
-- reject_request / cancel_request (pending only)
-- ---------------------------------------------------------------------
create function public.reject_request(p_request_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request public.supply_requests%rowtype;
begin
  perform app_private.require_admin();
  if app_private.nonblank(p_reason) is null then
    raise exception 'A reason is required to reject a request.' using errcode = '22023';
  end if;
  select * into v_request from public.supply_requests where id = p_request_id for update;
  if not found then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'Request % is already %.', v_request.ref_no, v_request.status using errcode = '55000';
  end if;
  update public.supply_requests
     set status = 'rejected', reject_reason = btrim(p_reason),
         reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_request_id;
end;
$$;

create function public.cancel_request(p_request_id uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request public.supply_requests%rowtype;
begin
  perform app_private.require_admin();
  select * into v_request from public.supply_requests where id = p_request_id for update;
  if not found then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'Request % is already %.', v_request.ref_no, v_request.status using errcode = '55000';
  end if;
  update public.supply_requests
     set status = 'cancelled', cancel_reason = app_private.nonblank(p_reason),
         reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_request_id;
end;
$$;

-- ---------------------------------------------------------------------
-- record_return: borrowables come back (partial returns allowed)
-- Returned units go back into stock (RETURN). Lost or damaged units are
-- recorded on the loan with a note and stay out of stock.
-- ---------------------------------------------------------------------
create function public.record_return(
  p_request_item_id uuid,
  p_qty_returned    integer,
  p_qty_lost        integer default 0,
  p_note            text default null,
  p_returned_at     timestamptz default now()
)
returns table (qty_out integer, on_hand_after integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ri       public.request_items%rowtype;
  v_status   text;
  v_type     text;
  v_code     text;
  v_out      integer;
  v_returned integer := coalesce(p_qty_returned, 0);
  v_lost     integer := coalesce(p_qty_lost, 0);
begin
  perform app_private.require_admin();

  select * into v_ri from public.request_items where id = p_request_item_id for update;
  if not found then
    raise exception 'Loan not found.' using errcode = 'P0002';
  end if;
  select r.status into v_status from public.supply_requests r where r.id = v_ri.request_id;
  select i.item_type, i.item_code into v_type, v_code from public.items i where i.id = v_ri.item_id for update;

  if v_type <> 'borrowable' then
    raise exception '% is a consumable; use Adjust stock for corrections.', v_code using errcode = '55000';
  end if;
  if v_status <> 'issued' then
    raise exception 'This request was not issued.' using errcode = '55000';
  end if;
  if v_ri.loan_closed_at is not null then
    raise exception 'This loan was closed at cutover.' using errcode = '55000';
  end if;
  if v_returned < 0 or v_lost < 0 or v_returned + v_lost = 0 then
    raise exception 'Enter how many came back and/or how many were lost.' using errcode = '22023';
  end if;
  if v_lost > 0 and app_private.nonblank(p_note) is null then
    raise exception 'Add a note for lost or damaged items.' using errcode = '22023';
  end if;
  if p_returned_at > now() + interval '1 day' then
    raise exception 'Return date is in the future.' using errcode = '22023';
  end if;

  v_out := v_ri.qty_approved - v_ri.qty_returned - v_ri.qty_lost;
  if v_returned + v_lost > v_out then
    raise exception 'Only % still out for %.', v_out, v_code using errcode = '22023';
  end if;

  insert into public.loan_returns (request_item_id, qty_returned, qty_lost, note, returned_at, recorded_by)
  values (v_ri.id, v_returned, v_lost, app_private.nonblank(p_note), coalesce(p_returned_at, now()), (select auth.uid()));

  if v_returned > 0 then
    insert into public.stock_movements (item_id, qty_change, kind, request_item_id, reason, occurred_at, performed_by)
    values (v_ri.item_id, v_returned, 'RETURN', v_ri.id, app_private.nonblank(p_note),
            coalesce(p_returned_at, now()), (select auth.uid()));
  end if;

  update public.request_items
     set qty_returned = qty_returned + v_returned,
         qty_lost     = qty_lost + v_lost
   where id = v_ri.id;

  return query
  select v_out - v_returned - v_lost, i.on_hand from public.items i where i.id = v_ri.item_id;
end;
$$;

-- ---------------------------------------------------------------------
-- record_delivery / adjust_stock / set_stock_count
-- ---------------------------------------------------------------------
create function public.record_delivery(
  p_item_id      uuid,
  p_qty          integer,
  p_delivered_at timestamptz default now(),
  p_note         text default null
)
returns integer   -- on_hand after
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item public.items%rowtype;
begin
  perform app_private.require_admin();
  if p_qty is null or p_qty <= 0 then
    raise exception 'Delivered quantity must be at least 1.' using errcode = '22023';
  end if;
  if p_delivered_at > now() + interval '1 day' then
    raise exception 'Delivery date is in the future.' using errcode = '22023';
  end if;
  select * into v_item from public.items where id = p_item_id for update;
  if not found then
    raise exception 'Item not found.' using errcode = 'P0002';
  end if;
  if not v_item.is_active then
    raise exception '% is archived. Restore it first.', v_item.item_code using errcode = '55000';
  end if;

  insert into public.stock_movements (item_id, qty_change, kind, reason, occurred_at, performed_by)
  values (p_item_id, p_qty, 'DELIVERY', app_private.nonblank(p_note),
          coalesce(p_delivered_at, now()), (select auth.uid()));

  return (select on_hand from public.items where id = p_item_id);
end;
$$;

create function public.adjust_stock(p_item_id uuid, p_qty_change integer, p_reason text)
returns integer   -- on_hand after
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item public.items%rowtype;
begin
  perform app_private.require_admin();
  if p_qty_change is null or p_qty_change = 0 then
    raise exception 'The adjustment can''t be 0.' using errcode = '22023';
  end if;
  if app_private.nonblank(p_reason) is null then
    raise exception 'A reason is required for a stock adjustment.' using errcode = '22023';
  end if;
  select * into v_item from public.items where id = p_item_id for update;
  if not found then
    raise exception 'Item not found.' using errcode = 'P0002';
  end if;
  if v_item.on_hand + p_qty_change < 0 then
    raise exception 'That would make % negative (% on hand).', v_item.item_code, v_item.on_hand
      using errcode = '23514';
  end if;

  insert into public.stock_movements (item_id, qty_change, kind, reason, performed_by)
  values (p_item_id, p_qty_change, 'ADJUSTMENT', btrim(p_reason), (select auth.uid()));

  return (select on_hand from public.items where id = p_item_id);
end;
$$;

-- Physical count: records the difference as an ADJUSTMENT (nothing if equal).
create function public.set_stock_count(p_item_id uuid, p_counted integer, p_reason text)
returns integer   -- on_hand after (= p_counted)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item public.items%rowtype;
begin
  perform app_private.require_admin();
  if p_counted is null or p_counted < 0 then
    raise exception 'The count must be 0 or more.' using errcode = '22023';
  end if;
  if app_private.nonblank(p_reason) is null then
    raise exception 'A reason is required for a stock count.' using errcode = '22023';
  end if;
  select * into v_item from public.items where id = p_item_id for update;
  if not found then
    raise exception 'Item not found.' using errcode = 'P0002';
  end if;
  if p_counted <> v_item.on_hand then
    insert into public.stock_movements (item_id, qty_change, kind, reason, performed_by)
    values (p_item_id, p_counted - v_item.on_hand, 'ADJUSTMENT',
            btrim(p_reason) || ' (counted ' || p_counted || ', system had ' || v_item.on_hand || ')',
            (select auth.uid()));
  end if;
  return p_counted;
end;
$$;

-- ---------------------------------------------------------------------
-- archive_item / restore_item (C5: never delete)
-- ---------------------------------------------------------------------
create function public.archive_item(p_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  update public.items
     set is_active = false, archived_at = now(), archived_by = (select auth.uid())
   where id = p_item_id and is_active;
  if not found and not exists (select 1 from public.items where id = p_item_id) then
    raise exception 'Item not found.' using errcode = 'P0002';
  end if;
end;
$$;

create function public.restore_item(p_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  update public.items
     set is_active = true, archived_at = null, archived_by = null
   where id = p_item_id and not is_active;
  if not found and not exists (select 1 from public.items where id = p_item_id) then
    raise exception 'Item not found.' using errcode = 'P0002';
  end if;
end;
$$;

-- ---------------------------------------------------------------------
-- record_past_request: "Record past request" for outages (C16)
--
-- During an outage GSO hands items over and writes them down on paper.
-- When the system is back, the admin types each one in here. It is saved
-- directly as issued, dated when it really happened.
--
-- Stock:
--   * dated AT or AFTER the cutover count (settings.cutover_at): the items
--     physically left after the count, so stock is deducted now with ISSUE
--     rows dated on the original date.
--   * dated BEFORE the cutover count: the count already reflects it, so it
--     is recorded as history only (no stock change; a borrowable is
--     recorded as a closed loan).
-- Refused before the cutover has run (there is no count to compare with).
--
-- p_items: [{"item_id": "<uuid>", "qty": 2, "due_back": "2026-12-15"}, ...]
-- ---------------------------------------------------------------------
create function public.record_past_request(
  p_requested_at   timestamptz,
  p_reason         text,
  p_requester_name text,
  p_requester_type text,
  p_items          jsonb,
  p_student_no     text default null,
  p_contact_no     text default null,
  p_college        text default null,
  p_department     text default null
)
returns table (request_id uuid, ref_no text, stock_deducted boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cutover   timestamptz;
  v_deduct    boolean;
  v_facility  uuid;
  v_count     integer;
  v_request   public.supply_requests%rowtype;
  bad         record;
begin
  perform app_private.require_admin();

  v_cutover := (app_private.setting('cutover_at') #>> '{}')::timestamptz;
  if v_cutover is null then
    raise exception 'The cutover has not run yet, so past requests can''t be recorded.' using errcode = '55000';
  end if;
  if p_requested_at is null then
    raise exception 'Enter the date the items were handed over.' using errcode = '22023';
  end if;
  if p_requested_at > now() then
    raise exception 'The date can''t be in the future.' using errcode = '22023';
  end if;
  if app_private.nonblank(p_reason) is null then
    raise exception 'A reason is required (for example, power outage).' using errcode = '22023';
  end if;
  if app_private.nonblank(p_requester_name) is null then
    raise exception 'Enter the requester''s name.' using errcode = '22023';
  end if;
  if p_requester_type is null or p_requester_type not in ('student', 'faculty') then
    raise exception 'Requester type must be student or faculty.' using errcode = '22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Add at least one item.' using errcode = '22023';
  end if;

  if to_regclass('pg_temp.past_lines') is null then
    create temp table past_lines (item_id uuid, qty integer, due_back date) on commit drop;
  end if;
  truncate pg_temp.past_lines;
  begin
    insert into pg_temp.past_lines
    select (e ->> 'item_id')::uuid, (e ->> 'qty')::integer, (app_private.nonblank(e ->> 'due_back'))::date
    from jsonb_array_elements(p_items) e;
  exception when invalid_text_representation or numeric_value_out_of_range
                 or invalid_datetime_format or datetime_field_overflow then
    raise exception 'Each item needs a valid item_id, a whole-number qty and a valid due_back date.' using errcode = '22023';
  end;
  if exists (select 1 from pg_temp.past_lines where item_id is null or qty is null or qty <= 0) then
    raise exception 'Each item needs an item and a quantity of at least 1.' using errcode = '22023';
  end if;
  if (select count(*) from pg_temp.past_lines) <> (select count(distinct item_id) from pg_temp.past_lines) then
    raise exception 'The same item is listed twice. Combine them into one line.' using errcode = '22023';
  end if;
  select count(*) into v_count from pg_temp.past_lines l join public.items i on i.id = l.item_id;
  if v_count <> (select count(*) from pg_temp.past_lines) then
    raise exception 'One of the items was not found.' using errcode = '22023';
  end if;
  if (select count(distinct i.facility_id) from pg_temp.past_lines l join public.items i on i.id = l.item_id) > 1 then
    raise exception 'All items in one request must come from the same section.' using errcode = '22023';
  end if;
  select i.facility_id into v_facility from pg_temp.past_lines l join public.items i on i.id = l.item_id limit 1;

  v_deduct := p_requested_at >= v_cutover;

  if v_deduct then
    -- lock the items in a fixed order, then check stock
    perform 1 from public.items i where i.id in (select item_id from pg_temp.past_lines) order by i.id for update;
    select i.item_code, i.on_hand, l.qty into bad
    from pg_temp.past_lines l join public.items i on i.id = l.item_id
    where l.qty > i.on_hand
    order by i.item_code limit 1;
    if found then
      raise exception 'The system shows only % of % on hand, but % went out. Record the missing delivery or a stock count first.',
        bad.on_hand, bad.item_code, bad.qty using errcode = '23514';
    end if;
  end if;

  insert into public.supply_requests
    (ref_no, requester_name, requester_type, student_no, contact_no, college, department,
     facility_id, status, reviewed_by, reviewed_at, requested_at,
     is_backfill, backfill_reason, entered_by)
  values
    ('FL-' || to_char(p_requested_at at time zone 'Asia/Manila', 'YYYY') || '-'
       || lpad(nextval('public.supply_request_ref_seq')::text, 6, '0'),
     btrim(p_requester_name), p_requester_type, app_private.nonblank(p_student_no),
     app_private.nonblank(p_contact_no), app_private.nonblank(p_college), app_private.nonblank(p_department),
     v_facility, 'issued', (select auth.uid()), p_requested_at, p_requested_at,
     true, btrim(p_reason), (select auth.uid()))
  returning * into v_request;

  insert into public.request_items
    (request_id, item_id, qty_requested, qty_approved, due_back, loan_closed_at, loan_closed_note)
  select v_request.id, l.item_id, l.qty, l.qty, l.due_back,
         case when not v_deduct and i.item_type = 'borrowable' then now() end,
         case when not v_deduct and i.item_type = 'borrowable'
              then 'Recorded after the fact; dated before the cutover count, which already settled its stock.' end
  from pg_temp.past_lines l join public.items i on i.id = l.item_id;

  if v_deduct then
    insert into public.stock_movements (item_id, qty_change, kind, request_item_id, reason, occurred_at, performed_by)
    select ri.item_id, -ri.qty_approved, 'ISSUE', ri.id, 'Recorded after the fact: ' || btrim(p_reason),
           p_requested_at, (select auth.uid())
    from public.request_items ri
    where ri.request_id = v_request.id
    order by ri.item_id;
  end if;

  return query select v_request.id, v_request.ref_no, v_deduct;
end;
$$;

-- ---------------------------------------------------------------------
-- EXECUTE privileges (Supabase grants new functions to everyone by default)
-- ---------------------------------------------------------------------
revoke all on function
  public.submit_request(text, text, jsonb, text, text, text, text),
  public.approve_and_issue(uuid, jsonb),
  public.reject_request(uuid, text),
  public.cancel_request(uuid, text),
  public.record_return(uuid, integer, integer, text, timestamptz),
  public.record_delivery(uuid, integer, timestamptz, text),
  public.adjust_stock(uuid, integer, text),
  public.set_stock_count(uuid, integer, text),
  public.archive_item(uuid),
  public.restore_item(uuid),
  public.record_past_request(timestamptz, text, text, text, jsonb, text, text, text, text)
  from public, anon, authenticated;

grant execute on function public.submit_request(text, text, jsonb, text, text, text, text)
  to anon, authenticated, service_role;

grant execute on function
  public.approve_and_issue(uuid, jsonb),
  public.reject_request(uuid, text),
  public.cancel_request(uuid, text),
  public.record_return(uuid, integer, integer, text, timestamptz),
  public.record_delivery(uuid, integer, timestamptz, text),
  public.adjust_stock(uuid, integer, text),
  public.set_stock_count(uuid, integer, text),
  public.archive_item(uuid),
  public.restore_item(uuid),
  public.record_past_request(timestamptz, text, text, text, jsonb, text, text, text, text)
  to authenticated, service_role;
