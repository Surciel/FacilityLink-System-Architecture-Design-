-- Phase 2 ROLLBACK: removes what the Phase 2 migration added and puts back
-- the Phase 1 versions. Run by hand, only if the Phase 2 screens are also
-- rolled back (they call these functions). Not a migration.
--
-- Data note: settings rows for the lists and the office-staff flag on items
-- are removed. Requests, items and the ledger are not touched.

begin;

drop function if exists public.get_request_form_options();
drop function if exists public.list_requestable_items(text, text);
drop function if exists public.admin_list_requests(text, text, integer, integer, text);
drop function if exists public.admin_get_request(uuid);
drop function if exists public.admin_dashboard();
drop function if exists public.admin_list_items(boolean);
drop function if exists public.admin_item_movements(uuid, integer);
drop function if exists public.admin_list_units();
drop function if exists public.admin_list_facilities();
drop function if exists public.admin_list_open_loans();
drop function if exists public.admin_get_settings();
drop function if exists public.admin_update_setting(text, jsonb);
drop function if exists public.admin_add_unit(text);
drop function if exists public.save_item(uuid, text, text, uuid, uuid, text, numeric, integer, integer, boolean, integer);
drop function if exists app_private.request_json(uuid);
drop function if exists app_private.item_json(public.items);

-- submit_request: back to the Phase 1 version (and its own grants)
drop function if exists public.submit_request(text, text, jsonb, text, text, text, text);
drop function if exists app_private.requestable_items(text, text);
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

revoke all on function public.submit_request(text, text, jsonb, text, text, text, text) from public, anon, authenticated;
grant execute on function public.submit_request(text, text, jsonb, text, text, text, text)
  to anon, authenticated, service_role;

alter table public.items drop column if exists office_staff_may_request;

grant insert (item_code, description, facility_id, unit_id, item_type, unit_cost,
              critical_stock, stock_threshold)
  on public.items to authenticated;
grant update (item_code, description, facility_id, unit_id, item_type, unit_cost,
              critical_stock, stock_threshold)
  on public.items to authenticated;

delete from public.settings
 where key in ('colleges', 'offices', 'full_access_departments', 'facility_by_requester_type');

do $$
begin
  if exists (select 1 from pg_publication_tables
             where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'supply_requests') then
    alter publication supabase_realtime drop table public.supply_requests;
  end if;
end
$$;

commit;
