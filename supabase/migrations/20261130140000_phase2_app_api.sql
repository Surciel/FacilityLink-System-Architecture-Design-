-- Phase 2: what the new screens need (C8, C9, C11, C15)
--
-- * Read functions, so every screen talks to the database through
--   supabase.rpc(...) only. The admin ones check is_admin() and return
--   JSON shaped for the screen. The Inbox pages on the server (C8).
-- * save_item / add_unit / update_setting: the last direct writes the old
--   Inventory page did, now as checked functions. Direct INSERT/UPDATE on
--   items is taken away from clients.
-- * Settings (C15): college and office lists, which departments may
--   request every item, which section each requester type uses, and a
--   per-item "office staff may request" flag (replaces the hard-coded
--   OFFICE_ALLOWED_ITEMS list). submit_request now enforces these rules
--   instead of trusting the browser.
-- * Realtime for the Inbox on supply_requests.
--
-- Nothing here decides how loans count on SSMI/RIS (D6).

-- ---------------------------------------------------------------------
-- Schema additions
-- ---------------------------------------------------------------------
alter table public.items
  add column office_staff_may_request boolean not null default false;
comment on column public.items.office_staff_may_request is
  'Faculty outside the full-access departments (e.g. office staff) may request this item.';

-- The 8 items office staff could request (was OFFICE_ALLOWED_ITEMS in the
-- request page). Does nothing before the cutover has filled items; the
-- cutover script sets the same flags.
update public.items set office_staff_may_request = true
 where item_code in ('JMS134','JMS145','JMS059','JMS012','JMS087','JMS021','JMS010','JMS063A');

revoke insert, update on public.items from authenticated;   -- save_item() instead

insert into public.settings (key, value) values
  ('colleges', '["College of Engineering","College of Science","College of Humanities and Social Science","College of Business Administration","College of Education","College of Nursing","College of Information Systems and Technology Management"]'::jsonb),
  ('offices', '["IT Department","HR Department","Finance Department","Operations Department","Marketing Department","Academic Affairs","Administration","Library Services","Student Affairs","Research and Development"]'::jsonb),
  ('full_access_departments', '["Utility worker"]'::jsonb),
  ('facility_by_requester_type', '{"faculty":"JMS","student":"GYM-S"}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------
-- Which items a requester may ask for (section + office-staff rule).
create function app_private.requestable_items(p_requester_type text, p_department text)
returns setof public.items
language sql
stable
security definer
set search_path = ''
as $$
  select i.*
  from public.items i
  join public.facilities f on f.id = i.facility_id
  where i.is_active
    and f.code = (app_private.setting('facility_by_requester_type') ->> p_requester_type)
    and (
      p_requester_type <> 'faculty'
      or i.office_staff_may_request
      or coalesce(app_private.setting('full_access_departments'), '[]'::jsonb) ? coalesce(p_department, '')
    )
$$;

-- One request as JSON, with its lines.
create function app_private.request_json(p_request_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id, 'ref_no', r.ref_no, 'status', r.status,
    'requester_name', r.requester_name, 'requester_type', r.requester_type,
    'student_no', r.student_no, 'contact_no', r.contact_no,
    'college', r.college, 'department', r.department,
    'facility_code', f.code,
    'requested_at', r.requested_at, 'created_at', r.created_at,
    'reviewed_at', r.reviewed_at, 'reject_reason', r.reject_reason, 'cancel_reason', r.cancel_reason,
    'is_backfill', r.is_backfill, 'backfill_reason', r.backfill_reason,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', ri.id, 'item_id', i.id, 'item_code', i.item_code, 'description', i.description,
        'unit_name', u.name, 'item_type', i.item_type, 'on_hand', i.on_hand, 'is_active', i.is_active,
        'qty_requested', ri.qty_requested, 'qty_approved', ri.qty_approved,
        'qty_reason', ri.qty_reason, 'qty_note', ri.qty_note,
        'qty_returned', ri.qty_returned, 'qty_lost', ri.qty_lost, 'due_back', ri.due_back
      ) order by i.item_code)
      from public.request_items ri
      join public.items i on i.id = ri.item_id
      left join public.units u on u.pkid = i.unit_id
      where ri.request_id = r.id), '[]'::jsonb)
  )
  from public.supply_requests r
  left join public.facilities f on f.id = r.facility_id
  where r.id = p_request_id
$$;

create function app_private.item_json(p_item public.items)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_item.id, 'item_code', p_item.item_code, 'description', p_item.description,
    'facility_id', p_item.facility_id, 'facility_code', (select code from public.facilities where id = p_item.facility_id),
    'unit_id', p_item.unit_id, 'unit_name', (select name from public.units where pkid = p_item.unit_id),
    'item_type', p_item.item_type, 'unit_cost', p_item.unit_cost, 'on_hand', p_item.on_hand,
    'critical_stock', p_item.critical_stock, 'stock_threshold', p_item.stock_threshold,
    'office_staff_may_request', p_item.office_staff_may_request,
    'is_active', p_item.is_active, 'archived_at', p_item.archived_at,
    'qty_out_on_loan', coalesce((select sum(qty_out) from public.open_loans l where l.item_id = p_item.id), 0)
  )
$$;

revoke all on all functions in schema app_private from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Request page (anon)
-- ---------------------------------------------------------------------
create function public.get_request_form_options()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'colleges', coalesce(app_private.setting('colleges'), '[]'::jsonb),
    'offices', coalesce(app_private.setting('offices'), '[]'::jsonb),
    'full_access_departments', coalesce(app_private.setting('full_access_departments'), '[]'::jsonb)
  )
$$;

create function public.list_requestable_items(p_requester_type text, p_department text default null)
returns table (id uuid, item_code text, description text, unit_name text, on_hand integer)
language sql
stable
security definer
set search_path = ''
as $$
  select i.id, i.item_code, i.description, u.name, i.on_hand
  from app_private.requestable_items(p_requester_type, p_department) i
  left join public.units u on u.pkid = i.unit_id
  order by i.item_code
$$;

-- submit_request: same as Phase 1, plus the section and office-staff rules.
create or replace function public.submit_request(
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
  v_department  text := app_private.nonblank(p_department);
  v_limit       integer := coalesce((app_private.setting('max_requests_per_hour'))::text::integer, 5);
  v_recent      integer;
  v_count       integer;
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
  if p_requester_type = 'faculty' and v_department is null then
    raise exception 'Please choose your department.' using errcode = '22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Add at least one item.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_items) > 50 then
    raise exception 'Too many items in one request (max 50).' using errcode = '22023';
  end if;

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

  -- Every item must be one this requester may ask for
  select count(*) into v_count
  from pg_temp.submit_lines l
  join app_private.requestable_items(p_requester_type, v_department) i on i.id = l.item_id;
  if v_count <> (select count(*) from pg_temp.submit_lines) then
    raise exception 'One of the items is not available to you.' using errcode = '22023';
  end if;
  select i.facility_id into v_facility
  from pg_temp.submit_lines l join public.items i on i.id = l.item_id
  limit 1;

  select i.item_code, i.description, i.on_hand, l.qty into bad
  from pg_temp.submit_lines l join public.items i on i.id = l.item_id
  where l.qty > i.on_hand
  order by i.item_code
  limit 1;
  if found then
    raise exception 'Requested quantity for "%" exceeds available stock (%).', bad.description, bad.on_hand
      using errcode = '22023';
  end if;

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
     app_private.nonblank(p_college), v_department, v_facility)
  returning * into v_request;

  insert into public.request_items (request_id, item_id, qty_requested)
  select v_request.id, l.item_id, l.qty from pg_temp.submit_lines l;

  return query select v_request.id, v_request.ref_no;
end;
$$;

-- ---------------------------------------------------------------------
-- Admin reads
-- ---------------------------------------------------------------------
-- Inbox, paged on the server. p_status: pending | issued | rejected | cancelled | all
create function public.admin_list_requests(
  p_status text default 'pending',
  p_search text default null,
  p_limit  integer default 20,
  p_offset integer default 0,
  p_sort   text default 'newest'      -- newest | oldest
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := '%' || lower(coalesce(btrim(p_search), '')) || '%';
  v_total  integer;
  v_rows   jsonb;
begin
  perform app_private.require_admin();
  if p_status not in ('pending', 'issued', 'rejected', 'cancelled', 'all') then
    raise exception 'Unknown status %.', p_status using errcode = '22023';
  end if;

  with matched as (
    select r.id, r.requested_at, r.ref_no
    from public.supply_requests r
    where (p_status = 'all' or r.status = p_status)
      and (coalesce(btrim(p_search), '') = ''
        or lower(r.requester_name) like v_search
        or lower(r.ref_no) like v_search
        or lower(coalesce(r.department, '')) like v_search
        or lower(coalesce(r.college, '')) like v_search
        or lower(coalesce(r.student_no, '')) like v_search
        or exists (select 1 from public.request_items ri join public.items i on i.id = ri.item_id
                   where ri.request_id = r.id
                     and (lower(i.description) like v_search or lower(i.item_code) like v_search)))
  )
  select (select count(*) from matched),
         coalesce((select jsonb_agg(app_private.request_json(m.id)
                                    order by case when p_sort = 'oldest' then m.requested_at end asc,
                                             case when p_sort = 'oldest' then m.ref_no end asc,
                                             m.requested_at desc, m.ref_no desc)
                   from (select * from matched
                         order by case when p_sort = 'oldest' then requested_at end asc,
                                  case when p_sort = 'oldest' then ref_no end asc,
                                  requested_at desc, ref_no desc
                         limit greatest(1, least(coalesce(p_limit, 20), 100))
                         offset greatest(0, coalesce(p_offset, 0))) m), '[]'::jsonb)
    into v_total, v_rows;

  return jsonb_build_object('total', v_total, 'rows', v_rows);
end;
$$;

create function public.admin_get_request(p_request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return app_private.request_json(p_request_id);
end;
$$;

create function public.admin_dashboard()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  perform app_private.require_admin();
  return jsonb_build_object(
    'total_items',    (select count(*) from public.items where is_active),
    'pending_count',  (select count(*) from public.supply_requests where status = 'pending'),
    'stale_pending',  (select count(*) from public.supply_requests
                       where status = 'pending' and (requested_at at time zone 'Asia/Manila')::date < v_today),
    'requests_today', (select count(*) from public.supply_requests
                       where (requested_at at time zone 'Asia/Manila')::date = v_today),
    'issued_today',   (select count(*) from public.supply_requests
                       where status = 'issued' and (reviewed_at at time zone 'Asia/Manila')::date = v_today),
    'open_loans',     (select count(*) from public.open_loans),
    'overdue_loans',  (select count(*) from public.open_loans where is_overdue),
    'low_stock', coalesce((
      select jsonb_agg(app_private.item_json(i) order by
               case when i.stock_threshold > 0 then i.on_hand::numeric / i.stock_threshold else 1 end, i.item_code)
      from public.items i
      where i.is_active and i.stock_threshold is not null and i.on_hand <= i.stock_threshold), '[]'::jsonb),
    'recent', coalesce((
      select jsonb_agg(app_private.request_json(r.id) order by r.requested_at desc, r.ref_no desc)
      from (select id, requested_at, ref_no from public.supply_requests order by requested_at desc, ref_no desc limit 8) r), '[]'::jsonb)
  );
end;
$$;

create function public.admin_list_items(p_include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return coalesce((
    select jsonb_agg(app_private.item_json(i) order by i.description, i.item_code)
    from public.items i
    where p_include_archived or i.is_active), '[]'::jsonb);
end;
$$;

create function public.admin_item_movements(p_item_id uuid, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', s.id, 'kind', s.kind, 'qty_change', s.qty_change, 'reason', s.reason,
      'occurred_at', s.occurred_at, 'created_at', s.created_at,
      'ref_no', r.ref_no, 'requester_name', r.requester_name
    ) order by s.occurred_at desc, s.id desc)
    from (select * from public.stock_movements where item_id = p_item_id
          order by occurred_at desc, id desc limit greatest(1, least(coalesce(p_limit, 50), 500))) s
    left join public.request_items ri on ri.id = s.request_item_id
    left join public.supply_requests r on r.id = ri.request_id), '[]'::jsonb);
end;
$$;

create function public.admin_list_units()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', pkid, 'name', name) order by name)
                   from public.units), '[]'::jsonb);
end;
$$;

create function public.admin_list_facilities()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'is_active', is_active) order by code)
                   from public.facilities), '[]'::jsonb);
end;
$$;

create function public.admin_list_open_loans()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return coalesce((select jsonb_agg(to_jsonb(l) order by l.is_overdue desc, l.due_back nulls last, l.issued_at)
                   from public.open_loans l), '[]'::jsonb);
end;
$$;

create function public.admin_get_settings()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  return coalesce((select jsonb_object_agg(key, value) from public.settings), '{}'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------
-- Admin writes
-- ---------------------------------------------------------------------
create function public.admin_update_setting(p_key text, p_value jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.require_admin();
  case p_key
    when 'allow_over_issue' then
      if jsonb_typeof(p_value) <> 'boolean' then
        raise exception 'allow_over_issue must be true or false.' using errcode = '22023';
      end if;
    when 'max_requests_per_hour' then
      if jsonb_typeof(p_value) <> 'number' or (p_value::text)::numeric not between 1 and 100
         or (p_value::text)::numeric <> trunc((p_value::text)::numeric) then
        raise exception 'max_requests_per_hour must be a whole number from 1 to 100.' using errcode = '22023';
      end if;
    when 'colleges', 'offices', 'full_access_departments' then
      if jsonb_typeof(p_value) <> 'array'
         or exists (select 1 from jsonb_array_elements(p_value) e
                    where jsonb_typeof(e) <> 'string' or btrim(e #>> '{}') = '') then
        raise exception '% must be a list of names.', p_key using errcode = '22023';
      end if;
    else
      raise exception 'Unknown or read-only setting %.', p_key using errcode = '22023';
  end case;

  update public.settings
     set value = p_value, updated_at = now(), updated_by = (select auth.uid())
   where key = p_key;
  if not found then
    insert into public.settings (key, value, updated_by) values (p_key, p_value, (select auth.uid()));
  end if;
end;
$$;

create function public.admin_add_unit(p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform app_private.require_admin();
  if app_private.nonblank(p_name) is null then
    raise exception 'Enter a unit name.' using errcode = '22023';
  end if;
  if exists (select 1 from public.units where lower(name) = lower(btrim(p_name))) then
    raise exception 'Unit "%" already exists.', btrim(p_name) using errcode = '23505';
  end if;
  insert into public.units (name, created_at) values (btrim(p_name), now()) returning pkid into v_id;
  return v_id;
end;
$$;

-- Create (p_item_id null) or edit an item. Stock is never set here, except
-- an optional starting count for a new item (recorded as an OPENING row).
create function public.save_item(
  p_item_id                  uuid,
  p_item_code                text,
  p_description              text,
  p_unit_id                  uuid,
  p_facility_id              uuid,
  p_item_type                text,
  p_unit_cost                numeric,
  p_critical_stock           integer,
  p_stock_threshold          integer,
  p_office_staff_may_request boolean default false,
  p_initial_count            integer default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code  text := app_private.nonblank(p_item_code);
  v_desc  text := app_private.nonblank(p_description);
  v_item  public.items%rowtype;
  v_id    uuid;
begin
  perform app_private.require_admin();
  if v_code is null or v_desc is null then
    raise exception 'Item code and description are required.' using errcode = '22023';
  end if;
  if p_item_type is null or p_item_type not in ('consumable', 'borrowable') then
    raise exception 'Type must be consumable or borrowable.' using errcode = '22023';
  end if;
  if coalesce(p_unit_cost, 0) < 0 or coalesce(p_critical_stock, 0) < 0 or coalesce(p_stock_threshold, 0) < 0 then
    raise exception 'Cost and stock levels can''t be negative.' using errcode = '22023';
  end if;
  if exists (select 1 from public.items where lower(item_code) = lower(v_code) and id is distinct from p_item_id) then
    raise exception 'Item code % is already used.', v_code using errcode = '23505';
  end if;
  if exists (select 1 from public.items where lower(description) = lower(v_desc) and id is distinct from p_item_id) then
    raise exception 'An item called "%" already exists.', v_desc using errcode = '23505';
  end if;
  if p_unit_id is not null and not exists (select 1 from public.units where pkid = p_unit_id) then
    raise exception 'Unit not found.' using errcode = '22023';
  end if;
  if p_facility_id is not null and not exists (select 1 from public.facilities where id = p_facility_id) then
    raise exception 'Section not found.' using errcode = '22023';
  end if;

  if p_item_id is null then
    if p_initial_count is not null and p_initial_count < 0 then
      raise exception 'Starting count can''t be negative.' using errcode = '22023';
    end if;
    insert into public.items (item_code, description, facility_id, unit_id, item_type, unit_cost,
                              critical_stock, stock_threshold, office_staff_may_request)
    values (v_code, v_desc, p_facility_id, p_unit_id, p_item_type, p_unit_cost,
            p_critical_stock, p_stock_threshold, coalesce(p_office_staff_may_request, false))
    returning id into v_id;
    if coalesce(p_initial_count, 0) > 0 then
      insert into public.stock_movements (item_id, qty_change, kind, reason, performed_by)
      values (v_id, p_initial_count, 'OPENING', 'Starting count when the item was added', (select auth.uid()));
    end if;
    return v_id;
  end if;

  select * into v_item from public.items where id = p_item_id for update;
  if not found then
    raise exception 'Item not found.' using errcode = 'P0002';
  end if;
  if v_item.item_type <> p_item_type and exists (select 1 from public.open_loans where item_id = p_item_id) then
    raise exception 'Can''t change the type while some are out on loan.' using errcode = '55000';
  end if;
  update public.items
     set item_code = v_code, description = v_desc, facility_id = p_facility_id, unit_id = p_unit_id,
         item_type = p_item_type, unit_cost = p_unit_cost, critical_stock = p_critical_stock,
         stock_threshold = p_stock_threshold,
         office_staff_may_request = coalesce(p_office_staff_may_request, false)
   where id = p_item_id;
  return p_item_id;
end;
$$;

-- ---------------------------------------------------------------------
-- Realtime for the Inbox (Supabase only; RLS still applies)
-- ---------------------------------------------------------------------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'supply_requests') then
    alter publication supabase_realtime add table public.supply_requests;
  end if;
end
$$;

-- ---------------------------------------------------------------------
-- EXECUTE privileges
-- ---------------------------------------------------------------------
revoke all on function
  public.get_request_form_options(),
  public.list_requestable_items(text, text),
  public.admin_list_requests(text, text, integer, integer, text),
  public.admin_get_request(uuid),
  public.admin_dashboard(),
  public.admin_list_items(boolean),
  public.admin_item_movements(uuid, integer),
  public.admin_list_units(),
  public.admin_list_facilities(),
  public.admin_list_open_loans(),
  public.admin_get_settings(),
  public.admin_update_setting(text, jsonb),
  public.admin_add_unit(text),
  public.save_item(uuid, text, text, uuid, uuid, text, numeric, integer, integer, boolean, integer)
  from public, anon, authenticated;

grant execute on function
  public.get_request_form_options(),
  public.list_requestable_items(text, text)
  to anon, authenticated, service_role;

grant execute on function
  public.admin_list_requests(text, text, integer, integer, text),
  public.admin_get_request(uuid),
  public.admin_dashboard(),
  public.admin_list_items(boolean),
  public.admin_item_movements(uuid, integer),
  public.admin_list_units(),
  public.admin_list_facilities(),
  public.admin_list_open_loans(),
  public.admin_get_settings(),
  public.admin_update_setting(text, jsonb),
  public.admin_add_unit(text),
  public.save_item(uuid, text, text, uuid, uuid, text, numeric, integer, integer, boolean, integer)
  to authenticated, service_role;
